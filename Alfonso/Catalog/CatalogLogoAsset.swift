import CoreFoundation
import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

struct CatalogLogoHash: Hashable, Sendable {
    let text: String

    init?(_ text: String) {
        guard text.utf8.count == 64, text.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) })
        else { return nil }
        self.text = text
    }
}

enum CatalogLogoImage {
    static let byteLimit = 262_144
    // One thumbnail covers every Catalog symbol slot through 3× display scale.
    static let thumbnailEdge = 96

    static func decode(_ data: Data, matching hash: CatalogLogoHash) -> CGImage? {
        guard data.count <= byteLimit,
              SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == hash.text,
              isStillPNG(data),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetType(source) as String? == UTType.png.identifier,
              CGImageSourceGetCount(source) == 1,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              properties[kCGImagePropertyPixelWidth] as? Int == 512,
              properties[kCGImagePropertyPixelHeight] as? Int == 512,
              CGImageSourceGetStatus(source) == .statusComplete
        else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: thumbnailEdge,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete
        else { return nil }
        return rounded(image)
    }

    /// Some vendors publish only a full square tile. Every logo gets an app
    /// icon's corners here, in the picture itself, because the view that shows
    /// it has the symbol's size and isn't square. Nothing is drawn behind it:
    /// a transparent logo keeps its own shape on light and dark.
    private static func rounded(_ image: CGImage) -> CGImage? {
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        guard let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let radius = bounds.width / 5
        context.addPath(CGPath(roundedRect: bounds, cornerWidth: radius, cornerHeight: radius, transform: nil))
        context.clip()
        context.draw(image, in: bounds)
        return context.makeImage()
    }

    private static func isStillPNG(_ data: Data) -> Bool {
        data.withUnsafeBytes { bytes in
            guard bytes.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]) else { return false }
            func word(at offset: Int) -> UInt32 {
                (UInt32(bytes[offset]) << 24) | (UInt32(bytes[offset + 1]) << 16)
                    | (UInt32(bytes[offset + 2]) << 8) | UInt32(bytes[offset + 3])
            }
            // ImageIO can show the first frame of an APNG, and can render some
            // truncated images. Require a still PNG with a complete end chunk.
            var offset = 8
            while bytes.count - offset >= 12 {
                let length = Int(word(at: offset))
                guard length <= bytes.count - offset - 12 else { return false }
                let end = offset + length + 12
                switch word(at: offset + 4) {
                case 0x6163544C, 0x6663544C, 0x66644154: return false // acTL, fcTL, fdAT
                case 0x49454E44: return length == 0 && end == bytes.count // IEND
                default: offset = end
                }
            }
            return false
        }
    }
}

enum CatalogLogoDownload: Sendable {
    case received(Data)
    case refused
    case unavailable
}

protocol CatalogLogoSource: Sendable {
    func download(_ hash: CatalogLogoHash) async -> CatalogLogoDownload
}

final class CatalogLogoNetwork: CatalogLogoSource {
    private let session: URLSession

    init(configuration: URLSessionConfiguration = .ephemeral) {
        configuration.timeoutIntervalForRequest = 10
        configuration.timeoutIntervalForResource = 10
        session = CatalogPublicClient.makeSession(configuration: configuration)
    }

    func download(_ hash: CatalogLogoHash) async -> CatalogLogoDownload {
        let url = CatalogPublicClient.origin.appendingPathComponent("v1/connectors/icons/\(hash.text)")
        var request = URLRequest(url: url)
        request.httpShouldHandleCookies = false
        do {
            let (bytes, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse, http.url == url else {
                bytes.task.cancel()
                return .refused
            }
            guard http.statusCode == 200 else {
                bytes.task.cancel()
                switch http.statusCode {
                case 408, 429, 500..<600: return .unavailable
                default: return .refused
                }
            }
            guard http.expectedContentLength <= Int64(CatalogLogoImage.byteLimit) else {
                bytes.task.cancel()
                return .refused
            }
            var data = Data()
            for try await byte in bytes {
                data.append(byte)
                if data.count > CatalogLogoImage.byteLimit {
                    bytes.task.cancel()
                    return .refused
                }
            }
            return .received(data)
        } catch {
            return .unavailable
        }
    }

    deinit { session.invalidateAndCancel() }
}
