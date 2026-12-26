import Foundation
import Testing
import UIKit
@testable import Alfonso

private enum SayVideoSamples {
    static let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/phone-reader-say-video-v1")
    static let page = "01-newest-page"
    static let h264 = "02-thumb-h264"
    static let session = "alfonso:head"
    static let artifact = "art_00000000000000a1"

    static func bytes(_ name: String) throws -> Data {
        try Data(contentsOf: directory.appendingPathComponent(name + ".json"))
    }

    static func object(_ name: String) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: bytes(name)) as? [String: Any])
    }

    static func params(_ response: String) throws -> [String: Any] {
        try #require(object(response + ".request")["params"] as? [String: Any])
    }

    static func decoded() throws -> AgentTranscriptPage {
        AgentTranscriptDecoder.decode(["messages": try rows()])
    }

    /// The recorded messages as they came.
    private static func rows() throws -> [[String: Any]] {
        let result = try FedManagementClient.decodeReply(body: bytes(page), method: FedOperation.sessionTranscriptPage.rawValue)
        return try #require(ToolDisplayWire.object(result)["messages"] as? [[String: Any]])
    }

    /// A chat with the recorded message that shows one video.
    static func oneTile() throws -> ChatListComputer {
        let say = try #require(rows().first { $0["messageId"] as? String == "m2" })
        var part = try #require((say["parts"] as? [[String: Any]])?.first)
        part["media"] = Array(try #require(part["media"] as? [[String: Any]]).prefix(1))
        return ChatListComputer([.person("Show me the clips.", message: 1),
                                 .say(try #require(part["text"] as? String), message: 2, part), .chat(isWorking: false)])
    }
}

@MainActor @Suite(.serialized)
struct ChatSayVideoTileTests: AsyncPredicateTestWaits {
    private let width: CGFloat = 402

    @Test func pinnedSayPageAndAllThumbRepliesDecodeWithTheExactWireKeys() async throws {
        let page = try SayVideoSamples.decoded()
        let videos = try spoken("m2", page: page).media
        let chips = try spoken("m4", page: page).media
        #expect(videos.map(\.name) == ["clip.mp4", "clip-av1.mp4"])
        #expect(chips.map(\.name) == ["clip.webm", "notes.pdf"])
        #expect(videos.map(\.video) == [
            TranscriptVideoFacts(width: 64, height: 64, durationMs: 1000, codec: "h264"),
            TranscriptVideoFacts(width: 64, height: 64, durationMs: 1000, codec: "av1"),
        ])
        #expect(chips.allSatisfy { $0.video == nil && $0.chip?.icon == "doc" })
        let directory = try ReaderMediaSamples.scratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        let disk = OccipitalThumbnailStore(directory: directory)
        let cases = [SayVideoSamples.h264, "03-thumb-no-decoder", "04-thumb-webm-refused", "05-thumb-pdf-refused",
                     "06-thumb-other-message-refused"]
        for (index, sample) in cases.enumerated() {
            let expected = try SayVideoSamples.params(sample)
            let base = try MediaSampleClient(body: SayVideoSamples.bytes(sample))
            let client = try #require(ModuleRoutedClient.sessionReader(over: base))
            let artifact = try #require(expected["artifact"] as? String)
            let messageID = try #require(expected["messageId"] as? String)
            let reply = try await OccipitalMedia.spokenThumbnail(client: client, session: SayVideoSamples.session,
                artifact: artifact, messageID: messageID, cache: disk)
            let request = try #require(await base.requests.first)
            let actual = try JSONSerialization.jsonObject(with: request.params) as? NSDictionary
            #expect(actual == expected as NSDictionary)
            #expect(request.method == "session.media" && request.module == "occipital")

            switch index {
            case 0:
                guard case .available(let still) = reply else { Issue.record("Expected the tagged still"); return }
                #expect(still.video == videos[0].video && still.width == 64 && still.height == 64)
                let expectedImage = try SayVideoSamples.object(sample)["result"] as? [String: Any]
                #expect(still.bytes.base64EncodedString() == expectedImage?["data"] as? String)
                let hit = try await OccipitalMedia.spokenThumbnail(client: client, session: SayVideoSamples.session,
                    artifact: artifact, messageID: messageID, cache: disk)
                #expect(hit == reply)
            case 1:
                let facts = try #require(videos[1].video)
                #expect(reply == .videoWithoutFrame(facts))
            default:
                #expect(reply == .unavailable(reason: .noThumbnail, detail: nil))
            }
            #expect(await base.requests.count == 1)
        }
    }

    @Test func spokenTilesHaveExactLonePhotoGeometryAndOneVoiceOverButton() async throws {
        let page = try SayVideoSamples.decoded()
        let parent = try #require(page.messages.first { $0.messageID == "m2" })
        var part = try spoken("m2", page: page)
        part.text = ""
        part.media = Array(part.media.prefix(1))
        part.media[0].video = TranscriptVideoFacts(width: 32, height: 64, durationMs: 42_999, codec: "h264")
        let entry = AlfonChatEntry.message(parent, part)
        try checkTile(entry, size: CGSize(width: 90, height: 180), at: width, name: "Video, 0:42, clip.mp4")
        try checkTile(entry, size: CGSize(width: 68, height: 136), at: 100, name: "Video, 0:42, clip.mp4")
        part.media[0].video = TranscriptVideoFacts(width: 64, height: 32, durationMs: nil, codec: "h264")
        try checkTile(.message(parent, part), size: CGSize(width: 180, height: 90), at: width, name: "Video, clip.mp4")
    }

    @Test func firstChipDecisionHoldsForLateFactsAndRefusalsWithAndWithoutWork() async throws {
        let page = try SayVideoSamples.decoded()
        let cache = TranscriptAttachmentThumbnailCache()
        for sample in ["04-thumb-webm-refused", "05-thumb-pdf-refused"] {
            let request = try SayVideoSamples.params(sample)
            let artifact = try #require(request["artifact"] as? String)
            let host = try MediaSampleClient(body: SayVideoSamples.bytes(sample))
            let client = try #require(ModuleRoutedClient.sessionReader(over: host))
            let reference = TranscriptAttachmentThumbnailReference.spokenArtifact(artifact: artifact, messageID: "m4")
            #expect(await cache.fetch(reference, harness: "broca", session: SayVideoSamples.session, client: client))
            #expect(cache.reply(for: reference) == .unavailable(reason: .noThumbnail, detail: nil))
        }
        let hydrated = cache.applying(to: page.messages)
        for level in ["everything", "conversation"] {
            let entries = ChatTranscriptFixture.foldedRows(of: hydrated, values: ChatTranscriptFixture.level(level))
            let complete = try #require(entries.first { if case .message(let turn, _) = $0 { return turn.messageID == "m2" }; return false })
            let fallback = try #require(entries.first { if case .message(let turn, _) = $0 { return turn.messageID == "m4" }; return false })
            guard case .message(let turn, let delivered) = complete, case .message(let fallbackTurn, var fallbackPart) = fallback else { return }
            var late = delivered
            late.text = ""
            late.media = Array(late.media.prefix(1))
            let firstPaint = TranscriptMediaLayout()
            var initial = late
            initial.media[0].video = nil
            let first = try #require(firstPaint.applying(to: [.message(turn, initial)]).first)
            let later = try #require(firstPaint.applying(to: [.message(turn, late)]).first)
            try checkChips(first, count: 1)
            try checkChips(later, count: 1)
            let reopened = try #require(TranscriptMediaLayout().applying(to: [.message(turn, late)]).first)
            try checkTile(reopened, size: CGSize(width: 180, height: 180), at: width, name: "Video, 0:01, clip.mp4")

            fallbackPart.text = ""
            #expect(fallbackPart.videoThumbnailDemands(messageID: fallbackTurn.messageID).isEmpty)
            try checkChips(.message(fallbackTurn, fallbackPart), count: 2)
        }
    }

    @Test func transcriptPersistenceKeepsFactsButNotStillBytes() async throws {
        let page = try SayVideoSamples.decoded()
        var item = try #require(spoken("m2", page: page).media.first)
        item.thumbnail = Data([1, 2, 3])
        let decoded = try JSONDecoder().decode(TranscriptSpokenMessage.Media.self, from: JSONEncoder().encode(item))
        #expect(decoded.video == item.video)
        #expect(decoded.thumbnail == nil)
    }

    @Test(arguments: ["everything", "conversation"])
    func hostedThumbRefreshesTheTileAndTapOpensTheArtifactReader(_ level: String) async throws {
        let host = try SayTileHost()
        try await inChat(over: host, level: level) { chat, window in
            try #require(await eventually {
                window.layoutIfNeeded()
                return tile(in: chat.collectionView).map(hasStill) == true
            })
            let button = try #require(tile(in: chat.collectionView))
            #expect(button.bounds.size == CGSize(width: 180, height: 180))
            let first = try #require(await host.mediaRequests.first)
            let params = try JSONSerialization.jsonObject(with: first) as? NSDictionary
            #expect(params == ["session": chat.session, "artifact": SayVideoSamples.artifact, "messageId": "m2", "size": "thumb"] as NSDictionary)
            #expect(await host.mediaRequests.count == 1)

            button.sendActions(for: .touchUpInside)
            let reader = try #require(chat.presentedViewController as? ChatDocumentReaderController)
            guard case .video(let title, let mime, _, let model) = reader.content else { Issue.record("Expected the video reader"); return }
            #expect(reader.modalPresentationStyle == .fullScreen)
            #expect(title == "clip.mp4" && mime == "video/mp4")
            #expect(model.address == .artifact(SayVideoSamples.artifact))
            #expect(await host.mediaRequests.count == 1, "Playback must not make a full session.media read")
            await withCheckedContinuation { continuation in chat.dismiss(animated: false) { continuation.resume() } }
        }
    }

    @Test func anArtifactThumbRefusalNeverRetriesOrShrinksTheFactsBackedTile() async throws {
        let reference = TranscriptAttachmentThumbnailReference.spokenArtifact(artifact: SayVideoSamples.artifact, messageID: "m2")
        let host = try SayTileHost(thumb: "06-thumb-other-message-refused")
        try await inChat(over: host) { chat, window in
            try #require(await eventually {
                window.layoutIfNeeded()
                return chat.thumbnailCache.reply(for: reference) == .unavailable(reason: .noThumbnail, detail: nil)
                    && tile(in: chat.collectionView) != nil
            })
            let shown = try #require(tile(in: chat.collectionView))
            #expect(shown.bounds.size == CGSize(width: 180, height: 180))
            #expect(shown.isEnabled && !hasStill(shown))

            let fetchedAgain = await chat.thumbnailCache.fetch(reference, harness: "broca", session: chat.session, client: chat.client)
            #expect(!fetchedAgain)
            #expect(await host.mediaRequests.count == 1)

            shown.sendActions(for: .touchUpInside)
            let reader = try #require(chat.presentedViewController as? ChatDocumentReaderController)
            guard case .video(_, _, _, let model) = reader.content else { Issue.record("Expected the video reader"); return }
            #expect(model.address == .artifact(SayVideoSamples.artifact))
            await withCheckedContinuation { continuation in chat.dismiss(animated: false) { continuation.resume() } }
        }
    }

    @Test func renderPinnedSayTileInLightAndDark() async throws {
        guard let directory = try TestRenders.folder("phone") else { return }
        for (name, style) in [("light", UIUserInterfaceStyle.light), ("dark", .dark)] {
            try await inChat(over: SayTileHost(), style: style, showsNavigation: true) { chat, window in
                try #require(await eventually {
                    window.layoutIfNeeded()
                    return tile(in: chat.collectionView).map(hasStill) == true
                })
                let capture = try UIKitComparison.capture(window)
                try capture.png.write(to: directory.appendingPathComponent("say-video-tile-\(name).png"))
            }
        }
    }

    private func spoken(_ messageID: String, page: AgentTranscriptPage) throws -> TranscriptSpokenMessage {
        let turn = try #require(page.messages.first { $0.messageID == messageID })
        return try #require(turn.spokenMessages.first)
    }

    private func row(_ entry: AlfonChatEntry, width: CGFloat) -> TranscriptRowView {
        let promised = TranscriptRowView.height(entry: entry, width: width)
        let row = TranscriptRowView(frame: CGRect(x: 0, y: 0, width: width, height: promised))
        row.render(entry: entry, onSelectCall: { _ in })
        row.layoutIfNeeded()
        return row
    }

    private func checkTile(_ entry: AlfonChatEntry, size: CGSize, at width: CGFloat, name: String) throws {
        let row = row(entry, width: width)
        let controls = allViews(row).compactMap { $0 as? UIControl }.filter { $0.accessibilityLabel == name }
        let tile = try #require(controls.first)
        #expect(controls.count == 1 && tile.isAccessibilityElement && tile.accessibilityTraits == [.button])
        #expect(tile.bounds.size == size)
        #expect(TranscriptRowView.height(entry: entry, width: width) == size.height + 12)
        #expect(drawnHeight(row, width: width) == size.height + 12)
    }

    private func checkChips(_ entry: AlfonChatEntry, count: Int) throws {
        let row = row(entry, width: width)
        #expect(allViews(row).filter { $0.accessibilityIdentifier == "transcript-message-file" }.count == count)
        #expect(!allViews(row).contains { $0.accessibilityIdentifier == "message-attachment-preview" })
        let exact = CGFloat(count * 44 + (count - 1) * 4 + 12)
        #expect(TranscriptRowView.height(entry: entry, width: width) == exact)
        #expect(drawnHeight(row, width: width) == exact)
    }

    private func drawnHeight(_ row: UIView, width: CGFloat) -> CGFloat {
        row.systemLayoutSizeFitting(CGSize(width: width, height: 0), withHorizontalFittingPriority: .required,
                                    verticalFittingPriority: .fittingSizeLevel).height
    }

    private func allViews(_ view: UIView) -> [UIView] { view.subviews.flatMap { [$0] + allViews($0) } }

    private func tile(in view: UIView) -> UIControl? {
        allViews(view).compactMap { $0 as? UIControl }.first { $0.accessibilityLabel == "Video, 0:01, clip.mp4" }
    }

    private func hasStill(_ tile: UIView) -> Bool {
        allViews(tile).compactMap { $0 as? UIImageView }.first?.image?.size == CGSize(width: 64, height: 64)
    }

    private func inChat(over base: SayTileHost, level: String = "everything", style: UIUserInterfaceStyle = .light,
                        showsNavigation: Bool = false,
                        body: @MainActor (AlfonChatViewController, UIWindow) async throws -> Void) async throws {
        let directory = try ReaderMediaSamples.scratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        let client = try #require(ModuleRoutedClient.sessionReader(over: base))
        let session = "alfonso:say-video-\(UUID().uuidString)"
        let store = SentMessageStore(directory: directory.appendingPathComponent("Sent"))
        let copies = ChatListCopies(directory: directory.appendingPathComponent("Conversation"))
        let wiring = ChatLevelWiring.fixture(level: level)
        let chat: AlfonChatViewController
        let root: UIViewController
        if showsNavigation {
            let screen = ConversationScreenController(label: "Alfonso", session: session, sender: SayTileSender(), client: client,
                harness: "broca", store: store, copies: copies,
                levelWiring: wiring)
            let navigation = UINavigationController()
            navigation.setViewControllers([UIViewController(), screen], animated: false)
            root = navigation
            chat = screen.chat
        } else {
            chat = AlfonChatViewController(agentLabel: "Alfonso", session: session, sender: SayTileSender(), client: client,
                harness: "broca", levelWiring: wiring, store: store,
                copies: copies, isForeground: { false })
            root = chat
        }
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: width, height: 874)
        window.overrideUserInterfaceStyle = style
        window.rootViewController = root
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
        await chat.list.catchUp(at: .full)
        try await body(chat, window)
    }
}

