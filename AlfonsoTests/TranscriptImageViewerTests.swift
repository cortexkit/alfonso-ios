import Foundation
import SubcChatAskSupport
import Testing
import UIKit
@testable import Alfonso

@MainActor
struct TranscriptImageViewerTests {
    private static var window: UIWindow?

    private func imageData(size: CGSize, color: UIColor) -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).pngData { context in
            color.setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }
    }

    private func subviews<T: UIView>(of type: T.Type, in view: UIView) -> [T] {
        view.subviews.flatMap { child in
            let match = (child as? T).map { [$0] } ?? []
            return match + subviews(of: type, in: child)
        }
    }

    private func attachmentControls(in row: UIView) -> [UIControl] {
        subviews(of: UIControl.self, in: row).filter {
            $0.accessibilityIdentifier == "message-attachment-preview"
                || $0.accessibilityIdentifier == "message-attachment-placeholder"
        }
    }

    @Test func tappingAmongSeveralImagesOpensTheExactAttachmentTapped() throws {
        let firstBytes = imageData(size: CGSize(width: 80, height: 50), color: .systemRed)
        let secondBytes = imageData(size: CGSize(width: 120, height: 90), color: .systemBlue)
        var first = AgentMessageFile(
            mime: "image/png", filename: "first.png", byteCount: firstBytes.count,
            width: 800, height: 500, sha256: "att_first")
        first.thumbnail = firstBytes
        first.thumbnailWidth = 80
        first.thumbnailHeight = 50
        var second = AgentMessageFile(
            mime: "image/png", filename: "second.png", byteCount: secondBytes.count,
            width: 1_200, height: 900, sha256: "att_second")
        second.thumbnail = secondBytes
        second.thumbnailWidth = 120
        second.thumbnailHeight = 90
        let entry = AlfonChatEntry.turn(AgentTranscriptMessage(
            ordinal: 4, role: "user", text: "", blockSummaries: [],
            files: [first, second]))
        let row = TranscriptRowView()
        var opened: TranscriptImageSource?
        row.render(entry: entry, onSelectImage: { source, _ in opened = source }) { _ in }

        let controls = attachmentControls(in: row)
        #expect(controls.count == 2)
        controls[1].sendActions(for: .touchUpInside)

        #expect(opened?.identity == .attachment(.mediaDigest("att_second")))
        #expect(opened?.bytes == secondBytes)
        #expect(opened?.pixelSize == CGSize(width: 120, height: 90))
    }

    @Test func aThumbnailThatHasNotLoadedCannotOpenAnEmptyViewer() throws {
        let entry = AlfonChatEntry.turn(AgentTranscriptMessage(
            ordinal: 5, role: "user", messageID: "msg_waiting", text: "",
            blockSummaries: [], files: [AgentMessageFile(
                mime: "image/png", filename: "waiting.png", byteCount: 200,
                partIndex: 0, width: 1_200, height: 800)]))
        let row = TranscriptRowView()
        var opened: TranscriptImageSource?
        row.render(entry: entry, onSelectImage: { source, _ in opened = source }) { _ in }

        let control = try #require(attachmentControls(in: row).first)
        #expect(control.accessibilityIdentifier == "message-attachment-placeholder")
        #expect(control.isEnabled == false)
        control.sendActions(for: .touchUpInside)
        #expect(opened == nil)
    }

    @Test func aLocallySentPhotoOpensItsOwnPreviewBytes() throws {
        let bytes = imageData(size: CGSize(width: 100, height: 70), color: .systemGreen)
        let message = SentMessage(text: "", attachments: [SentAttachment(
            filename: "local.png", mime: "image/png",
            encodedByteCount: bytes.count, thumbnail: bytes)])
        let row = TranscriptRowView()
        var opened: TranscriptImageSource?
        row.render(
            entry: .sent(message),
            onSelectImage: { source, _ in opened = source }
        ) { _ in }

        let control = try #require(attachmentControls(in: row).first)
        control.sendActions(for: .touchUpInside)

        #expect(opened?.identity == .localSent(
            messageID: message.id, attachmentIndex: 0))
        #expect(opened?.bytes == bytes)
    }

    @Test func anExplicitlyUnavailableAttachmentNeverPresentsAViewer() async throws {
        let client = UnavailableViewerThumbnailClient()
        let cache = TranscriptAttachmentThumbnailCache()
        let reference = TranscriptAttachmentThumbnailReference.mediaDigest("att_gone")
        _ = await cache.fetch(
            reference, harness: "opencode", session: "ses_1", client: client)
        let message = AgentTranscriptMessage(
            ordinal: 6, role: "user", text: "", blockSummaries: [],
            files: [AgentMessageFile(
                mime: "image/png", filename: "gone.png", byteCount: 100,
                width: 640, height: 480, sha256: "att_gone")])
        let entry = AlfonChatEntry.turn(cache.applying(to: [message])[0])
        let row = TranscriptRowView()
        var opened: TranscriptImageSource?
        row.render(entry: entry, onSelectImage: { source, _ in opened = source }) { _ in }

        #expect(attachmentControls(in: row).isEmpty)

        #expect(cache.reply(for: reference) == .unavailable(
            reason: .noThumbnail, detail: nil))
        #expect(opened == nil)
    }

    /// Mutation proof: replacing either viewer button frame with a literal makes
    /// this named test red because both frames must be the conversation derivation.
    @Test func viewerChromeFramesEqualTheConversationNavigationDerivation() throws {
        let conversationChrome = ConversationNavigationChromeGeometry.derived(
            in: CGRect(x: 0, y: 0, width: 402, height: 874),
            safeAreaInsets: UIEdgeInsets(top: 62, left: 0, bottom: 34, right: 0))
        #expect(conversationChrome.leadingFrame == CGRect(x: 16, y: 62, width: 44, height: 44))
        #expect(conversationChrome.trailingFrame == CGRect(x: 346, y: 66, width: 36, height: 36))

        let bytes = imageData(size: CGSize(width: 80, height: 50), color: .systemBlue)
        let source = try #require(TranscriptImageSource(
            identity: .attachment(.mediaDigest("att_chrome")), bytes: bytes))
        let viewer = try #require(TranscriptImageViewerViewController(selection:
            TranscriptImageSelection(
                source: source,
                sourceView: { nil },
                navigationChrome: conversationChrome)))
        viewer.loadViewIfNeeded()
        viewer.view.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        viewer.view.setNeedsLayout()
        viewer.view.layoutIfNeeded()

        #expect(viewer.closeButton.frame == conversationChrome.leadingFrame)
        // The share button keeps the conversation's trailing CENTER but the leading
        // control's DIAMETER: the viewer's pair floats over one backdrop and must
        // match in size, while centers stay aligned with the chrome underneath.
        #expect(viewer.shareButton.frame == conversationChrome.viewerTrailingFrame)
        #expect(
            viewer.shareButton.frame.midX == conversationChrome.trailingFrame.midX)
        #expect(
            viewer.shareButton.frame.midY == conversationChrome.trailingFrame.midY)
        #expect(viewer.closeButton.bounds.width == conversationChrome.leadingFrame.width)
        #expect(viewer.shareButton.bounds.width == viewer.closeButton.bounds.width)

        let sourceURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Alfonso/Chat/TranscriptImageViewer.swift")
        let implementation = try String(contentsOf: sourceURL, encoding: .utf8)
        try #require(implementation.contains("private func configureChrome()"))
        #expect(implementation.contains(
            "constant: navigationChrome.leadingFrame.minX"))
        #expect(implementation.contains(
            "constant: navigationChrome.viewerTrailingFrame.minX"))
    }

    @Test func viewerOpensAtIdentityWithAnAspectFitImage() throws {
        let bytes = imageData(
            size: CGSize(width: 320, height: 180), color: .systemOrange)
        let source = try #require(TranscriptImageSource(
            identity: .attachment(.mediaDigest("att_identity")),
            bytes: bytes,
            pixelSize: CGSize(width: 3_200, height: 1_800)))
        let viewer = try #require(TranscriptImageViewerViewController(selection:
            TranscriptImageSelection(
                source: source,
                sourceView: { nil })))
        viewer.loadViewIfNeeded()
        viewer.view.frame = CGRect(x: 0, y: 0, width: 400, height: 800)
        viewer.view.layoutIfNeeded()
        viewer.beginAppearanceTransition(true, animated: false)
        viewer.endAppearanceTransition()

        #expect(viewer.scrollView.zoomScale == 1)
        #expect(viewer.imageView.bounds.size == CGSize(width: 400, height: 225))
    }

    /// Mutation proof: replacing the formula with a literal makes this named test
    /// red — the low-density case must land exactly on the floor while a dense
    /// source must rise above it by the density formula.
    @Test func zoomCeilingUsesSourcePixelDimensionsInsteadOfALiteral() {
        let viewport = CGSize(width: 400, height: 800)
        let thumbnailCeiling = TranscriptImageViewerViewController.maximumZoomScale(
            sourcePixelSize: CGSize(width: 512, height: 288),
            viewportSize: viewport,
            displayScale: 3)
        let fullResolutionCeiling = TranscriptImageViewerViewController.maximumZoomScale(
            sourcePixelSize: CGSize(width: 6_400, height: 3_600),
            viewportSize: viewport,
            displayScale: 2)

        // A sparse source gets the floor, never less: pinch always has range.
        #expect(
            thumbnailCeiling == TranscriptImageViewerViewController.magnificationFloor)
        // A dense source's ceiling comes from its own pixels: 6400 px across a
        // 400 pt fit at 2x is 8, which no shared literal also satisfies.
        #expect(abs(fullResolutionCeiling - 8) < 0.001)
        #expect(fullResolutionCeiling > thumbnailCeiling)
    }

    @Test func openingFetchedThumbnailRequestsTappedFullImageExactlyOnce() async throws {
        let thumbnailBytes = imageData(
            size: CGSize(width: 160, height: 90), color: .systemBrown)
        let client = PendingFullResolutionViewerClient()
        let controller = AlfonChatViewController(
            agentLabel: "Full image fixture", session: "ses_full",
            sender: ViewerFixtureSender(), client: client,
            harness: ConversationHarness.chat, levelWiring: .fixture())
        controller.loadViewIfNeeded()
        let fullBytes = imageData(size: CGSize(width: 6400, height: 3600), color: .systemIndigo)
        let reference = TranscriptAttachmentThumbnailReference.mediaDigest(AttachmentUploadPlan.digestHex(of: fullBytes))
        let source = try #require(TranscriptImageSource(
            identity: .attachment(reference),
            bytes: thumbnailBytes,
            pixelSize: CGSize(width: 512, height: 288)))
        let selection = TranscriptImageSelection(
            source: source,
            sourceView: { nil })
        let viewer = try #require(controller.presentImageViewer(selection))
        viewer.loadViewIfNeeded()
        viewer.view.frame = CGRect(x: 0, y: 0, width: 400, height: 800)
        viewer.view.layoutIfNeeded()
        let thumbnailCeiling = viewer.scrollView.maximumZoomScale

        // Real sleeps rather than bare yields: the delivery crosses a client
        // actor, an AsyncStream, and a MainActor install, and a yield-only loop
        // can exhaust before the chain is ever scheduled in an otherwise idle
        // focused test run.
        for _ in 0..<100 {
            let callCount = await client.fullCallCount
            if callCount == 1 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let calls = await client.fullCalls
        let call = try #require(calls.first)
        #expect(calls.count == 1)
        #expect(call.harness == "opencode")
        #expect(call.session == "ses_full")
        #expect(call.reference == reference)
        #expect(viewer.scrollView.maximumZoomScale == thumbnailCeiling)

        // Dense enough that the density rule clears the magnification floor in any
        // viewport this fixture can present — otherwise the floor owns both sides
        // and a risen ceiling is unobservable, which is the property under test.
        await client.resolveAvailable(
            bytes: fullBytes, mime: "image/png", width: 6_400, height: 3_600)
        for _ in 0..<100 where viewer.scrollView.maximumZoomScale == thumbnailCeiling {
            try await Task.sleep(for: .milliseconds(10))
        }
        let expectedCeiling = TranscriptImageViewerViewController.maximumZoomScale(
            sourcePixelSize: CGSize(width: 6_400, height: 3_600),
            viewportSize: viewer.scrollView.bounds.size,
            displayScale: viewer.traitCollection.displayScale)

        #expect(viewer.scrollView.maximumZoomScale == expectedCeiling)
        #expect(viewer.scrollView.maximumZoomScale > thumbnailCeiling)
        #expect(await client.fullCallCount == 1)
    }

    @Test func refusedFullImageKeepsThumbnailAndDoesNotRefetchOnSameViewer() async throws {
        let thumbnailBytes = imageData(
            size: CGSize(width: 160, height: 90), color: .systemOrange)
        let client = PendingFullResolutionViewerClient()
        let controller = AlfonChatViewController(
            agentLabel: "Refusal fixture", session: "ses_refused",
            sender: ViewerFixtureSender(), client: client,
            harness: ConversationHarness.chat, levelWiring: .fixture())
        controller.loadViewIfNeeded()
        let source = try #require(TranscriptImageSource(
            identity: .attachment(.mediaDigest("att_refused")),
            bytes: thumbnailBytes,
            pixelSize: CGSize(width: 512, height: 288)))
        let selection = TranscriptImageSelection(
            source: source,
            sourceView: { nil })
        let viewer = try #require(controller.presentImageViewer(selection))
        viewer.loadViewIfNeeded()
        viewer.view.frame = CGRect(x: 0, y: 0, width: 400, height: 800)
        viewer.view.layoutIfNeeded()
        let thumbnailCeiling = viewer.scrollView.maximumZoomScale

        // Real sleeps rather than bare yields: the delivery crosses a client
        // actor, an AsyncStream, and a MainActor install, and a yield-only loop
        // can exhaust before the chain is ever scheduled in an otherwise idle
        // focused test run.
        for _ in 0..<100 {
            let callCount = await client.fullCallCount
            if callCount == 1 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        await client.resolveUnavailable(reason: "gone", detail: "original removed")
        for _ in 0..<10 { await Task.yield() }
        let reopenedSource = controller.imageSourceForViewer(source)
        for await _ in reopenedSource.subsequentDeliveries() {}

        #expect(reopenedSource is TranscriptAttachmentFullImageSource == false)
        #expect(viewer.scrollView.maximumZoomScale == thumbnailCeiling)
        #expect(viewer.imageView.image?.cgImage?.width == 160)
        #expect(viewer.imageView.image?.cgImage?.height == 90)
        #expect(await client.fullCallCount == 1)
    }

    /// A phone-sent photo that has LANDED sources the viewer from its attachment
    /// reference so the original can be fetched from the host — the send-time
    /// preview store keeps only render-sized thumbnails, so sourcing the viewer
    /// from the local preview showed a permanently soft image. The held preview
    /// still opens first when it beats the served thumbnail.
    @Test func landedLocalPhotoFetchesTheOriginalAndOpensOnItsBestHeldPixels() async throws {
        let thumbnailBytes = imageData(
            size: CGSize(width: 160, height: 90), color: .systemGreen)
        let localPreviewBytes = imageData(
            size: CGSize(width: 1_600, height: 900), color: .systemMint)
        var file = AgentMessageFile(
            mime: "image/png", filename: "local.png", byteCount: localPreviewBytes.count,
            width: 3_200, height: 1_800, sha256: "att_local")
        file.thumbnail = thumbnailBytes
        file.thumbnailWidth = 512
        file.thumbnailHeight = 288
        var message = AgentTranscriptMessage(
            ordinal: 7, role: "user", messageID: "msg_local", text: "",
            blockSummaries: [], files: [file])
        message.localPreviews = [localPreviewBytes]
        message.localPhotoKeys = [.init(message: "msg_local", index: 0)]
        let source = try #require(TranscriptRowView.previewSlots(for: message).first?.source)

        // The identity is the attachment, which is what routes the viewer into
        // the full-resolution wire fetch.
        #expect(source.identity == .attachment(.mediaDigest("att_local")))
        // The held preview outpixels the served thumbnail, so it is the opening
        // image rather than the smaller fetched one.
        #expect(source.initialDelivery.pixelSize == CGSize(width: 1_600, height: 900))

        let client = PendingFullResolutionViewerClient()
        let controller = AlfonChatViewController(
            agentLabel: "Local fixture", session: "ses_local",
            sender: ViewerFixtureSender(), client: client,
            harness: ConversationHarness.chat, levelWiring: .fixture())
        controller.loadViewIfNeeded()
        let selection = TranscriptImageSelection(
            source: controller.imageSourceForViewer(source),
            sourceView: { nil })
        let viewer = try #require(controller.presentImageViewer(selection))
        viewer.loadViewIfNeeded()
        viewer.view.frame = CGRect(x: 0, y: 0, width: 400, height: 800)
        viewer.view.layoutIfNeeded()
        for _ in 0..<100 {
            let callCount = await client.fullCallCount
            if callCount == 1 { break }
            try await Task.sleep(for: .milliseconds(10))
        }

        // The landed photo now asks the host for the original.
        #expect(await client.fullCallCount == 1)
    }

    /// A photo whose turn has NOT landed has no reference to fetch: the sender's
    /// own preview is the only picture that exists anywhere, and no wire call is
    /// fabricated for it.
    @Test func unlandedLocalPhotoStaysLocalWithoutAWireFetch() async throws {
        let localPreviewBytes = imageData(
            size: CGSize(width: 1_600, height: 900), color: .systemMint)
        var message = AgentTranscriptMessage(
            ordinal: 7, role: "user", messageID: "msg_pending", text: "",
            blockSummaries: [], files: [])
        message.localPreviews = [localPreviewBytes]
        let source = try #require(TranscriptRowView.previewSlots(for: message).first?.source)
        #expect(source.identity == .localTurn(messageID: "msg_pending", previewIndex: 0))

        let client = PendingFullResolutionViewerClient()
        let controller = AlfonChatViewController(
            agentLabel: "Pending fixture", session: "ses_pending",
            sender: ViewerFixtureSender(), client: client,
            harness: ConversationHarness.chat, levelWiring: .fixture())
        controller.loadViewIfNeeded()
        // The viewer wrapper leaves non-attachment identities untouched, so no
        // fetch task exists to run.
        let wrapped = controller.imageSourceForViewer(source)
        #expect(wrapped.identity == source.identity)
        for await _ in wrapped.subsequentDeliveries() {}
        #expect(await client.fullCallCount == 0)
    }

    @Test func dismissingViewerCancelsPendingFullImageFetch() async throws {
        let bytes = imageData(size: CGSize(width: 160, height: 90), color: .systemTeal)
        let client = PendingFullResolutionViewerClient()
        let controller = AlfonChatViewController(
            agentLabel: "Cancellation fixture", session: "ses_cancel",
            sender: ViewerFixtureSender(), client: client,
            harness: ConversationHarness.chat, levelWiring: .fixture())
        controller.loadViewIfNeeded()
        let source = try #require(TranscriptImageSource(
            identity: .attachment(.mediaDigest("att_cancel")),
            bytes: bytes,
            pixelSize: CGSize(width: 512, height: 288)))
        let selection = TranscriptImageSelection(
            source: source,
            sourceView: { nil })
        let viewer = try #require(controller.presentImageViewer(selection))
        viewer.loadViewIfNeeded()
        // Real sleeps rather than bare yields: the delivery crosses a client
        // actor, an AsyncStream, and a MainActor install, and a yield-only loop
        // can exhaust before the chain is ever scheduled in an otherwise idle
        // focused test run.
        for _ in 0..<100 {
            let callCount = await client.fullCallCount
            if callCount == 1 { break }
            try await Task.sleep(for: .milliseconds(10))
        }

        viewer.dismissViewer()
        for _ in 0..<100 {
            let cancellationCount = await client.cancellationCount
            if cancellationCount == 1 { break }
            try await Task.sleep(for: .milliseconds(10))
        }

        #expect(await client.fullCallCount == 1)
        #expect(await client.cancellationCount == 1)
    }

    /// Dismissal owns base zoom and the scroll view owns zoomed images; removing
    /// the zoom comparison makes one of these boundary cases fail.
    @Test func dragDismissalIsDisabledWheneverTheImageIsZoomed() throws {
        let bytes = imageData(
            size: CGSize(width: 320, height: 180), color: .systemPurple)
        let source = try #require(TranscriptImageSource(
            identity: .attachment(.mediaDigest("att_arbitration")),
            bytes: bytes,
            pixelSize: CGSize(width: 3_200, height: 1_800)))
        let viewer = try #require(TranscriptImageViewerViewController(selection:
            TranscriptImageSelection(
                source: source,
                sourceView: { nil })))
        viewer.loadViewIfNeeded()
        viewer.view.frame = CGRect(x: 0, y: 0, width: 400, height: 800)
        viewer.view.layoutIfNeeded()
        viewer.viewDidLayoutSubviews()
        #expect(viewer.scrollView.maximumZoomScale > 1.5)

        viewer.scrollView.zoomScale = 1
        viewer.updateGestureOwnership()
        #expect(viewer.allowsInteractiveDismissal)
        #expect(viewer.scrollView.panGestureRecognizer.isEnabled == false)

        viewer.scrollView.zoomScale = 1.5
        viewer.updateGestureOwnership()
        #expect(viewer.allowsInteractiveDismissal == false)
        #expect(viewer.scrollView.panGestureRecognizer.isEnabled)
    }

    @Test func nativePinchZoomsTheImageView() throws {
        let bytes = imageData(size: CGSize(width: 320, height: 180), color: .systemCyan)
        let source = try #require(TranscriptImageSource(
            identity: .attachment(.mediaDigest("att_pinch")),
            bytes: bytes,
            pixelSize: CGSize(width: 3_200, height: 1_800)))
        let viewer = try #require(TranscriptImageViewerViewController(selection:
            TranscriptImageSelection(
                source: source,
                sourceView: { nil })))
        viewer.loadViewIfNeeded()
        viewer.view.frame = CGRect(x: 0, y: 0, width: 400, height: 800)
        viewer.view.layoutIfNeeded()
        viewer.viewDidLayoutSubviews()

        let pinch = try #require(viewer.scrollView.pinchGestureRecognizer)
        #expect(pinch.isEnabled)
        #expect(viewer.viewForZooming(in: viewer.scrollView) === viewer.imageView)
    }

    /// A later full-resolution delivery must update the existing viewer's zoom
    /// ceiling without requiring the image to be closed and reopened.
    @Test func aLaterImageDeliveryRaisesTheZoomCeilingWithoutReopening() async throws {
        var continuation: AsyncStream<TranscriptImageDelivery>.Continuation?
        let updates = AsyncStream<TranscriptImageDelivery> {
            continuation = $0
        }
        let thumbnailBytes = imageData(
            size: CGSize(width: 160, height: 90), color: .systemBrown)
        let sourceCandidate = TranscriptImageSource(
            identity: .attachment(.mediaDigest("att_upgrade")),
            bytes: thumbnailBytes,
            pixelSize: CGSize(width: 512, height: 288),
            subsequentDeliveries: { updates })
        let source = try #require(sourceCandidate)
        let viewer = try #require(TranscriptImageViewerViewController(selection:
            TranscriptImageSelection(
                source: source,
                sourceView: { nil })))
        viewer.loadViewIfNeeded()
        viewer.view.frame = CGRect(x: 0, y: 0, width: 400, height: 800)
        viewer.view.layoutIfNeeded()
        let thumbnailCeiling = viewer.scrollView.maximumZoomScale
        viewer.scrollView.zoomScale = 2

        let fullBytes = imageData(
            size: CGSize(width: 320, height: 180), color: .systemIndigo)
        // Dense enough that the density rule clears the magnification floor,
        // so a risen ceiling is observable.
        let fullDelivery = try #require(TranscriptImageDelivery(
            bytes: fullBytes,
            pixelSize: CGSize(width: 6_400, height: 3_600)))
        continuation?.yield(fullDelivery)
        for _ in 0..<10 where viewer.scrollView.maximumZoomScale == thumbnailCeiling {
            await Task.yield()
        }
        continuation?.finish()

        // The image is laid out as soon as the viewer has a size, so the
        // thumbnail's ceiling is the floor rather than an unlaid-out 1.
        #expect(thumbnailCeiling == TranscriptImageViewerViewController.magnificationFloor)
        #expect(viewer.scrollView.maximumZoomScale > thumbnailCeiling)
        #expect(viewer.imageView.image?.cgImage?.width == 320)
        #expect(viewer.imageView.image?.cgImage?.height == 180)
        #expect(viewer.scrollView.zoomScale == 2)
        viewer.view.setNeedsLayout()
        viewer.view.layoutIfNeeded()
        #expect(viewer.scrollView.zoomScale == 2, "a later layout must not reset an image upgraded during zoom")
    }
}

