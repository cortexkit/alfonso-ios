import Foundation
import Testing
import UIKit
@testable import Alfonso

private enum SayPictureSamples {
    static let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/phone-reader-say-picture-v1")
    static let session = "alfonso:head"
    static let large = "02-thumb-large"
    static let svgRefused = "04-thumb-svg-refused"
    static let unknown = "05-thumb-other-message-refused"
    static let tooLarge = Data(#"{"code":"media_too_large_to_thumb","message":"too large"}"#.utf8)
    static let notNow = Data(#"{"code":"provider_unavailable","message":"not now"}"#.utf8)

    static func file(_ name: String) throws -> Data { try Data(contentsOf: directory.appendingPathComponent(name)) }
    static func reply(_ name: String) throws -> Data { try file(name + ".json") }
    static func object(_ name: String) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: reply(name)) as? [String: Any])
    }

    /// The bytes a recorded reply carries, base64-decoded.
    static func picture(_ name: String) throws -> Data {
        let encoded = try #require((object(name)["result"] as? [String: Any])?["data"] as? String)
        return try #require(Data(base64Encoded: encoded))
    }

    static func page() throws -> AgentTranscriptPage {
        let result = try FedManagementClient.decodeReply(body: reply("01-newest-page"),
                                                         method: FedOperation.sessionTranscriptPage.rawValue)
        return AgentTranscriptDecoder.decode(try ToolDisplayWire.object(result))
    }

    /// The recorded row with only its large picture, whose file is said to
    /// hold `byteCount` bytes.
    @MainActor static func row(byteCount: Int) async throws -> AlfonChatEntry {
        let turn = try #require(try page().messages.first { $0.messageID == "m2" })
        var part = try #require(turn.spokenMessages.first)
        part.media = Array(part.media.prefix(1))
        part.media[0].byteCount = byteCount
        return .message(turn, part)
    }

    @MainActor static func text() async throws -> AlfonChatEntry {
        guard case .message(let turn, var part) = try await row(byteCount: 1) else { throw CancellationError() }
        part.media = []
        return .message(turn, part)
    }
}

@MainActor @Suite(.serialized)
struct ChatSayPictureTests {
    private static let width: CGFloat = 402
    private static let largeFile = 2_000_000

    @Test func theRecordedExchangesReplayThroughTheProductionReader() async throws {
        let messages = try SayPictureSamples.page().messages
        let sent = try #require(messages.first { $0.messageID == "m2" }?.spokenMessages.first).media
        let drawing = try #require(messages.first { $0.messageID == "m4" }?.spokenMessages.first).media
        #expect(sent.map(\.artifact) == ["art_00000000000000b1", "art_00000000000000b2"])
        #expect(sent.map(\.byteCount) == [32_899, 481])
        #expect(drawing.map(\.mime) == ["image/svg+xml"])

        let directory = try ReaderMediaSamples.scratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        let disk = OccipitalThumbnailStore(directory: directory)
        for name in [SayPictureSamples.large, "03-thumb-see-through", SayPictureSamples.svgRefused, SayPictureSamples.unknown] {
            let base = try MediaSampleClient(body: SayPictureSamples.reply(name))
            let client = try #require(ModuleRoutedClient.sessionReader(over: base))
            let request = try SayPictureSamples.object(name + ".request")
            let params = try #require(request["params"] as? [String: Any])
            let reply = await OccipitalMedia.spokenPicture(client: client, session: SayPictureSamples.session,
                artifact: try #require(params["artifact"] as? String), messageID: try #require(params["messageId"] as? String),
                cache: disk)
            let asked = try #require(await base.requests.first)
            #expect(asked.method == request["method"] as? String && asked.module == "occipital")
            #expect(try JSONSerialization.jsonObject(with: asked.params) as? NSDictionary == params as NSDictionary)
            #expect(await base.requests.count == 1)

            switch name {
            case SayPictureSamples.svgRefused: #expect(reply == .onlyWholeFile)
            case SayPictureSamples.unknown: #expect(reply == .unknown)
            default:
                guard case .small(let small) = reply else { Issue.record("\(name): \(reply)"); continue }
                #expect(small.bytes == (try SayPictureSamples.picture(name)))
                let size = [small.width, small.height]
                #expect(small.mime == (name == SayPictureSamples.large ? "image/jpeg" : "image/png"))
                #expect(size == (name == SayPictureSamples.large ? [1_024, 512] : [120, 80]))
            }
        }
    }

