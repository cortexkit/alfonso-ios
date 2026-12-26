import AVFoundation
import Foundation
import Photos
import Testing
import UIKit
@testable import Alfonso

private enum VideoReaderSamples {
    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/phone-reader-media-video-v3")
    static let harness = "opencode2"
    static let session = "ses_head"
    static let portrait = "02-thumb-iphone-portrait"
    static let full = "08-full"

    static func bytes(_ name: String) throws -> Data {
        try Data(contentsOf: root.appendingPathComponent(name + ".json"))
    }

    static func object(_ name: String) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: bytes(name)) as? [String: Any])
    }

    static func digest(_ name: String) throws -> String {
        try #require((object(name + ".request")["params"] as? [String: Any])?["sha256"] as? String)
    }

    static func client(_ bytes: Data) throws -> ModuleRoutedClient {
        try #require(ModuleRoutedClient.sessionReader(over: MediaSampleClient(body: bytes)))
    }

    static func page(onlyParts: Bool = false) throws -> AgentTranscriptPage {
        let messages = try rows().map { onlyParts ? $0.filter { $0.key != "files" } : $0 }
        return AgentTranscriptDecoder.decode(["messages": messages])
    }

    /// The recorded messages as they came.
    static func rows() throws -> [[String: Any]] {
        let result = try FedManagementClient.decodeReply(body: bytes("01-newest-page"),
                                                         method: FedOperation.sessionTranscriptPage.rawValue)
        return try #require(ToolDisplayWire.object(result)["messages"] as? [[String: Any]])
    }

    /// The entry of a recorded message, sent under `id`.
    static func entry(_ row: [String: Any], id: String? = nil) throws -> ChatListSample {
        let name = try #require(row["messageId"] as? String)
        var entry = ChatListSample.person("", message: try #require(row["ordinal"] as? Int), id: id ?? name)
        entry.raw["message"] = name
        entry.content = row
        return entry
    }
}

@MainActor @Suite(.serialized)
struct ChatVideoTileTests: AsyncPredicateTestWaits {
    private let width: CGFloat = 402
    /// A person's message has `TranscriptRowView.messagePadding` above and
    /// below its tiles or chip.
    private let room = 2 * TranscriptRowView.messagePadding