private actor UnavailableViewerThumbnailClient: ManagementClient {
    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        try JSONSerialization.data(withJSONObject: [
            "code": "unknown_media",
        ])
    }
}

private actor PendingFullResolutionViewerClient: ManagementClient {
    struct FullCall: Equatable, Sendable {
        let harness: String?
        let session: String?
        let reference: TranscriptAttachmentThumbnailReference?
    }

    private var calls: [FullCall] = []
    private var pending: CheckedContinuation<Data, Error>?
    private var pendingWasCancelled = false
    private var cancellations = 0

    var fullCalls: [FullCall] { calls }
    var fullCallCount: Int { calls.count }
    var cancellationCount: Int { cancellations }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        guard method == FedOperation.sessionMedia.rawValue else {
            return try JSONSerialization.data(withJSONObject: [
                "messages": [String: Any](), "emptyReason": "empty",
            ])
        }
        calls.append(FullCall(
            harness: params["harness"] as? String,
            session: params["session"] as? String,
            reference: (params["sha256"] as? String).map(TranscriptAttachmentThumbnailReference.mediaDigest)))

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if pendingWasCancelled {
                    pendingWasCancelled = false
                    continuation.resume(throwing: CancellationError())
                } else {
                    pending = continuation
                }
            }
        } onCancel: {
            Task { await self.cancelPending() }
        }
    }

    func resolveAvailable(bytes: Data, mime: String, width: Int, height: Int) {
        resolve([
            "data": bytes.base64EncodedString(), "size": bytes.count, "offset": 0,
            "mime": mime, "width": width, "height": height,
        ])
    }

    func resolveUnavailable(reason: String, detail: String) {
        resolve(["code": "unknown_media"])
    }

    private func resolve(_ reply: [String: Any]) {
        guard let pending else { return }
        self.pending = nil
        do {
            pending.resume(returning: try JSONSerialization.data(withJSONObject: reply))
        } catch {
            pending.resume(throwing: error)
        }
    }

    private func cancelPending() {
        cancellations += 1
        guard let pending else {
            pendingWasCancelled = true
            return
        }
        self.pending = nil
        pending.resume(throwing: CancellationError())
    }

}

