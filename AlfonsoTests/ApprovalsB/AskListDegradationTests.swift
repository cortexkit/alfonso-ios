import Foundation
import SubcChatAskSupport
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// One unreadable ask costs exactly that ask.
///
/// The failure this pins: an ask carrying an artifact-pointer attachment reached
/// a build whose model required an inline attachment's `index`, the whole-array
/// decode threw, and every pending ask disappeared at once — with the reason
/// legible only as a decode path on screen. The board surface already decodes
/// its blocks one at a time for this reason; the ask surface did not.
///
/// Decoding runs through the phone's own read, not through a bare JSONDecoder,
/// because the transform that normalizes reply keys is part of the path a row
/// travels and a decoder proven without it has not been proven here.
@MainActor
struct AskListDegradationTests {
    @Test func listPageDecodingRunsOffTheMainThread() async {
        let client = FixtureReplyClient(reply: Data(#"{"asks":[{"requestID":"ask_a","question":"Ready?","askedAt":1}]}"#.utf8))
        let model = AskListViewModel(client: client)
        let probe = AskDecodeThreadProbe()
        model.willDecodeListForTesting = { probe.record() }
        #expect(await model.refresh())
        #expect(probe.observations == [false])
        #expect(model.asks.map(\.requestID) == ["ask_a"])
    }

    @Test func equalPagesAreNotAppliedAgainButChangedUnreadableRowsAre() async {
        let client = LiveUpdateTestClient(pendingJSON: #"{"asks":[{"requestID":"ask_a","question":"Ready?","askedAt":1}]}"#)
        let model = ProjectsViewModel(client: client)
        await model.refresh()
        let engineApplications = model.askEngine.listPagesAppliedForTesting
        let projectApplications = model.askPagesAppliedForTesting
        #expect(engineApplications == 1)
        #expect(projectApplications == 1)

        // Equality is about rows, not JSON formatting or keyed-object order.
        await client.setPendingList(#"{ "asks": [ { "askedAt": 1, "question": "Ready?", "requestID": "ask_a" } ] }"#)
        await model.refresh()
        #expect(model.askEngine.listPagesAppliedForTesting == engineApplications)
        #expect(model.askPagesAppliedForTesting == projectApplications)

        await client.setPendingList(#"{"asks":[{"requestID":"ask_a","question":"Ready?","askedAt":1},{"requestID":"ask_bad"}]}"#)
        await model.refresh()
        #expect(model.askEngine.listPagesAppliedForTesting == engineApplications + 1)
        #expect(model.askPagesAppliedForTesting == projectApplications + 1)
        #expect(model.unreadableAsks.map(\.requestID) == ["ask_bad"])
        #expect(model.pendingAsks.map(\.requestID) == ["ask_a"])
    }

    /// A minimal well-formed ask row, spelled as the wire spells it.
    private static func askRow(
        id: String, askedAt: Int64, attachments: [[String: Any]]? = nil
    ) -> [String: Any] {
        var row: [String: Any] = [
            "requestID": id,
            "recipientKind": "user",
            "askerSessionID": "ses_fixture",
            "question": "Ship the verified fix?",
            "askedAt": askedAt,
        ]
        if let attachments { row["attachments"] = attachments }
        return row
    }

    private static func reply(rows: [Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["asks": rows])
    }

    /// The production shape: a row whose only attachment is an artifact pointer,
    /// which carries an id and no ordinal.
    @Test func anArtifactPointerAttachmentReadsWithoutAnIndex() async throws {
        let rows: [Any] = [
            Self.askRow(
                id: "ask_28135e18", askedAt: 1_700_000_000_000,
                attachments: [[
                    "artifactID": "art_0000000000000004",
                    "title": "restart scope",
                    "mime": "text/plain",
                    "byteCount": 2048,
                    "sealed": true,
                ]])
        ]
        let page = try await FixtureReplyClient(reply: try Self.reply(rows: rows)).pendingAsks()

        #expect(page.unreadable.isEmpty, "a pointer attachment is a valid shape, not a broken row")
        let ask = try #require(page.asks.first)
        let attachment = try #require(ask.attachments?.first)
        #expect(attachment.artifactID == "art_0000000000000004")
        #expect(attachment.index == nil, "minting an ordinal for a pointer would collide with inline indexes")
        #expect(attachment.title == "restart scope")
    }

    /// Only a missing revision means the first question. Treating a damaged
    /// value as missing would let an answer confirm the wrong revision.
    @Test func aMalformedRevisionIsUnreadableInBothTheListAndDetail() async throws {
        let first = Self.askRow(id: "first", askedAt: 1)
        var second = Self.askRow(id: "second", askedAt: 3)
        second["revision"] = 2
        for revision in [NSNull(), 0, -1, "2", false, 1.5] as [Any] {
            var bad = Self.askRow(id: "bad", askedAt: 2)
            bad["revision"] = revision
            let list = FixtureReplyClient(reply: try Self.reply(rows: [first, bad, second]))
            let page = try await list.pendingAsks()
            #expect(page.asks.map(\.requestID) == ["first", "second"])
            #expect(page.asks.map { $0.revision ?? 1 } == [1, 2])
            #expect(page.unreadable.map(\.requestID) == ["bad"])
            let detail = FixtureReplyClient(reply: try JSONSerialization.data(withJSONObject: bad))
            await #expect(throws: DecodingError.self) { _ = try await detail.ask(requestID: "bad") }
        }
        for (row, id, revision) in [(first, "first", 1), (second, "second", 2)] {
            let detail = FixtureReplyClient(reply: try JSONSerialization.data(withJSONObject: row))
            let record = try #require(try await detail.ask(requestID: id))
            #expect(record.requestID == id)
            #expect((record.revision ?? 1) == revision)
        }
    }

    /// The rule itself: a row this build cannot read must not take its siblings.
    @Test func oneUnreadableRowCostsOnlyItself() async throws {
        let rows: [Any] = [
            Self.askRow(id: "ask_first", askedAt: 1),
            // No question: a required field, so this row cannot be modelled at all.
            ["requestID": "ask_broken", "askerSessionID": "ses_fixture", "recipientKind": "user", "askedAt": 2],
            Self.askRow(id: "ask_last", askedAt: 3),
        ]
        let page = try await FixtureReplyClient(reply: try Self.reply(rows: rows)).pendingAsks()

        #expect(page.asks.map(\.requestID) == ["ask_first", "ask_last"])
        #expect(page.unreadable.count == 1)
        let unreadable = try #require(page.unreadable.first)
        #expect(unreadable.requestID == "ask_broken",
            "the row must name which ask is missing; a count alone cannot be acted on")
        #expect(unreadable.askerSessionID == "ses_fixture",
            "the asking session is what places the notice under the right alfonso")
        #expect(!unreadable.reason.isEmpty)
    }

    /// Identity is salvaged from the raw row, whatever the producer spelled it.
    @Test func theSalvagedIdentityAcceptsEitherSpelling() async throws {
        let rows: [Any] = [
            ["request_id": "ask_snake", "asker_session_id": "ses_a", "recipientKind": "user"],
            ["requestId": "ask_lower", "askerSessionId": "ses_b", "recipientKind": "user"],
            ["recipientKind": "user"],
        ]
        let page = try await FixtureReplyClient(reply: try Self.reply(rows: rows)).pendingAsks()

        #expect(page.asks.isEmpty)
        #expect(page.unreadable.map(\.requestID) == ["ask_snake", "ask_lower", nil])
        #expect(page.unreadable.map(\.askerSessionID) == ["ses_a", "ses_b", nil])
    }

    /// A reply that is not a list at all is still a failure, not an empty list.
    ///
    /// Degrading this would hide a broken read behind "no asks" — the exact
    /// sentence the reader must never be told falsely.
    @Test func aReplyThatIsNotAnArrayStillThrows() async throws {
        let reply = try JSONSerialization.data(withJSONObject: ["asks": ["unexpected": true]])
        await #expect(throws: (any Error).self) {
            _ = try await FixtureReplyClient(reply: reply).pendingAsks()
        }
    }
}

private struct FixtureReplyClient: ManagementClient {
    let reply: Data

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        reply
    }
}

private final class AskDecodeThreadProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Bool] = []
    var observations: [Bool] { lock.withLock { values } }
    func record() { lock.withLock { values.append(Thread.isMainThread) } }
}