    @Test func aRowDrawsTheSmallVersionOnceHoweverOftenItScrolls() async throws {
        let host = try PictureHost(thumbs: [SayPictureSamples.reply(SayPictureSamples.large)])
        let drawn = try await scrolled(over: host, byteCount: Self.largeFile)
        #expect(drawn)
        #expect(await host.thumbReads == 1)
        #expect(await host.fileReads == 0, "drawing a row loaded the whole file")
    }

    @Test(arguments: ["media_not_image", "media_too_large_to_thumb"])
    func aRefusedSmallVersionFallsBackToTheWholeFileOnce(_ code: String) async throws {
        let refusal = code == "media_not_image" ? try SayPictureSamples.reply(SayPictureSamples.svgRefused) : SayPictureSamples.tooLarge
        #expect(String(decoding: refusal, as: UTF8.self).contains(code))
        let host = try PictureHost(thumbs: [refusal])
        let drawn = try await scrolled(over: host, byteCount: Self.largeFile)
        #expect(drawn)
        #expect(await host.thumbReads == 1)
        #expect(await host.fileReads == 1)
    }

    @Test func aFileTheMessageDoesNotSendIsNeverRead() async throws {
        let host = try PictureHost(thumbs: [SayPictureSamples.reply(SayPictureSamples.unknown)])
        let drawn = try await scrolled(over: host, byteCount: Self.largeFile, draws: false)
        #expect(!drawn)
        #expect(await host.thumbReads == 1)
        #expect(await host.fileReads == 0)
    }

    @Test func aSmallFileIsReadAtOnce() async throws {
        let host = try PictureHost(thumbs: [SayPictureSamples.reply(SayPictureSamples.large)])
        let drawn = try await scrolled(over: host, byteCount: TranscriptSpokenPicture.smallFileBytes - 1)
        #expect(drawn)
        #expect(await host.thumbReads == 0)
        #expect(await host.fileReads == 1)
    }

    @Test func aRowOnScreenAsksAgainWhenTheComputerCouldNotReadTheFile() async throws {
        let host = try PictureHost(thumbs: [SayPictureSamples.notNow, SayPictureSamples.reply(SayPictureSamples.large)])
        let drawn = try await scrolled(over: host, byteCount: Self.largeFile)
        #expect(drawn)
        #expect(await host.thumbReads == 2)
        #expect(await host.fileReads == 0)
    }

    @Test func aReopenedChatDrawsTheSmallVersionFromDiskWithoutAnyCall() async throws {
        let directory = try ReaderMediaSamples.scratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        let reply = try SayPictureSamples.reply(SayPictureSamples.large)
        #expect(try await scrolled(over: PictureHost(thumbs: [reply]), byteCount: Self.largeFile, disk: directory))
        let reopened = try PictureHost(thumbs: [reply])
        #expect(try await scrolled(over: reopened, byteCount: Self.largeFile, disk: directory))
        #expect(await reopened.calls == 0)
    }

    @Test func theChatNamesItsSessionForItsPictures() throws {
        let chat = try controller(over: PictureHost(thumbs: []))
        #expect(chat.linkScope.transcriptSession == chat.session)
    }