private actor ViewerFixtureSender: AlfonChatSender {
    func availability() async -> AlfonChatAvailability { .available }

    func send(
        _ message: String, _ attachments: [MessageAttachment], clientMessageID _: String
    ) async throws -> EnqueueMessageOutcome {
        .delivered
    }
}

private actor ViewerFixtureClient: ManagementClient {
    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        try JSONSerialization.data(withJSONObject: [
            "messages": [String: Any](), "emptyReason": "empty",
        ])
    }
}

/// A conversation screen whose transcript holds text turns and, last, one
/// photo, opened in a window the way the app opens it.
@MainActor
private struct ImageTranscriptScreen {
    let window: UIWindow
    let controller: AlfonChatViewController

    static func make(textTurns: Int = 10) throws -> Self {
        let screen = try ChatScreenSupport.makeScreen(
            client: PhotoChat.computer(textTurns: textTurns),
            session: "ses_image_\(UUID().uuidString)")
        return Self(window: screen.window, controller: screen.controller)
    }

    var collection: TranscriptCollectionView? {
        func find(_ view: UIView) -> TranscriptCollectionView? {
            if let match = view as? TranscriptCollectionView { return match }
            for child in view.subviews {
                if let match = find(child) { return match }
            }
            return nil
        }
        return find(controller.view)
    }

