import Foundation
import SubcChatAskSupport
import Testing
@testable import Alfonso

/// Decodes the producer's own fixture rather than bytes I invented.
///
/// A hand-written fixture tests my decoder against my reading of a contract,
/// which is exactly the mistake that has to be caught before a producer ships:
/// the two agree because one person wrote both. These are the bytes the module
/// is being built to emit.
struct AskEvidenceTests {

    private func fixture() throws -> [String: Any] {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/ask-ux-wire-fixture-v1.json")
        let data = try Data(contentsOf: url)
        return try #require(
            try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func payload(_ name: String) throws -> Data {
        let cases = try #require(try fixture()["cases"] as? [[String: Any]])
        let match = try #require(
            cases.first { ($0["name"] as? String)?.contains(name) == true },
            "the fixture has no case matching '\(name)'")
        let body = try #require(match["reply"] ?? match["payload"])
        return try JSONSerialization.data(withJSONObject: body)
    }

    /// Digests decode from the list projection.
    @Test func digestsDecode() throws {
        struct Projection: Codable { let attachments: [AskAttachment]? }
        let decoded = try JSONDecoder().decode(
            Projection.self, from: try payload("digest projection"))
        let attachments = try #require(decoded.attachments)

        #expect(attachments.count == 2)
        #expect(attachments[0].index == 0)
        #expect(attachments[0].title == "staged diff")
        #expect(attachments[0].mime == "text/x-diff")
        #expect(attachments[0].byteCount == 2048)
    }

    /// The list projection carries NO content.
    ///
    /// The board asks lane is polled every few seconds while a screen is open,
    /// so content arriving there would put evidence bytes on a hot path to be
    /// read once.
    @Test func thelistProjectionCarriesNoBytes() throws {
        let raw = try #require(
            try JSONSerialization.jsonObject(
                with: try payload("digest projection")) as? [String: Any])
        let attachments = try #require(raw["attachments"] as? [[String: Any]])

