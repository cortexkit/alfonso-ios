import CryptoKit
import Foundation
import Testing
#if canImport(UIKit)
import ImageIO
import UIKit
#endif
@testable import Alfonso

/// Attachments are encoded as the harness stores them, and offered only where the
/// daemon says they will work.
struct MessageAttachmentTests {


    /// The size check counts ENCODED bytes.
    ///
    /// The daemon's limit is stated in encoded bytes, and base64 expands by about a
    /// third — so a raw-byte check would pass files the daemon then refuses, after
    /// the reader has waited through the upload the check existed to avoid.
    @Test func theSizeCheckCountsEncodedBytes() {
        // 3 raw bytes encode to exactly 4 characters; 4 raw bytes to 8 with padding.
        #expect(MessageAttachment(mime: "image/png", filename: "a", data: Data(count: 3))
            .encodedByteCount == 4)
        #expect(MessageAttachment(mime: "image/png", filename: "a", data: Data(count: 4))
            .encodedByteCount == 8)

        // A file under the limit raw but over it encoded must be refused.
        let raw = AttachmentPolicy.maximumBytes + 1_000
        let oversized = MessageAttachment(mime: "image/png", filename: "big.png", data: Data(count: raw))
        #expect(oversized.data.count > AttachmentPolicy.maximumBytes,
                "the fixture must be under the limit RAW, or it proves nothing")
        #expect(AttachmentPolicy.refusal(for: oversized, capability: .imagesAccepted)
            == .tooLarge(limitBytes: AttachmentPolicy.maximumBytes))
    }

    /// An unanswered capability offers nothing.
    ///
    /// A daemon that does not report leaves the control hidden without asserting
    /// anything about the session — the client cannot verify, so it does not claim.
    @Test func anUnknownCapabilityOffersNothing() {
        #expect(!AttachmentCapability.unknown.isOffered)
        #expect(AttachmentCapability.unknown.acceptsAttachments == nil,
                "cannot-verify must stay distinguishable from verified-no")
    }

    /// A verified refusal is distinguishable from an unanswered one.
    ///
    /// Both hide the control, but only one is worth retrying — so they must not
    /// collapse into a single value.
    @Test func averifiedRefusalIsNotTheSameAsSilence() {
        let refused = AttachmentCapability(acceptsAttachments: false, acceptedMimeTypes: [])
        #expect(!refused.isOffered)
        #expect(refused.acceptsAttachments == false)
        #expect(refused != .unknown)
    }

    /// Accepting attachments while naming no type is not an offer.
    ///
    /// No file could satisfy it, so the control would produce a refusal at send —
    /// which is the outcome the capability signal exists to prevent.
    @Test func acceptingNothingIsNotAnOffer() {
        let empty = AttachmentCapability(acceptsAttachments: true, acceptedMimeTypes: [])
        #expect(!empty.isOffered)
    }

    /// A type the daemon does not name is refused.
    @Test func anUnacceptedTypeIsRefused() {
        let pdf = MessageAttachment(mime: "application/pdf", filename: "a.pdf", data: Data([1]))
        #expect(AttachmentPolicy.refusal(for: pdf, capability: .imagesAccepted)
            == .wrongType("application/pdf"))
    }

    /// An accepted type within the limit is allowed.
    @Test func anAcceptedTypeIsAllowed() {
        let png = MessageAttachment(mime: "image/png", filename: "a.png", data: Data(count: 1_000))
        #expect(AttachmentPolicy.refusal(for: png, capability: .imagesAccepted) == nil)
    }

    /// A fifth file is refused at the moment it is picked.
    ///
    /// The daemon refuses the WHOLE message when the count is exceeded, so a fifth
    /// file would cost the reader the four that were fine and the words they had
    /// typed. Refusing it here keeps the message sendable.
    @Test func afifthFileIsRefusedBeforeItCostsTheMessage() {
        let png = MessageAttachment(mime: "image/png", filename: "a.png", data: Data(count: 10))

        #expect(AttachmentPolicy.refusal(
            for: png, capability: .imagesAccepted, alreadyStaged: 3) == nil,
            "a fourth file is within the daemon's limit")
        #expect(AttachmentPolicy.refusal(
            for: png, capability: .imagesAccepted, alreadyStaged: 4)
            == .tooMany(limit: AttachmentPolicy.maximumParts))
    }

    /// The capability decodes from a session's reply object, and absence is not refusal.
    @Test func theCapabilityDecodesFromAProjection() {
        let answered = AttachmentCapability.from([
            "acceptsAttachments": true,
            "acceptedMimeTypes": ["image/png", "image/jpeg"],
        ])
        #expect(answered.isOffered)
        #expect(answered.acceptedMimeTypes == ["image/png", "image/jpeg"])

        // A live session the daemon cannot currently resolve has no capability answer.
        #expect(AttachmentCapability.from(["session": "s"]) == .unknown)
    }

    /// A message with no attachments sends no `parts` key.
    ///
    /// An absent `parts` means "text only" to the daemon, which is what every caller
    /// did before attachments existed — sending an empty array instead would be a new
    /// shape for the unchanged case.
    @Test func aPlainMessageSendsNoPartsKey() async throws {
        let client = RecordingEnqueueClient()
        _ = try await occipitalTestSender(client).enqueueUserMessage(session: "s", text: "hello", harness: "broca")

        let params = try #require(client.lastParams)
        #expect(params["text"] as? String == "hello")
        #expect(params["parts"] == nil, "an empty parts array was sent for a plain message")
    }

}

private extension AttachmentCapability {
    /// A session that takes images, as the daemon reports one.
    static let imagesAccepted = AttachmentCapability(
        acceptsAttachments: true, acceptedMimeTypes: ["image/png", "image/jpeg"])
}

/// Captures the parameters an enqueue would put on the wire, and answers the staging
/// calls that now precede it.
///
/// Sending an attachment stages it first, so a double that only answers the enqueue
/// makes every attachment test fail on the upload rather than on what it asserts.
private final class RecordingEnqueueClient: ManagementClient, @unchecked Sendable {
    var lastParams: [String: any Sendable]?

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        switch method {
        case "attachment.begin":
            return try JSONSerialization.data(withJSONObject: [
                "attachmentId": "att_double", "chunkBytes": 47_613,
                "maxBytes": 20_971_520,
                "expiresAt": Date().addingTimeInterval(3600).timeIntervalSince1970 * 1000,
            ])
        case "attachment.append":
            return try JSONSerialization.data(withJSONObject: [
                "landedOffset": params["offset"] as? Int ?? 0,
            ])
        case "attachment.status":
            // Reports everything landed: this double exists to capture the enqueue
            // params, and a resume loop here would test the uploader instead.
            return try JSONSerialization.data(withJSONObject: ["landedOffsets": [0]])
        case "attachment.commit":
            return try JSONSerialization.data(withJSONObject: ["committed": true])
        default:
            lastParams = params
            return try JSONSerialization.data(withJSONObject: ["ok": true])
        }
    }

    func isOperationAvailable(_ method: String) async -> Bool { true }
}

/// An image is made to fit before it is sent, and only in a type the session takes.
struct AttachmentPreparerTests {

