import AVFoundation
import CryptoKit
import Foundation
import SubcFed
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// A video streams from its computer through 1 MiB range reads, after one
/// check of its file. These tests drive that check with prefrontal's recorded stat
/// replies (`artifact-range-v1`) and a stand-in for the computer.
@MainActor
struct VideoPlayerTests {
@Test func aBinaryVideoModelUsesTheCallersTitle() async throws {
        let computer = try VideoBytesComputer(bytes: await VideoPlayerTestsHelpers.movie(fileType: .mov),
                                              mime: "application/octet-stream", title: nil)
        let model = VideoPlayerModel(address: .ask(requestID: "ask_video", index: 0), client: computer, title: "clip.mp4")
        defer { model.stop() }
        await model.load()
        let item = try #require(model.player?.currentItem)
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(30))
        while item.status == .unknown, clock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(item.status == .readyToPlay, "\(String(describing: item.error))")
        #expect(await computer.rangeCalls > 0)
    }

@Test func aStatCanOmitItsTitleWithoutLosingOtherMetadata() throws {
        for (name, title) in [("stat-sealed", "range.bin"), ("stat-unsealed", "growing.bin")] {
            var sample = try VideoComputer.sample(name)
            let original = try JSONDecoder().decode(ArtifactStat.self,
                from: JSONSerialization.data(withJSONObject: sample))
            #expect(original.title == title)
            sample.removeValue(forKey: "title")
            let withoutTitle = try JSONDecoder().decode(ArtifactStat.self,
                from: JSONSerialization.data(withJSONObject: sample))
            #expect(withoutTitle.title.isEmpty)
            #expect(withoutTitle.size == original.size && withoutTitle.mime == original.mime)
            #expect(withoutTitle.sealed == original.sealed && withoutTitle.sha256 == original.sha256)
            sample["title"] = NSNull()
            let untitled = try JSONDecoder().decode(ArtifactStat.self,
                from: JSONSerialization.data(withJSONObject: sample))
            #expect(untitled == withoutTitle)
        }
    }

@Test func binaryVideosShareTheirFilenameContentTypeAndPageChoice() {
        let cases: [(String, String, String?)] = [
            ("application/octet-stream", "clip.mp4", "public.mpeg-4"),
            ("application/octet-stream", "clip.m4v", "com.apple.m4v-video"),
            ("application/octet-stream", "clip.mov", "com.apple.quicktime-movie"),
            ("Application/Octet-Stream; charset=binary", "CLIP.MOV", "com.apple.quicktime-movie"),
            ("application/octet-stream", "clip", nil),
            ("application/octet-stream", "clip.txt", nil),
            ("application/octet-stream", "clip.mp4.txt", nil),
            ("image/png", "clip.mp4", nil),
            ("application/x-custom", "clip.mp4", nil),
            ("video/mp4", "clip.mov", nil),
        ]
        for (mime, title, expected) in cases {
            #expect(ArtifactVideoType.binaryFallback(mime: mime, title: title)?.identifier == expected,
                    "mime=\(mime), title=\(title)")
            #expect(VideoPlayerModel.isVideo(mime: mime, title: title)
                    == (mime.hasPrefix("video/") || expected != nil))
        }
        #expect(!VideoPlayerModel.isVideo(mime: "application/octet-stream"))
        #expect(AskDetailView.attachmentIcon(for: "application/octet-stream", title: "clip.mp4") == "play.rectangle")
    }

@Test func aBinaryVideoArtifactOpensInThePlayer() {
        let scope = ChatLinkScope(client: VideoComputer(stat: nil), links: ChatLinks())
        let summary = ArtifactSummary(id: "art_binary", title: "clip.mp4", kind: "file",
                                      mime: "application/octet-stream", byteCount: 10, url: nil)
        let reader = ChatDocumentReaderModel(document: .artifact(summary), scope: scope)
        #expect(reader.video?.address == .artifact("art_binary"))
    }

@Test func aQuickTimeMovieAnnouncedAsMP4BecomesReady() async throws {
        try await expectReady(fileType: .mov, mime: "video/mp4", title: "clip.mp4")
    }