    @Test func pinnedPageAndThumbsDecodeThroughTheProductionReaders() async throws {
        let page = try VideoReaderSamples.page()
        let partOnly = try VideoReaderSamples.page(onlyParts: true)
        let files = page.messages.flatMap(\.files)
        #expect(partOnly.messages.flatMap(\.files) == files)
        #expect(files.count == 6)
        let byName = Dictionary(uniqueKeysWithValues: files.map { ($0.displayName, $0) })
        let cases = [
            (VideoReaderSamples.portrait, "IMG_0043.MOV", TranscriptVideoFacts(width: 32, height: 64, durationMs: 1000, codec: "hevc"), true),
            ("03-thumb-h264", "clip.mp4", TranscriptVideoFacts(width: 64, height: 64, durationMs: 1000, codec: "h264"), true),
            ("04-thumb-turned", "turned.mp4", TranscriptVideoFacts(width: 32, height: 64, durationMs: 1000, codec: "h264"), true),
            ("05-thumb-no-decoder", "clip-av1.mp4", nil, false),
            ("07-thumb-other-codec", "IMG_0042.MOV", nil, false),
        ]
        let directory = try ReaderMediaSamples.scratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = OccipitalThumbnailStore(directory: directory)
        for (sample, name, exact, hasFrame) in cases {
            let file = try #require(byName[name])
            let facts = try #require(file.video)
            if let exact { #expect(facts == exact) }
            let base = try MediaSampleClient(body: VideoReaderSamples.bytes(sample))
            let client = try #require(ModuleRoutedClient.sessionReader(over: base))
            let digest = try VideoReaderSamples.digest(sample)
            #expect(file.sha256 == digest)
            #expect(file.width == nil && file.height == nil)
            let answer = try await OccipitalMedia.thumbnail(client: client, harness: VideoReaderSamples.harness,
                session: VideoReaderSamples.session, sha256: digest, cache: cache)
            if hasFrame, case .available(let still) = answer {
                #expect(still.video == facts)
                #expect(still.width == facts.width && still.height == facts.height)
                let expected = try #require((VideoReaderSamples.object(sample)["result"] as? [String: Any])?["data"] as? String)
                #expect(still.bytes.base64EncodedString() == expected)
            } else {
                #expect(!hasFrame && answer == .videoWithoutFrame(facts))
            }
            let request = try #require(await base.requests.first)
            let expected = try VideoReaderSamples.object(sample + ".request")
            #expect(request.module == "occipital")
            #expect(request.method == expected["method"] as? String)
            #expect(try JSONSerialization.jsonObject(with: request.params) as? NSDictionary == expected["params"] as? NSDictionary)
        }
        #expect(byName["clip-av1.mp4"]?.video?.codec == "av1")
        #expect(byName["IMG_0042.MOV"]?.video?.codec == "other")
        let webm = try #require(byName["clip.webm"])
        #expect(webm.video == nil)
        let refusal = try VideoReaderSamples.client(VideoReaderSamples.bytes("06-thumb-webm-refused"))
        #expect(try await OccipitalMedia.thumbnail(client: refusal, harness: VideoReaderSamples.harness,
            session: VideoReaderSamples.session, sha256: #require(webm.sha256), cache: cache)
            == .unavailable(reason: .noThumbnail, detail: nil))
    }

    /// Photos answers a request for a sent video on a queue of its own. Swift
    /// stops the app when a closure that belongs to the main actor runs on
    /// another queue, which is what stopped the app when a sent video was
    /// tapped.
    @Test func aSentVideoOpensWhenPhotosAnswersOnItsOwnQueue() async {
        let movie = AVURLAsset(url: URL(fileURLWithPath: "/dev/null"))
        let loaded = await ChatLibraryVideo.playback(of: PHAsset(), manager: OwnQueueImageManager(answer: movie))
        #expect(loaded?.asset === movie)
    }

    @Test func durationAndVoiceOverDoNotCountAnUnfinishedSecond() {
        let times: [(Int?, String?)] = [(nil, nil), (42_999, "0:42"), (59_999, "0:59"),
                                        (3_599_999, "59:59"), (3_600_000, "1:00:00"), (3_723_999, "1:02:03")]
        for (milliseconds, duration) in times {
            let file = AgentMessageFile(mime: "video/quicktime", filename: "IMG_0043.MOV", sha256: "digest",
                video: .init(width: 32, height: 64, durationMs: milliseconds, codec: "new-codec"))
            let row = draw(.turn(message(with: [file])))
            let buttons = tiles(in: row)
            #expect(buttons.count == 1)
            #expect(buttons.first?.isAccessibilityElement == true)
            #expect(buttons.first?.accessibilityTraits == [.button])
            if let duration {
                #expect(buttons.first?.accessibilityLabel == "Video, \(duration), IMG_0043.MOV")
                let labels = descendants(row).compactMap { ($0 as? UILabel)?.text }
                #expect(labels.contains(duration))
            } else {
                #expect(buttons.first?.accessibilityLabel == "Video, IMG_0043.MOV")
                #expect(!buttons.flatMap(descendants).contains { $0 is UILabel })
            }
        }
    }

    @Test func photosDurationDoesNotRoundUpBeforeTheNextSecond() {
        #expect(ChatLibraryVideo.formatDuration(seconds: ChatLibraryVideo.finishedSeconds(59.999)) == "0:59")
        #expect(ChatLibraryVideo.formatDuration(seconds: ChatLibraryVideo.finishedSeconds(3_599.999)) == "59:59")
        #expect(ChatLibraryVideo.formatDuration(seconds: ChatLibraryVideo.finishedSeconds(3_600)) == "1:00:00")
    }