    /// The encoded-size helper agrees with real base64.
    ///
    /// Checked against Foundation's own encoder rather than against the formula
    /// restated: a size check that reproduces its own arithmetic proves nothing about
    /// what the bytes actually become.
    @Test func theEncodedSizeMatchesRealBase64() {
        for count in [0, 1, 2, 3, 4, 100, 999, 1_000] {
            let data = Data(count: count)
            #expect(AttachmentPreparer.encodedSize(data) == data.base64EncodedString().count,
                    "encoded size disagreed with base64 at \(count) bytes")
        }
    }

    /// A re-encoded image is renamed to match its bytes.
    ///
    /// A file called `.png` carrying JPEG data reads as corrupt to anything that
    /// trusts the extension.
    @Test func aReencodedImageIsRenamed() {
        #expect(AttachmentPreparer.jpegName(from: "shot.png") == "shot.jpg")
        #expect(AttachmentPreparer.jpegName(from: "no-extension") == "no-extension.jpg")
        #expect(AttachmentPreparer.jpegName(from: "") == "image.jpg")
    }

    #if canImport(UIKit)
    /// A large image is reduced to the longest-edge limit.
    @Test func aLargeImageIsDownscaled() throws {
        let big = solidImage(width: 2500, height: 1800)
        let scaled = AttachmentPreparer.downscaled(big, longestEdge: 2048)

        // Asserted in PIXELS, not points. UIImage.size is in points, so a renderer
        // left at the default scale multiplies each edge by the screen scale and the
        // pixel count by its square, while reporting an unchanged size — and pixels
        // are the quantity being limited, so a point-based assertion cannot see it.
        let pixels = try #require(scaled.cgImage)
        #expect(max(pixels.width, pixels.height) == 2048, """
            the image carries \(pixels.width)x\(pixels.height) pixels rather than the \
            requested longest edge, so the file is larger than the limit intends
            """)
        // Aspect ratio preserved, so a screenshot is not distorted.
        #expect(abs(Double(pixels.width) / Double(pixels.height) - 2500.0 / 1800.0) < 0.01)
    }

    /// An image whose longest edge is already within the limit is returned untouched.
    ///
    /// Redrawing resamples the image even when the dimensions are unchanged, so an
    /// image that needs no reduction must not be re-rendered.
    @Test func asmallImageIsNotRedrawn() {
        let small = solidImage(width: 100, height: 80)
        let result = AttachmentPreparer.downscaled(small, longestEdge: 2048)
        #expect(result === small, "an image within the limit was needlessly re-rendered")
    }

    /// A rotated camera photo that fits the size limit still arrives upright as PNG.
    ///
    /// A camera stores sensor-oriented pixels and records the rotation in
    /// `imageOrientation`; PNG encoding drops that rotation. The fixture is a
    /// 40x20 bitmap, red on its left half and blue on its right, tagged `.right`:
    /// shown upright it is 20 wide and 40 tall with red on top. The encoded file
    /// is decoded WITHOUT applying any orientation metadata, so only pixels that
    /// were actually rotated can pass.
    @Test func arotatedPhotoWithinTheLimitIsEncodedUpright() throws {
        let sensor = try #require(twoToneBitmap(width: 40, height: 20))
        let photo = UIImage(cgImage: sensor, scale: 1, orientation: .right)
        #expect(photo.size == CGSize(width: 20, height: 40))
        let pngOnly = AttachmentCapability(
            acceptsAttachments: true, acceptedMimeTypes: ["image/png"])

        let prepared = try #require(AttachmentPreparer.prepare(photo, capability: pngOnly))
        #expect(prepared.mime == "image/png")
        let source = try #require(CGImageSourceCreateWithData(prepared.data as CFData, nil))
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let orientation = (properties?[kCGImagePropertyOrientation] as? Int) ?? 1
        let decoded = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))

        #expect(orientation == 1, "the PNG relies on an orientation flag of \(orientation)")
        #expect(decoded.width == 20 && decoded.height == 40, """
            the PNG carries \(decoded.width)x\(decoded.height) pixels, so the photo \
            arrives sideways
            """)
        let top = try #require(pixel(of: decoded, x: 10, y: 5))
        let bottom = try #require(pixel(of: decoded, x: 10, y: 35))
        #expect(top.red > 200 && top.blue < 50, "the top of the upright photo is not red: \(top)")
        #expect(bottom.blue > 200 && bottom.red < 50, "the bottom is not blue: \(bottom)")
    }

    /// A bitmap whose left half is red and right half is blue.
    private func twoToneBitmap(width: Int, height: Int) -> CGImage? {
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width / 2, height: height))
        context.setFillColor(red: 0, green: 0, blue: 1, alpha: 1)
        context.fill(CGRect(x: width / 2, y: 0, width: width - width / 2, height: height))
        return context.makeImage()
    }

    /// The colour at a pixel, with `y` counted from the top row of the image.
    private func pixel(of image: CGImage, x: Int, y: Int) -> (red: UInt8, blue: UInt8)? {
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let drawn: Bool = bytes.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(
                data: buffer.baseAddress, width: image.width, height: image.height,
                bitsPerComponent: 8, bytesPerRow: image.width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return true
        }
        guard drawn else { return nil }
        // A bitmap context's memory starts at the top row.
        let offset = (y * image.width + x) * 4
        return (bytes[offset], bytes[offset + 2])
    }

    /// A camera-sized image is reduced to the pixel-edge limit.
    ///
    /// The invariant: a byte limit does not constrain pixel dimensions. An
    /// implementation that reduced only when an encoding overflowed would leave a
    /// large image at full resolution whenever its encoding happened to fit.
    @Test func acameraSizedImageIsReducedEvenWhenItWouldFit() throws {
        // Above the pixel-edge limit, as a modern camera sensor is; a phone
        // screenshot sits below the limit and must travel untouched instead.
        let camera = solidImage(width: 6000, height: 4500)
        let accepted = AttachmentCapability(
            acceptsAttachments: true, acceptedMimeTypes: ["image/png", "image/jpeg"])

        let prepared = try #require(
            AttachmentPreparer.prepare(camera, capability: accepted))
        let image = try #require(UIImage(data: prepared.data))
        let pixels = try #require(image.cgImage)

        #expect(max(pixels.width, pixels.height) == Int(AttachmentPreparer.maximumPixelEdge), """
            the image travelled at \(pixels.width)x\(pixels.height), so full sensor \
            resolution is being sent whenever it happens to fit the size limit
            """)
    }

    /// A phone screenshot travels at its full pixel size.
    ///
    /// Sent pixels bound what a reader can zoom into later, and a screenshot is
    /// zoomed at precisely its small text — a limit that shrank screenshots would
    /// blur the one thing they are sent to show. Guards the limit's floor: it must
    /// stay above current phone screen heights.
    @Test func aphoneScreenshotTravelsAtFullResolution() throws {
        let screenshot = solidImage(width: 1179, height: 2556)
        let accepted = AttachmentCapability(
            acceptsAttachments: true, acceptedMimeTypes: ["image/png", "image/jpeg"])

        let prepared = try #require(
            AttachmentPreparer.prepare(screenshot, capability: accepted))
        let image = try #require(UIImage(data: prepared.data))
        let pixels = try #require(image.cgImage)

        #expect(max(pixels.width, pixels.height) == 2556, """
            a screenshot travelled at \(pixels.width)x\(pixels.height), so its text \
            was resampled before send and cannot be read under zoom
            """)
    }

    /// Preparation honours the session's accepted types.
    ///
    /// A session that takes only PNG must never receive the JPEG the size fallback
    /// would otherwise produce — which would be refused at send, after the reader had
    /// been told it was staged.
    @Test func preparationNeverProducesAnUnacceptedType() throws {
        let image = solidImage(width: 100, height: 100)
        let pngOnly = AttachmentCapability(
            acceptsAttachments: true, acceptedMimeTypes: ["image/png"])

        let prepared = try #require(AttachmentPreparer.prepare(image, capability: pngOnly))
        #expect(prepared.mime == "image/png")
    }

    /// A session accepting nothing yields no attachment.
    @Test func preparationYieldsNothingWhenNoTypeIsAccepted() {
        let image = solidImage(width: 100, height: 100)
        #expect(AttachmentPreparer.prepare(image, capability: .unknown) == nil)
    }

    private func solidImage(width: CGFloat, height: CGFloat) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format)
            .image { context in
                UIColor.systemBlue.setFill()
                context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            }
    }
    #endif
}

/// The composer's send rule.
@MainActor
struct ComposerSendRuleTests {

    /// A photograph with no words is sendable.
    ///
    /// The send control appears only when there is something to send, so this rule
    /// decides whether it is drawn at all: an attachment-only message failing it would
    /// be unsendable with no visible reason, the button simply absent.
    @Test func anAttachmentWithNoTextIsSendable() {
        #expect(AlfonChatViewController.maySend(
            availability: .available, isSending: false, draft: "", attachmentCount: 1),
            "a message carrying only a file cannot be sent, and the button is hidden")
    }

    /// Nothing at all is not sendable.
    @Test func anEmptyComposerIsNotSendable() {
        #expect(!AlfonChatViewController.maySend(
            availability: .available, isSending: false, draft: "   ", attachmentCount: 0))
    }

    /// A send already in flight blocks another.
    @Test func aSendInFlightBlocksAnother() {
        #expect(!AlfonChatViewController.maySend(
            availability: .available, isSending: true, draft: "hello", attachmentCount: 0))
    }

    /// A device that may not send cannot send, whatever is staged.
    @Test func anUnpermittedDeviceCannotSend() {
        #expect(!AlfonChatViewController.maySend(
            availability: .notPermitted, isSending: false, draft: "hello", attachmentCount: 2))
    }
}

/// A staged file is judged against the session's answer at SEND time.
struct StagedAttachmentRevalidationTests {

    /// A staged file is refused once the session stops accepting attachments.
    ///
    /// The capability refreshes on every poll, so a session that switches to a model
    /// without vision mid-compose hides the add button while leaving an already-picked
    /// file behind. The daemon refuses the whole message in that case, costing the
    /// words as well as the file — so the refusal has to happen here, against the latest
    /// reported capability rather than the one that held when the file was staged.
    @Test func aStagedFileIsRefusedOnceTheSessionStopsAcceptingFiles() {
        let staged = MessageAttachment(
            mime: "image/png", filename: "a.png", data: Data(count: 10))

        // Staged while the session's reported capability accepted images.
        #expect(AttachmentPolicy.refusal(for: staged, capability: .imagesAccepted) == nil)

        // The session now reports that it accepts no attachments at all.
        let withdrawn = AttachmentCapability(
            acceptsAttachments: false, acceptedMimeTypes: [])
        #expect(AttachmentPolicy.refusal(for: staged, capability: withdrawn)
            == .notSupported)
    }

    /// A session that narrows its accepted types refuses a now-unaccepted file.
    ///
    /// Narrowing is the subtler case: attachments are still accepted, so a check that
    /// only asked "does this session take files" would pass and the daemon would
    /// refuse on type.
    @Test func aNarrowedTypeListRefusesAStagedFile() {
        let jpeg = MessageAttachment(
            mime: "image/jpeg", filename: "a.jpg", data: Data(count: 10))
        let pngOnly = AttachmentCapability(
            acceptsAttachments: true, acceptedMimeTypes: ["image/png"])

        #expect(AttachmentPolicy.refusal(for: jpeg, capability: .imagesAccepted) == nil)
        #expect(AttachmentPolicy.refusal(for: jpeg, capability: pngOnly)
            == .wrongType("image/jpeg"))
    }
}

/// Removing a staged file cannot take the wrong one, or trap.
struct AttachmentRemovalTests {

    /// Removal by value survives a stale position.
    ///
    /// A row captures its position when it is drawn. Removing an earlier file shifts
    /// every later index, so a second tap already in flight would remove the wrong
    /// file — and past the new end, an index-based removal traps rather than doing
    /// something merely wrong.
    @Test func removingByValueSurvivesAStalePosition() {
        var staged = [
            attachment("a.png"), attachment("b.png"), attachment("c.png"),
        ]

        // Two removals decided against the ORIGINAL list, as two quick taps would be.
        let first = staged[0]
        let third = staged[2]
        staged.removeAll { $0 == first }
        staged.removeAll { $0 == third }

        #expect(staged.map(\.filename) == ["b.png"], """
            removal took the wrong files: \(staged.map(\.filename))
            """)
    }

    /// Removing something already gone is a no-op.
    @Test func removingAnAbsentFileDoesNothing() {
        var staged = [attachment("a.png")]
        staged.removeAll { $0 == attachment("gone.png") }
        #expect(staged.count == 1)
    }

    /// Two files with the same name are distinguishable.
    ///
    /// The picker names every photo `image.png`, so identity cannot rest on the name:
    /// removing one of two would otherwise remove both.
    @Test func twoFilesWithOneNameAreDistinct() {
        let one = MessageAttachment(mime: "image/png", filename: "image.png", data: Data([1]))
        let two = MessageAttachment(mime: "image/png", filename: "image.png", data: Data([2]))
        var staged = [one, two]

        staged.removeAll { $0 == one }
        #expect(staged.count == 1, "removing one file removed both, because names collided")
        #expect(staged.first?.data == Data([2]))
    }

    private func attachment(_ name: String) -> MessageAttachment {
        MessageAttachment(mime: "image/png", filename: name, data: Data(name.utf8))
    }
}

/// The client derives attachment availability and validation from the types the
/// daemon reports.
struct AcceptedTypeAgreementTests {

    /// A session accepting more types than this app can produce is handled.
    ///
    /// The daemon accepts webp, gif and pdf alongside png and jpeg, while the photo
    /// picker offers images and the preparer emits only png or jpeg. That is a
    /// deliberate narrowing rather than a gap — but the client must not REFUSE a
    /// broader list, because the refusal would read as the session rejecting files it
    /// actually takes.
    @Test func abroaderAcceptedListStillOffersTheControl() {
        let broad = AttachmentCapability(
            acceptsAttachments: true,
            acceptedMimeTypes: [
                "image/png", "image/jpeg", "image/webp", "image/gif", "application/pdf",
            ])

        #expect(broad.isOffered)
        let png = MessageAttachment(mime: "image/png", filename: "a.png", data: Data([1]))
        #expect(AttachmentPolicy.refusal(for: png, capability: broad) == nil)
    }

    /// A session accepting only types this app cannot produce still shows the control.
    ///
    /// The session does take files, so hiding it would be wrong. Every image this app
    /// can produce is then refused with a reason naming the type, rather than failing
    /// silently on the wire.
    @Test func atypeThisAppCannotProduceIsRefusedWithItsReason() {
        let pdfOnly = AttachmentCapability(
            acceptsAttachments: true, acceptedMimeTypes: ["application/pdf"])
        let png = MessageAttachment(mime: "image/png", filename: "a.png", data: Data([1]))

        #expect(AttachmentPolicy.refusal(for: png, capability: pdfOnly)
            == .wrongType("image/png"))
    }
}

/// A batch of picked photos cannot exceed what a message may carry.
struct BatchStagingTests {

    /// The picker's capacity is what remains, not the whole allowance.
    ///
    /// Offering the full count when files are already staged lets the reader select a
    /// batch that cannot all be kept, and the surplus is then refused after they have
    /// chosen it — a refusal the bound exists to make impossible.
    @Test func thepickerOffersOnlyTheRemainingCapacity() {
        #expect(AttachmentPolicy.maximumParts - 0 == 4)
        #expect(AttachmentPolicy.maximumParts - 3 == 1)
        // Never negative: a selection count below zero is not expressible, and the
        // staged count can reach the limit exactly.
        #expect(max(0, AttachmentPolicy.maximumParts - 4) == 0)
    }

    /// Judging a batch against a stale count would let it overflow.
    ///
    /// Each photo must be checked against the count INCLUDING its predecessors in the
    /// same batch. Here three files are staged and two more arrive: the first fills
    /// the allowance and the second is refused. Judged against the count from before
    /// the batch began, both would see three staged, both would pass, and the message
    /// would carry five.
    @Test func abatchIsJudgedAgainstTheRunningCount() {
        var staged: [MessageAttachment] = [
            MessageAttachment(mime: "image/png", filename: "a.png", data: Data([1])),
            MessageAttachment(mime: "image/png", filename: "b.png", data: Data([2])),
            MessageAttachment(mime: "image/png", filename: "c.png", data: Data([3])),
        ]
        let incoming = [
            MessageAttachment(mime: "image/png", filename: "d.png", data: Data([4])),
            MessageAttachment(mime: "image/png", filename: "e.png", data: Data([5])),
        ]

        var refusals = 0
        for attachment in incoming {
            if AttachmentPolicy.refusal(
                for: attachment, capability: .imagesAccepted,
                alreadyStaged: staged.count) == nil {
                staged.append(attachment)
            } else {
                refusals += 1
            }
        }

        #expect(staged.count == AttachmentPolicy.maximumParts, """
            \(staged.count) files were staged against a limit of \
            \(AttachmentPolicy.maximumParts)
            """)
        #expect(refusals == 1)
    }
}

/// The same photo staged twice is two attachments.
struct DuplicateStagingTests {

    /// Removing one staging of a photo leaves the other.
    ///
    /// Picking the same image twice produces values equal in every field — the picker
    /// names every photo `image.png` — so identity has to be per staging. Otherwise
    /// one tap on a remove control takes both, and the reader cannot express "keep one
    /// of these".
    @Test func removingOneStagingKeepsTheOther() {
        let png = Data(repeating: 0x89, count: 64)
        let first = MessageAttachment(mime: "image/png", filename: "image.png", data: png)
        let second = MessageAttachment(mime: "image/png", filename: "image.png", data: png)
        var staged = [first, second]

        staged.removeAll { $0 == first }

        #expect(staged.count == 1, """
            removing one staging removed \(2 - staged.count) attachments, so two \
            pickings of the same photo cannot be managed separately
            """)
        #expect(staged.first == second)
    }

    /// Two stagings of one photo are distinct list members.
    ///
    /// A list keyed by value would collapse them into a single row, so the reader
    /// would see one chip for two files and send more than they could see.
    @Test func twoStagingsAreDistinctMembers() {
        let png = Data(repeating: 0x89, count: 64)
        let staged = [
            MessageAttachment(mime: "image/png", filename: "image.png", data: png),
            MessageAttachment(mime: "image/png", filename: "image.png", data: png),
        ]

        #expect(Set(staged).count == 2, "two stagings of one photo collapsed into one row")
    }

    /// A staging still equals itself, so removal by value works at all.
    @Test func astagingEqualsItself() {
        let one = MessageAttachment(mime: "image/png", filename: "a.png", data: Data([1]))
        var staged = [one]
        staged.removeAll { $0 == one }
        #expect(staged.isEmpty, "an attachment could not be removed by its own value")
    }
}

/// A refusal leaves a record, not only a sentence on screen.
struct AttachmentRefusalLogTests {

    /// Counting is by CAUSE, not by rendered wording.
    ///
    /// The sentence shown to a reader can be reworded at any time, and counting it
    /// would silently split one cause across two tallies — so a rewording would look
    /// like a new kind of failure appearing.
    @Test func causesAreCountedByVocabularyNotWording() {
        #expect(AttachmentRefusal.notSupported.vocabulary == "not-supported")
        #expect(AttachmentRefusal.wrongType("image/png").vocabulary == "wrong-type")
        #expect(AttachmentRefusal.tooLarge(limitBytes: 1).vocabulary == "too-large")
        #expect(AttachmentRefusal.tooMany(limit: 4).vocabulary == "too-many")

        // Two refusals of the same cause with different detail share a vocabulary,
        // so they tally together.
        #expect(AttachmentRefusal.wrongType("application/pdf").vocabulary
            == AttachmentRefusal.wrongType("image/gif").vocabulary)
    }

    /// Nothing refused reads as nothing refused.
    ///
    /// Worth stating plainly rather than inferring from an absence of complaints:
    /// this is the answer to "has this ever happened".
    @Test func anEmptyLogSaysSo() async {
        let log = AttachmentRefusalLog(directory: Self.scratch())
        #expect(await log.summary() == "No attachment has been refused.")
    }

    /// A recorded refusal names the type and the cause.
    @Test func arecordedRefusalNamesTypeAndCause() async {
        let log = AttachmentRefusalLog(directory: Self.scratch())
        await log.record(.wrongType("application/pdf"), mime: "application/pdf",
                         acceptedTypes: ["image/png"])

        let summary = await log.summary()
        #expect(summary.contains("wrong-type"))
        #expect(summary.contains("application/pdf"))
        #expect(summary.contains("1×"))
    }

    /// Repeats tally rather than accumulating lines.
    @Test func repeatsTally() async {
        let log = AttachmentRefusalLog(directory: Self.scratch())
        for _ in 0..<3 {
            await log.record(.tooLarge(limitBytes: 8), mime: "image/png", acceptedTypes: [])
        }
        #expect(await log.summary().contains("3×"))
    }

    /// The record keeps the newest and stays bounded.
    ///
    /// A bound rather than volume management: refusals are rare on one device, so
    /// this exists to stop an unnoticed loop growing without limit.
    @Test func thelogStaysBounded() async {
        let log = AttachmentRefusalLog(directory: Self.scratch())
        for _ in 0..<80 {
            await log.record(.notSupported, mime: "image/png", acceptedTypes: [])
        }
        #expect(await log.all().count == 50)
    }

    /// A refused file's contents are not kept.
    ///
    /// The reason, the type and what the session claimed to accept make a pattern
    /// legible; the file itself is the reader's business and never leaves the picker.
    @Test func thelogKeepsNoFileContents() async throws {
        let log = AttachmentRefusalLog(directory: Self.scratch())
        await log.record(.wrongType("image/gif"), mime: "image/gif",
                         acceptedTypes: ["image/png"])

        let entry = try #require(await log.all().first)
        let encoded = try JSONEncoder().encode(entry)
        let text = try #require(String(data: encoded, encoding: .utf8))
        #expect(!text.contains("filename"), "a refused file's name is being stored")
        #expect(encoded.count < 300, "the record is large enough to be holding file data")
    }
}

/// The refusal record has a reader, and the refusal sites feed it.
struct AttachmentRefusalWiringTests {

    /// Fixture rendering covers the counts; the live reader must also be wired to the log.
    @Test func messagesAndFilesReadsTheRefusalRecord() throws {
        let facts = try Self.read("Alfonso/Diagnostics/DiagnosticsLocalFacts.swift")
        let factory = try Self.read("Alfonso/Diagnostics/DiagnosticsPageFactory.swift")
        #expect(facts.contains("let refusals = await AttachmentRefusalLog.shared.all()"))
        #expect(facts.contains("attachmentRefusals: DiagnosticsAttachmentTally.counting(refusals)"))
        #expect(factory.contains("DiagnosticsMessagesPage(read: localFacts.messages"))
    }

    /// Every refusal site records, not just the one the reader sees first.
    ///
    /// The sites refuse for different reasons — a photo too large to encode, a
    /// document of a type the session does not take, a capability that changed
    /// between picking and sending — so a record fed by some of them would misreport
    /// which cause is common.
    ///
    /// Counted rather than named, because the count is what changes when a new way
    /// to attach something is added and its refusal path is forgotten.
    @Test func everyRefusalSiteRecords() throws {
        let source = try AlfonChatSource.read()
        let recordings = source.components(separatedBy: "AttachmentRefusalLog.shared.record").count - 1
        let refusals = source.components(separatedBy: "sendError = refusal.message").count - 1

        #expect(recordings == 5, """
            \(recordings) refusal sites record; picking, preparation, files, and the \
            two send-time capability checks must all feed the tally
            """)
        #expect(recordings >= refusals, """
            \(refusals) sites tell the reader about a refusal but only \(recordings) \
            record it, so a cause is visible once and then lost
            """)
    }

    private static func read(_ path: String) throws -> String {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent(path)
        let source = try String(contentsOf: url, encoding: .utf8)
        try #require(!source.isEmpty, "scanned nothing at \(path)")
        return source
    }
}


extension AttachmentRefusalLogTests {
    /// A fresh directory per test, so one test's records cannot be read by another.
    ///
    /// Without this every test shares the real on-disk file: a tally test would count
    /// entries written by its neighbours, and the outcome would depend on run order.
    static func scratch() -> URL {
        let url = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("refusal-tests-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

/// A refusal recorded today is still readable after the app is killed.
struct AttachmentRefusalPersistenceTests {

    /// The record survives a new process.
    ///
    /// iOS terminates a backgrounded app freely, and the question this record answers
    /// is asked days later — so an in-memory tally would read as "this never
    /// happened" almost every time it was consulted.
    @Test func arefusalSurvivesARestart() async {
        let directory = AttachmentRefusalLogTests.scratch()

        let before = AttachmentRefusalLog(directory: directory)
        await before.record(.wrongType("application/pdf"), mime: "application/pdf",
                            acceptedTypes: ["image/png"])

        // A separate instance is what a relaunch produces.
        let after = AttachmentRefusalLog(directory: directory)
        let summary = await after.summary()

        #expect(summary.contains("wrong-type"), """
            the record did not survive a relaunch, so a refusal reported days later \
            reads as never having happened
            """)
        #expect(await after.all().count == 1)
    }

    /// A device that has refused nothing still says so after a restart.
    @Test func anEmptyRecordStaysEmpty() async {
        let directory = AttachmentRefusalLogTests.scratch()
        let log = AttachmentRefusalLog(directory: directory)
        #expect(await log.summary() == "No attachment has been refused.")
    }

    /// The 50-entry limit is enforced after reloading too, so repeated app launches
    /// cannot grow the file without limit.
    @Test func theboundAppliesAcrossRestarts() async {
        let directory = AttachmentRefusalLogTests.scratch()
        for _ in 0..<70 {
            let log = AttachmentRefusalLog(directory: directory)
            await log.record(.notSupported, mime: "image/png", acceptedTypes: [])
        }
        let reader = AttachmentRefusalLog(directory: directory)
        #expect(await reader.all().count == 50)
    }
}


/// What a refused attachment tells the reader.
///
/// A refusal is the only thing they see, so a number rendered in the wrong unit or a
/// suggestion they cannot act on is the whole experience of the feature.
struct AttachmentRefusalMessageTests {

    /// A sub-megabyte limit is never rendered as "0 MB".
    ///
    /// Whole-megabyte division reads as zero for every limit under a million bytes —
    /// a limit no file can satisfy, in a sentence that reads as a bug.
    @Test func asmallLimitIsNotRenderedAsZeroMegabytes() {
        for limit in [40_000, 65_535, 500_000, 999_999] {
            let message = AttachmentRefusal.tooLarge(limitBytes: limit).message
            #expect(!message.contains("0 MB"), """
                a \(limit)-byte limit rendered as "0 MB": \(message)
                """)
            #expect(!message.isEmpty)
        }
    }

    /// A workable limit still reports the number.
    @Test func aworkableLimitReportsItsSize() {
        let message = AttachmentRefusal.tooLarge(limitBytes: 20 * 1_048_576).message
        #expect(message.contains("20 MB"), "\(message)")
        #expect(!message.contains("Photos cannot be sent yet"), """
            a limit large enough for photographs claims photographs cannot be sent
            """)
    }
}

/// A real photograph passes staging.
///
/// The ceiling is a local sanity bound, not the transport's per-call limit: an
/// attachment crosses in pieces, so the number that belongs here is the host's
/// per-file ceiling. A bound left at the per-call size refuses every photograph
/// while the upload path that made it unnecessary sits directly behind it.
struct PhotographPassesStagingTests {

    /// A camera-sized image is accepted after the preparer resizes it.
    @Test func acameraPhotographIsAccepted() throws {
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        // 12 megapixels, the shape a phone camera produces.
        let photo = UIGraphicsImageRenderer(
            size: CGSize(width: 4032, height: 3024), format: format
        ).image { context in
            UIColor.systemTeal.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 4032, height: 3024))
            UIColor.systemOrange.setFill()
            for i in 0..<120 {
                context.fill(CGRect(x: CGFloat(i) * 33, y: 0, width: 11, height: 3024))
            }
        }

        let prepared = try #require(
            AttachmentPreparer.prepare(photo, capability: .imagesAccepted), """
                a camera photograph was refused at staging, so the picker offers a \
                control that cannot accept anything a phone actually takes
                """)
        #expect(AttachmentPolicy.refusal(for: prepared, capability: .imagesAccepted) == nil, """
            the prepared image is refused by the policy that follows the preparer
            """)
    }

    /// The bound is the host's per-file ceiling, not the transport's per-call one.
    ///
    /// Pinned as an order of magnitude rather than an exact value, so the number can
    /// track the host without editing a test, while a collapse back to the per-call
    /// size fails.
    @Test func theboundIsAPerFileCeiling() {
        #expect(AttachmentPolicy.maximumBytes > 1_000_000, """
            the attachment ceiling is \(AttachmentPolicy.maximumBytes) bytes, \
            which is the transport's per-call limit rather than the host's per-file \
            one — every photograph is refused before an upload is attempted
            """)
    }
}

/// A photo sent from this device stays visible after its turn lands.
///
/// The transcript describes a message's text and tool activity and drops its file
/// parts, so a landed photo returns as a message with nothing to draw. A locally
/// kept thumbnail is the only thing that keeps it on screen.
@MainActor
struct SentThumbnailTests {

    private func pngData(_ side: Int) -> Data {
        let size = CGSize(width: side, height: side)
        return UIGraphicsImageRenderer(size: size).image { context in
            UIColor.systemTeal.setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }.pngData() ?? Data()
    }

    /// An image keeps a thumbnail small enough that a phone can hold one for every
    /// photo the reader has ever sent.
    @Test func animageKeepsASmallThumbnail() throws {
        let original = pngData(1600)
        let thumbnail = try #require(
            AttachmentPreparer.thumbnail(for: original, mime: "image/png"),
            "an image must keep a thumbnail, or its message renders empty")

        #expect(thumbnail.count < original.count / 4, """
            the thumbnail is \(thumbnail.count) bytes against an original of \
            \(original.count): storing something this size for every sent photo \
            defeats the point of a thumbnail
            """)
        let decoded = try #require(UIImage(data: thumbnail))
        #expect(max(decoded.size.width, decoded.size.height)
            <= AttachmentPreparer.thumbnailLongestEdge + 1)
    }

    /// A non-image keeps none: there is nothing to draw, and the filename is shown.
    @Test func anonImageKeepsNoThumbnail() {
        #expect(AttachmentPreparer.thumbnail(for: Data("%PDF-1.4".utf8),
                                             mime: "application/pdf") == nil)
    }

    /// A record written before thumbnails existed still loads.
    ///
    /// Every sent message already on the reader's phone was written without this
    /// field. A decoder that required it would fail the whole file and take the
    /// reader's own history with it.
    @Test func arecordWithoutAThumbnailStillDecodes() throws {
        let json = Data("""
            [{"id":"A1","text":"sent before thumbnails","sentAt":"2026-01-01T00:00:00Z",
              "attachments":[{"filename":"image.png","mime":"image/png","encodedByteCount":1024}]}]
            """.utf8)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let messages = try decoder.decode([SentMessage].self, from: json)

        let attachment = try #require(messages.first?.attachments.first)
        #expect(attachment.thumbnail == nil)
        #expect(attachment.filename == "image.png")
    }
}

/// The picked-image preview is retained when the message becomes a sent record.
///
/// A provider preview can arrive before sendable bytes exist. The sent record gets
/// that preview; without one, including for an attachment restored from saved
/// composition data, its thumbnail is made from the sent bytes.
@MainActor
struct SentThumbnailWiringTests {
    private static func photo() -> MessageAttachment {
        let size = CGSize(width: 900, height: 600)
        let data = UIGraphicsImageRenderer(size: size).pngData { context in
            UIColor.systemTeal.setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }
        return MessageAttachment(mime: "image/png", filename: "photo.png", data: data)
    }

    @Test func aPickedPreviewIsTheThumbnail() async {
        let preview = Data("the picker's own small picture".utf8)
        #expect(await StagedComposerAttachment(attachment: Self.photo(), preview: preview).thumbnailData() == preview)
    }

    @Test func aPhotoWithoutAPreviewGetsAThumbnailOfItsOwn() async throws {
        let attachment = Self.photo()
        let thumbnail = try #require(await StagedComposerAttachment(attachment: attachment).thumbnailData())
        let picture = try #require(UIImage(data: thumbnail))
        #expect(max(picture.size.width, picture.size.height) <= AttachmentPreparer.thumbnailLongestEdge + 1)
    }

    @Test func aFileThatIsNoPictureHasNone() async {
        let attachment = MessageAttachment(mime: "text/plain", filename: "notes.txt", data: Data("Words".utf8))
        #expect(await StagedComposerAttachment(attachment: attachment).thumbnailData() == nil)
    }

    /// The send path itself needs a whole chat screen, so its source is read.
    @Test func theSendPathTakesThatThumbnail() throws {
        #expect(try AlfonChatSource.read().contains("SentAttachment(attachment, thumbnail: await staged.thumbnailData())"))
    }
}

/// A photo stays a photo once the chat's list has its message.
///
/// The phone's record holds a small copy of what was sent; the stored message
/// only describes it. Without the copy, a photo that somebody watched
/// themselves send would turn into a line of text a moment later.
@MainActor
struct PreviewHandoverTests {
    private func sentPhoto(_ preview: Data, sentUnder id: String) -> SentMessage {
        var message = SentMessage(
            text: "", sentAt: Date(timeIntervalSince1970: 1_797_940_800),
            attachments: [
                SentAttachment(
                    MessageAttachment(mime: "image/png", filename: "shot.png", data: Data()),
                    thumbnail: preview)
            ])
        message.clientMessageID = id
        message.deliveredAt = message.sentAt
        return message
    }

    private func storedPhoto(message: Int, id: String? = nil) -> ChatListSample {
        .person("", message: message, id: id, files: [["mime": "image/png", "filename": "shot.png", "byteCount": 4096]])
    }

    private func turns(_ rows: [AlfonChatEntry]) -> [AgentTranscriptMessage] {
        rows.compactMap { if case .turn(let turn) = $0 { turn } else { nil } }
    }

    @Test func aStoredPhotoKeepsThePhonesCopy() async throws {
        let preview = Data("PREVIEW-BYTES".utf8)
        let rows = try await ChatScreenSupport.drawnRows(
            [storedPhoto(message: 7, id: "photo-first")], sent: [sentPhoto(preview, sentUnder: "photo-first")])

        #expect(rows.count == 1, "the photo is shown twice")
        #expect(turns(rows).map(\.localPreviews) == [[preview]], "the photo became a line of text once it was stored")
    }

    /// A photo sent from another device has no copy here. Its description is
    /// what the person gets, and it must be drawn.
    @Test func aPhotoFromAnotherDeviceHasNoCopyHere() async throws {
        let turn = try #require(turns(await ChatScreenSupport.drawnRows([storedPhoto(message: 7)], sent: [])).first)
        #expect(turn.localPreviews.isEmpty && turn.files.first?.thumbnail == nil)
        #expect(turn.files.map(\.filename) == ["shot.png"])
    }

    /// Two photos sent one after the other each stay with their own message.
    @Test func eachMessageKeepsItsOwnPhoto() async throws {
        let first = Data("FIRST".utf8)
        let second = Data("SECOND".utf8)
        let rows = try await ChatScreenSupport.drawnRows(
            [storedPhoto(message: 7, id: "photo-first"), storedPhoto(message: 8, id: "photo-second")],
            sent: [sentPhoto(first, sentUnder: "photo-first"), sentPhoto(second, sentUnder: "photo-second")])
        #expect(rows.count == 2)
        #expect(turns(rows).map(\.localPreviews) == [[first], [second]])
    }
}

/// Kept previews are bounded, so a long conversation cannot fill the phone.
///
/// A preview is tens of kilobytes against a record's few hundred bytes, so previews
/// are the whole size of this store. Unbounded, they measured at 90 MB for a single
/// busy session — on a device the reader never expected to spend storage on.
@MainActor
struct PreviewBudgetTests {

    private func photoMessage(_ index: Int, previewBytes: Int) -> SentMessage {
        SentMessage(
            text: "photo \(index)",
            sentAt: Date(timeIntervalSince1970: Double(1_770_000_000 + index)),
            attachments: [
                SentAttachment(
                    filename: "shot\(index).jpg", mime: "image/jpeg",
                    encodedByteCount: previewBytes,
                    thumbnail: Data(repeating: UInt8(index % 251), count: previewBytes))
            ])
    }

    private func keptBytes(_ messages: [SentMessage]) -> Int {
        messages.reduce(0) { total, message in
            total + message.attachments.reduce(0) { $0 + ($1.thumbnail?.count ?? 0) }
        }
    }

    /// Previews past the budget are released.
    @Test func keptPreviewsStayWithinBudget() {
        // 60 photos at 50 KB is 3 MB, comfortably past the budget.
        let messages = (0..<60).map { photoMessage($0, previewBytes: 50 * 1024) }
        let trimmed = SentMessageStore.withinPreviewBudget(messages)

        #expect(keptBytes(trimmed) <= 2 * 1_048_576, """
            \(keptBytes(trimmed) / 1024) KB of previews survived a 2 MB budget, so a \
            busy conversation grows without bound
            """)
    }

    /// No record is lost, and every file is still described.
    ///
    /// The budget releases pictures, never messages: a reader must not find that a
    /// photo they sent has disappeared from the conversation entirely.
    @Test func recordsSurviveWhenPreviewsAreReleased() throws {
        let messages = (0..<60).map { photoMessage($0, previewBytes: 50 * 1024) }
        let trimmed = SentMessageStore.withinPreviewBudget(messages)

        #expect(trimmed.count == messages.count, "a record was dropped, not just its preview")
        let oldest = try #require(trimmed.first)
        #expect(oldest.attachments.first?.thumbnail == nil, "the oldest preview should go first")
        #expect(oldest.attachments.first?.filename == "shot0.jpg",
                "the file must still be described once its preview is released")
        #expect(oldest.text == "photo 0", "the message text must survive")
    }

    /// The NEWEST photos are the ones kept.
    ///
    /// A preview exists to cover the window between sending a photo and the
    /// transcript describing it, so recency is exactly what makes one worth keeping.
    @Test func thenewestPreviewsAreTheOnesKept() throws {
        let messages = (0..<60).map { photoMessage($0, previewBytes: 50 * 1024) }
        let trimmed = SentMessageStore.withinPreviewBudget(messages)

        // Found by IDENTITY rather than by position. A rule that keeps the wrong
        // end also reorders the result, so `last` would quietly refer to a
        // different message and the assertion would hold against a broken rule.
        let newest = try #require(trimmed.first { $0.text == "photo 59" })
        #expect(newest.attachments.first?.thumbnail != nil, """
            the most recently sent photo lost its preview, which is the one the \
            reader is still looking at
            """)
        // And the ordering itself is part of the contract: a conversation must not
        // come back rearranged by a storage rule.
        #expect(trimmed.map(\.text) == messages.map(\.text),
                "trimming reordered the conversation")
    }

    /// A conversation inside the budget keeps everything.
    @Test func asmallConversationIsUntouched() {
        let messages = (0..<4).map { photoMessage($0, previewBytes: 50 * 1024) }
        let trimmed = SentMessageStore.withinPreviewBudget(messages)

        #expect(keptBytes(trimmed) == keptBytes(messages),
                "previews were released from a conversation that fits the budget")
    }
}

/// The budget is applied where records are STORED, not merely available.
///
/// The trimming itself is fully tested above and none of it runs unless the store
/// asks for it — a rule nothing invokes is a rule that does not exist.
@MainActor
struct PreviewBudgetWiringTests {

    @Test func thebudgetIsAppliedWhenARecordIsStored() async throws {
        let directory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("preview-budget-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SentMessageStore(directory: directory)

        // Seed the state just before the next photo crosses the budget. The older
        // records have already lost their previews, as they would after real sends.
        let messages = (0..<60).map { index in
            SentMessage(
                text: "photo \(index)",
                sentAt: Date(timeIntervalSince1970: Double(1_770_000_000 + index)),
                attachments: [
                    SentAttachment(
                        filename: "shot\(index).jpg", mime: "image/jpeg",
                        encodedByteCount: 50 * 1024,
                        thumbnail: index < 19 ? nil : Data(repeating: 7, count: 50 * 1024))
                ])
        }
        let seeded = Array(messages.prefix(59))
        #expect(SentMessageStore.previewBytes(seeded) <= 2 * 1_048_576)
        #expect(SentMessageStore.previewBytes(messages) > 2 * 1_048_576)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let digest = SHA256.hash(data: Data("ses_budget".utf8))
        let name = digest.prefix(16).map { String(format: "%02x", $0) }.joined()
        let file = directory.appendingPathComponent("\(name).json")
        try encoder.encode(seeded).write(to: file, options: .atomic)

        await store.append(messages[59], forSession: "ses_budget")

        // Decode the file directly: reading through the store could repair a
        // missing append-time trim and hide the failure this test must catch.
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let onDisk = try decoder.decode([SentMessage].self, from: Data(contentsOf: file))
        let bytes = onDisk.reduce(0) { total, message in
            total + message.attachments.reduce(0) { $0 + ($1.thumbnail?.count ?? 0) }
        }

        #expect(onDisk.count == 60, "records were dropped rather than their previews")
        #expect(onDisk.map(\.id) == messages.map(\.id), "the persisted records changed")
        #expect(onDisk.prefix(20).allSatisfy { $0.attachments.first?.thumbnail == nil },
                "the oldest preview was not trimmed first")
        #expect(onDisk.suffix(40).allSatisfy { $0.attachments.first?.thumbnail?.count == 50 * 1024 },
                "a newer preview was trimmed instead of the oldest")
        #expect(bytes <= 2 * 1_048_576, """
            the store holds \(bytes / 1024) KB of previews after 60 photos: the budget \
            exists but nothing applies it when a message is stored
            """)
    }
}

/// A store written before the budget existed is brought inside it on read.
///
/// A budget applied only when a message is stored never reaches a conversation the
/// reader does not write to again — which is precisely the population that already
/// holds oversized records. Reading is the only event guaranteed to happen.
@MainActor
struct PreviewBudgetMigrationTests {

    private func oversizedFile(at directory: URL, session: String, photos: Int) throws -> Int {
        let messages = (0..<photos).map { index in
            SentMessage(
                text: "photo \(index)",
                sentAt: Date(timeIntervalSince1970: Double(1_770_000_000 + index)),
                attachments: [
                    SentAttachment(
                        filename: "shot\(index).jpg", mime: "image/jpeg",
                        encodedByteCount: 50 * 1024,
                        thumbnail: Data(repeating: UInt8(index % 251), count: 50 * 1024))
                ])
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(messages)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // Written through the store's own naming, so this exercises the real path.
        let digest = SHA256.hash(data: Data(session.utf8))
        let name = digest.prefix(16).map { String(format: "%02x", $0) }.joined()
        try data.write(to: directory.appendingPathComponent("\(name).json"))
        return SentMessageStore.previewBytes(messages)
    }

    /// Reading an oversized store returns records within the budget.
    @Test func areadBringsAnOversizedStoreWithinBudget() async throws {
        let directory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("budget-migration-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let originalBytes = try oversizedFile(at: directory, session: "ses_old", photos: 60)
        #expect(originalBytes > 2 * 1_048_576, "the fixture is not actually oversized")

        let store = SentMessageStore(directory: directory)
        let read = await store.messages(forSession: "ses_old")

        #expect(read.count == 60, "records were dropped rather than their previews")
        #expect(SentMessageStore.previewBytes(read) <= 2 * 1_048_576, """
            reading returned \(SentMessageStore.previewBytes(read) / 1024) KB of \
            previews: a store written before the budget stays oversized forever \
            unless the reader writes to it again
            """)
    }

    /// The bytes are RELEASED, not merely hidden from the returned view.
    ///
    /// Trimming in memory alone would leave the file as large as it was, so the
    /// phone keeps spending the storage while the app reports it does not.
    @Test func thebytesAreReleasedFromDisk() async throws {
        let directory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("budget-release-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = try oversizedFile(at: directory, session: "ses_old", photos: 60)

        let path = try #require(
            FileManager.default.contentsOfDirectory(atPath: directory.path).first)
        let before = try #require(
            try FileManager.default.attributesOfItem(
                atPath: directory.appendingPathComponent(path).path)[.size] as? Int)

        let store = SentMessageStore(directory: directory)
        _ = await store.messages(forSession: "ses_old")

        let after = try #require(
            try FileManager.default.attributesOfItem(
                atPath: directory.appendingPathComponent(path).path)[.size] as? Int)
        #expect(after < before, """
            the file is still \(after / 1024) KB: the previews were hidden from the \
            returned view rather than released from disk
            """)

        // The decisive check, and the one that does not depend on encoding: read the
        // file back FRESH and confirm what it now holds is inside the budget. File
        // size alone cannot express this, since JSON stores previews base64-encoded
        // and so runs about a third larger than the bytes the budget bounds.
        let raw = try Data(contentsOf: directory.appendingPathComponent(path))
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let onDisk = try decoder.decode([SentMessage].self, from: raw)
        #expect(SentMessageStore.previewBytes(onDisk) <= 2 * 1_048_576, """
            the file holds \(SentMessageStore.previewBytes(onDisk) / 1024) KB of \
            previews after a read, so the trim was never persisted
            """)
        #expect(onDisk.count == 60, "records were lost from disk, not just previews")
    }

    /// A store already inside the budget is left alone.
    ///
    /// The write-back exists to migrate an oversized store once; repeating it on
    /// every read would rewrite the file continuously while the app is open.
    @Test func awithinBudgetStoreIsNotRewritten() async throws {
        let directory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("budget-noop-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = try oversizedFile(at: directory, session: "ses_small", photos: 4)

        let path = try #require(
            FileManager.default.contentsOfDirectory(atPath: directory.path).first)
        let url = directory.appendingPathComponent(path)
        let store = SentMessageStore(directory: directory)
        _ = await store.messages(forSession: "ses_small")
        let firstModified = try #require(
            try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date)

        try await Task.sleep(nanoseconds: 1_100_000_000)
        _ = await store.messages(forSession: "ses_small")
        let secondModified = try #require(
            try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date)

        #expect(firstModified == secondModified, """
            the file was rewritten by a read that had nothing to trim, so every read \
            of every conversation writes to disk
            """)
    }
}

/// The local ceiling bounds the same quantity the host does.
///
/// The host compares the size an upload DECLARES — the file's own bytes — against
/// its limit. A local check measuring encoded bytes against a number of the same
/// magnitude refuses files the host would accept, because encoding is about a third
/// larger, and reports a limit that exists on neither side.
@MainActor
struct AttachmentCeilingUnitTests {

    private func attachment(rawBytes: Int) -> MessageAttachment {
        MessageAttachment(
            mime: "image/png", filename: "shot.png", data: Data(count: rawBytes))
    }

    private let capability = AttachmentCapability(
        acceptsAttachments: true, acceptedMimeTypes: ["image/png"])

    /// A file just inside the ceiling is accepted, though its ENCODED size is not.
    ///
    /// This is the whole dead range: raw under the limit, encoded over it. Measuring
    /// the wrong quantity refuses every file in it.
    @Test func afileWhoseEncodedSizeExceedsTheCeilingIsStillAccepted() {
        let raw = AttachmentPolicy.maximumBytes - 1_000
        let file = attachment(rawBytes: raw)

        #expect(file.encodedByteCount > AttachmentPolicy.maximumBytes,
                "the fixture does not exercise the dead range")
        #expect(AttachmentPolicy.refusal(for: file, capability: capability) == nil, """
            a file of \(raw) raw bytes was refused against a \
            \(AttachmentPolicy.maximumBytes)-byte ceiling, so the check is measuring \
            the encoded size and rejecting files the host accepts
            """)
    }

    /// A file over the ceiling is still refused.
    @Test func afileOverTheCeilingIsRefused() {
        let file = attachment(rawBytes: AttachmentPolicy.maximumBytes + 1)
        #expect(AttachmentPolicy.refusal(for: file, capability: capability)
            == .tooLarge(limitBytes: AttachmentPolicy.maximumBytes))
    }

    /// The staged size shown to the reader is the file's own size.
    ///
    /// The reader compares what they see against the stated limit, so showing an
    /// inflated number makes a permitted file look too large.
    @Test func thesizeShownIsTheFilesOwnSize() {
        let file = attachment(rawBytes: 3 * 1_048_576)
        #expect(file.data.count == 3 * 1_048_576)
        #expect(file.encodedByteCount > file.data.count,
                "encoding must inflate, or this test proves nothing")
    }
}

/// Descriptions are hidden only when every described file is already drawn.
///
/// A turn can carry more described files than kept previews: this device keeps a
/// preview only for what it sent and only within a storage budget, while the host
/// describes everything the message carried. Hiding all descriptions whenever any
/// preview exists would drop the uncovered files from the conversation.
@MainActor
struct PartialPreviewCoverageTests {

    private func turn(files: Int, previews: Int) -> AgentTranscriptMessage {
        var message = AgentTranscriptMessage(
            ordinal: 4, role: "user", text: "", blockSummaries: [],
            files: (0..<files).map {
                AgentMessageFile(mime: "image/png", filename: "shot\($0).png", byteCount: 2048)
            },
            createdAtMs: 1_770_000_000_000)
        message.localPreviews = (0..<previews).map { Data("PREVIEW\($0)".utf8) }
        return message
    }

    /// Full coverage hides the descriptions.
    @Test func fullyCoveredFilesAreNotAlsoNamed() {
        #expect(TranscriptRowView.showsDescriptions(for: turn(files: 2, previews: 2)) == false,
                "a photo drawn AND named states the same thing twice")
    }

    /// Partial coverage keeps them, so nothing is lost.
    @Test func partiallyCoveredFilesAreStillNamed() {
        #expect(TranscriptRowView.showsDescriptions(for: turn(files: 2, previews: 1)), """
            one preview against two described files hid both descriptions, so the \
            uncovered file vanished from the conversation
            """)
    }

    /// No previews at all keeps them, which is a photo from another device.
    @Test func uncoveredFilesAreNamed() {
        #expect(TranscriptRowView.showsDescriptions(for: turn(files: 1, previews: 0)))
    }

    /// A turn with no described files has nothing to name either way.
    @Test func aturnWithNoDescribedFilesNamesNothing() {
        #expect(TranscriptRowView.showsDescriptions(for: turn(files: 0, previews: 1)) == false)
    }
}

/// The render asks the predicate rather than restating the rule inline.
///
/// The rule is fully tested above and none of it applies unless the view body
/// consults it — and a view body is exactly what no unit test can evaluate, so the
/// binding has to be asserted against the source.
@MainActor
struct DescriptionSuppressionWiringTests {

    @Test func therenderConsultsTheCoveragePredicate() throws {
        let source = try AlfonChatSource.read()

        // Proves the scan reached the real file rather than passing over nothing.
        #expect(source.contains("static func showsDescriptions(for message:"),
                "the scan did not find the predicate, so it proves nothing")
        #expect(source.contains("showsDescriptions(for: message)"), """
            the file rows do not consult the coverage predicate, so the rule it \
            encodes governs nothing that reaches the screen
            """)
    }
}

/// Documents are passed through rather than re-encoded, so what the session
/// accepts is the whole of what may be sent.
@MainActor
struct DocumentAttachmentTests {

    /// Built through the same wire path the app uses, so a change to how a
    /// capability is read from a reply is a change these tests see too.
    private func capability(_ types: [String]) -> AttachmentCapability {
        AttachmentCapability.from([
            "acceptsAttachments": true,
            "acceptedMimeTypes": types,
        ])
    }

    /// A type the session did not name is refused before anything is sent.
    ///
    /// Sending it hopefully would produce a host-side rejection the reader cannot
    /// act on; refusing here names the reason while the file is still in hand.
    @Test func anunacceptedTypeIsRefused() {
        let outcome = AttachmentPreparer.prepareFile(
            data: Data("x".utf8), mime: "application/pdf", filename: "a.pdf",
            capability: capability(["image/png"]))

        #expect(outcome.attachment == nil, """
            a PDF was staged for a session that accepts only PNG, so the refusal \
            happens on the host where the reader cannot see why
            """)
        #expect(outcome.refusal != nil)
    }

    /// An accepted type is passed through byte for byte.
    ///
    /// A document cannot be re-encoded without changing it, so the bytes that
    /// arrive must be the bytes that were picked.
    @Test func anacceptedTypePassesThroughUnchanged() {
        let bytes = Data((0..<64).map { UInt8($0) })
        let outcome = AttachmentPreparer.prepareFile(
            data: bytes, mime: "application/pdf", filename: "report.pdf",
            capability: capability(["image/png", "application/pdf"]))

        let attachment = outcome.attachment
        #expect(attachment?.data == bytes, "the document's bytes were altered")
        #expect(attachment?.mime == "application/pdf")
        #expect(attachment?.filename == "report.pdf")
        #expect(outcome.refusal == nil)
    }

    /// A document past the size limit is refused rather than truncated.
    @Test func anoversizedDocumentIsRefused() {
        let outcome = AttachmentPreparer.prepareFile(
            data: Data(count: AttachmentPolicy.maximumBytes + 1),
            mime: "application/pdf", filename: "big.pdf",
            capability: capability(["application/pdf"]))

        #expect(outcome.attachment == nil)
        #expect(outcome.refusal != nil)
    }

    /// The offered document types come from the session, not from a fixed list.
    ///
    /// A session that accepts only images must offer no document route at all: an
    /// importer showing types the session will reject invites a refusal the reader
    /// could not have predicted.
    @Test func offeredTypesFollowTheSession() {
        #expect(AttachmentPolicy.documentTypes(acceptedBy: ["image/png"]).isEmpty, """
            a document type was offered for an image-only session
            """)
        #expect(AttachmentPolicy.documentTypes(
            acceptedBy: ["image/png", "application/pdf"]).isEmpty == false)
    }
}