@Test func anMP4MovieAnnouncedAsMP4BecomesReady() async throws {
        try await expectReady(fileType: .mp4, mime: "video/mp4", title: "clip.mp4")
    }

@Test(arguments: ["clip.mp4", "clip.mov"])
    func aQuickTimeMovieAnnouncedAsBinaryBecomesReady(title: String) async throws {
        try await expectReady(fileType: .mov, mime: "application/octet-stream", title: title)
    }

private func expectReady(fileType: AVFileType, mime: String, title: String) async throws {
        let bytes = try await VideoPlayerTestsHelpers.movie(fileType: fileType)
        #expect(String(decoding: bytes[4..<8], as: UTF8.self) == "ftyp")
        if fileType == .mov {
            #expect(String(decoding: bytes[8..<12], as: UTF8.self) == "qt  ")
        }
        let computer = try VideoBytesComputer(bytes: bytes, mime: mime, title: "Open and close animation")
        let loader = ArtifactResourceLoader(address: .ask(requestID: "ask_video", index: 0), client: computer, title: title)
        let item = AVPlayerItem(asset: loader.asset)
        let player = AVPlayer(playerItem: item)
        defer {
            player.replaceCurrentItem(with: nil)
            loader.cancel()
        }
        player.play()
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(30))
        while item.status == .unknown, clock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(item.status == .readyToPlay,
                "container=\(fileType.rawValue), mime=\(mime), title=\(title), error=\(String(describing: item.error))")
        #expect(await computer.rangeCalls > 0, "the player must read through the production loader")
    }

@Test func aFinishedVideoStartsPlaying() async throws {
        let computer = VideoComputer(stat: try VideoPlayerTestsHelpers.sealedVideo())
        let model = VideoPlayerModel(address: .artifact("art_1"), client: computer)
        await model.load()
        #expect(model.playback == .playing)
        #expect(model.player != nil)
        model.stop()
        #expect(model.player == nil, "stopping left the player and its reads running")
    }

    /// A file still being written can change under a seek, so it isn't played.
    @Test func aVideoStillBeingWrittenWaits() async throws {
        let computer = VideoComputer(stat: try JSONSerialization.data(withJSONObject: try VideoComputer.sample("stat-unsealed")))
        let model = VideoPlayerModel(address: .ask(requestID: "ask_1", index: 0), client: computer)
        await model.load()
        #expect(model.playback == .stillBeingWritten)
        #expect(model.player == nil)
    }

@Test func aComputerWithoutRangeReadsSaysSoWithoutAsking() async throws {
        let computer = VideoComputer(stat: try VideoPlayerTestsHelpers.sealedVideo(), offersRanges: false)
        let model = VideoPlayerModel(address: .artifact("art_1"), client: computer)
        await model.load()
        guard case let .refused(message) = model.playback else {
            Issue.record("expected a refusal, got \(model.playback)")
            return
        }
        #expect(message.contains("can't stream video"))
        #expect(await computer.statCalls == 0)
    }

    /// A refusal reads in the reader's words, never the computer's code.
    @Test func aRefusalNamesWhatHappenedNotTheCode() async throws {
        let computer = VideoComputer(stat: nil, refusal: "artifact_unknown")
        let model = VideoPlayerModel(address: .artifact("art_1"), client: computer)
        await model.load()
        #expect(model.playback == .refused("The computer doesn't have it anymore."))
        for code in ["artifact_foreign_project", "range_too_large", "something_new"] {
            #expect(!ArtifactReadError.refusalSentence(code).contains(code))
        }
    }

@Test func aCodedVideoFailureShowsTheTitleWithoutTheComputersWords() async {
        let code = "store_busy"
        let words = "COMPUTER WORDS"
        let source = ManagementModuleSource(moduleID: "prefrontal", prefrontalModuleID: "prefrontal")
        let client = ReaderFailureClient(error: ManagementCallError(message: words, code: code, moduleSource: source))
        let model = VideoPlayerModel(address: .artifact("art_1"), client: client)
        await model.load()

        let page = VideoPlayerPage(title: "Clip.mp4", mime: "video/mp4", digest: "Video", model: model, close: {})
        let texts = UIKitComparison.visibleTexts(in: page.view)
        #expect(texts.contains("Couldn't play this video."))
        #expect(!texts.contains { $0.contains(words) || $0.contains(code) })
    }