    @Test func promisedAndDrawnHeightsAgreeWithPortraitLandscapeFramelessAndChip() {
        let testCases: [(Int, Int, Bool, CGSize?, CGFloat)] = [
            (32, 64, true, CGSize(width: 90, height: 180), 180 + room),
            (64, 32, true, CGSize(width: 180, height: 90), 90 + room),
            (32, 64, false, CGSize(width: 90, height: 180), 180 + room),
            (32, 64, false, nil, 31 + room),
        ]
        for (w, h, hasFrame, tileSize, expectedHeight) in testCases {
            let facts = tileSize.map { _ in TranscriptVideoFacts(width: w, height: h, durationMs: 1000, codec: "h264") }
            let file = AgentMessageFile(mime: "video/mp4", filename: "clip.mp4", byteCount: 1234,
                thumbnail: hasFrame ? picture(width: w, height: h) : nil, sha256: "clip", video: facts)
            let entry = AlfonChatEntry.turn(message(with: [file]))
            checkHeight(entry, exact: expectedHeight)
            let row = draw(entry)
            #expect(tiles(in: row).first?.bounds.size == tileSize)
            #expect(TranscriptRowView.describedFiles(for: message(with: [file])).count == (tileSize == nil ? 1 : 0))
        }
    }

    @Test func mixedPhotoAndVideoGroupHasExactHeightAndUnclippedHourBadge() throws {
        let rowEntry = AlfonChatEntry.turn(message(with: [
            AgentMessageFile(mime: "image/jpeg", filename: "photo.jpg", width: 40, height: 40,
                             thumbnail: picture(width: 40, height: 40), sha256: "photo"),
            AgentMessageFile(mime: "video/mp4", filename: "clip.mp4", sha256: "clip",
                             video: .init(width: 32, height: 64, durationMs: 3_723_000, codec: "hevc")),
        ]))
        checkHeight(rowEntry, exact: 90 + room)
        let row = draw(rowEntry)
        let video = try #require(tiles(in: row).first { $0.accessibilityLabel == "Video, 1:02:03, clip.mp4" })
        #expect(video.bounds.size == CGSize(width: 90, height: 90))
        let time = try #require(descendants(video).compactMap { $0 as? UILabel }.first { $0.text == "1:02:03" })
        #expect(video.bounds.contains(time.convert(time.bounds, to: video)))
    }

    @Test func latePageFactsKeepTheChipUntilTheChatReopens() throws {
        var file = AgentMessageFile(mime: "video/mp4", filename: "clip.mp4", byteCount: 1234, sha256: "clip")
        let opened = TranscriptMediaLayout()
        let first = try #require(opened.applying(to: [.turn(message(with: [file]))]).first)
        checkHeight(first, exact: 31 + room)
        file.video = .init(width: 32, height: 64, durationMs: 42_000, codec: "h264")
        file.thumbnail = picture(width: 32, height: 64)
        let newPage = AlfonChatEntry.turn(message(with: [file]))
        let repeated = try #require(opened.applying(to: [newPage]).first)
        checkHeight(repeated, exact: 31 + room)
        #expect(tiles(in: draw(repeated)).isEmpty)
        let reopened = try #require(TranscriptMediaLayout().applying(to: [newPage]).first)
        checkHeight(reopened, exact: 180 + room)
        #expect(tiles(in: draw(reopened)).count == 1)
    }

