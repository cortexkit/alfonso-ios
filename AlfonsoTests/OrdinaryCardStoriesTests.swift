import Foundation
import Testing
@testable import Alfonso

/// The stories Approvals recorded for the cards a phone answers without a
/// signature (`phone-ordinary-cards-v1.2`): every reply to this phone, read by
/// the app's own readers.
struct OrdinaryCardStoriesTests {
    struct Step {
        let story: String
        let method: String
        let reply: [String: Any]

        /// What the phone reads, or nil when the computer refused the call
        /// itself. The connection throws such a refusal before any reader.
        func result() throws -> Any? {
            guard reply["result"] != nil else { return nil }
            let data = try FedManagementClient.decodeReply(body: JSONSerialization.data(withJSONObject: reply), method: method)
            return try JSONSerialization.jsonObject(with: data)
        }
    }

    private static func steps(_ file: String) throws -> [Step] {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/phone-ordinary-cards-v1/\(file).json")
        let object = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let all = try #require(object["steps"] as? [[String: Any]])
        return try all.filter { $0["route"] as? String == "phone" }.map { step in
            let request = try #require(step["request"] as? [String: Any])
            return Step(story: try #require(step["story"] as? String), method: try #require(request["method"] as? String),
                        reply: try #require(step["reply"] as? [String: Any]))
        }
    }

    @Test(arguments: [("consent", 28, 2), ("tool-permission", 19, 1), ("macos-permission", 5, 0), ("sandbox-escape", 20, 5), ("refusals", 11, 7), ("target-id", 3, 0)])
    func everyReplyIsReadAsItWasMeant(file: String, count: Int, refusals: Int) throws {
        let steps = try Self.steps(file)
        try #require(steps.count == count)
        var refused = 0
        for step in steps {
            let place = Comment(rawValue: "\(file), \(step.story), \(step.method)")
            guard let result = try step.result() else {
                #expect(step.reply["code"] is String, place)
                refused += 1
                continue
            }
            let object = try #require(result as? [String: Any], place)
            switch step.method {
            case FedOperation.consentListPending.rawValue:
                let page = try ElicitationReplyParser.page(from: object)
                let rows = try #require(object["records"] as? [[String: Any]])
                #expect(page.unreadable.isEmpty, place)
                #expect(page.records.map(\.elicitationID) == rows.compactMap { $0["elicitationId"] as? String }, place)
            case FedOperation.consentGet.rawValue:
                try Self.check(ElicitationRecord(wire: object), against: object, place)
            case FedOperation.consentAnswer.rawValue:
                try Self.checkAnswer(object, place)
            default:
                Issue.record("a method the phone doesn't use: \(step.method)")
            }
        }
        #expect(refused == refusals)
    }

    private static func check(_ record: ElicitationRecord, against wire: [String: Any], _ place: Comment) throws {
        #expect(record.elicitationID == wire["elicitationId"] as? String, place)
        #expect(record.state == wire["state"] as? String, place)
        let options = wire["options"] as? [[String: Any]] ?? []
        #expect(record.options.map(\.id) == options.compactMap { $0["id"] as? String }, place)
        #expect(record.options.filter(\.effect.isGrant).count == options.count { $0["effect"] as? String == "grant" }, place)
    }

    private static func checkAnswer(_ object: [String: Any], _ place: Comment) throws {
        let card = object["elicitation"] as? [String: Any]
        switch (object["ok"] as? Bool, object["code"] as? String) {
        case (true, _):
            guard case let .settled(record) = try ElicitationReplyParser.answerOutcome(from: object) else {
                Issue.record("\(place.rawValue): not read as answered")
                return
            }
            try check(record, against: #require(card, place), place)
        case (false, "conflict"):
            guard case let .conflict(record) = try ElicitationReplyParser.answerOutcome(from: object) else {
                Issue.record("\(place.rawValue): not read as settled some other way")
                return
            }
            #expect(!record.isPending, place)
            try check(record, against: #require(card, place), place)
        case (false, "elicitation_presence_required"):
            guard case .cardRefused(.presenceRequired, let record, _) = try ElicitationReplyParser.answerOutcome(from: object) else {
                Issue.record("\(place.rawValue): not read as needing the check")
                return
            }
            #expect(record.isPending, place)
        case (false, "not_found"):
            #expect(try ElicitationReplyParser.answerOutcome(from: object) == .notFound, place)
        default:
            // Answers the phone never offers on these cards. They must never
            // read as an answer that was recorded.
            #expect(throws: ManagementCallError.self, place) { try ElicitationReplyParser.answerOutcome(from: object) }
        }
    }
}