@Test func aLostConnectionCanBeTriedAgain() async throws {
        let computer = VideoComputer(stat: nil)
        let model = VideoPlayerModel(address: .artifact("art_1"), client: computer)
        await model.load()
        guard case .failed = model.playback else {
            Issue.record("expected a failure to retry, got \(model.playback)")
            return
        }
        await computer.serve(try VideoPlayerTestsHelpers.sealedVideo())
        await model.load()
        #expect(model.playback == .playing)
    }

    /// The player asks for many ranges; a finished file's stat is read once.
    @Test func theLoaderReadsTheFileStatOnce() async throws {
        let computer = VideoComputer(stat: try VideoPlayerTestsHelpers.sealedVideo())
        let loader = ArtifactResourceLoader(address: .artifact("art_1"), client: computer)
        _ = try await loader.fileStat()
        _ = try await loader.fileStat()
        #expect(await computer.statCalls == 1)
    }

@Test func videosAreToldByTheirType() {
        #expect(VideoPlayerModel.isVideo(mime: "video/mp4"))
        #expect(VideoPlayerModel.isVideo(mime: "Video/QuickTime"))
        #expect(!VideoPlayerModel.isVideo(mime: "image/png"))
        #expect(AskDetailView.attachmentIcon(for: "video/mp4") == "play.rectangle")
    }

    /// A stored video opens in the player; a file opened by its path, which
    /// has no range read, and any other artifact stay with the reader.
    @Test func onlyAStoredVideoOpensInThePlayer() {
        let scope = ChatLinkScope(client: VideoComputer(stat: nil), links: ChatLinks())
        func summary(_ mime: String) -> ChatDocument {
            .artifact(ArtifactSummary(id: "art_1", title: "clip", kind: "file", mime: mime, byteCount: 10, url: nil))
        }
        #expect(ChatDocumentReaderModel(document: summary("video/mp4"), scope: scope).video?.address == .artifact("art_1"))
        #expect(ChatDocumentReaderModel(document: summary("image/png"), scope: scope).video == nil)
        #expect(ChatDocumentReaderModel(
            document: .file(path: "/tmp/clip.mp4", line: nil, size: 10), scope: scope).video == nil)
    }

@Test func anAttachmentIsAddressedThroughItsAskOrItsArtifact() {
        #expect(AskAttachmentRef.inline(2).address(requestID: "ask_1") == .ask(requestID: "ask_1", index: 2))
        #expect(AskAttachmentRef.artifact("art_9").address(requestID: "ask_1") == .artifact("art_9"))
    }
}

/// Serves the encoded movie itself, so readiness depends on AVFoundation
/// accepting the loader's content information as well as its range responses.
private actor VideoBytesComputer: ManagementClient {
    private let bytes: Data
    private let stat: Data
    private(set) var rangeCalls = 0

    init(bytes: Data, mime: String, title: String?) throws {
        self.bytes = bytes
        stat = try JSONSerialization.data(withJSONObject: [
            "size": bytes.count, "sealed": true, "mime": mime,
            "title": title as Any? ?? NSNull(),
            "sha256": SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined(),
        ])
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        switch method {
        case FedOperation.artifactStat.rawValue: return stat
        case FedOperation.artifactReadRange.rawValue:
            let offset = try #require(params["offset"] as? Int)
            let length = try #require(params["length"] as? Int)
            try #require(offset >= 0 && length > 0 && length <= ArtifactRangeReader.maximumRangeLength)
            try #require(offset <= bytes.count)
            rangeCalls += 1
            return bytes.subdata(in: offset..<min(offset + length, bytes.count))
        default: throw ManagementCallError(message: "not served: \(method)")
        }
    }
}