    @Test func aVideoAndPhotoStayTogetherAtEveryChatLevel() async throws {
        let page = try VideoReaderSamples.page()
        var turn = try #require(page.messages.first)
        turn.files.append(AgentMessageFile(mime: "image/jpeg", filename: "photo.jpg", width: 40, height: 40,
                                           thumbnail: picture(width: 40, height: 40), sha256: "photo"))
        let levels = try #require(ChatLevelsTable.load()?.levels)
        for level in levels {
            let entries = ChatTranscriptFixture.foldedRows(of: [turn], values: level.values)
            let row = draw(try #require(entries.first))
            #expect(tiles(in: row).count == 2, "\(level.id)")
        }
    }

    @Test func ownVideoKeepsItsFrameAndOrderAcrossTheLandedEcho() async throws {
        let recorded = try #require(VideoReaderSamples.rows().first)
        let poster = picture(width: 103, height: 181)
        var video = SentAttachment(filename: "IMG_0043.MOV", mime: "video/quicktime", encodedByteCount: 1234, thumbnail: poster)
        video.libraryVideo = ChatLibraryVideo(assetIdentifier: nil, duration: 1, pixelWidth: 32, pixelHeight: 64)
        video.libraryVideoAvailable = true
        let photo = SentAttachment(filename: "photo.jpg", mime: "image/jpeg", encodedByteCount: 1234, thumbnail: picture(width: 40, height: 40))
        for attachments in [[video], [video, photo], [photo, video]] {
            var record = SentMessage(text: try #require(recorded["text"] as? String), attachments: attachments)
            record.outboxStanding = .init(problem: nil, provablyUnsent: false, uploadProgress: [attachments.firstIndex(of: video)!:
                .init(uploadID: "send", acknowledgedBytes: 240, totalBytes: 1234)])
            let outgoing = draw(.sent(record))
            let id = record.clientMessageID ?? record.id
            let computer = ChatListComputer()
            let screen = try ChatScreenSupport.makeScreen(client: computer)
            defer { screen.window.isHidden = true }
            let chat = screen.controller
            func rows() -> [AlfonChatEntry] { chat.drawnRows.filter { $0.id == AlfonChatEntry.sentID(id) } }
            try #require(await ChatScreenSupport.eventually { chat.list.hasAnswered })
            chat.sentMessages = [record]
            chat.sentHere = [record.id]
            chat.refreshScreen()
            try #require(await ChatScreenSupport.eventually { if case .sent? = rows().first { true } else { false } })
            computer.put(try VideoReaderSamples.entry(recorded, id: id))
            try #require(await ChatScreenSupport.eventually { if case .turn? = rows().first { true } else { false } })
            #expect(rows().count == 1)
            let entry = try #require(rows().first)
            guard case .turn = entry else { Issue.record("The echo did not take over the send"); return }
            let landed = draw(entry)
            let before = try #require(tiles(in: outgoing).first { $0.accessibilityLabel?.hasPrefix("Video,") == true })
            let after = try #require(tiles(in: landed).first { $0.accessibilityLabel?.hasPrefix("Video,") == true })
            #expect(before.convert(before.bounds, to: outgoing) == after.convert(after.bounds, to: landed))
            #expect(before.accessibilityValue?.hasPrefix("Uploading,") == true)
            #expect(after.accessibilityValue == nil)
            #expect(tiles(in: outgoing).count == tiles(in: landed).count)
            if attachments.count == 1 {
                #expect(before.bounds.size == CGSize(width: 103, height: 180), "Use the local poster's actual aspect ratio, before rounding")
            }
        }
    }

    @Test func closingTheReaderCancelsAFullReadAndUnlinksItsPartialFile() async throws {
        let directory = try ReaderMediaSamples.scratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        let bytes = try Data(contentsOf: VideoReaderSamples.root.appendingPathComponent("clip.mp4"))
        let host = HeldVideoFullRead(bytes: bytes)
        defer { Task { await host.release() } }
        let model = VideoPlayerModel(transcriptDigest: try VideoReaderSamples.digest(VideoReaderSamples.full),
            harness: VideoReaderSamples.harness, session: VideoReaderSamples.session, client: host,
            title: "clip.mp4", directory: directory)
        let page = VideoPlayerPage(title: "clip.mp4", mime: "video/mp4", digest: "", model: model, close: {})
        page.loadViewIfNeeded()
        page.beginAppearanceTransition(true, animated: false)
        page.endAppearanceTransition()
        try #require(await eventually { await host.offsets == [0, 128] })
        let partial = try #require(FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).first)
        #expect(try Data(contentsOf: partial) == bytes.prefix(128))
        #expect(model.playback == .checking)

        page.beginAppearanceTransition(false, animated: false)
        page.endAppearanceTransition()
        #expect(!FileManager.default.fileExists(atPath: partial.path), "Close must remove the file before a stalled reply returns")
        await host.release()
        try #require(await eventually { await host.secondReplyReturned })
        #expect(model.player == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
    }

    @Test func thePinnedFullReadPlaysOnlyAfterItsDigestMatches() async throws {
        let directory = try ReaderMediaSamples.scratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        let sample = VideoReaderSamples.full
        let bytes = try VideoReaderSamples.bytes(sample)
        let digest = try VideoReaderSamples.digest(sample)
        let client = try VideoReaderSamples.client(bytes)
        for expected in [String(repeating: "0", count: 64), digest] {
            let model = VideoPlayerModel(transcriptDigest: expected,
                harness: VideoReaderSamples.harness, session: VideoReaderSamples.session, client: client,
                title: "clip.mp4", directory: directory)
            await model.load()
            if expected == digest {
                #expect(model.playback == .playing)
                #expect(model.player != nil)
                let file = try #require(FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).first)
                #expect(try Data(contentsOf: file) == Data(contentsOf: VideoReaderSamples.root.appendingPathComponent("clip.mp4")))
            } else {
                #expect(model.playback == .failed("The video stopped loading."))
                #expect(model.player == nil)
            }
            model.stop()
            #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
        }
    }

    @Test func theHostedRowDoesNotMoveWhenItsStillArrivesAndTheTileOpensTheReader() async throws {
        let thumb = try VideoReaderSamples.bytes(VideoReaderSamples.portrait)
        let digest = AttachmentUploadPlan.digestHex(of: Data(UUID().uuidString.utf8))
        let entries = try fixtureEntries { messages in
            var message = try #require(messages.first)
            var files = try #require(message["files"] as? [[String: Any]])
            files[0]["sha256"] = digest
            message["files"] = files
            return [message]
        }
        let host = VideoTileHost(entries: entries, thumbs: [digest: thumb], heldDigest: digest)
        defer { Task { await host.releaseStill() } }
        try await inChat(over: host) { chat, window in
            @MainActor func tile() -> UIControl? { tiles(in: chat.collectionView).first }
            @MainActor func position() throws -> (CGRect, CGRect) {
                let tile = try #require(tile())
                let cell = try #require(chat.collectionView.visibleCells.first { tile.isDescendant(of: $0) })
                return (cell.frame, tile.convert(tile.bounds, to: cell))
            }
            @MainActor func still() -> UIImage? { tile().flatMap { descendants($0).compactMap { $0 as? UIImageView }.first?.image } }

            try #require(await eventually {
                window.layoutIfNeeded()
                let requests = await host.mediaRequests
                return tile() != nil && requests == ["thumb"]
            })
            let before = try position()
            #expect(before.1.size == CGSize(width: 90, height: 180))
            #expect(still() == nil)
            await host.releaseStill()
            try #require(await eventually {
                window.layoutIfNeeded()
                return still()?.size == CGSize(width: 32, height: 64)
            })
            let after = try position()
            #expect(after.0 == before.0)
            #expect(after.1 == before.1)
            #expect(await host.mediaRequests == ["thumb"])