    @Test func theViewerOpensOnTheSmallVersionAndSharesOnlyTheOriginalBytes() async throws {
        let host = try PictureHost(thumbs: [SayPictureSamples.reply(SayPictureSamples.large)], holdsFile: true)
        let original = try SayPictureSamples.file("wide.png")
        let viewer = try await openedViewer(over: host)
        #expect(viewer.shown.bytes == (try SayPictureSamples.picture(SayPictureSamples.large)))
        #expect(viewer.shown.pixelSize == CGSize(width: 2_048, height: 1_024))
        #expect(!viewer.shareButton.isEnabled, "Share would hand over the small version")
        #expect(viewer.previewNotice.isHidden)
        viewer.scrollView.zoomScale = 2
        viewer.scrollView.contentOffset.x = 90
        let offset = viewer.scrollView.contentOffset, layouts = viewer.viewportLayouts

        try #require(await WatchTestSupport.eventually { await host.fileReads == 1 })
        await host.releaseFile()
        try #require(await WatchTestSupport.eventually { viewer.shareButton.isEnabled })
        #expect(viewer.shown.bytes == original)
        #expect(viewer.imageView.image?.cgImage?.width == 2_048)
        #expect(viewer.scrollView.zoomScale == 2 && viewer.scrollView.contentOffset == offset)
        #expect(viewer.viewportLayouts == layouts, "the picture was laid out again")
        #expect(viewer.previewNotice.isHidden)

        let (item, finish) = try share(from: viewer)
        let url = try #require(item as? URL)
        #expect(url.pathExtension == "png")
        #expect(try Data(contentsOf: url) == original)
        finish()
        #expect(!FileManager.default.fileExists(atPath: url.path), "the shared file was left behind")
        #expect(await host.fileReads == 1)
    }

    @Test func whenTheWholeFileCannotBeLoadedTheViewerSaysSoAndSharesThePreview() async throws {
        let host = try PictureHost(thumbs: [SayPictureSamples.reply(SayPictureSamples.large)], servesFile: false)
        let viewer = try await openedViewer(over: host)
        try #require(await WatchTestSupport.eventually { !viewer.previewNotice.isHidden })
        #expect(viewer.previewNotice.text == "Showing a preview. The full photo isn't available.")
        #expect(viewer.shareButton.isEnabled)
        let small = try SayPictureSamples.picture(SayPictureSamples.large)
        #expect(viewer.shown.bytes == small)
        let (item, finish) = try share(from: viewer)
        let url = try #require(item as? URL)
        #expect(["jpg", "jpeg"].contains(url.pathExtension))
        #expect(try Data(contentsOf: url) == small)
        finish()
    }

    /// The original can have no more pixels than what is on screen, and Share
    /// still has to hand over its bytes.
    @Test func thePersonsOwnPhotoIsSharedOnlyOnceItsOriginalIsThere() async throws {
        let preview = try SayPictureSamples.picture(SayPictureSamples.large)
        let original = try SayPictureSamples.file("glass.png")
        let gate = AsyncStream<Void>.makeStream()
        let opening = try #require(TranscriptImageSource(identity: .localSent(messageID: "sent", attachmentIndex: 0), bytes: preview))
        let source = TranscriptKeptPhotoSource(source: opening, kept: {
            for await _ in gate.stream { break }
            return original
        }, fallback: nil)
        let viewer = try laidOut(source)
        #expect(!viewer.shareButton.isEnabled)
        gate.continuation.yield()
        try #require(await WatchTestSupport.eventually { viewer.shareButton.isEnabled })
        let (item, finish) = try share(from: viewer)
        #expect(try Data(contentsOf: #require(item as? URL)) == original)
        finish()
    }