    /// The photo's thumbnail control in the transcript, when its row is in
    /// the window. `loadedThumbnail()` waits for its picture to load.
    var thumbnail: UIControl? {
        func find(_ view: UIView) -> UIControl? {
            if let control = view as? UIControl,
               control.accessibilityIdentifier == "message-attachment-preview",
               control.window != nil {
                return control
            }
            for child in view.subviews {
                if let match = find(child) { return match }
            }
            return nil
        }
        return collection.flatMap(find)
    }

    func loadedThumbnail() async throws -> UIControl {
        _ = await ChatScreenSupport.eventually(seconds: 6) { thumbnail?.isEnabled == true }
        let rows = ChatScreenSupport.rowTexts(in: controller.view)
        let ids = Self.identifiers(in: controller.view)
        return try #require(thumbnail, "the photo's row never showed its thumbnail; rows \(rows.count) last \(rows.suffix(2)) ids \(ids)")
    }

    /// Whether the transcript draws its own copy of the photo: the thumbnail,
    /// its picture, and every view above it up to the window are visible.
    func thumbnailIsDrawn() -> Bool {
        guard let control = thumbnail else { return false }
        var view: UIView? = control
        while let current = view {
            if current.isHidden || current.alpha < 0.01 || current.layer.opacity < 0.01 {
                return false
            }
            view = current.superview
        }
        return control.subviews.contains { $0 is UIImageView && !$0.isHidden && $0.alpha > 0.01 }
    }

