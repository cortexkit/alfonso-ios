import ImageIO
import Testing
import UIKit
import UniformTypeIdentifiers
@testable import Alfonso
@testable import AlfonsoTestSupport

/// A photograph is sent as JPEG; a screenshot keeps its lossless text.
///
/// PNG used to be taken whenever it fitted the byte ceiling, and a photograph's
/// PNG fits easily while being many times the size of its JPEG — two ordinary
/// phone photos were staged at 16 MB and 14.6 MB, minutes of upload for an
/// image indistinguishable from a one-megabyte one.
@MainActor
@Suite("photo encoding choice")
struct PhotoEncodingChoiceTests {
    private var bothTypes: AttachmentCapability {
        AttachmentCapability(
            acceptsAttachments: true,
            acceptedMimeTypes: ["image/png", "image/jpeg"])
    }

    /// Detail at pixel scale, which is what PNG cannot compress.
    ///
    /// Drawn per pixel from a fixed sequence rather than in blocks: blocks are
    /// flat regions, and PNG compresses those well enough that the image stops
    /// standing in for a photograph at all — a first attempt at this fixture used
    /// two-pixel squares and PNG beat JPEG on it, which would have made the test
    /// pass for the wrong reason.
    private func photograph() -> UIImage {
        let width = 600
        let height = 450
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        var seed: UInt64 = 0x2545_F491_4F6C_DD1D
        for index in stride(from: 0, to: pixels.count, by: 4) {
            seed ^= seed << 13
            seed ^= seed >> 7
            seed ^= seed << 17
            pixels[index] = UInt8(truncatingIfNeeded: seed)
            pixels[index + 1] = UInt8(truncatingIfNeeded: seed >> 16)
            pixels[index + 2] = UInt8(truncatingIfNeeded: seed >> 32)
            pixels[index + 3] = 255
        }
        let provider = CGDataProvider(data: Data(pixels) as CFData)!
        let cgImage = CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
            bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false,
            intent: .defaultIntent)!
        return UIImage(cgImage: cgImage)
    }

    /// Flat colour and hard edges, which is what PNG is for.
    private func screenshot() -> UIImage {
        let size = CGSize(width: 1200, height: 900)
        return UIGraphicsImageRenderer(size: size).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            UIColor.black.setFill()
            for row in 0..<20 {
                context.fill(CGRect(x: 40, y: 40 + row * 40, width: 700, height: 12))
            }
        }
    }

    @Test func aPhotographIsSentAsJpeg() throws {
        let prepared = try #require(
            AttachmentPreparer.prepare(photograph(), capability: bothTypes))

        #expect(prepared.mime == "image/jpeg", """
            a continuous-tone image was staged as \(prepared.mime) at \
            \(prepared.data.count) bytes, which is the encoding that cannot \
            compress it
            """)
    }

    @Test func aScreenshotKeepsItsLosslessText() throws {
        let prepared = try #require(
            AttachmentPreparer.prepare(screenshot(), capability: bothTypes))

        #expect(prepared.mime == "image/png", """
            flat colour with sharp edges was staged as \(prepared.mime), losing \
            the crispness PNG exists to keep
            """)
    }

    /// The choice must actually save bytes, not merely change the label.
    @Test func theChosenEncodingIsTheSmallerOne() throws {
        let image = photograph()
        let prepared = try #require(
            AttachmentPreparer.prepare(image, capability: bothTypes))
        let asPNG = try #require(image.pngData())

        #expect(prepared.data.count < asPNG.count / 2, """
            staging chose \(prepared.data.count) bytes where PNG was \
            \(asPNG.count) — no meaningful saving
            """)
    }

    /// A session that takes only PNG still gets one.
    @Test func aPngOnlySessionStillReceivesAnImage() throws {
        let pngOnly = AttachmentCapability(
            acceptsAttachments: true, acceptedMimeTypes: ["image/png"])

        let prepared = try #require(
            AttachmentPreparer.prepare(photograph(), capability: pngOnly))

        #expect(prepared.mime == "image/png", """
            a preference for JPEG left a PNG-only session with nothing to send
            """)
    }

    /// The privacy policy says that a photo is sent without the place where it was taken. A photo from the library
    /// arrives here as the camera has written it.
    @Test(arguments: [UTType.jpeg, .heic, .png], [true, false])
    func thePlaceAndTheTimeOfAPhotoStayOnThePhone(taken type: UTType, sentAsPNG: Bool) throws {
        func details(of bytes: Data) throws -> (place: Bool, time: Bool) {
            let source = try #require(CGImageSourceCreateWithData(bytes as CFData, nil))
            let all = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
            let exif = all[kCGImagePropertyExifDictionary] as? [CFString: Any]
            return (all[kCGImagePropertyGPSDictionary] != nil, exif?[kCGImagePropertyExifDateTimeOriginal] != nil)
        }
        let taken = NSMutableData()
        let file = try #require(CGImageDestinationCreateWithData(taken, type.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(file, try #require(photograph().cgImage), [
            kCGImagePropertyGPSDictionary: [
                kCGImagePropertyGPSLatitude: 12.5, kCGImagePropertyGPSLatitudeRef: "N",
                kCGImagePropertyGPSLongitude: 34.5, kCGImagePropertyGPSLongitudeRef: "E",
            ] as [CFString: Any],
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2026:01:02 03:04:05"] as [CFString: Any],
        ] as CFDictionary)
        try #require(CGImageDestinationFinalize(file))
        try #require(try details(of: taken as Data) == (true, true))

        let sent = try #require(AttachmentPreparer.prepare(data: taken as Data, capability: AttachmentCapability(
            acceptsAttachments: true, acceptedMimeTypes: [sentAsPNG ? "image/png" : "image/jpeg"])))
        #expect(try details(of: sent.data) == (false, false))
    }
}
