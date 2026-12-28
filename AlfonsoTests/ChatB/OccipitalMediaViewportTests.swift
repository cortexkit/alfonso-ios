import Foundation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

private actor MediaViewportSender: AlfonChatSender {
    func availability() async -> AlfonChatAvailability { .available }
    func send(_ message: String, _ attachments: [MessageAttachment], clientMessageID: String) async throws -> EnqueueMessageOutcome { .delivered }
}

@Suite(.serialized) @MainActor
struct OccipitalMediaViewportTests {
    private static var window: UIWindow?

    @Test func aLongPageMeasuresWithoutFetchingAndOnlyRealizedRowsDemandThumbnails() async throws {
        let layout = TranscriptExactFlowLayout()
        layout.scrollDirection = .vertical
        layout.minimumLineSpacing = 0; layout.minimumInteritemSpacing = 0
        layout.sectionInset = .zero; layout.estimatedItemSize = .zero
        let collection = TranscriptCollectionView(frame: CGRect(x: 0, y: 0, width: 390, height: 400), collectionViewLayout: layout)
        let controller = TranscriptCollectionController()
        collection.delegate = controller
        controller.install(on: collection)
        collection.prepareHeightsForWidth = { [weak controller] in controller?.prepareHeights(for: $0) }
        let base = try MediaSampleClient(["02-thumb"])
        let client = try #require(ModuleRoutedClient.sessionReader(over: base))
        let cache = TranscriptAttachmentThumbnailCache()
        var demands = Set<TranscriptAttachmentThumbnailReference>()
        var tasks: [Task<Void, Never>] = []
        controller.onRequestThumbnail = { reference in
            demands.insert(reference)
            tasks.append(Task { _ = await cache.fetch(reference, harness: "opencode2", session: "ses_head", client: client) })
        }
        let nonce = UUID().uuidString
        let entries: [AlfonChatEntry] = (0..<500).map { index in
            let digest = AttachmentUploadPlan.digestHex(of: Data("\(nonce)-\(index)".utf8))
            return .turn(AgentTranscriptMessage(ordinal: Int64(index), role: "user", messageID: "media-\(index)", text: "", blockSummaries: [], files: [
                AgentMessageFile(mime: "image/jpeg", filename: "photo.jpg", width: 4, height: 8, sha256: digest)]))
        }
        await controller.prepareHeightsGradually(for: entries, width: 390)
        #expect(await base.requests.isEmpty)
        let host = UIViewController()
        host.view.addSubview(collection)
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 400)
        window.rootViewController = host; window.isHidden = false; Self.window = window
        controller.update(entries: entries,
            version: ChatDrawVersion(number: 500001),
            topInset: 0, bottomInset: 0, scrollToNewestRequest: 0)
        for _ in 0..<3 { await Task.yield() }
        collection.layoutIfNeeded()
        for task in tasks { await task.value }
        #expect(!demands.isEmpty)
        #expect(demands.count < 20)
        #expect(await base.requests.count < 20)
        #expect(await base.requests.allSatisfy { !$0.onMainThread })
        let visible = Set(collection.indexPathsForVisibleItems.map(\.item))
        #expect(!visible.isEmpty)
        for index in 0..<500 where visible.allSatisfy({ abs($0 - index) > 20 }) {
            guard case .turn(let message) = entries[index] else { continue }
            #expect(!demands.contains(.mediaDigest(message.files[0].sha256!)))
        }
    }

    @Test func tappingAMediaThumbnailOpensImmediatelyThenInstallsTheExifOriginalForSharing() async throws {
        let original = try ReaderMediaSamples.rotatedJPEG()
        let digest = AttachmentUploadPlan.digestHex(of: original)
        let base = MediaPieceClient(bytes: original, mime: "image/jpeg", piece: 200, hold: true)
        defer { Task { await base.release() } }
        let client = try #require(ModuleRoutedClient.sessionReader(over: base))
        let encoded = try #require((ReaderMediaSamples.object("02-thumb")["result"] as? [String: Any])?["data"] as? String)
        let thumbnail = try #require(Data(base64Encoded: encoded))
        let controller = AlfonChatViewController(agentLabel: "Photo", session: "ses_head", sender: MediaViewportSender(), client: client, harness: "opencode2", levelWiring: .fixture())
        controller.loadViewIfNeeded()
        var message = try ReaderMediaSamples.page().messages[2]
        message.files[0].sha256 = digest
        message.files[0].thumbnail = thumbnail
        message.files[0].thumbnailWidth = 4; message.files[0].thumbnailHeight = 8
        let row = TranscriptRowView()
        var viewer: TranscriptImageViewerViewController?
        row.render(entry: .turn(message), onSelectImage: { source, _ in
            viewer = controller.presentImageViewer(.init(source: source, sourceView: { nil }))
        }) { _ in }
        func controls(_ view: UIView) -> [UIControl] {
            view.subviews.flatMap { child in (child as? UIControl).map { [$0] } ?? controls(child) }
        }
        let button = try #require(controls(row).first { $0.accessibilityIdentifier == "message-attachment-preview" })
        button.sendActions(for: .touchUpInside)
        let opened = try #require(viewer)
        opened.loadViewIfNeeded()
        opened.view.frame = CGRect(x: 0, y: 0, width: 390, height: 800)
        opened.view.layoutIfNeeded()
        #expect(opened.imageView.image?.imageOrientation == .up)
        for _ in 0..<100 {
            if await base.offsets.count == 1 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(await base.offsets == [0])
        await base.release()
        for _ in 0..<100 where opened.imageView.image?.imageOrientation != .right || opened.source.fullImageUnavailable {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(opened.imageView.image?.imageOrientation == .right)
        #expect(opened.imageView.image?.cgImage?.width == 8 && opened.imageView.image?.cgImage?.height == 4)
        #expect(!opened.source.fullImageUnavailable)
        #expect(!opened.shareButton.isHidden)
        #expect(await base.offsets.count > 1)
    }
}