    static func identifiers(in view: UIView) -> [String] {
        (view.accessibilityIdentifier.map { [$0] } ?? []) + view.subviews.flatMap(identifiers)
    }

    func frameInWindow(_ view: UIView) -> CGRect {
        view.convert(view.bounds, to: window)
    }

    func finish() {
        controller.presentedViewController?.dismiss(animated: false)
        window.isHidden = true
    }
}

/// A chat of replies followed by one photo of the person's, on a computer that
/// also serves the photo's thumbnail.
private enum PhotoChat {
    static func computer(textTurns: Int) -> ChatListComputer {
        let replies = (0..<textTurns).map { turn -> ChatListSample in
            .passage(String(repeating: "Turn \(turn + 1) is long enough to take several lines of its own. ", count: 8), message: turn + 1)
        }
        let file: [String: Any] = [
            "mime": "image/png", "filename": "photo.png", "byteCount": photo.count, "partIndex": 1,
            "sha256": AttachmentUploadPlan.digestHex(of: photo), "width": 600, "height": 400,
        ]
        let computer = ChatListComputer(replies + [
            .person("Here is the photo.", message: textTurns + 1, files: [file]), .chat(isWorking: false),
        ])
        computer.answer(.sessionMedia) { _ in
            try JSONSerialization.data(withJSONObject: [
                "data": photo.base64EncodedString(), "size": photo.count, "offset": 0,
                "mime": "image/png", "width": 600, "height": 400,
            ])
        }
        return computer
    }

    static let photo: Data = {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let size = CGSize(width: 600, height: 400)
        return UIGraphicsImageRenderer(size: size, format: format).pngData { context in
            UIColor.systemIndigo.setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }
    }()
}

/// The transcript's own thumbnail of the open photo, and where the photo
/// lands when the viewer closes.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
struct TranscriptImageThumbnailTests {
    /// While a photo is open, the transcript never draws its own copy of it,
    /// including in a row rebuilt for it while the viewer was open, and draws
    /// it again once the viewer has closed.
    @Test func theOpenPhotosThumbnailStaysHiddenEvenInARebuiltRow() async throws {
        let screen = try ImageTranscriptScreen.make()
        defer { screen.finish() }
        let collection = try #require(screen.collection)
        let tapped = try await screen.loadedThumbnail()
        #expect(screen.thumbnailIsDrawn(), "setup: the thumbnail isn't drawn before it is tapped")

        tapped.sendActions(for: .touchUpInside)
        let viewer = try #require(
            screen.controller.presentedViewController as? TranscriptImageViewerViewController,
            "tapping the thumbnail didn't open the viewer")
        #expect(!screen.thumbnailIsDrawn(), "the transcript draws the photo under the open viewer")

        // Scroll the photo's row away so its cell is reused for other rows,
        // then back so a cell is configured for the photo again.
        collection.sticksToBottom = false
        // Without prefetching, a row out of view gives up its cell at once.
        collection.isPrefetchingEnabled = false
        collection.setContentOffset(.zero, animated: false)
        collection.layoutIfNeeded()
        collection.setContentOffset(
            CGPoint(x: 0, y: collection.contentSize.height - collection.bounds.height
                + collection.adjustedContentInset.bottom),
            animated: false)
        collection.layoutIfNeeded()
        let rebuilt = try #require(screen.thumbnail, "the photo's row didn't come back on screen")
        #expect(rebuilt !== tapped, "setup: the row wasn't rebuilt with a new thumbnail")
        #expect(!screen.thumbnailIsDrawn(), "a row rebuilt while the viewer is open draws the photo")