private struct SayTileSender: AlfonChatSender {
    func availability() async -> AlfonChatAvailability { .available }
    func send(_ message: String, _ attachments: [MessageAttachment], clientMessageID: String) async throws -> EnqueueMessageOutcome { .delivered }
}

private actor SayTileHost: ModuleRoutingClient {
    private let chat: ChatListComputer
    let thumb: Data
    private(set) var mediaRequests: [Data] = []

    init(thumb: String = SayVideoSamples.h264) throws {
        chat = try SayVideoSamples.oneTile()
        self.thumb = try SayVideoSamples.bytes(thumb)
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data { Data("{}".utf8) }
    func watch(method: String, params: [String: any Sendable], module: String) async throws -> any ManagementWatch {
        try await chat.watch(method: method, params: params)
    }
    func isOperationAvailable(_ method: String, module: String) async -> Bool { true }

    func call(method: String, params: [String: any Sendable], module: String) async throws -> Data {
        switch method {
        case FedOperation.sessionChatRead.rawValue:
            return try await chat.call(method: method, params: params)
        case FedOperation.sessionMedia.rawValue:
            mediaRequests.append(try JSONSerialization.data(withJSONObject: params))
            return try FedManagementClient.decodeReply(body: thumb, method: method)
        default: return Data("{}".utf8)
        }
    }
}
