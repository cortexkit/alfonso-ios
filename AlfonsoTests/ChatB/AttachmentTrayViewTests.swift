import Foundation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The staged-file tray, realised in a view hierarchy.
@MainActor
struct AttachmentTrayViewTests {

    /// Keeps the realised hierarchy alive for the duration of a test.
    private static var window: UIWindow?

    @discardableResult
    private func realise(_ view: UIView, width: CGFloat, height: CGFloat) -> UIView {
        guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene else {
            fatalError("no window scene: a realised hierarchy cannot be inspected without one")
        }
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: width, height: max(height, 200))
        let controller = UIViewController()
        controller.view.addSubview(view)
        window.rootViewController = controller
        window.isHidden = false
        Self.window = window
        view.frame = CGRect(x: 0, y: 0, width: width, height: height)
        view.layoutIfNeeded()
        view.layoutIfNeeded()
        return view
    }

    /// A 1x1 red PNG: the smallest bytes that decode as an image.
    private let pngBytes = Data(base64Encoded:
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==")!

    private func imageAttachment(_ filename: String) -> MessageAttachment {
        MessageAttachment(mime: "image/png", filename: filename, data: pngBytes)
    }

    private func documentAttachment(_ filename: String) -> MessageAttachment {
        MessageAttachment(
            mime: "text/plain", filename: filename,
            data: Data("plain words".utf8))
    }

    private func staged(_ attachment: MessageAttachment) -> StagedComposerAttachment {
        StagedComposerAttachment(attachment: attachment)
    }

    /// The height promised before insertion is the height the realised tray
    /// renders.
    @Test func thePromisedHeightMatchesTheRealisedTray() {
        let tray = AttachmentTrayView()
        tray.configure(attachments: [
            staged(imageAttachment("screenshot.png")),
            staged(documentAttachment("notes.txt")),
        ])
        let width: CGFloat = 340

        let promised = tray.height(for: width)
        #expect(promised > 0, "the tray measured no height for its chips")

        realise(tray, width: width, height: promised)
        let realised = tray.systemLayoutSizeFitting(
            CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel)

        print("attachment tray height: promised \(promised)pt, realised \(realised.height)pt at \(width)pt wide")
        #expect(abs(realised.height - promised) <= 0.5, """
            the tray promised \(promised)pt but the realised view wants \
            \(realised.height)pt at the same width — rows would overlap
            """)
    }

    /// Nothing staged, nothing drawn: an empty tray occupies no height.
    @Test func anEmptyTrayMeasuresZero() {
        let tray = AttachmentTrayView()
        tray.configure(attachments: [])

        #expect(tray.height(for: 340) == 0)

        realise(tray, width: 340, height: 40)
        let realised = tray.systemLayoutSizeFitting(
            CGSize(width: 340, height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel)
        #expect(realised.height <= 0.5, """
            an empty tray still occupies \(realised.height)pt of the row
            """)
    }

    /// A chip shows a thumbnail when its bytes decode as an image.
    @Test func aChipShowsAThumbnailWhenTheBytesDecodeAsAnImage() {
        let tray = AttachmentTrayView()
        tray.configure(attachments: [staged(imageAttachment("screenshot.png"))])

        let chip = tray.chips.first
        #expect(chip?.showsImageThumbnail == true, """
            image bytes did not become a thumbnail
            """)
        #expect(chip?.filename == "screenshot.png")
    }

    /// A chip shows the filename when the bytes are not an image.
    ///
    /// A file whose bytes will not render as an image is still going to be
    /// sent, and an attachment with no chip is one the reader cannot remove.
    @Test func aChipShowsTheFilenameWhenThereIsNoThumbnail() {
        let tray = AttachmentTrayView()
        tray.configure(attachments: [staged(documentAttachment("notes.txt"))])

        let chip = tray.chips.first
        #expect(chip?.showsImageThumbnail == false, """
            non-image bytes were treated as a thumbnail
            """)
        #expect(chip?.filename == "notes.txt")
    }

    /// Removing a chip reports the file behind THAT chip.
    ///
    /// By value rather than by position: with two files staged, removing the
    /// second must name the second — a position captured when the row was drawn
    /// can be stale when the tap arrives.
    @Test func removingAChipReportsTheRightFile() {
        let first = imageAttachment("first.png")
        let second = documentAttachment("second.txt")
        var removed: [StagedComposerAttachment] = []
        let tray = AttachmentTrayView()
        tray.onRemove = { removed.append($0) }
        tray.configure(attachments: [staged(first), staged(second)])

        #expect(tray.chips.count == 2)
        #expect(tray.chips[1].removeButton.accessibilityLabel == "Remove second.txt")

        tray.chips[1].removeButton.sendActions(for: .touchUpInside)
        #expect(removed.count == 1)
        #expect(removed.first?.id == second.id, """
            removing the second chip reported \
            \(removed.first?.filename ?? "nothing") instead of \(second.filename)
            """)
    }

    /// A picked-image preview is visible while its sendable bytes are absent, and
    /// the preparation itself is not shown: no spinner and no wording, only the
    /// picture and its name. VoiceOver still hears that it is being prepared.
    @Test func apreparingChipShowsThePickedImageAndItsState() {
        let pending = StagedComposerAttachment(
            provisionalFilename: "picked.png",
            preview: pngBytes)
        let tray = AttachmentTrayView()
        tray.configure(attachments: [pending])

        let chip = tray.chips.first
        #expect(chip?.showsImageThumbnail == true)
        #expect(chip?.filename == "picked.png")
        #expect(chip?.detail == "")
        #expect(chip?.accessibilityValue == "Preparing")
        let spinners = chip.map { Self.descendants(of: UIActivityIndicatorView.self, in: $0) } ?? []
        let visibleSpinners = spinners.filter { !$0.isHidden }
        #expect(visibleSpinners.isEmpty, "a preparing chip shows a spinner")
    }

    private static func descendants<T: UIView>(of type: T.Type, in view: UIView) -> [T] {
        view.subviews.flatMap { subview -> [T] in
            ((subview as? T).map { [$0] } ?? []) + descendants(of: type, in: subview)
        }
    }

    /// Settling replaces preparation wording with the prepared file's byte count.
    @Test func asettledChipShowsItsPreparedByteCount() {
        let prepared = imageAttachment("picked.png")
        var staged = StagedComposerAttachment(
            provisionalFilename: "picked.png",
            preview: pngBytes)
        staged.preparation = .ready(prepared)
        let tray = AttachmentTrayView()
        tray.configure(attachments: [staged])

        let chip = tray.chips.first
        #expect(chip?.detail == AgentTranscriptDecoder.byteLabel(Int64(prepared.data.count)))
        #expect(chip?.accessibilityValue == chip?.detail)
    }
}
