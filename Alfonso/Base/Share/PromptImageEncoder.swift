import Foundation
import ImageIO
import UniformTypeIdentifiers

package enum PromptImageEncoder {
    package enum Failure: Error { case tooLarge }

    /// If decoding is needed, decode only a bounded raster. Folder uploads never enter this encoder.
    package static func encode(_ data: Data, maxBytes: Int?, maxDimension: Int?) throws -> Data {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) > 0 else { return data }
        let budget = maxBytes ?? 3_750_000
        var edge = maxDimension ?? 2048
        guard budget > 1, edge > 0 else { throw Failure.tooLarge }
        if data.count <= budget, canReuse(source, maxDimension: edge) { return data }
        while edge > 0 {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: edge,
                kCGImageSourceShouldCacheImmediately: true,
            ]
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { throw Failure.tooLarge }
            for quality in [0.85, 0.65, 0.45, 0.25] {
                let bytes = NSMutableData()
                if let destination = CGImageDestinationCreateWithData(bytes, UTType.jpeg.identifier as CFString, 1, nil) {
                    CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
                    if CGImageDestinationFinalize(destination), bytes.length < budget { return bytes as Data }
                }
            }
            edge = edge > 1 ? edge / 2 : 0
        }
        throw Failure.tooLarge
    }

    /// The longest side in pixels. Nil when it's no picture.
    package static func longSide(of data: Data) -> Int? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return max(width, height)
    }

    private static func canReuse(_ source: CGImageSource, maxDimension: Int) -> Bool {
        // Keep fitting bytes to avoid compressing the photo twice. Changing the bytes
        // after the upload has begun changes their hash, so the caller has to start a new upload.
        // Keep rotated photos and photos with location metadata on the re-encode path.
        guard let type = CGImageSourceGetType(source) as String?,
              type == UTType.jpeg.identifier || type == UTType.png.identifier,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0, max(width, height) <= maxDimension,
              properties[kCGImagePropertyGPSDictionary] == nil else { return false }
        let orientation = properties[kCGImagePropertyOrientation]
        return orientation == nil || orientation as? Int == 1
    }
}
