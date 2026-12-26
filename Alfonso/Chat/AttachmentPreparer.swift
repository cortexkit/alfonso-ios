import Foundation
#if canImport(UIKit)
import ImageIO
import UIKit
#endif

/// Turns a picked or pasted image into something a session will accept.
///
/// A session states a limit in ENCODED BYTES, which does not bound pixel dimensions:
/// a camera image can satisfy the byte limit and still carry many times the
/// resolution anything downstream will use. So the size is reduced here, before
/// encoding, rather than only when an encoding overflows.
enum AttachmentPreparer {

    /// The longest edge an image is reduced to before encoding.
    ///
    /// Sent pixels are the ceiling on what any reader can later zoom into — the
    /// image viewer magnifies transcripts on every device, so resolution discarded
    /// here is unrecoverable everywhere downstream. A phone screenshot (~2556 px
    /// tall) must survive untouched: shrinking it blurs exactly the small text a
    /// reader zooms in to read. This limit therefore sits above every current
    /// phone screen while still reining in camera sensors, whose 8000 px sides
    /// are upload weight with no legible text to protect.
    static let maximumPixelEdge: CGFloat = 4096

    /// JPEG quality used when PNG exceeds the byte limit.
    ///
    /// Reached only after PNG is tried and rejected for size. PNG is lossless, so a
    /// screenshot keeps its sharp text edges; JPEG trades that away for a smaller
    /// file, which is the right trade only when PNG will not fit.
    static let jpegQuality: CGFloat = 0.8

    /// How much larger than its JPEG a PNG may be and still be preferred.
    ///
    /// Lossless is worth some extra bytes and not unlimited ones. A screenshot's
    /// PNG lands at or below its JPEG, so it clears this comfortably; a
    /// photograph's runs to ten times or more and does not.
    static let pngSizePremium: Double = 1.5

    #if canImport(UIKit)
    /// Whether decoded image input has an encoding path the session will accept.
    ///
    /// Input such as HEIC is not sent in its original type: preparation redraws it as
    /// PNG or JPEG, so eligibility follows those possible outputs rather than the
    /// provider's source MIME type.
    static func canPrepareImage(for capability: AttachmentCapability) -> Bool {
        capability.isOffered && capability.acceptedMimeTypes.contains {
            $0 == "image/png" || $0 == "image/jpeg"
        }
    }