        for attachment in attachments {
            #expect(attachment["contentB64"] == nil, """
                the polled projection carries attachment bytes, which puts \
                evidence on the path that is read every few seconds
                """)
        }
    }

    /// Content decodes, and its bytes are recoverable.
    @Test func contentDecodes() throws {
        let decoded = try JSONDecoder().decode(
            AskAttachmentPayload.self, from: try payload("content fetch"))

        #expect(decoded.index == 0)
        let bytes = try #require(decoded.data, "the payload is not valid base64")
        #expect(String(data: bytes, encoding: .utf8)?.hasPrefix("diff --git") == true)
    }

    /// A clarification thread decodes oldest-first with its author.
    @Test func clarificationDecodes() throws {
        struct Threaded: Codable { let thread: [AskThreadEntry]? }
        let decoded = try JSONDecoder().decode(
            Threaded.self, from: try payload("clarification request"))
        let thread = try #require(decoded.thread)

        #expect(thread.count == 1)
        #expect(thread[0].who == "user")
        #expect(thread[0].text == "Which service does this restart?")
    }

    /// An agent's reply can point at an attachment by index.
    @Test func anagentReplyPointsAtAnAttachment() throws {
        struct Threaded: Codable { let thread: [AskThreadEntry]? }
        let decoded = try JSONDecoder().decode(
            Threaded.self, from: try payload("agent sibling append"))
        let thread = try #require(decoded.thread)

        #expect(thread.count == 2)
        #expect(thread[0].atMs < thread[1].atMs, "the thread is not oldest-first")
        #expect(thread[1].who == "agent")
        #expect(thread[1].attachmentIndexes == [2])
    }

    /// An ask with neither attachments nor a thread decodes to absent, not empty.
    ///
    /// The producer never emits the key rather than emitting null or [], and the
    /// distinction matters at the render: an empty array would draw an
    /// "Attachments" heading over nothing.
    @Test func absenceIsAbsent() throws {
        struct Both: Codable {
            let attachments: [AskAttachment]?
            let thread: [AskThreadEntry]?
        }
        let raw = try #require(
            try JSONSerialization.jsonObject(
                with: try payload("without attachments")) as? [String: Any])
        #expect(raw["attachments"] == nil, "the producer emitted an attachments key")
        #expect(raw["thread"] == nil, "the producer emitted a thread key")

        let decoded = try JSONDecoder().decode(
            Both.self, from: try payload("without attachments"))
        #expect(decoded.attachments == nil)
        #expect(decoded.thread == nil)
    }

    /// An unknown author does not fail the decode.
    ///
    /// `who` is a wire string, so a producer adding a third author must not take
    /// the ask's question down with it.
    @Test func anunknownAuthorSurvives() throws {
        let json = """
            {"who": "system", "text": "timer suspended", "atMs": 1786900000000}
            """
        let decoded = try JSONDecoder().decode(
            AskThreadEntry.self, from: Data(json.utf8))
        #expect(decoded.who == "system")
        #expect(decoded.who != "user")
    }
}

/// The shape production actually decodes: one reply holding everything at once.
///
/// The other cases are each scoped to one feature, so all of them can pass while
/// the combined reply nests a collection under a wrapper or renames it on the
/// way out of the projection — and the first live ask would be the first thing
/// to notice. This mirrors the real decode path instead.
struct AskCombinedReplyTests {

    /// What one ask.get reply carries, as the app declares it.
    private struct AskReply: Codable {
        let requestID: String
        let question: String
        let attachments: [AskAttachment]?
        let thread: [AskThreadEntry]?
        let answeredAtMs: Int64?
        let resolutionAtMs: Int64?
        let resolution: String?

        /// Recorded but not yet in the agent's hands.
        ///
        /// The wire says an answer is DELIVERED by stamping a resolution, and
        /// says nothing at all while redelivery is still being attempted. So the
        /// screen can distinguish an answer that has landed from one that has
        /// only been written down, rather than claiming receipt the moment a
        /// write returns.
        var isRecordedButUndelivered: Bool { answeredAtMs != nil && resolution == nil }
    }

    private func combinedPayload() throws -> Data {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/ask-ux-wire-fixture-v1.json")
        let root = try #require(
            try JSONSerialization.jsonObject(with: try Data(contentsOf: url))
                as? [String: Any])
        let cases = try #require(root["cases"] as? [[String: Any]])
        let match = try #require(
            cases.first { ($0["name"] as? String)?.contains("combined") == true },
            "the fixture has no combined case, so the production shape is unpinned")
        return try JSONSerialization.data(
            withJSONObject: try #require(match["reply"] ?? match["payload"]))
    }

    /// Everything decodes from one reply, as top-level siblings.
    @Test func thecombinedReplyDecodes() throws {
        let decoded = try JSONDecoder().decode(AskReply.self, from: try combinedPayload())

        #expect(decoded.question.isEmpty == false)
        let attachments = try #require(decoded.attachments, "attachments did not survive")
        let thread = try #require(decoded.thread, "the thread did not survive")
        #expect(attachments.count == 3)
        #expect(thread.count == 2)
    }

    /// A thread entry's index resolves against the same reply's attachment list.
    ///
    /// The join is by index and the list is append-only by contract, so an entry
    /// pointing at an agent-appended file must find it. A reordered list would
    /// silently repoint every entry at the wrong file, which is why this asserts
    /// the resolved TITLE rather than merely that an index exists.
    @Test func athreadEntryResolvesToItsAttachment() throws {
        let decoded = try JSONDecoder().decode(AskReply.self, from: try combinedPayload())
        let attachments = try #require(decoded.attachments)
        let thread = try #require(decoded.thread)

        let pointing = try #require(
            thread.first { ($0.attachmentIndexes?.isEmpty == false) },
            "no thread entry points at an attachment")
        let index = try #require(pointing.attachmentIndexes?.first)
        let target = try #require(
            attachments.first { $0.index == index },
            "a thread entry points at attachment \(index), which the reply does not carry")

        #expect(target.title == "restart scope")
    }
}