        viewer.reportDismissal()
        #expect(screen.thumbnailIsDrawn(), "the thumbnail didn't come back when the viewer closed")
    }

    /// When the transcript scrolls while the photo is open, as it does when
    /// new messages arrive, the photo lands on its thumbnail where the
    /// thumbnail is now, and the transcript stays where it moved to.
    @Test func thePhotoLandsWhereItsThumbnailIsAfterTheTranscriptMoved() async throws {
        let screen = try ImageTranscriptScreen.make()
        defer { screen.finish() }
        let collection = try #require(screen.collection)
        let tapped = try await screen.loadedThumbnail()
        let atTap = screen.frameInWindow(tapped)

        tapped.sendActions(for: .touchUpInside)
        let viewer = try #require(
            screen.controller.presentedViewController as? TranscriptImageViewerViewController,
            "tapping the thumbnail didn't open the viewer")

        // As a reply arriving below would, the transcript moves the photo up.
        collection.sticksToBottom = false
        collection.setContentOffset(
            CGPoint(x: 0, y: collection.contentOffset.y + 120), animated: false)
        collection.layoutIfNeeded()
        let moved = collection.contentOffset
        let thumbnail = try #require(screen.thumbnail, "setup: the thumbnail left the screen")
        let now = screen.frameInWindow(thumbnail)
        #expect(abs(now.minY - (atTap.minY - 120)) < 1, "setup: the thumbnail didn't move with the transcript")

        let landing = try #require(
            collapseTarget(of: viewer), "the photo has no thumbnail to land on")
        #expect(abs(landing.minX - now.minX) < 0.5 && abs(landing.minY - now.minY) < 0.5
            && abs(landing.width - now.width) < 0.5 && abs(landing.height - now.height) < 0.5,
            "the photo lands at \(landing), but its thumbnail is at \(now)")

        viewer.reportDismissal()
        #expect(collection.contentOffset == moved,
            "closing the viewer moved the transcript from \(moved) to \(collection.contentOffset)")
    }

    /// When the transcript has scrolled the thumbnail out of view, the viewer
    /// has nothing to land on, and the thumbnail is drawn again once it has
    /// closed.
    @Test func thePhotoHasNothingToLandOnWhenItsThumbnailScrolledAway() async throws {
        let screen = try ImageTranscriptScreen.make()
        defer { screen.finish() }
        let collection = try #require(screen.collection)
        let tapped = try await screen.loadedThumbnail()
        tapped.sendActions(for: .touchUpInside)
        let viewer = try #require(
            screen.controller.presentedViewController as? TranscriptImageViewerViewController,
            "tapping the thumbnail didn't open the viewer")
        #expect(collapseTarget(of: viewer) != nil, "setup: the visible thumbnail isn't a landing spot")

        collection.sticksToBottom = false
        collection.isPrefetchingEnabled = false
        collection.setContentOffset(.zero, animated: false)
        collection.layoutIfNeeded()

        #expect(collapseTarget(of: viewer) == nil,
            "the photo would fly to a thumbnail that is off screen")
        viewer.reportDismissal()
        #expect(collection.contentOffset == .zero, "closing the viewer scrolled the transcript")
    }

    /// The app owns the visible zoom so input and thumbnail restoration are
    /// independent of UIKit's longer modal-transition completion.
    @Test func theViewerOpensWithAnInterruptibleZoomTransition() throws {
        let bytes = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 30)).pngData { context in
            UIColor.systemTeal.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 40, height: 30))
        }
        let source = try #require(TranscriptImageSource(
            identity: .attachment(.mediaDigest("att_zoom")), bytes: bytes))
        let viewer = try #require(TranscriptImageViewerViewController(selection:
            TranscriptImageSelection(source: source, sourceView: { nil })))
        #expect(viewer.preferredTransition == nil)
        #expect(viewer.modalPresentationStyle == .custom)
        #expect(viewer.transitioningDelegate === viewer)
    }
}

/// Where the viewer's collapse would land in the window right now: the frame
/// of the view the zoom transition is handed as it starts to close, or nil
/// when it has no thumbnail to land on.
@MainActor
private func collapseTarget(of viewer: TranscriptImageViewerViewController) -> CGRect? {
    viewer.zoomSourceView().map { $0.convert($0.bounds, to: nil) }
}

@MainActor
@Suite(.serialized)
struct TranscriptImageTransitionTests {
    @Test(arguments: [
        (CGRect(x: 100, y: 0, width: 200, height: 800), CGRect(x: 100, y: 300, width: 200, height: 200), CGFloat(0.4)),
        (CGRect(x: 0, y: 300, width: 400, height: 200), CGRect(x: 100, y: 300, width: 200, height: 200), CGFloat(0.4)),
        (CGRect(x: 0, y: 200, width: 400, height: 400), CGRect(x: 0, y: 200, width: 400, height: 400), CGFloat(0.2)),
    ])
    func squareThumbnailUsesACenteredAspectFillCrop(image: CGRect, expected: CGRect, scale: CGFloat) {
        let target = CGRect(x: 20, y: 700, width: 80, height: 80)
        let viewport = CGSize(width: 400, height: 800)
        let landing = TranscriptImageTransitionGeometry.landing(image: image, thumbnail: target, viewport: viewport)
        #expect(landing.crop == expected)
        #expect(landing.scale == scale)
        let transformed = CGRect(
            x: landing.center.x + (landing.crop.minX - viewport.width / 2) * landing.scale,
            y: landing.center.y + (landing.crop.minY - viewport.height / 2) * landing.scale,
            width: landing.crop.width * landing.scale, height: landing.crop.height * landing.scale)
        #expect(transformed == target)
    }

    @Test func aspectFitTranscriptThumbnailKeepsItsPaddingAndOwnCornerRadius() {
        let landing = TranscriptImageTransitionGeometry.landing(
            image: CGRect(x: 0, y: 300, width: 400, height: 200),
            thumbnail: CGRect(x: 20, y: 700, width: 80, height: 41),
            viewport: CGSize(width: 400, height: 800), thumbnailCornerRadius: 18, aspectFill: false)
        #expect(landing.scale == 0.2)
        #expect(landing.crop == CGRect(x: 0, y: 297.5, width: 400, height: 205))
        #expect(landing.cornerRadius * landing.scale == 18)
    }

    @Test func viewerIsRemovedInTheCompletionThatLandsTheCard() throws {
        let viewer = composerPreview()
        let context = ViewerTransitionContext(viewer: viewer, presenting: false)
        let thumbnail = UIView(frame: CGRect(x: 30, y: 680, width: 80, height: 80))
        thumbnail.layer.cornerRadius = 16
        thumbnail.layer.cornerCurve = .continuous
        context.presenter.view.addSubview(thumbnail)
        viewer.sourceView = { thumbnail }
        #expect(viewer.view.superview === context.containerView)
        var completed = false
        context.onComplete = { success in
            #expect(success)
            #expect(viewer.view.superview == nil, "no flying image may survive the landing completion")
            let landed = viewer.card.convert(viewer.cardMask.frame, to: context.containerView)
            #expect(abs(landed.minX - thumbnail.frame.minX) < 0.01)
            #expect(abs(landed.minY - thumbnail.frame.minY) < 0.01)
            #expect(abs(landed.width - thumbnail.frame.width) < 0.01)
            #expect(abs(landed.height - thumbnail.frame.height) < 0.01)
            #expect(abs(viewer.cardMask.layer.cornerRadius * viewer.card.transform.a - 16) < 0.01)
            #expect(viewer.cardMask.layer.cornerCurve == .continuous)
            completed = true
        }
        let transition = TranscriptImageTransition(viewer: viewer, presenting: false)
        let animation = transition.interruptibleAnimator(using: context)
        animation.startAnimation()
        animation.stopAnimation(false)
        animation.finishAnimation(at: .end)
        #expect(completed)
    }

