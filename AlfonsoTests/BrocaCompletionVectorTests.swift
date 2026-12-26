import CryptoKit
import Foundation
import Testing
@testable import Alfonso

/// Broca transcript pages as Occipital serves them now that every assistant
/// row says when it finished: recorded from the paired simulator against two
/// throwaway Broca workers, one from 23 October and one from 25 October,
/// tagged by Thalamus's owner as `phone-reader-broca-completion-v1` and copied
/// here byte for byte. Each `*.request.json` is the body the recording sent and
/// each matching file without `.request` is the transport's reply.
///
/// No recorded row carries `completion: "unknown"`: Broca now serves a write
/// time even for the older session's replies. That case is covered by the
/// hand-written rows in `MessageCompletionTests.anUnknownCompletionIsNotJudged`.
struct BrocaCompletionVectorTests {
    private static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/phone-reader-broca-completion-v1")
    private static let pages = [
        "02-old-newest-page.json", "03-old-older-page.json",
        "04-new-newest-page.json", "05-new-older-page.json",
    ]

    private static func data(_ name: String) throws -> Data {
        try Data(contentsOf: folder.appendingPathComponent(name))
    }

    private static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// One recorded page, read the way the transport hands a reply to the
    /// chat: the `result` object, through the chat's own decoder.
    private static func page(_ name: String) throws -> AgentTranscriptPage {
        let reply = try #require(try JSONSerialization.jsonObject(with: data(name)) as? [String: Any])
        let result = try #require(reply["result"] as? [String: Any], "\(name) has no result")
        return AgentTranscriptDecoder.decode(result)
    }

    @Test func theSamplesMatchTheirPinnedDigests() throws {
        let sums = try Self.data("SHA256SUMS")
        #expect(Self.sha256(sums) == "a3292164abe293217b142b33bce4b2205ff5e454f87b77fb30cacda5a631cb54",
                "phone-reader-broca-completion-v1's SHA256SUMS changed")
        #expect(Self.sha256(try Self.data("README.md"))
                == "3a8a70da509e4206ec120c46980dd76ab430034f877078f2803cc192d0cc2d88")
        let lines = String(decoding: sums, as: UTF8.self).split(separator: "\n")
        #expect(lines.count == 10, "SHA256SUMS no longer lists the ten files")
        for line in lines {
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            try #require(parts.count == 2, "unreadable SHA256SUMS line: \(line)")
            #expect(Self.sha256(try Self.data(String(parts[1]))) == String(parts[0]),
                    "\(parts[1]) differs from SHA256SUMS")
        }
    }

    /// Every recorded reply reads as finished at the time Broca wrote it, so
    /// none can ever be called unfinished, however old it gets.
    @Test func everyRecordedReplyReadsAsFinishedAtItsWriteTime() throws {
        for name in Self.pages {
            let replies = try Self.page(name).messages.filter { $0.role == "assistant" }
            #expect(!replies.isEmpty, "\(name) holds no reply, so it proves nothing")
            for reply in replies {
                let written = try #require(reply.createdAtMs, "\(name) ordinal \(reply.ordinal) has no time")
                #expect(reply.completion == .completed(atMs: written),
                        "\(name) ordinal \(reply.ordinal) didn't read as finished when Broca wrote it")
                let aYearLater = Date(timeIntervalSince1970: Double(written) / 1000 + 365 * 86_400)
                #expect(!reply.isAbandoned(now: aYearLater),
                        "\(name) ordinal \(reply.ordinal) was called unfinished")
            }
        }
    }

    /// The conversation as the screen folds it shows no recorded reply as
    /// unfinished either.
    @MainActor @Test func noRecordedReplyIsShownAsUnfinished() throws {
        for name in Self.pages {
            let messages = try Self.page(name).messages
            // Each entry's step carries the finish time Broca wrote, so folding
            // it can only leave a reply unmarked when the row itself did.
            let samples = messages.flatMap { message -> [ChatListSample] in
                var step: [String: Any] = [:]
                if case .completed(let atMs) = message.completion { step["completedAtMs"] = atMs }
                return ChatListSample.page([message]).map { sample in
                    var sample = sample
                    sample.content["step"] = step
                    return sample
                }
            }
            let rows = ChatTranscriptFixture.foldedRows(of: ChatListSample.read(samples))
            let replies = rows.compactMap(\.replyTurn).filter { $0.role == "assistant" }
            let calls = ChatTranscriptFixture.calls(in: rows)
            #expect(!replies.isEmpty || !calls.isEmpty, "\(name) folded to no assistant content")
            #expect(rows.allSatisfy { $0.replyTurn?.isAbandoned() != true }, "\(name) shows a reply as unfinished")
        }
    }
}
