import Foundation
import SubcFed
import Testing
@testable import Alfonso

@Suite
struct RecoveryPasskeyPhoneConsentTests {
    private typealias F = RecoveryPhoneSamples
    private let features = [RecoveryPasskeyPhoneCard.feature]

    @Test func pendingGetListAndWatchProjectTheVaultStatement() throws {
        let statement = try F.statement()
        let served = try F.servedCard()
        let record = try ElicitationRecord(wire: served)
        #expect(record.isRecoveryPasskeyPhone)
        #expect(record.recoveryPasskeyPhone == statement)
        #expect(RecoveryPasskeyPhoneCard.Choice.allow.isOffered(on: record))
        #expect(RecoveryPasskeyPhoneCard.Choice.decline.isOffered(on: record))
        #expect(!record.requirePresence)
        #expect(try list("phone-list-reply").page?.records == [record])
        #expect(try watch("created") == record)

        var changed = served
        changed["expiresAtMs"] = statement.expiresAtMillis + 1
        #expect(try ElicitationRecord(wire: changed).recoveryPasskeyPhone == nil)
        changed = served
        changed["vaultRecoveryPasskey"] = ["statement_b64url": Base64URL.encode(statement.bytes), "rp_id": "wrong.example"]
        #expect(try ElicitationRecord(wire: changed).recoveryPasskeyPhone == nil)
    }

    @Test func expiredAndWithdrawnCardsLeaveThePendingListButRemainReadable() throws {
        for state in ["expired", "withdrawn"] {
            let record = try F.record("\(state)-phone-get-reply")
            #expect(record.state == state)
            #expect(record.answeredChoiceID == nil)
            #expect(record.recoveryPasskeyPhone != nil)
            #expect(try list("\(state)-phone-list-reply").page?.records == [])
            #expect(try watch(state) == record)
        }
    }

    @Test func withdrawalAloneDoesNotInvalidateTheOriginalStatementForReplay() throws {
        let original = try F.record()
        let withdrawn = try F.record("withdrawn-phone-get-reply")
        #expect(RecoveryPasskeyPhoneCard.canReplay(original, current: withdrawn))
        #expect(try !RecoveryPasskeyPhoneCard.canReplay(original, current: F.record("expired-phone-get-reply")))
        var changed = try F.servedCard()
        changed["round"] = 2
        #expect(try !RecoveryPasskeyPhoneCard.canReplay(original, current: ElicitationRecord(wire: changed)))
    }

    @Test func declineAndAllowSendOnlyTheirConsentParams() async throws {
        let record = try F.record()
        for choice in [RecoveryPasskeyPhoneCard.Choice.allow, .decline] {
            let name = "answer-phone-\(choice.rawValue)"
            let client = try ConsentRecorder(reply: F.servedBytes(name + "-reply"))
            guard case .settled(.settled(let answered)) = await client.answerRecoveryPasskeyCard(record, choice: choice, features: features)
            else { Issue.record("Expected the recorded \(choice.rawValue) answer"); continue }
            #expect(answered.answeredChoiceID == choice.rawValue)
            #expect(answered.recoveryPasskeyPhone == record.recoveryPasskeyPhone)
            let call = try #require(await client.calls.first)
            let frame = try #require(JSONSerialization.jsonObject(with: F.servedBytes(name + "-request")) as? [String: Any])
            let params = try #require(frame["params"] as? [String: Any])
            #expect(call.method == frame["method"] as? String)
            #expect(call.params == (try ConsentRecorder.shape(ConsentFixture.answerParams(params))))
        }
    }

    @Test(arguments: [false, true])
    func recoveryAnswersPreserveDeviceFeaturesAndOnlyRequestedPresence(_ needsPresence: Bool) async throws {
        // The recordings name just this card's feature. A device advertises
        // the others too, even though the simulator cannot use them.
        let device = ["option-group", "served-time", "secret-use-approval", "config-plan", "config-plan-files",
                      "flow-install-grants",
                      "secret-use-envelope",
                      "sandbox-escape-approval", "sandbox-escape-always", "sandbox-escape-always-label", "vault-access-approval", "vault-recovery-passkey",
                      "flow-install-entry-statements", "flow-install-fleet-statements",
                      "grant-card", "grant-card-groups", "grant-card-secrets", "grant-card-batch", "grant-card-alternatives",
                      "secret-hour", "secret-sign-in",
                      "option-presence", "option-grant"]
        #expect(CingulateClientFeatures.device == device)
        #if !targetEnvironment(simulator)
        #expect(CingulateClientFeatures.declared == device + ["transient-preview", "transient-preview-once"])
        #endif
        var record = try F.record()
        record.requirePresence = needsPresence
        for choice in [RecoveryPasskeyPhoneCard.Choice.allow, .decline] {
            let client = try ConsentRecorder(reply: F.servedBytes("answer-phone-\(choice.rawValue)-reply"))
            _ = await client.answerRecoveryPasskeyCard(record, choice: choice, features: device)
            var expected: [String: ConsentRecorder.Value] = [
                "elicitationId": .text(record.elicitationID), "choiceId": .text(choice.rawValue), "clientFeatures": .array(device),
            ]
            if needsPresence && choice == .allow { expected["userPresence"] = .text("verified") }
            let calls = await client.calls
            try #require(calls.count == 1)
            #expect(calls[0].method == FedOperation.consentAnswer.rawValue)
            #expect(calls[0].params == expected)
        }
    }