/// The fetch half: an attachment is asked for by the identity it carries.
///
/// Sending an ordinal for an artifact pointer would reach the daemon's inline
/// arm, which looks the ordinal up in a list the pointer is not in — so the
/// reply would be either a refusal or, worse, the wrong evidence.
@MainActor
struct AskAttachmentFetchIdentityTests {
    @Test func aPointerIsFetchedByArtifactIdAndAnInlineByOrdinal() async throws {
        let client = RecordingAttachmentClient()

        _ = try? await client.askAttachmentContent(
            requestID: "ask_28135e18", ref: .artifact("art_0000000000000004"))
        #expect(client.lastParams?["artifactID"] as? String == "art_0000000000000004")
        #expect(client.lastParams?["index"] == nil,
            "a pointer carries no ordinal; sending one would address the wrong arm")

        _ = try? await client.askAttachmentContent(requestID: "ask_inline", ref: .inline(2))
        #expect(client.lastParams?["index"] as? Int == 2)
        #expect(client.lastParams?["artifactID"] == nil)
    }

    /// An attachment with neither identity has no reference, so the detail can
    /// render it as unopenable rather than offering a dead control.
    @Test func anAttachmentWithoutEitherIdentityHasNoReference() {
        let neither = AskAttachment(
            index: nil, artifactID: nil, title: "mystery", mime: "text/plain",
            byteCount: nil, sealed: nil)
        #expect(AskAttachmentRef(neither) == nil)

        let pointer = AskAttachment(
            index: nil, artifactID: "art_1", title: "scope", mime: "text/plain",
            byteCount: 10, sealed: true)
        #expect(AskAttachmentRef(pointer) == .artifact("art_1"))
    }
}

private final class RecordingAttachmentClient: ManagementClient, @unchecked Sendable {
    private(set) var lastParams: [String: any Sendable]?

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        lastParams = params
        return Data("{}".utf8)
    }
}
