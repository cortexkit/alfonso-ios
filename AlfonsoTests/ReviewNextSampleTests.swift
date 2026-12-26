import Foundation
import SubcChatAskSupport
import SubcFed
import Testing
@testable import Alfonso

/// Review replies that the older samples (`ReviewVectors`) don't have: a watch
/// that brings a state and a round, a Fonso on the move, and a note that is too
/// long. The recording is a preview (`-pretag`) that Agent Coordination may
/// still change, so `project.yml` doesn't pin it.
@MainActor struct ReviewNextSampleTests {
    private static func data(_ file: String, _ path: [String]) throws -> Data {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/reviews-v1.7/\(file).json")
        var value = try JSONSerialization.jsonObject(with: Data(contentsOf: url))
        for key in path { value = try #require((value as? [String: Any])?[key]) }
        return try JSONSerialization.data(withJSONObject: value)
    }

    private static func json(_ file: String, _ path: [String]) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: data(file, path))
    }

    private static func sent(_ call: ReviewTestClient.Call) throws -> JSONValue {
        .object(["method": .string(call.method), "params": try ReviewVectors.json(call.params)])
    }

    @Test func theWatchBringsAStateAndARound() async throws {
        let client = ReviewTestClient([.data(try Self.data("watch-state-event", ["watch", "reply"])),
                                       .data(try Self.data("watch-round-event", ["watch", "reply"]))])
        for (file, kind) in [("watch-state-event", "state"), ("watch-round-event", "round")] {
            guard case let .object(request) = try Self.json(file, ["watch", "request", "params"]),
                  case let .string(cursor)? = request["cursor"] else { Issue.record("\(file) has no cursor"); return }
            let page = try await client.reviewWatch(at: ReviewVectors.location, cursor: cursor)
            #expect(page.events.contains { $0.kind == kind } && !page.more, "\(file)")
            #expect(try await Self.sent(#require(client.calls.last)) == Self.json(file, ["watch", "request"]))
        }
    }

    /// A state is applied to the review the phone has. A round names only its
    /// notes, so the phone reads the review again.
    @Test func aStateIsAppliedAndARoundIsRead() throws {
        var review = try ReviewVectors.decode(ReviewRoundReceipt.self, "open-with-three-notes.json", ["open", "reply"]).review
        let decoder = JSONDecoder()
        let state = try decoder.decode(ReviewWatchPage.self, from: Self.data("watch-state-event", ["watch", "reply"]))
        #expect(try review.merge(#require(state.events.first)))
        #expect(review.notes[0].state == .done)
        let round = try decoder.decode(ReviewWatchPage.self, from: Self.data("watch-round-event", ["watch", "reply"]))
        #expect(try !review.merge(#require(round.events.first { $0.kind == "round" })))
        let receipt = try decoder.decode(ReviewRoundReceipt.self, from: Self.data("watch-round-event", ["round", "reply"]))
        #expect(receipt.clientNoteIds == ["cw1": "n5"] && receipt.review.notes.contains { $0.id == "n5" })
    }

    @Test(arguments: [("moving-refusal", ReviewRefusal.agentMoving, false), ("moved-refusal", .reviewNotFound, true),
                      ("moved-kept-refusal", .agentMovedAway, true)])
    func aMoveIsToldByItsCode(file: String, refusal: ReviewRefusal, mayHaveMoved: Bool) throws {
        guard case let .object(error) = try Self.json(file, ["error"]), case let .string(code)? = error["code"] else {
            Issue.record("\(file) has no code"); return
        }
        let read = ReviewRefusal(code: code)
        #expect(read == refusal && read.mayHaveMoved == mayHaveMoved)
    }

    /// The refusal names the note, so the phone can say which one is too long.
    @Test func aNoteThatIsTooLongIsNamed() throws {
        guard case let .object(error) = try Self.json("note-too-large-refusal", ["error"]),
              case let .object(served)? = error["detail"], case let .number(limit)? = served["limit"],
              case let .number(index)? = served["index"], case let .string(part)? = served["part"],
              case let .string(field)? = served["field"] else { Issue.record("the refusal has no detail"); return }
        let detail = FedJSONValue.object(.init(["part": .string(part), "index": .integer(UInt64(index)),
                                                "limit": .integer(UInt64(limit)), "field": .string(field)]))
        #expect(ReviewRefusal(code: "too_large", detail: detail) == .tooLarge(field: "text", limit: 8_192))
        let address = try #require(ReviewRoundRefusalIndex(detail))
        #expect(address.part == .notes && address.index == 1)
    }

    /// The members that the older set has are read as before.
    @Test func theOlderSamplesReadAsBefore() throws {
        let decoder = JSONDecoder()
        for (file, path) in [("open-with-three-notes", ["open", "reply"]), ("second-round", ["round", "reply"])] {
            let old = try ReviewVectors.decode(ReviewRoundReceipt.self, file + ".json", path)
            let new = try decoder.decode(ReviewRoundReceipt.self, from: Self.data(file, path))
            #expect(new.review.notes == old.review.notes && new.clientNoteIds == old.clientNoteIds, "\(file)")
        }
    }
}