    @Test func anOriginalOfAnotherSizeKeepsThePlaceThePersonZoomedInto() async throws {
        let bytes = try SayPictureSamples.picture(SayPictureSamples.large)
        let updates = AsyncStream<TranscriptImageDelivery>.makeStream()
        let made = TranscriptImageSource(identity: .localTurn(messageID: "turn", previewIndex: 0), bytes: bytes,
            pixelSize: CGSize(width: 1_024, height: 512), subsequentDeliveries: { updates.stream })
        let source = try #require(made)
        let viewer = try laidOut(source)
        viewer.scrollView.zoomScale = 2
        viewer.scrollView.contentOffset.x = 120
        let layouts = viewer.viewportLayouts
        updates.continuation.yield(try #require(TranscriptImageDelivery(bytes: bytes, pixelSize: CGSize(width: 2_048, height: 1_000))))
        try #require(await WatchTestSupport.eventually { viewer.viewportLayouts > layouts })
        #expect(viewer.scrollView.zoomScale == 2)
        #expect(abs(viewer.scrollView.contentOffset.x - 120) < 1, "the picture moved to \(viewer.scrollView.contentOffset)")
        updates.continuation.finish()
    }

    @Test func thePageSizeIsUsedOnlyWhenItHasTheSmallVersionsShape() {
        let small = CGSize(width: 1_024, height: 577)
        #expect(TranscriptSpokenImageView.viewerSize(small: small, whole: CGSize(width: 4_000, height: 2_253)) == CGSize(width: 4_000, height: 2_253))
        #expect(TranscriptSpokenImageView.viewerSize(small: small, whole: CGSize(width: 2_253, height: 4_000)) == small)
        #expect(TranscriptSpokenImageView.viewerSize(small: small, whole: nil) == small)
    }

    @Test func renderTheViewerWhileTheOriginalLoadsAndAfter() async throws {
        guard let directory = try TestRenders.folder("phone") else { return }
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        for (name, style) in [("light", UIUserInterfaceStyle.light), ("dark", .dark)] {
            let host = try PictureHost(thumbs: [SayPictureSamples.reply(SayPictureSamples.large)], holdsFile: true)
            let viewer = try await openedViewer(over: host)
            let previous = scene.keyWindow
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: Self.width, height: 874)
            window.overrideUserInterfaceStyle = style
            window.rootViewController = viewer
            window.makeKeyAndVisible()
            defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
            window.layoutIfNeeded()
            try UIKitComparison.capture(window).png.write(to: directory.appendingPathComponent("say-picture-loading-\(name).png"))
            try #require(await WatchTestSupport.eventually { await host.fileReads == 1 })
            await host.releaseFile()
            try #require(await WatchTestSupport.eventually { viewer.shareButton.isEnabled })
            window.layoutIfNeeded()
            try UIKitComparison.capture(window).png.write(to: directory.appendingPathComponent("say-picture-loaded-\(name).png"))
        }
    }

    // MARK: Helpers

    /// Draws the row, scrolls it away and back twice, and returns whether it
    /// showed the picture each time. Its height never changes.
    private func scrolled(over host: PictureHost, byteCount: Int, draws: Bool = true, disk: URL? = nil) async throws -> Bool {
        let directory = try disk ?? ReaderMediaSamples.scratch()
        defer { if disk == nil { try? FileManager.default.removeItem(at: directory) } }
        let scope = scope(over: host, disk: directory)
        let photo = try await SayPictureSamples.row(byteCount: byteCount), text = try await SayPictureSamples.text()
        let height = TranscriptRowView.height(entry: photo, width: Self.width)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        var drawn: [Bool] = []
        try await AppearanceProbe.withWindow(in: scene, make: { UIViewController() }) { window, controller in
            let row = TranscriptRowView(frame: CGRect(x: 0, y: 0, width: Self.width, height: height))
            controller.view.addSubview(row)
            for _ in 1...3 {
                row.render(entry: photo, linkScope: scope) { _ in }
                window.layoutIfNeeded()
                let picture = try #require(Self.picture(in: row))
                let before = picture.bounds.size
                if draws {
                    drawn.append(await WatchTestSupport.eventually { picture.pictureView.image != nil })
                } else {
                    try #require(await WatchTestSupport.eventually { await host.thumbReads == 1 })
                    try await Task.sleep(for: .milliseconds(100))
                    drawn.append(picture.pictureView.image != nil)
                }
                window.layoutIfNeeded()
                #expect(picture.bounds.size == before && picture.bounds.height > 100)
                #expect(TranscriptRowView.height(entry: photo, width: Self.width) == height)
                row.render(entry: text, linkScope: scope) { _ in }
                window.layoutIfNeeded()
            }
        }
        #expect(Set(drawn).count == 1, "the row drew differently when it came back: \(drawn)")
        return drawn.allSatisfy { $0 }
    }