            try #require(tile()).sendActions(for: .touchUpInside)
            let reader = try #require(chat.presentedViewController as? ChatDocumentReaderController)
            guard case let .video(title, _, _, model) = reader.content else { Issue.record("Expected the video reader"); return }
            #expect(reader.modalPresentationStyle == .fullScreen)
            #expect(title == "IMG_0043.MOV")
            try #require(await eventually { model.playback == .failed("The video stopped loading.") })
            #expect(await host.mediaRequests == ["thumb", "full"])
            await withCheckedContinuation { continuation in chat.dismiss(animated: false) { continuation.resume() } }
        }
    }

    @Test func renderPinnedVideosInPhoneChat() async throws {
        guard let directory = try TestRenders.folder("phone") else { return }
        let portrait = VideoReaderSamples.portrait
        let noFrame = "05-thumb-no-decoder"
        let square = "03-thumb-h264"
        let portraitPage = try fixtureEntries { messages in [try #require(messages.first)] }
        let landscapeDigest = AttachmentUploadPlan.digestHex(of: Data("landscape-render".utf8))
        let landscapePage = try fixtureEntries { messages in
            var message = try #require(messages.first { $0["messageId"] as? String == "msg_clip2" })
            var files = try #require(message["files"] as? [[String: Any]])
            files[0]["sha256"] = landscapeDigest
            files[0]["video"] = ["width": 64, "height": 32, "durationMs": 3_723_000, "codec": "h264"]
            message["files"] = files
            return [message]
        }
        let groups = try fixtureEntries { messages in
            var mixed = try #require(messages.first { $0["messageId"] as? String == "msg_clip2" })
            var files = try #require(mixed["files"] as? [[String: Any]])
            var facts = try #require(files[0]["video"] as? [String: Any])
            facts["durationMs"] = 3_723_000
            files[0]["video"] = facts
            files.insert(["mime": "image/jpeg", "filename": "photo.jpg", "width": 64, "height": 64,
                          "sha256": "afd9ceabc556db368d5cb77dfcc9064d0753a1c04b32c61a287019ae94cc2c70"], at: 0)
            mixed["files"] = files
            return messages.compactMap { message in
                if message["messageId"] as? String == "msg_clip2" { return mixed }
                let file = (message["files"] as? [[String: Any]])?.first
                return ["clip-av1.mp4", "clip.webm"].contains(file?["filename"] as? String ?? "") ? message : nil
            }
        }
        let stills = try [portrait, noFrame, square].reduce(into: [String: Data]()) { replies, sample in
            replies[try VideoReaderSamples.digest(sample)] = try VideoReaderSamples.bytes(sample)
        }
        let jpeg = picture(width: 64, height: 64)
        let photoReply = try JSONSerialization.data(withJSONObject: ["result": ["mime": "image/jpeg", "width": 64, "height": 64,
                                                                                "data": jpeg.base64EncodedString()]])
        var frames = stills
        frames["afd9ceabc556db368d5cb77dfcc9064d0753a1c04b32c61a287019ae94cc2c70"] = photoReply
        // The pin has no landscape still; crop its H.264 image into the landscape case.
        let base64 = try #require((VideoReaderSamples.object(square)["result"] as? [String: Any])?["data"] as? String)
        let frameBytes = try #require(Data(base64Encoded: base64))
        let photo = try #require(UIImage(data: frameBytes)?.cgImage)
        let cropped = try #require(photo.cropping(to: CGRect(x: 0, y: 8, width: 64, height: 32)))
        let landscape = try #require(UIImage(cgImage: cropped).jpegData(compressionQuality: 0.9))
        frames[landscapeDigest] = try JSONSerialization.data(withJSONObject: ["result": ["mime": "image/jpeg", "width": 64, "height": 32,
                                                                                         "data": landscape.base64EncodedString()]])
        let cases: [(String, UIUserInterfaceStyle, UIContentSizeCategory, [ChatListSample], String)] = [
            ("light", .light, .large, portraitPage, "Video, 0:01, IMG_0043.MOV"),
            ("dark", .dark, .large, portraitPage, "Video, 0:01, IMG_0043.MOV"),
            ("largest-text", .light, .accessibilityExtraExtraExtraLarge, portraitPage, "Video, 0:01, IMG_0043.MOV"),
            ("landscape", .light, .large, landscapePage, "Video, 1:02:03, clip.mp4"),
            ("mixed-and-fallbacks", .light, .large, groups, "Video, 1:02:03, clip.mp4"),
        ]
        for (name, style, text, entries, label) in cases {
            try await inChat(over: VideoTileHost(entries: entries, thumbs: frames), style: style, text: text,
                             showsNavigation: true) { chat, window in
                try #require(await eventually {
                    window.layoutIfNeeded()
                    return tiles(in: chat.collectionView).contains { tile in
                        tile.accessibilityLabel == label
                        && descendants(tile).compactMap { $0 as? UIImageView }.first?.image != nil
                    }
                })
                let capture = try UIKitComparison.capture(window)
                try capture.png.write(to: directory.appendingPathComponent("video-tiles-\(name).png"))
            }
        }
    }

    private func fixtureEntries(_ edit: ([[String: Any]]) throws -> [[String: Any]]) throws -> [ChatListSample] {
        try edit(VideoReaderSamples.rows()).map { try VideoReaderSamples.entry($0) } + [.chat(isWorking: false)]
    }

    private func inChat(over host: VideoTileHost, style: UIUserInterfaceStyle = .light, text: UIContentSizeCategory = .large,
                        showsNavigation: Bool = false,
                        body: @MainActor (AlfonChatViewController, UIWindow) async throws -> Void) async throws {
        let directory = try ReaderMediaSamples.scratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        let client = try #require(ModuleRoutedClient.sessionReader(over: host))
        let sent = SentMessageStore(directory: directory.appendingPathComponent("Sent"))
        let copies = ChatListCopies(directory: directory.appendingPathComponent("Conversation"))
        let wiring = ChatLevelWiring.fixture(values: ChatTranscriptFixture.messagesOnly)
        let chat: AlfonChatViewController
        let root: UIViewController
        if showsNavigation {
            let screen = ConversationScreenController(label: "Alfonso", session: VideoReaderSamples.session, sender: VideoTileSender(),
                client: client, harness: VideoReaderSamples.harness, store: sent, copies: copies,
                levelWiring: wiring)
            let navigation = UINavigationController()
            navigation.setViewControllers([UIViewController(), screen], animated: false)
            chat = screen.chat
            root = navigation
        } else {
            chat = AlfonChatViewController(agentLabel: "Alfonso", session: VideoReaderSamples.session, sender: VideoTileSender(),
                client: client, harness: VideoReaderSamples.harness, levelWiring: wiring,
                store: sent, copies: copies, isForeground: { false })
            root = chat
        }
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: width, height: 874)
        window.overrideUserInterfaceStyle = style
        window.traitOverrides.preferredContentSizeCategory = text
        window.rootViewController = root
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
        await chat.list.catchUp(at: .full)
        try await body(chat, window)
    }

    private func message(with files: [AgentMessageFile]) -> AgentTranscriptMessage {
        AgentTranscriptMessage(ordinal: 1, role: "user", messageID: "media", text: "", blockSummaries: [], files: files)
    }

    private func draw(_ entry: AlfonChatEntry) -> TranscriptRowView {
        let row = TranscriptRowView(frame: CGRect(x: 0, y: 0, width: width, height: TranscriptRowView.height(entry: entry, width: width)))
        row.render(entry: entry, onSelectCall: { _ in })
        row.layoutIfNeeded()
        return row
    }

    private func checkHeight(_ entry: AlfonChatEntry, exact: CGFloat) {
        let row = draw(entry)
        #expect(TranscriptRowView.height(entry: entry, width: width) == exact)
        #expect(row.systemLayoutSizeFitting(CGSize(width: width, height: 0), withHorizontalFittingPriority: .required,
                                           verticalFittingPriority: .fittingSizeLevel).height == exact)
    }

    private func descendants(_ view: UIView) -> [UIView] { view.subviews.flatMap { [$0] + descendants($0) } }

    private func tiles(in view: UIView) -> [UIControl] {
        descendants(view).compactMap { $0 as? UIControl }.filter { $0.accessibilityIdentifier == "message-attachment-preview" }
    }

    private func picture(width: Int, height: Int) -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        return UIGraphicsImageRenderer(size: rect.size, format: format).jpegData(withCompressionQuality: 0.9) { context in
            UIColor.systemBlue.setFill()
            context.fill(rect)
        }
    }
}

