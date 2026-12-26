import CryptoKit
import Foundation
import SubcChatAskSupport
import Testing
@testable import Alfonso

/// Prefrontal's form ask samples (tag `ask-form-v1.4` in the prefrontal repository), produced by
/// prefrontal's real code and read from their source folder rather than the test
/// bundle.
enum AskFormVectors {
    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/ask-form-v1")

    static func object(_ file: String) throws -> [String: Any] {
        try JSONSerialization.jsonObject(with: Data(contentsOf: root.appendingPathComponent(file))) as! [String: Any]
    }

    /// One served value as the phone receives it: wrapped in the transport's
    /// result envelope and unwrapped by the same code a live reply goes
    /// through, for the operation that serves it.
    static func served(_ value: Any, by operation: FedOperation) throws -> Data {
        let body = try JSONSerialization.data(withJSONObject: ["result": value])
        return try FedManagementClient.decodeReply(body: body, method: operation.rawValue)
    }

    static func record(_ key: String, file: String = "records.json") throws -> AskRequest {
        try JSONDecoder().decode(AskRequest.self, from: served(object(file)[key]!, by: .askGet))
    }

    /// A served record changed the way a test needs, then decoded as above.
    static func record(_ key: String, editing edit: (inout [String: Any]) -> Void) throws -> AskRequest {
        var raw = try object("records.json")[key] as! [String: Any]
        edit(&raw)
        return try JSONDecoder().decode(AskRequest.self, from: served(raw, by: .askGet))
    }

    static func reply(_ key: String) throws -> [String: Any] {
        try object("replies.json")[key] as! [String: Any]
    }
}

struct AskFormVectorTests {
    @Test func everyVendoredFileMatchesItsProducerDigest() throws {
        let hashes = [
            "README.md": "3d20c4984b6e1ae9381c5ef94141a7eb6a45f1ab1f3581d61a4cbad70e27210a",
            "SHA256SUMS": "4291d09c9ceff8813d5071bb7451de9ecc9625720af7f93767cd60ddcedb8c5c",
            "answer-text.json": "c3452fab669b8f9f3852218d44bf1e5adf249a4eb02e5a138fb191183290ad75",
            "legacy-answer-text.json": "d7edb1f0cc6d097a577a9cd7477a154126105780937e390d8e0971d68e3a5405",
            "legacy-records.json": "13ef7046c8f614c54245e008214d7df8ae340df05e956bab842554368c4d4264",
            "legacy-replies.json": "11c89035841d2576d301a63cac3543486155d1fb635cf93df6a4acaeb0ae1dd2",
            "push.json": "19cd135c5fd09e64983c7a2846c9944b8ef6d7a7ec2f5e77e5333d40779a1f1c",
            "records.json": "3d3af06703d12944b0b307f7492054ef6dbafc13619ea29f4fa6a4fe1be48983",
            "replies.json": "0b9f6742342f9bba91dc36f98801ec661d3655368a1372d4d58d4bebc8287b67",
            "persist-answer-revised-legacy-conflict.json": "08685d7b3eaac423c999791fc85bb44ac0de575c84441ac47a9e59f2addeb493",
        ]
        for (file, hash) in hashes {
            let bytes = try Data(contentsOf: AskFormVectors.root.appendingPathComponent(file))
            #expect(SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined() == hash, "\(file)")
        }
    }

    /// Every form record prefrontal serves reads as a form with a current round, and
    /// a recorded answer stays keyed by its question's id. The phone's key
    /// conversion would turn `retry_window` into `retryWindow`, so this fails
    /// if the ask reads are converted again.
    @Test func everyServedFormDecodesWithItsAnswersKeyedByQuestion() throws {
        let keys = ["answered_get", "kinds_get", "silence_resolved_get", "two_round_answered_get",
                    "two_round_open_get", "unknown_kind_answered_get", "unknown_kind_get"]
        for key in keys {
            let ask = try AskFormVectors.record(key)
            #expect(AskForm.isForm(ask), "\(key)")
            #expect(AskForm.currentRound(of: ask) != nil, "\(key)")
        }
        let answered = try AskFormVectors.record("answered_get")
        let answers = try #require(answered.rounds?.first?.answers)
        #expect(answers["retry_window"]?.source == "recommended")
        #expect(answers["retry_window"]?.value == .number(15))
        #expect(answers["route"]?.source == "person")
        #expect(answers["route"]?.value == .string("split"))
        #expect(answers["retryWindow"] == nil)
    }

    @Test func thePendingListReadsEachFormWhole() throws {
        let rows = try AskFormVectors.object("records.json")["list_pending_for_user"]!
        let page = try AskListPage.decode(reply: AskFormVectors.served(rows, by: .askListPendingForUser))
        #expect(page.unreadable.isEmpty)
        let ask = try #require(page.asks.first)
        #expect(page.asks.count == 1)
        #expect(AskForm.currentRound(of: ask)?.questions.map(\.id)
                == ["route", "platforms", "codename", "notes", "retry_window", "rollout"])
    }

    /// The reply to a sent form carries the recorded form, and its answers are
    /// read under their question ids too.
    @Test func theAnswerReplyKeepsItsAnswersKeyedByQuestion() throws {
        let raw = try JSONSerialization.jsonObject(with: AskFormVectors.served(
            AskFormVectors.reply("persist_answer_success"), by: .askPersistAnswer))
        let outcome = try AskPersistAnswerReplyParser.parse(raw)
        guard case let .answered(request, alreadyAnswered) = outcome else {
            Issue.record("expected an answered outcome, got \(outcome)")
            return
        }
        #expect(alreadyAnswered == false)
        #expect(request.rounds?.first?.answers?["retry_window"]?.source == "recommended")
    }

    @Test func aConflictReplyIsAnAnswerMadeElsewhere() throws {
        let raw = try JSONSerialization.jsonObject(with: AskFormVectors.served(
            AskFormVectors.reply("persist_answer_conflict"), by: .askPersistAnswer))
        guard case .answeredElsewhereOrAutoProceeded = try AskPersistAnswerReplyParser.parse(raw) else {
            Issue.record("expected a conflict to read as answered elsewhere")
            return
        }
    }

    @Test func aRefusalNamesEachQuestionAndWhy() throws {
        let refusal = AskFormAnswersRefused(reply: try AskFormVectors.reply("persist_answer_invalid_answers"))
        #expect(refusal.entries == [
            .init(questionID: "route", reason: "not_an_option"),
            .init(questionID: "retry_window", reason: "off_step"),
            .init(questionID: "ghost", reason: "unknown_question"),
        ])
        let wrongType = AskFormAnswersRefused(reply: try AskFormVectors.reply("persist_answer_unknown_kind_sent"))
        #expect(wrongType.entries == [.init(questionID: "shade", reason: "wrong_type")])
    }

    /// A one-question ask is not a form: it keeps its options and free text.
    @Test func aOneQuestionAskIsNotAForm() throws {
        for key in ["answered_get", "get"] {
            let ask = try AskFormVectors.record(key, file: "legacy-records.json")
            #expect(AskForm.isForm(ask) == false)
            #expect(AskFormDraft(ask: ask) == nil)
            #expect(ask.options?.map(\.label) == ["Use the admin route", "Use the project route"])
        }
    }
}
