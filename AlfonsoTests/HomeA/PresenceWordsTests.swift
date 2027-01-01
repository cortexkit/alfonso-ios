import Foundation
import SignedKit
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The question of "Verify it's you" in the person's language, from the notices that Connected Devices recorded.
@MainActor
struct PresenceWordsTests {
    private static func recording(_ watch: String) throws -> [[String: Any]] {
        let file = TestFolders.fixtures
            .appendingPathComponent("presence-words-v1/cases.json")
        let root = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        return try #require((root[watch] as? [String: Any])?["notices"] as? [[String: Any]])
    }

    /// The simple questions of a watch; the full reviews among the notices are read elsewhere.
    private static func questions(_ watch: String) throws -> [OperatorPresenceRequest] {
        try recording(watch).compactMap { notice in
            let bytes = try JSONSerialization.data(withJSONObject: notice)
            guard case .request(let request) = try OperatorPresenceNotice.decode(
                FedManagementWatch.normalised(bytes, verbatim: true)) else { return nil }
            return request
        }
    }

    @Test func aQuestionOfConnectedDevicesIsSaidInThePersonsLanguage() throws {
        let asked = try Self.questions("words_watch")
        try #require(asked.count == 4)
        let access = asked[0].question(on: "Laptop", languages: ["tr"]), shared = asked[3].question(on: "Laptop", languages: ["tr"])
        #expect(access.language == "tr" && access.text.contains("Studio") && !access.text.contains("this computer"))
        #expect(shared.language == "tr" && shared.text != asked[3].summary && !shared.text.isEmpty)
        // A phrase that nobody here knows, and one that the computer left out because it wasn't well-formed.
        for one in asked[1...2] { #expect(one.question(on: "Laptop", languages: ["tr"]) == PermissionText(one.summary, language: "en")) }
    }

    /// The phrase changes nothing of what the person says yes to.
    @Test func whatIsSignedIsTheSameWithAndWithoutThePhrase() throws {
        let with = try Self.questions("words_watch"), without = try Self.questions("plain_watch")
        #expect(with.count == without.count && !with.isEmpty)
        for (one, other) in zip(with, without) {
            #expect(other.phrase == nil && one.summaryMatchesHash && one.summary == other.summary)
            #expect(try #require(one.statement) == other.statement)
            #expect(one.dismissalID(from: "a") == other.dismissalID(from: "a"))
        }
        #expect(with.contains { $0.phrase != nil })
    }

    /// A phrase that doesn't say in English what the computer asks is never shown in its place.
    @Test func aPhraseForAnotherQuestionIsNotShown() throws {
        var notice = try #require(try Self.recording("words_watch").first)
        notice["summary"] = "Turn off Settings protection?"
        guard case .request(let request) = try OperatorPresenceNotice.decode(JSONSerialization.data(withJSONObject: notice)) else {
            Issue.record("Expected a request"); return
        }
        #expect(request.phrase != nil)
        #expect(request.question(on: "Laptop", languages: ["tr"]) == PermissionText("Turn off Settings protection?", language: "en"))
    }

    private struct Question: Decodable { let summary: String, words: Words; struct Words: Codable { let module: String, code: String, values: [String: String] } }

    /// What Fonsos and Projects asks a phone. In another language it's said only if its English sentence is exactly what the computer sent,
    /// so this holds for the long names, too, that the computer cut.
    @Test(arguments: ["tr", "de", "es", "fr", "zh-Hans"])
    func everyQuestionAboutProjectsAndMailIsSaidInThePersonsLanguage(_ language: String) throws {
        let file = TestFolders.fixtures.appendingPathComponent("phone-questions-v1/questions.json")
        let questions = try JSONDecoder().decode([Question].self, from: Data(contentsOf: file))
        // The phone doesn't move projects yet, and the shared rules 0.63.0 have no words for that question. It's shown in English.
        let unsaid = "ask_move_project_to_workspace"
        for question in questions where question.words.code != unsaid {
            var notice = try #require(JSONSerialization.jsonObject(with: PresenceWireFixture.request(summary: question.summary)) as? [String: Any])
            notice["words"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(question.words))
            guard case .request(let request) = try OperatorPresenceNotice.decode(JSONSerialization.data(withJSONObject: notice)) else {
                Issue.record("Expected a request"); return
            }
            #expect(request.kind == .init(module: "entorhinal", code: question.words.code))
            let said = request.question(on: question.words.values["computer"] ?? "Study", languages: [language])
            #expect(said.language == language && said.text != question.summary, "\(question.words.code): \(said.text)")
        }
        // The phone makes no workspace alone and lifts no limit. Should one of these be asked while it makes something else, a press begins the check.
        let own = MailWire.questions.union(HiringWire.Register.questions)
        #expect(Set(questions.map(\.words.code)).subtracting(own) == ["ask_create_workspace", "ask_mail_lift_limit", unsaid])
        #expect(own.isSubset(of: questions.map(\.words.code)))
    }

    @Test func onlyAComputerThatListsThePhrasesIsAskedForThem() {
        func asked(_ features: Set<String>) -> [String: Bool] { OperatorPresenceSubscription.openingParameters(peerAdvertisedFeatures: features) }
        #expect(asked(["presence-words-v1"]) == ["any_device": true, "words": true])
        #expect(asked(["presence-words-v1", "presence-marks-v1"]) == ["any_device": true, "marks": true, "words": true])
        #expect(asked(["presence-words-v2"]) == ["any_device": true])
    }
}