private struct VideoTileSender: AlfonChatSender {
    func availability() async -> AlfonChatAvailability { .available }
    func send(_ message: String, _ attachments: [MessageAttachment], clientMessageID: String) async throws -> EnqueueMessageOutcome { .delivered }
}

private actor VideoTileHost: ModuleRoutingClient {
    private let chat: ChatListComputer
    let thumbs: [String: Data]
    private var heldDigest: String?
    private var pendingStill: CheckedContinuation<Void, Never>?
    private(set) var mediaRequests: [String] = []

    init(entries: [ChatListSample], thumbs: [String: Data], heldDigest: String? = nil) {
        chat = ChatListComputer(entries)
        self.thumbs = thumbs
        self.heldDigest = heldDigest
    }

    func releaseStill() { heldDigest = nil; pendingStill?.resume(); pendingStill = nil }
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
            let digest = try #require(params["sha256"] as? String)
            let size = try #require(params["size"] as? String)
            mediaRequests.append(size)
            guard size == "thumb", let frame = thumbs[digest] else {
                throw ManagementCallError(message: "Unavailable", code: "unknown_media")
            }
            if digest == heldDigest { await withCheckedContinuation { pendingStill = $0 } }
            return try FedManagementClient.decodeReply(body: frame, method: method)
        default: return Data("{}".utf8)
        }
    }
}