    /// Taps the drawn row's picture and lays out the viewer the chat opens.
    private func openedViewer(over host: PictureHost) async throws -> TranscriptImageViewerViewController {
        let directory = try ReaderMediaSamples.scratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        let scope = scope(over: host, disk: directory)
        let photo = try await SayPictureSamples.row(byteCount: Self.largeFile)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        var tapped: TranscriptImageSource?
        try await AppearanceProbe.withWindow(in: scene, make: { UIViewController() }) { window, controller in
            let row = TranscriptRowView(frame: CGRect(x: 0, y: 0, width: Self.width,
                                                      height: TranscriptRowView.height(entry: photo, width: Self.width)))
            controller.view.addSubview(row)
            row.render(entry: photo, linkScope: scope, onSelectImage: { source, _ in tapped = source }) { _ in }
            window.layoutIfNeeded()
            let picture = try #require(Self.picture(in: row))
            try #require(await WatchTestSupport.eventually { picture.isEnabled })
            picture.sendActions(for: .primaryActionTriggered)
        }
        return try laidOut(controller(over: host).imageSourceForViewer(try #require(tapped)))
    }

    private func laidOut(_ source: any TranscriptImageSourceProviding) throws -> TranscriptImageViewerViewController {
        let viewer = try #require(TranscriptImageViewerViewController(selection: .init(source: source, sourceView: { nil })))
        viewer.loadViewIfNeeded()
        viewer.view.frame = CGRect(x: 0, y: 0, width: 400, height: 800)
        viewer.view.layoutIfNeeded()
        return viewer
    }

    /// Taps Share and returns what the sheet was given, and the call it makes
    /// when it is done.
    private func share(from viewer: TranscriptImageViewerViewController) throws -> (Any, () -> Void) {
        var given: (Any, () -> Void)?
        viewer.makeShareSheet = { item, finish in
            given = (item, finish)
            return UIViewController()
        }
        viewer.shareButton.sendActions(for: .touchUpInside)
        return try #require(given)
    }

    private func scope(over host: PictureHost, disk: URL) -> ChatLinkScope {
        let scope = ChatLinkScope(client: host)
        scope.transcriptSession = SayPictureSamples.session
        scope.spokenPictures = TranscriptSpokenPictureCache(thumbnails: OccipitalThumbnailStore(directory: disk))
        scope.spokenPictures.firstRetryDelay = .milliseconds(10)
        return scope
    }

    private func controller(over host: PictureHost) -> AlfonChatViewController {
        AlfonChatViewController(agentLabel: "Pictures", session: SayPictureSamples.session, sender: PictureSender(),
                                client: host, harness: "broca", levelWiring: .fixture())
    }

    private static func picture(in root: UIView) -> TranscriptSpokenImageView? {
        (root as? TranscriptSpokenImageView) ?? root.subviews.lazy.compactMap(picture(in:)).first
    }
}

private struct PictureSender: AlfonChatSender {
    func availability() async -> AlfonChatAvailability { .available }
    func send(_ message: String, _ attachments: [MessageAttachment], clientMessageID: String) async throws -> EnqueueMessageOutcome { .delivered }
}

/// Serves the small version from recorded replies, in order and then the last
/// one again, and the whole file from `artifact.read`.
private actor PictureHost: ManagementClient {
    nonisolated let computerID: String? = "studio"
    private var thumbs: [Data]
    private let file: Data?
    private var holdsFile: Bool
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private(set) var thumbReads = 0
    private(set) var fileReads = 0
    var calls: Int { thumbReads + fileReads }

    init(thumbs: [Data], servesFile: Bool = true, holdsFile: Bool = false) throws {
        self.thumbs = thumbs
        file = servesFile ? try SayPictureSamples.file("wide.png") : nil
        self.holdsFile = holdsFile
    }

    func releaseFile() {
        holdsFile = false
        waiting.forEach { $0.resume() }
        waiting = []
    }

    func isOperationAvailable(_ method: String) async -> Bool {
        [FedOperation.artifactRead.rawValue, FedOperation.sessionMedia.rawValue].contains(method)
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        switch method {
        case FedOperation.sessionMedia.rawValue:
            #expect(params["size"] as? String == "thumb")
            thumbReads += 1
            guard let reply = thumbs.count > 1 ? thumbs.removeFirst() : thumbs.first else { throw CancellationError() }
            return try FedManagementClient.decodeReply(body: reply, method: method)
        case FedOperation.artifactRead.rawValue:
            fileReads += 1
            if holdsFile { await withCheckedContinuation { waiting.append($0) } }
            guard let file else { throw ManagementCallError(message: "No such artifact", code: "not_found") }
            return try JSONSerialization.data(withJSONObject: ["byteCount": file.count, "offset": 0,
                "nextOffset": file.count, "contentB64": file.base64EncodedString()])
        default: return Data("{}".utf8)
        }
    }
}
