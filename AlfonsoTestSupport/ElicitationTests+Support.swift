import CryptoKit
import Foundation
import SubcChatAskSupport
import Testing
import UIKit
import UserNotifications
@testable import Alfonso

/// Consent-card records spelled as the wire spells them.
///
/// Every key comes from `ElicitationWireKeys`, the names the producer's
/// vectors pin (see `ElicitationVectorTests`), so these hand-built cases can
/// only use spellings the production decoder accepts.
enum ConsentFixture {
    typealias K = ElicitationWireKeys

    static var grant: [String: Any] { [
        K.optionID: "transfer:chrome", K.optionLabel: "Allow", K.optionEffect: K.effectGrant,
    ] }
    static var decline: [String: Any] { [
        K.optionID: "deny", K.optionLabel: "Don't allow", K.optionEffect: K.effectDecline,
    ] }
    static var unknownEffect: [String: Any] { [
        K.optionID: "allow_always", K.optionLabel: "Always allow", K.optionEffect: "grant_forever",
    ] }

    static func record(
        id: String = "eli_1",
        head: String? = "agt_pine",
        options: [[String: Any]] = [grant, decline],
        defaultChoice: String? = "deny",
        state: String? = ElicitationWireKeys.statePending,
        answeredChoice: String? = nil,
        execution: String? = nil,
        blockUntilMs: Int64? = nil
    ) -> [String: Any] {
        var record: [String: Any] = [
            K.elicitationID: id,
            K.createdAtMs: 1_700_000_000_000,
            K.expiresAtMs: 1_700_000_300_000,
            K.kind: "consent",
            K.title: "Copy a login",
            K.prompt: "PINE wants to copy your github.com login from a browser on this computer",
            K.subject: head.map { [K.subjectHeadAgentID: $0, K.subjectLabel: "PINE"] }
                ?? [K.subjectLabel: "operator"],
            K.target: [K.targetKind: "site", K.targetLabel: "github.com"],
            K.options: options,
        ]
        if let defaultChoice { record[K.defaultChoice] = defaultChoice }
        if let state { record[K.state] = state }
        if let answeredChoice { record[K.answeredChoiceID] = answeredChoice }
        if let execution { record[K.execution] = execution }
        if let blockUntilMs { record[K.blockUntilMs] = blockUntilMs }
        return record
    }

    /// A successful `consent.answer` reply carrying the settled record.
    static func answered(_ choice: String, execution: String? = nil, again: Bool = false) -> Data {
        data([
            K.replyOK: true, K.replyAlreadyAnswered: again,
            K.replyRecord: record(state: K.stateAnswered, answeredChoice: choice, execution: execution),
        ])
    }

    static func data(_ value: Any) -> Data {
        // Force-tried because every fixture here is a literal JSON object.
        try! JSONSerialization.data(withJSONObject: value, options: .fragmentsAllowed)
    }

    static func list(_ records: [[String: Any]]) -> Data {
        data([K.listRows: records, "revision": UUID().uuidString])
    }

    /// Recordings name only the card's features. The phone also declares all
    /// the features it used to read the card.
    static func answerFeatures(_ recorded: [String]) -> [String] {
        let read = CingulateClientFeatures.declared
        return read + recorded.filter { !read.contains($0) }
    }

    static func answerParams(_ recorded: [String: Any]) throws -> [String: Any] {
        var params = recorded
        params[K.paramClientFeatures] = answerFeatures(try #require(recorded[K.paramClientFeatures] as? [String]))
        return params
    }
}

/// A management double that answers the three consent operations from bytes a
/// test sets, and can hold an answer on the wire until the test releases it.
actor ScriptedConsentClient: ManagementClient {
    private var listReply = ConsentFixture.list([])
    private var getReply: Data?
    private var answerReply = Data("{}".utf8)
    private(set) var answers: [(id: String, choice: String)] = []
    private var holdsAnswer = false
    private var release: CheckedContinuation<Void, Never>?

    func setList(_ data: Data) { listReply = data }
    func setGet(_ data: Data) { getReply = data }
    func setAnswer(_ data: Data) { answerReply = data }
    func holdNextAnswer() { holdsAnswer = true }
    func answerCount() -> Int { answers.count }
    func lastChoice() -> String? { answers.last?.choice }

    func releaseAnswer() {
        release?.resume()
        release = nil
    }

    func isOperationAvailable(_ method: String) async -> Bool {
        method.hasPrefix("consent.")
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        switch method {
        case FedOperation.consentListPending.rawValue:
            return listReply
        case FedOperation.consentGet.rawValue:
            guard let getReply else {
                throw ManagementCallError(message: "No such card", code: "elicitation_not_found")
            }
            return getReply
        case FedOperation.consentAnswer.rawValue:
            answers.append((
                params[ElicitationWireKeys.paramElicitationID] as? String ?? "",
                params[ElicitationWireKeys.paramChoiceID] as? String ?? ""))
            if holdsAnswer {
                holdsAnswer = false
                await withCheckedContinuation { release = $0 }
            }
            return answerReply
        default:
            throw ManagementCallError(message: "\(method): not scripted")
        }
    }
}