private actor HeldVideoFullRead: ManagementClient {
    let bytes: Data
    private(set) var offsets: [Int] = []
    private(set) var secondReplyReturned = false
    private var held: CheckedContinuation<Void, Never>?

    init(bytes: Data) { self.bytes = bytes }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        try #require(method == "session.media" && params["size"] as? String == "full")
        let offset = params["offset"] as? Int ?? 0
        offsets.append(offset)
        if offset != 0 {
            await withCheckedContinuation { held = $0 }
            secondReplyReturned = true
        }
        let end = offset == 0 ? 128 : bytes.count
        return try JSONSerialization.data(withJSONObject: ["mime": "video/mp4", "size": bytes.count, "offset": offset,
                                                           "data": bytes.subdata(in: offset..<end).base64EncodedString()])
    }

    func release() { held?.resume(); held = nil }
}

/// Answers a video request on a queue of its own, as Photos does.
private final class OwnQueueImageManager: PHImageManager, @unchecked Sendable {
    /// The handler and the answer cross to the answering queue together.
    private struct Delivery: @unchecked Sendable {
        let handler: (AVAsset?, AVAudioMix?, [AnyHashable: Any]?) -> Void
        let answer: AVAsset
    }

    private let answer: AVAsset

    init(answer: AVAsset) {
        self.answer = answer
        super.init()
    }

    override func requestAVAsset(forVideo asset: PHAsset, options: PHVideoRequestOptions?,
                                 resultHandler: @escaping (AVAsset?, AVAudioMix?, [AnyHashable: Any]?) -> Void)
        -> PHImageRequestID {
        let delivery = Delivery(handler: resultHandler, answer: answer)
        DispatchQueue(label: "test.photos.requestAVAsset").async { delivery.handler(delivery.answer, nil, nil) }
        return 1
    }
}