    /// Prepares an image for a session, or returns nil when it cannot be made to fit.
    ///
    /// Reduced to `maximumPixelEdge` first, then tried as PNG and finally as JPEG.
    /// PNG precedes JPEG because it is lossless and keeps text edges sharp; JPEG is
    /// used only when the PNG exceeds the byte limit.
    ///
    /// Honours the session's accepted types, so a session that takes only PNG never
    /// receives a JPEG produced by the fallback.
    static func prepare(
        _ image: UIImage,
        filename: String = "image.png",
        capability: AttachmentCapability
    ) -> MessageAttachment? {
        // The file's own bytes, matching what the host bounds and what the policy
        // check applies — comparing an encoded size here would reject encodings the
        // host would have accepted.
        let limit = AttachmentPolicy.maximumBytes
        let acceptsPNG = capability.acceptedMimeTypes.contains("image/png")
        let acceptsJPEG = capability.acceptedMimeTypes.contains("image/jpeg")

        // Reduced unconditionally, not only when an encoding overflows. The byte
        // limit does not bound pixel dimensions, so a camera image can pass it while
        // still carrying resolution nothing downstream uses — paid for in upload time.
        //
        // `downscaled` returns the image unchanged when its longest edge is already
        // within the limit AND it is stored upright, so a small screenshot is never
        // re-rendered. A rotated camera photo is redrawn even when it fits, because
        // PNG encoding drops the rotation flag.
        let scaled = downscaled(image, longestEdge: maximumPixelEdge)

        // BOTH ENCODINGS, THEN CHOSE BETWEEN THEM — rather than PNG first and JPEG
        // only when PNG overflowed. PNG was accepted whenever it fitted the byte
        // ceiling, and a photograph's PNG fits easily while being ten times the
        // size of its JPEG: two ordinary phone photos went out at 16 MB and
        // 14.6 MB, minutes of upload for an image nobody could tell apart from a
        // one-megabyte one.
        //
        // The ratio between the two encodings is what separates the cases, so no
        // guess about the picture's CONTENT is needed. A screenshot is flat colour
        // and sharp edges, which is what PNG is good at — its PNG comes out near
        // or below its JPEG. A photograph is continuous tone, which PNG cannot
        // compress, so its PNG comes out several times larger. Keeping PNG only
        // while it stays close to JPEG preserves crisp text where it matters and
        // refuses to pay ten times the bytes where it does not.
        let png = acceptsPNG ? scaled.pngData() : nil
        let jpeg = acceptsJPEG ? scaled.jpegData(compressionQuality: jpegQuality) : nil

        if let png, png.count <= limit,
           jpeg.map({ Double(png.count) <= Double($0.count) * pngSizePremium }) ?? true {
            return MessageAttachment(mime: "image/png", filename: filename, data: png)
        }

        if let jpeg, jpeg.count <= limit {
            return MessageAttachment(
                mime: "image/jpeg", filename: jpegName(from: filename), data: jpeg)
        }

        // PNG remains the fallback when JPEG is the one that will not fit, so a
        // session accepting both still sends rather than refusing over a
        // preference.
        if let png, png.count <= limit {
            return MessageAttachment(mime: "image/png", filename: filename, data: png)
        }

        // No route produced an acceptable attachment: every accepted type either
        // exceeded the byte limit or failed to encode, or the session accepts neither
        // PNG nor JPEG. Returning nil rather than the smallest attempt, so the caller
        // reports a refusal instead of silently sending a degraded image.
        return nil
    }

    /// Decodes picked bytes for the composer's background preparation closure.
    ///
    /// Keeping the closure's input as `Data` means a camera-sized `UIImage` never
    /// has to be retained by the chip or transferred between executors.
    static func prepare(
        data: Data,
        filename: String = "image.png",
        capability: AttachmentCapability
    ) -> MessageAttachment? {
        guard let image = UIImage(data: data) else { return nil }
        return prepare(image, filename: filename, capability: capability)
    }

    /// Accepts a file as it is, for types this app must not re-encode.
    ///
    /// An image is re-encoded because it can be made smaller without losing what it
    /// says. A document cannot: re-encoding a PDF would either change it or fail, so
    /// the only honest options are to send the bytes or to refuse them.
    ///
    /// Inline attachments must match the session's accepted types. Project uploads
    /// are different: the agent receives a path and can read the file with tools,
    /// so a type the model cannot take inline is still useful.
    static func prepareFile(
        data: Data,
        mime: String,
        filename: String,
        capability: AttachmentCapability
    ) -> (attachment: MessageAttachment?, refusal: AttachmentRefusal?) {
        guard capability.acceptsMime(mime) else {
            return (nil, .wrongType(mime))
        }
        guard data.count <= AttachmentPolicy.maximumBytes else {
            return (nil, .tooLarge(limitBytes: AttachmentPolicy.maximumBytes))
        }
        return (MessageAttachment(mime: mime, filename: filename, data: data), nil)
    }

    /// A small copy of an image, kept beside this device's own sent record.
    ///
    /// Exists because a landed photo is invisible in a transcript page: the host
    /// serves text and tool activity, so a file part is never described and a photo
    /// message comes back with nothing to draw.
    ///
    /// Sized to be recognised in a conversation rather than examined — a few
    /// kilobytes, so two hundred records cost little — and always JPEG, since a
    /// thumbnail has no transparency worth keeping and PNG at this size is several
    /// times larger for no visible gain.
    static func thumbnail(for data: Data, mime: String) -> Data? {
        guard mime.hasPrefix("image/"),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetType(source) != nil,
              CGImageSourceGetCount(source) > 0
        else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: Int(thumbnailLongestEdge),
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(
            source, 0, options as CFDictionary)
        else { return nil }
        return UIImage(cgImage: image).jpegData(compressionQuality: thumbnailQuality)
    }