    @Test func bothChoicesAfterWithdrawalDecodeAsNormalConflicts() async throws {
        let record = try F.record()
        for choice in [RecoveryPasskeyPhoneCard.Choice.allow, .decline] {
            let client = try ConsentRecorder(reply: F.servedBytes("answer-after-withdrawn-\(choice.rawValue)-reply"))
            guard case .settled(.conflict(let withdrawn)) = await client.answerRecoveryPasskeyCard(record, choice: choice, features: features)
            else { Issue.record("Expected a withdrawn card"); continue }
            #expect(withdrawn.state == "withdrawn")
            #expect(withdrawn.answeredChoiceID == nil)
        }
    }

    @Test func recordedExpiryIsReadByCodeIncludingAfterLostAnswer() async throws {
        let record = try F.record()
        let direct = try ConsentRecorder(reply: F.servedBytes("answer-after-expired-allow-reply"))
        guard case .expired = await direct.answerRecoveryPasskeyCard(record, choice: .allow, features: features) else {
            Issue.record("Expected the expired answer"); return
        }
        let lost = try ConsentRecorder(reply: F.servedBytes("answer-after-expired-allow-reply"), lost: true)
        guard case .expired = await lost.answerRecoveryPasskeyCard(record, choice: .allow, features: features) else {
            Issue.record("Expected the expired answer after the lost reply"); return
        }
    }

    @Test func unadmittedReadersNeverGetARecoveryCardAndAnswersRefuseByCode() throws {
        for peer in ["phone-no-feature", "development-phone", "desktop"] {
            #expect(try list("\(peer)-list-reply").page?.records == [])
            try refusal("\(peer)-get-reply", method: .consentGet, code: "elicitation_not_found")
            try refusal("answer-refused-\(peer)-reply", method: .consentAnswer, code: "elicitation_vault_recovery_passkey_required")
        }
        try refusal("simulator-list-reply", method: .consentListPending, code: "elicitation_operator_required")
        try refusal("simulator-get-reply", method: .consentGet, code: "elicitation_requester_refused")
        try refusal("answer-refused-simulator-reply", method: .consentAnswer, code: "elicitation_operator_required")
    }

    private func list(_ name: String) throws -> CingulateListReply {
        try CingulateListReply(raw: JSONSerialization.jsonObject(with: F.servedBody(name, method: .consentListPending)), hidingKinds: [])
    }

    private func watch(_ name: String) throws -> ElicitationRecord {
        let bytes = try F.servedBytes("recovery-passkey-watch-" + name)
        #expect(try JSONDecoder().decode(ConsentWatchNotice.self, from: bytes).type == ConsentWatchNotice.changed)
        let event = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        return try ElicitationRecord(wire: #require(event["card"]))
    }

    private func refusal(_ name: String, method: FedOperation, code: String) throws {
        let body = try F.servedBytes(name)
        do {
            _ = try FedManagementClient.decodeReply(body: body, method: method.rawValue)
            Issue.record("Expected refusal: \(name)")
        } catch { #expect(error.managementCode == code) }
    }
}

private actor ConsentRecorder: ManagementClient {
    enum Value: Equatable, Sendable { case text(String), array([String]) }
    struct Call: Sendable { let method: String; let params: [String: Value] }
    private(set) var calls: [Call] = []
    let reply: Data
    let lost: Bool

    init(reply: Data, lost: Bool = false) { self.reply = reply; self.lost = lost }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        Issue.record("Consent answers require a tracked mutation")
        throw ManagementCallError(message: "Unexpected untracked call")
    }

    func callTracked(method: String, params: [String: any Sendable]) async throws -> ManagementTrackedReply {
        // Check the final request. Recording the card's dictionary alone misses
        // any fields the transport adds before the computer receives it.
        let body = try FedManagementClient.wireParams(params, harness: "unused", sessionID: "unused",
                                                      callerDirectory: "/unused", method: method).jsonData()
        let outgoing = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        calls.append(Call(method: method, params: try Self.shape(outgoing)))
        if lost {
            throw ManagementTrackedCallError(effect: "recorded", underlying: ManagementCallError(message: "Lost reply"))
        }
        return try ManagementTrackedReply(body: FedManagementClient.decodeReply(body: reply, method: method), effect: nil)
    }

    func settledOutcome(ofEffect effect: String, method: String, timeout: Duration) async throws -> Data {
        try FedManagementClient.decodeReply(body: reply, method: method)
    }

    static func shape(_ params: [String: Any]) throws -> [String: Value] {
        try params.mapValues { value -> Value in
            if let text = value as? String { return .text(text) }
            return try .array(#require(value as? [String]))
        }
    }
}