    private func viewer() throws -> TranscriptImageViewerViewController {
        let bytes = UIGraphicsImageRenderer(size: CGSize(width: 160, height: 90)).pngData {
            UIColor.systemTeal.setFill()
            $0.fill(CGRect(x: 0, y: 0, width: 160, height: 90))
        }
        let source = try #require(TranscriptImageSource(
            identity: .attachment(.mediaDigest("transition")), bytes: bytes))
        let viewer = try #require(TranscriptImageViewerViewController(selection:
            TranscriptImageSelection(source: source, sourceView: { nil })))
        viewer.loadViewIfNeeded()
        viewer.view.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        viewer.view.layoutIfNeeded()
        return viewer
    }

    @Test func thumbnailIsVisibleBeforeTheCollapseCompletes() throws {
        let viewer = try viewer()
        let thumbnail = UIView()
        thumbnail.alpha = 0
        viewer.onDismiss = { thumbnail.alpha = 1 }
        let animator = try #require(viewer.transitioningDelegate?
            .animationController?(forDismissed: viewer), "dismissal must own the visual completion")
        let context = ViewerTransitionContext(viewer: viewer, presenting: false)
        var completed = false
        context.onComplete = { success in
            #expect(success)
            #expect(thumbnail.alpha == 1, "the landing frame must already contain the thumbnail")
            completed = true
        }
        let animation = animator.interruptibleAnimator!(using: context)
        animation.startAnimation()
        animation.stopAnimation(false)
        animation.finishAnimation(at: .end)
        #expect(completed)
    }

    @Test func fittedDragIsAcceptedBeforeOpeningAnimationEnds() throws {
        let viewer = try viewer()
        let pan = try #require(viewer.view.gestureRecognizers?.compactMap { $0 as? UIPanGestureRecognizer }.first,
            "a fitted photo needs an interruptible drag even while opening")
        let animator = try #require(viewer.transitioningDelegate?.animationController?(
            forPresented: viewer, presenting: UIViewController(), source: UIViewController()))
        let context = ViewerTransitionContext(viewer: viewer, presenting: true)
        let animation = animator.interruptibleAnimator!(using: context)
        animation.startAnimation()
        #expect(animation.isRunning)
        #expect(pan.isEnabled)
        #expect(pan.delegate?.gestureRecognizerShouldBegin?(pan) == true,
            "opening animation must not gate the fitted drag")
        animation.stopAnimation(false)
        animation.finishAnimation(at: .end)
    }

    private func composerPreview() -> ComposerPhotoPreviewViewController {
        let bytes = UIGraphicsImageRenderer(size: CGSize(width: 160, height: 90)).pngData {
            UIColor.systemTeal.setFill()
            $0.fill(CGRect(x: 0, y: 0, width: 160, height: 90))
        }
        let preview = ComposerPhotoPreviewViewController(attachment: StagedComposerAttachment(
            attachment: MessageAttachment(mime: "image/png", filename: "draft.png", data: bytes)))
        preview.loadViewIfNeeded()
        preview.view.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        preview.view.layoutIfNeeded()
        return preview
    }

    @Test func composerDragInterruptsTheOpeningAndMovesTheVisibleCard() throws {
        let preview = composerPreview()
        let pan = try #require(preview.view.gestureRecognizers?.compactMap { $0 as? UIPanGestureRecognizer }.first)
        let context = ViewerTransitionContext(viewer: preview, presenting: true)
        var installed = false
        context.onComplete = { installed = $0 }
        let animator = try #require(preview.transitioningDelegate?.animationController?(
            forPresented: preview, presenting: context.presenter, source: context.presenter))
        #expect(animator is TranscriptImageTransition)
        let animation = animator.interruptibleAnimator!(using: context)
        animation.startAnimation()
        #expect(installed, "UIKit must accept input before the visible opening animation ends")
        #expect(animation.isRunning)
        #expect(pan.delegate?.gestureRecognizerShouldBegin?(pan) == true)
        #expect(!preview.scrollView.panGestureRecognizer.isEnabled)

        let drag = TranscriptImageDragDismissal(viewer: preview)
        let input = PhotoDismissalTestPan()
        drag.dragged(input)
        #expect(preview.openingAnimations.isEmpty)
        #expect(!animation.isRunning)
        let origin = preview.card.center
        let scale = preview.card.transform.a
        input.phase = .changed
        input.offset = CGPoint(x: 20, y: 80)
        drag.dragged(input)
        #expect(preview.card.center == CGPoint(x: origin.x + 20, y: origin.y + 80))
        #expect(preview.card.transform.a < scale)
        input.phase = .cancelled
        drag.dragged(input)
        preview.openingAnimations.forEach { $0.stopAnimation(false); $0.finishAnimation(at: .end) }
        #expect(preview.card.transform == .identity)
        #expect(preview.card.alpha == 1)
        preview.scrollView.setZoomScale(2, animated: false)
        #expect(pan.delegate?.gestureRecognizerShouldBegin?(pan) == false)
        #expect(preview.scrollView.panGestureRecognizer.isEnabled)
    }

    @Test func composerOpeningAndCollapseResolveTheCurrentTrayThumbnail() throws {
        let preview = composerPreview()
        var thumbnail = UIView(frame: CGRect(x: 30, y: 680, width: 80, height: 80))
        preview.sourceView = { thumbnail }
        let opening = ViewerTransitionContext(viewer: preview, presenting: true)
        opening.presenter.view.addSubview(thumbnail)
        let image = preview.imageFrame(in: preview.card)
        let landing = TranscriptImageTransitionGeometry.landing(
            image: image, thumbnail: thumbnail.frame, viewport: preview.card.bounds.size)
        let animator = TranscriptImageTransition(viewer: preview, presenting: true)
        let animation = animator.interruptibleAnimator(using: opening)
        #expect(preview.card.transform.a == landing.scale)
        // Position starts immediately, so its model center is already the
        // destination while the scale animator still starts at the thumbnail.
        #expect(preview.openingAnimations.count == 2)
        #expect(preview.openingAnimations[1].isRunning)
        #expect(preview.cardMask.frame == landing.crop)
        animation.startAnimation()
        preview.openingAnimations.forEach { $0.stopAnimation(false); $0.finishAnimation(at: .end) }

        thumbnail.removeFromSuperview()
        thumbnail = UIView(frame: CGRect(x: 170, y: 700, width: 90, height: 90))
        let closing = ViewerTransitionContext(viewer: preview, presenting: false)
        closing.presenter.view.addSubview(thumbnail)
        let collapse = TranscriptImageTransition(viewer: preview, presenting: false)
        var completed = false
        closing.onComplete = { completed = $0 }
        let collapseAnimation = collapse.interruptibleAnimator(using: closing)
        collapseAnimation.startAnimation()
        collapseAnimation.stopAnimation(false)
        collapseAnimation.finishAnimation(at: .end)
        #expect(completed)
        let landed = preview.card.convert(preview.cardMask.frame, to: closing.containerView)
        #expect(abs(landed.width - thumbnail.frame.width) < 0.01)
        #expect(abs(landed.midX - thumbnail.frame.midX) < 0.01)
        #expect(abs(landed.midY - thumbnail.frame.midY) < 0.01)
    }
}