    /// A thumbnail for the composer, read from an image file as cheaply as the
    /// file allows.
    ///
    /// Unlike `thumbnail(for:mime:)`, this takes the small image a camera embeds
    /// in the file when there is one, rather than decoding the whole photo, so
    /// it is ready in a few milliseconds. That embedded image can be smaller
    /// than `maxPixelSize`; the caller decides whether to replace it later.
    /// Decoded here, off the main thread, so drawing it costs nothing more.
    static func quickThumbnail(at url: URL, maxPixelSize: CGFloat) -> UIImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              CGImageSourceGetCount(source) > 0
        else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageIfAbsent: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: Int(maxPixelSize),
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(
            source, 0, options as CFDictionary)
        else { return nil }
        return UIImage(cgImage: image)
    }

    /// Sized against the 240pt the bubble draws, not against the original.
    ///
    /// 480px is sharp at that width on a 2x screen and acceptable on 3x, and costs
    /// roughly half of 600px on a photograph — measured at 51 KB against 115 KB for
    /// a noisy 12 MP source. Quality follows the same reasoning: the difference is
    /// invisible at this size and the bytes are kept for the life of the record.
    static let thumbnailLongestEdge: CGFloat = 480
    static let thumbnailQuality: CGFloat = 0.6

    /// Redraws an image so its longest edge is at most `longestEdge` and its pixels
    /// are stored upright.
    ///
    /// Returns the original untouched when its longest edge is already within
    /// `longestEdge` and it is already upright, so a small screenshot is never
    /// re-rendered — redrawing resamples the image even when the dimensions are
    /// unchanged.
    ///
    /// An image that is not upright is always redrawn. A camera keeps its sensor's
    /// pixel layout and records the rotation separately in `imageOrientation`
    /// (usually `.right` for a portrait photo). `pngData()` writes the stored pixels
    /// and drops that rotation, so a 12 MP photo that fits the size limit would
    /// arrive sideways whenever PNG is the encoding chosen. Drawing applies the
    /// rotation to the pixels themselves.
    static func downscaled(_ image: UIImage, longestEdge: CGFloat) -> UIImage {
        let size = image.size
        let longest = max(size.width, size.height)
        guard longest > 0 else { return image }
        guard longest > longestEdge else {
            guard image.imageOrientation != .up else { return image }
            // Same size, only rotated upright. The image's own scale keeps every
            // pixel: `size` is in points, so a scale of 1 here would shrink a 2x
            // or 3x image.
            let format = UIGraphicsImageRendererFormat()
            format.scale = image.scale
            return UIGraphicsImageRenderer(size: size, format: format).image { _ in
                image.draw(in: CGRect(origin: .zero, size: size))
            }
        }

        let scale = longestEdge / longest
        let target = CGSize(width: size.width * scale, height: size.height * scale)
        let format = UIGraphicsImageRendererFormat()
        // Explicitly 1, because the default follows the screen's scale: on a 3x
        // device each edge would be multiplied by three and the pixel count by nine,
        // producing exactly the oversized image this function exists to prevent.
        format.scale = 1
        return UIGraphicsImageRenderer(size: target, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: target))
        }
    }
    #endif

    /// The size these bytes will occupy once base64-encoded.
    static func encodedSize(_ data: Data) -> Int {
        (data.count + 2) / 3 * 4
    }

    /// The same name with a JPEG extension, for an image re-encoded to fit.
    ///
    /// The name follows the bytes: a file called `.png` carrying JPEG data reads as
    /// corrupt to anything that trusts the extension.
    static func jpegName(from filename: String) -> String {
        let base = (filename as NSString).deletingPathExtension
        return (base.isEmpty ? "image" : base) + ".jpg"
    }
}