@MainActor
private final class PhotoDismissalTestPan: UIPanGestureRecognizer {
    var phase: UIGestureRecognizer.State = .began
    var offset = CGPoint.zero
    override var state: UIGestureRecognizer.State {
        get { phase }
        set { phase = newValue }
    }
    override func translation(in view: UIView?) -> CGPoint { offset }
}

@MainActor
private final class ViewerTransitionContext: NSObject, UIViewControllerContextTransitioning {
    let containerView = UIView(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
    let viewer: UIViewController
    let presenter = UIViewController()
    let presenting: Bool
    var transitionWasCancelled = false
    var onComplete: ((Bool) -> Void)?
    var isAnimated: Bool { true }
    var isInteractive: Bool { false }
    var presentationStyle: UIModalPresentationStyle { .custom }
    var targetTransform: CGAffineTransform { .identity }
    init(viewer: UIViewController, presenting: Bool) {
        self.viewer = viewer
        self.presenting = presenting
        super.init()
        containerView.addSubview(presenter.view)
        if !presenting { containerView.addSubview(viewer.view) }
    }
    func viewController(forKey key: UITransitionContextViewControllerKey) -> UIViewController? {
        (key == .to) == presenting ? viewer : presenter
    }
    func view(forKey key: UITransitionContextViewKey) -> UIView? {
        viewController(forKey: key == .to ? .to : .from)?.view
    }
    func initialFrame(for vc: UIViewController) -> CGRect { containerView.bounds }
    func finalFrame(for vc: UIViewController) -> CGRect { containerView.bounds }
    func updateInteractiveTransition(_ percentComplete: CGFloat) {}
    func finishInteractiveTransition() {}
    func cancelInteractiveTransition() {}
    func pauseInteractiveTransition() {}
    func completeTransition(_ didComplete: Bool) { onComplete?(didComplete) }
}

extension TranscriptImageTransitionTests {
    @Test func cancelledCollapseNeverRevealsTheThumbnail() throws {
        let viewer = try viewer()
        var revealed = false
        viewer.onDismiss = { revealed = true }
        let context = ViewerTransitionContext(viewer: viewer, presenting: false)
        context.transitionWasCancelled = true
        var completed: Bool?
        context.onComplete = { completed = $0 }
        let animator = try #require(viewer.transitioningDelegate?.animationController?(forDismissed: viewer))
        let animation = animator.interruptibleAnimator!(using: context)
        animation.startAnimation()
        animation.stopAnimation(false)
        animation.finishAnimation(at: .end)
        #expect(completed == false)
        #expect(!revealed)
        #expect(viewer.view.superview === context.containerView)
        #expect(viewer.imageView.image != nil)
        #expect(viewer.card.alpha == 1)
    }

    @Test func dragGeometryCropsTheBottomAndKeepsTheTranscriptDimConstant() {
        let viewport = CGSize(width: 393, height: 852)
        #expect(TranscriptImageTransitionGeometry.scale(distance: 0) == 1)
        #expect(abs(TranscriptImageTransitionGeometry.scale(distance: 180) - 0.8) < 0.001)
        let mask = TranscriptImageTransitionGeometry.mask(viewport: viewport, targetAspect: 1.5, distance: 180)
        #expect(mask.minY == 0)
        #expect(mask.width == 393)
        #expect(mask.height < 852 && mask.height > 262)
        #expect(abs(mask.height - 727.3529411764706) < 0.001)
        #expect(TranscriptImageTransitionGeometry.mask(viewport: viewport, targetAspect: 1.5, distance: 0)
            == CGRect(x: 0, y: 0, width: 393, height: 852))
        #expect(TranscriptImageTransitionGeometry.mask(viewport: viewport, targetAspect: 1.5, distance: 852)
            == CGRect(x: 0, y: 0, width: 393, height: 262))
        #expect(TranscriptImageTransitionGeometry.dimAlpha == 0.175)
        for travel in [CGFloat(100), CGFloat(300)] {
            let damping = TranscriptImageTransitionGeometry.collapseDamping(travel: travel)
            let overshoot = exp(-CGFloat.pi * damping / sqrt(1 - damping * damping)) * travel
            #expect(abs(overshoot - 2.5) < 0.001)
        }
        let image = CGRect(x: 0, y: 295, width: 393, height: 262)
        let target = CGRect(x: 200, y: 600, width: 150, height: 100)
        let landing = TranscriptImageTransitionGeometry.landing(image: image, thumbnail: target, viewport: viewport)
        let transformed = CGRect(x: landing.center.x + (image.minX - viewport.width / 2) * landing.scale,
                                 y: landing.center.y + (image.minY - viewport.height / 2) * landing.scale,
                                 width: image.width * landing.scale, height: image.height * landing.scale)
        #expect(abs(transformed.minX - target.minX) < 0.001)
        #expect(abs(transformed.minY - target.minY) < 0.001)
        #expect(abs(transformed.width - target.width) < 0.001)
        #expect(abs(transformed.height - target.height) < 0.001)
    }

    @Test func topScrimIsAboveThePhotoBelowButtonsAndNeverInterceptsInput() throws {
        let viewer = try viewer()
        viewer.view.layoutIfNeeded()
        let siblings = viewer.card.subviews
        #expect(siblings.firstIndex(of: viewer.scrollView)! < siblings.firstIndex(of: viewer.topScrim)!)
        #expect(siblings.firstIndex(of: viewer.topScrim)! < siblings.firstIndex(of: viewer.closeButton)!)
        #expect(viewer.topScrim.bounds.height == 140)
        #expect(!viewer.topScrim.isUserInteractionEnabled)
        let gradient = try #require(viewer.topScrim.layer as? CAGradientLayer)
        let colors = try #require(gradient.colors as? [CGColor])
        #expect(UIColor(cgColor: colors[0]).cgColor.alpha == 0.4)
        #expect(colors[1].alpha == 0)
        viewer.setChromeAlpha(0)
        #expect(viewer.topScrim.alpha == viewer.closeButton.alpha)
        viewer.overrideUserInterfaceStyle = .light
        #expect(gradient.colors as? [CGColor] == colors)
        viewer.overrideUserInterfaceStyle = .dark
        #expect(gradient.colors as? [CGColor] == colors)
    }
}
