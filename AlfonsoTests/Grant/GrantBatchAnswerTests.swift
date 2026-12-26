import CryptoKit
import Foundation
import SignedKit
import LocalAuthentication
import SubcFed
import Synchronization
import Testing
import UIKit
@testable import Alfonso

actor BatchAnswerGate {
    private var opened = false
    private var continuation: CheckedContinuation<Void, Never>?

    var waiting: Bool { continuation != nil }

    func wait() async {
        guard !opened else { return }
        await withCheckedContinuation { continuation = $0 }
    }

    func open() {
        opened = true
        continuation?.resume()
        continuation = nil
    }
}

actor BatchAnswerComputer: ManagementClient, ConfigConsentSessions, GrantBatchSessionSnapshot {
    nonisolated let computerID: String?
    nonisolated let vaultMemberID: String?
    private let session = Synchronization.Mutex<UInt64?>(1)
    enum GetReply: Sendable {
        case body(Data?)
        case timedOut
    }

    enum SettlementReply: Sendable {
        case body(Data)
        case timedOut
        case notSent
        case indeterminate
        case refused(String)
    }

    private var gets: [GetReply] = []
    private var getGate: BatchAnswerGate?
    private var answer: Data?
    private var answerIsLost = false
    private var answerEffect: String?
    private var beforeWrite: BatchAnswerGate?
    private var afterWrite: BatchAnswerGate?
    private var settlements: [SettlementReply] = []
    private var settlementGate: BatchAnswerGate?
    private(set) var getFeatures: [[String]] = []
    private(set) var writes: [[String: any Sendable]] = []
    private(set) var vetoes = 0
    private(set) var registrations = 0
    private(set) var lookups = 0
    let status: Data

    /// `vault` is the member id of its vault, if a recording names another than the one that follows from `computerID`.
    init(computerID: String, vault: String? = nil, status: Data) {
        self.computerID = computerID
        vaultMemberID = vault ?? SecretVaultMembers.memberID(computerID: computerID)
        self.status = status
    }

    nonisolated func presenceSessionSerial() -> UInt64? { session.withLock { $0 } }
    nonisolated func publishSession(_ serial: UInt64?) { session.withLock { $0 = serial } }
    func liveSessionSerial() async -> UInt64? { presenceSessionSerial() }

    func scriptGets(_ bodies: [Data?]) { gets += bodies.map { .body($0) } }
    func scriptGet(_ reply: GetReply) { gets.append(reply) }
    func holdNextGet(on gate: BatchAnswerGate) { getGate = gate }

    func scriptAnswer(_ body: Data, beforeWrite: BatchAnswerGate? = nil, afterWrite: BatchAnswerGate? = nil) {
        answer = body
        answerIsLost = false
        self.beforeWrite = beforeWrite
        self.afterWrite = afterWrite
    }

    func loseAnswer(effect: String?, afterWrite: BatchAnswerGate? = nil) {
        answerIsLost = true
        answerEffect = effect
        self.afterWrite = afterWrite
    }

    func scriptSettlement(_ reply: SettlementReply, on gate: BatchAnswerGate? = nil) {
        settlements.append(reply)
        settlementGate = gate
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        switch method {
        case FedOperation.consentKeyStatus.rawValue: return status
        case FedOperation.consentKeyRegister.rawValue:
            registrations += 1
            throw ManagementCallError(message: "Unexpected registration")
        case FedOperation.consentGet.rawValue:
            getFeatures.append(params["clientFeatures"] as? [String] ?? [])
            let reply = gets.isEmpty ? .body(nil) : gets.removeFirst()
            let gate = getGate
            getGate = nil
            await gate?.wait()
            switch reply {
            case let .body(body):
                guard let body else { throw ManagementCallError(message: "Not found", code: "elicitation_not_found") }
                return body
            case .timedOut: throw URLError(.timedOut)
            }
        default: throw ManagementCallError(message: "Unexpected test call: \(method)")
        }
    }

    func callTracked(method: String, params: [String: any Sendable],
                     dispatchAllowed: (@Sendable () -> Bool)?) async throws -> ManagementTrackedReply {
        guard method == FedOperation.consentAnswer.rawValue else {
            return ManagementTrackedReply(body: try await call(method: method, params: params), effect: nil)
        }
        await beforeWrite?.wait()
        guard dispatchAllowed?() != false else {
            vetoes += 1
            throw ManagementTrackedCallError(effect: nil, underlying: UndispatchedCallError(ManagementDispatchVeto()))
        }
        writes.append(params)
        await afterWrite?.wait()
        if answerIsLost {
            throw ManagementTrackedCallError(effect: answerEffect, underlying: URLError(.timedOut))
        }
        return ManagementTrackedReply(body: try #require(answer), effect: "batch-answer")
    }

    func settledOutcome(ofEffect effect: String, method: String, timeout: Duration) async throws -> Data {
        lookups += 1
        #expect(effect == "batch-answer" && method == FedOperation.consentAnswer.rawValue)
        let gate = settlementGate
        settlementGate = nil
        await gate?.wait()
        let reply = settlements.isEmpty ? .timedOut : settlements.removeFirst()
        switch reply {
        case let .body(body): return body
        case .timedOut: throw FedSettledOutcomeError.timedOut
        case .notSent: throw FedFailure.mutationNotSent(code: "not_sent")
        case .indeterminate: throw FedFailure.indeterminateMutation
        case let .refused(code): throw ManagementCallError(message: "Refused", code: code)
        }
    }
}

actor BatchOwnerChecks {
    enum Result { case refuse, wrongKey, invalidDER }

    private var response: (position: Int, result: Result)?
    private var hold: (position: Int, gate: BatchAnswerGate)?
    private(set) var reasons: [String] = []
    private(set) var returned: [Data] = []
    nonisolated let log = OwnerCheckLog()

    func answer(_ result: Result, at position: Int) { response = (position, result) }
    func hold(_ gate: BatchAnswerGate, at position: Int) { hold = (position, gate) }

    func sign(seed: Data, bytes: Data, reason: String) async throws(SecretFault) -> Data {
        reasons.append(reason)
        let position = reasons.count
        if let hold, hold.position == position { await hold.gate.wait() }
        let result = response.flatMap { $0.position == position ? $0.result : nil }
        let signature: Data
        switch result {
        case .refuse: throw .signingKeyUnavailable(.authenticationRefused)
        case .wrongKey: signature = try await SecretSoftwareSigner(seed: Data(repeating: 7, count: 32)).sign(bytes, reason: reason)
        case .invalidDER: signature = Data([0])
        case nil: signature = try await SecretSoftwareSigner(seed: seed).sign(bytes, reason: reason)
        }
        returned.append(signature)
        return signature
    }
}

struct BatchKeyMaker: SecretApprovalKeyMaker {
    let seed: Data
    let checks: BatchOwnerChecks

    func makeKey() throws(SecretFault) -> (keyData: Data, publicKey: Data) {
        (seed, try SecretSoftwareSigner(seed: seed).publicKeyX963())
    }

    func signer(keyData: Data, publicKey: Data) -> any SecretApprovalSigner {
        Signer(seed: keyData, checks: checks)
    }

    private struct Signer: ContextualApprovalSigner {
        let seed: Data
        let checks: BatchOwnerChecks
        func publicKeyX963() throws(SecretFault) -> Data { try SecretSoftwareSigner(seed: seed).publicKeyX963() }
        func sign(_ bytes: Data, reason: String) async throws(SecretFault) -> Data {
            checks.log.note(nil)
            return try await checks.sign(seed: seed, bytes: bytes, reason: reason)
        }
        func sign(_ bytes: Data, context: ApprovalAuthenticationContext) async throws(SecretFault) -> Data {
            checks.log.note(context)
            return try await checks.sign(seed: seed, bytes: bytes, reason: context.value.localizedReason)
        }
    }
}

final class BatchAnswerClock: Sendable {
    private let value: Synchronization.Mutex<Date>
    private let instant = Synchronization.Mutex(ContinuousClock.now)

    init(_ date: Date) { value = Synchronization.Mutex(date) }
    var date: Date {
        get { value.withLock { $0 } }
        set { value.withLock { $0 = newValue } }
    }

    var dispatchNow: ContinuousClock.Instant { instant.withLock { $0 } }
    func advanceDispatch(by duration: Duration) { instant.withLock { $0 = $0.advanced(by: duration) } }
}

@MainActor @Suite(.serialized)
struct GrantBatchAnswerTests: AsyncPredicateTestWaits {
    typealias Object = BatchFixtures.Object
    nonisolated static let nowMs: Int64 = 1_800_000_001_000

    @MainActor struct Harness {
        let computer: BatchAnswerComputer
        let registry: ConfigConsentKeyRegistry
        let store: ElicitationStore
        let shown: ElicitationRecord
        let checks: BatchOwnerChecks
        let publicKey: Data
        let clock: BatchAnswerClock

        func register() async throws {
            let id = try #require(computer.computerID)
            await registry.sessionReady(computerID: id, client: computer)
            try #require(registry.registration(computerID: id) != nil)
        }
    }

    /// A phone that is paired with one computer, has a key registered there, and holds this card.
    static func harness(_ wire: Object, vault: String? = nil, registered: Bool = true, nowMs: Int64 = nowMs) async throws -> Harness {
        let computerID = ConfigConsentKeyTests.computer
        let computer = BatchAnswerComputer(computerID: computerID, vault: vault, status: try status(for: computerID))
        let seed = try ConfigConsentSamples.testKeySeed()
        let publicKey = try SecretSoftwareSigner(seed: seed).publicKeyX963()
        let checks = BatchOwnerChecks()
        let keys = ConfigConsentKeyStore(keychain: InMemorySecretKeychain(), maker: BatchKeyMaker(seed: seed, checks: checks),
                                         derivePublicKey: { try? SecretSoftwareSigner(seed: $0).publicKeyX963() }, deleteStored: {}, deleteTapKey: {})
        let phone = ConfigConsentKeyTests.phone
        let registry = ConfigConsentKeyRegistry(keys: keys, enabled: true, phoneFingerprint: { phone })
        let clock = BatchAnswerClock(Date(timeIntervalSince1970: Double(nowMs) / 1_000))
        let store = ElicitationStore(clients: [computer], now: { clock.date },
                                     dispatchNow: { clock.dispatchNow }, configConsent: registry)
        let shown = try show(wire, in: store)
        let harness = Harness(computer: computer, registry: registry, store: store, shown: shown,
                              checks: checks, publicKey: publicKey, clock: clock)
        if registered { try await harness.register() }
        return harness
    }

    private func setup(_ wire: Object, registered: Bool = true) async throws -> Harness {
        try await Self.harness(wire, registered: registered)
    }

    private static func status(for computerID: String) throws -> Data {
        var wire = try #require(ConfigConsentSamples.keyCases()["status_registered"]?["reply"] as? Object)
        wire["computer"] = computerID
        return try JSONSerialization.data(withJSONObject: wire)
    }

    @discardableResult
    static func show(_ wire: Object, in store: ElicitationStore) throws -> ElicitationRecord {
        let record = try ElicitationRecord(wire: wire, vault: store.secretVaultMembers.memberIDs.first ?? nil)
        store.apply(page: ElicitationListPage(records: [record], unreadable: []))
        return record
    }

    private func fiveRecords(multiRow: Bool = false) throws -> Object {
        let f = try BatchFixtures()
        return try f.batch([
            f.entry(40, using: "agent-secret", computers: [f.firstComputer]) { payload in
                if multiRow { try Self.repeatRow(in: &payload) }
            },
            f.entry(10, using: "flow-api-key", computers: [f.secondComputer]),
            f.entry(30, using: "flow-site-login"),
            f.entry(20, using: "local-program", computers: [f.firstComputer]),
            f.entry(50, using: "flow-saved-token-key"),
        ])
    }

    /// A second row of the same Fonso with another secret. Rows stand in the order of their keys, so its name has to come
    /// after the first one's.
    private static func repeatRow(in payload: inout Object) throws {
        let rows = try #require(payload["rows"] as? [Object])
        var other = try #require(rows.first)
        var subject = try #require(other["subject"] as? Object)
        subject["id"] = "z-\(subject["id"] ?? "")"
        other["subject"] = subject
        payload["rows"] = rows + [other]
    }

    private func receipt(_ wire: Object, choice: String = "approve") throws -> Data {
        var answered = wire
        answered["state"] = "answered"
        answered["answeredChoiceId"] = choice
        answered["answeredAtMs"] = Self.nowMs
        return try JSONSerialization.data(withJSONObject: ["ok": true, "alreadyAnswered": false, "elicitation": answered])
    }

    private func queueApproval(_ wire: Object, in h: Harness,
                               beforeWrite: BatchAnswerGate? = nil, afterWrite: BatchAnswerGate? = nil) async throws {
        let data = try JSONSerialization.data(withJSONObject: wire)
        await h.computer.scriptGets([data, data])
        await h.computer.scriptAnswer(try receipt(wire), beforeWrite: beforeWrite, afterWrite: afterWrite)
    }

    @Test(arguments: [false, true])
    func signsTheWholeCardOnceAndSendsOneTrackedAnswer(multiRow: Bool) async throws {
        let wire = try fiveRecords(multiRow: multiRow)
        let h = try await setup(wire)
        let records = try #require(h.shown.permissionCard).permissions.map(\.served.record)
        let prompt = BatchAnswerGate()
        await h.checks.hold(prompt, at: 1)
        try await queueApproval(wire, in: h)

        let attempt = Task { await h.store.approveGrant(h.shown) }
        let held = await eventually { await prompt.waiting }
        await h.store.approveGrant(h.shown)
        await h.store.declineGrant(h.shown)
        #expect(await h.computer.writes.isEmpty)
        await prompt.open()
        await attempt.value
        try #require(held)

        #expect(await h.checks.reasons == ["Keep these permissions? (\(multiRow ? 6 : 5) permissions)"])
        #expect(h.checks.log.asked == 1, "one card asks its owner once, however many permissions it holds")
        #expect(await h.computer.getFeatures == Array(repeating: CingulateClientFeatures.declared, count: 2))
        #expect(await h.computer.registrations == 0)
        let writes = await h.computer.writes
        try #require(writes.count == 1)
        let sent = writes[0]
        #expect(Set(sent.keys) == ["choiceId", "elicitationId", "clientFeatures", "grantListSignature"])
        #expect(sent["choiceId"] as? String == "approve")
        #expect(sent["elicitationId"] as? String == h.shown.elicitationID)
        #expect(sent["clientFeatures"] as? [String] == ConsentFixture.answerFeatures(
            GrantAnswer.features))
        let proof = try #require(sent["grantListSignature"] as? Object)
        #expect(Set(proof.keys) == ["signer", "digests", "signature_b64url"])
        let signer = try #require(proof["signer"] as? String)
        #expect(signer == ConfigConsentKeyStore.fingerprint(publicKey: h.publicKey))
        // Made here from the records alone, in another order than the card's.
        let digests = records.reversed().map { Hex.lowercase(Data(SHA256.hash(data: $0))) }.sorted()
        #expect(proof["digests"] as? [String] == digests)
        let text = try #require(SecretCanonicalJSON.encode([
            "kind": "signature-list/v1", "digests": digests, "signer": ["key": "device", "fingerprint": signer],
        ] as Object))
        let signature = try #require((proof["signature_b64url"] as? String).flatMap(Base64URL.decode))
        #expect(SecretSignature.isValid(signature, for: text, publicKey: h.publicKey))
        #expect(h.store.localState(id: h.shown.id) == .answeredHere)
    }

    @Test(arguments: [false, true])
    func missingBatchAtEitherGetVetoes(beforePrompts: Bool) async throws {
        let wire = try fiveRecords()
        let h = try await setup(wire)
        let data = try JSONSerialization.data(withJSONObject: wire)
        await h.computer.scriptGets(beforePrompts ? [nil] : [data, nil])
        await h.store.approveGrant(h.shown)
        #expect(await h.checks.reasons.count == (beforePrompts ? 0 : 1))
        #expect(await h.computer.getFeatures == Array(repeating: CingulateClientFeatures.declared, count: beforePrompts ? 1 : 2))
        #expect(await h.computer.writes.isEmpty)
        #expect(h.store.signingGrantID == nil)
    }

    @Test func cancellationDiscardsEvenAValidSignatureReturnedFromThePrompt() async throws {
        let wire = try fiveRecords()
        let h = try await setup(wire)
        let prompt = BatchAnswerGate()
        await h.checks.hold(prompt, at: 1)
        await h.computer.scriptGets([try JSONSerialization.data(withJSONObject: wire)])
        let attempt = Task { await h.store.approveGrant(h.shown) }
        let held = await eventually { await prompt.waiting }
        attempt.cancel()
        await prompt.open()
        await attempt.value
        try #require(held)
        #expect(await h.checks.reasons.count == 1)
        #expect(await h.checks.returned.count == 1)
        #expect(await h.computer.getFeatures.count == 1)
        #expect(await h.computer.writes.isEmpty)
        #expect(h.store.signingGrantID == nil)

        try await queueApproval(wire, in: h)
        await h.store.approveGrant(h.shown)
        #expect(h.checks.log.asked == 2, "a second try asks again")
        let writes = await h.computer.writes
        try #require(writes.count == 1)
        let proof = try #require(writes[0]["grantListSignature"] as? Object)
        let returned = await h.checks.returned
        try #require(returned.count == 2)
        // A signature has two valid forms with the same first half. Approvals takes only one of them, so the answer can have
        // the other form than the key gave.
        func firstHalf(_ signature: Data) throws -> Data {
            try P256.Signing.ECDSASignature(derRepresentation: signature).rawRepresentation.prefix(32)
        }
        let sent = try #require((proof["signature_b64url"] as? String).flatMap(Base64URL.decode))
        #expect(try firstHalf(sent) == firstHalf(returned[1]))
        #expect(try firstHalf(sent) != firstHalf(returned[0]))
    }

    @Test(arguments: ["refused", "wrong key", "invalid DER"])
    func anInvalidOwnerProofSendsNothing(failure: String) async throws {
        let wire = try fiveRecords()
        let h = try await setup(wire)
        let result: BatchOwnerChecks.Result = failure == "refused" ? .refuse : failure == "wrong key" ? .wrongKey : .invalidDER
        await h.checks.answer(result, at: 1)
        await h.computer.scriptGets([try JSONSerialization.data(withJSONObject: wire)])
        await h.store.approveGrant(h.shown)
        #expect(h.checks.log.asked == 1)
        #expect(h.store.failure?.text == (failure == "refused" ? ConfigPlanCard.cancelled : ConfigPlanCard.keyFailed))
        #expect(await h.computer.getFeatures.count == 1)
        #expect(await h.computer.writes.isEmpty)
        #expect(h.store.signingGrantID == nil)
    }

    @Test(arguments: [false, true])
    func onlyThePermissionPageCanAnswer(malformed: Bool) async throws {
        let f = try BatchFixtures()
        var wire = try f.batch(f.pair())
        if malformed { wire["grant"] = ["records": NSNull()] }
        let h = try await setup(wire)
        #expect(h.store.canAnswer(h.shown))
        try #require(h.shown.inputsUnreadable == malformed)
        for option in h.shown.options {
            await h.store.tap(option, on: h.shown)
            await h.store.tap(option, on: h.shown)
        }
        #expect(await h.computer.writes.isEmpty)
        guard malformed else { return }
        // One that the phone can't read is never allowed, and a no needs nothing of it.
        await h.store.approveGrant(h.shown)
        #expect(await h.computer.writes.isEmpty)
        await h.computer.scriptAnswer(try answerReply(wire, choice: "decline"))
        await h.store.declineGrant(h.shown)
        #expect(await h.checks.reasons.isEmpty)
        #expect(await h.computer.getFeatures.isEmpty)
        #expect(await h.computer.writes.map { $0["choiceId"] as? String } == ["decline"])
        #expect(h.store.localState(id: h.shown.id) == .answeredHere)
    }

    @Test func aBatchMarkerOnAHiddenGetIsNotNotFound() async throws {
        let f = try BatchFixtures()
        var wire = try f.batch(f.pair())
        let h = try await setup(wire, registered: false)
        wire["kind"] = RecoveryPasskeyPhoneCard.kind
        let marked = try JSONSerialization.data(withJSONObject: wire)
        wire["grant"] = nil
        let unmarked = try JSONSerialization.data(withJSONObject: wire)
        await h.computer.scriptGets([marked, unmarked])
        await #expect(throws: ElicitationDecodeError.self) { try await h.computer.elicitation(id: h.shown.elicitationID) }
        if CingulateClientFeatures.hiddenKinds.contains(RecoveryPasskeyPhoneCard.kind) {
            #expect(try await h.computer.elicitation(id: h.shown.elicitationID) == nil)
        }
    }

    @Test(arguments: [300_000, 300_001] as [Int64])
    func issuanceBoundAppliesToTheSecondRecord(offset: Int64) async throws {
        let f = try BatchFixtures()
        let wire = try f.batch([f.entry(1), f.entry(2, issuedAtMs: Self.nowMs + offset)])
        let h = try await setup(wire)
        try #require(h.shown.permissionCard != nil)
        try await queueApproval(wire, in: h)
        await h.store.approveGrant(h.shown)
        let allowed = offset == 300_000
        #expect(await h.checks.reasons.count == (allowed ? 1 : 0))
        #expect(await h.computer.getFeatures.count == (allowed ? 2 : 0))
        #expect(await h.computer.writes.count == (allowed ? 1 : 0))
    }

    @Test(arguments: ["changed", "list no longer taken", "expired", "withdrawn", "re-registered"])
    func changesDuringThePromptSendNothing(circumstance: String) async throws {
        let wire = try fiveRecords()
        let h = try await setup(wire)
        let prompt = BatchAnswerGate()
        await h.checks.hold(prompt, at: 1)
        try await queueApproval(wire, in: h)
        let attempt = Task { await h.store.approveGrant(h.shown) }
        let held = await eventually { await prompt.waiting }
        do {
            switch circumstance {
            case "changed":
                var changed = wire
                changed["expiresAtMs"] = try #require(h.shown.expiresAtMs) - 1
                let replacement = try Self.show(changed, in: h.store)
                try #require(replacement.permissionCard != nil && !h.shown.sameGrantStatement(as: replacement))
                try Self.show(wire, in: h.store) // Restoration must not revive the original check.
            case "list no longer taken":
                var changed = wire
                changed["signatureList"] = false
                let replacement = try Self.show(changed, in: h.store)
                #expect(h.shown.sameGrantStatement(as: replacement) && !h.shown.keepsGrantReviewOpen(with: replacement))
                try Self.show(wire, in: h.store)
            case "expired":
                h.clock.date = Date(timeIntervalSince1970: Double(try #require(h.shown.expiresAtMs)) / 1_000 + 1)
            case "withdrawn":
                h.store.apply(page: ElicitationListPage(records: [], unreadable: []), completedComputers: [0])
            default:
                let id = try #require(h.computer.computerID)
                let previous = try #require(h.registry.registration(computerID: id))
                h.registry.forgetAll()
                try await h.register()
                #expect(h.registry.registration(computerID: id) == previous)
            }
        } catch {
            await prompt.open()
            await attempt.value
            throw error
        }
        await prompt.open()
        await attempt.value
        try #require(held)
        #expect(await h.checks.reasons.count == 1)
        #expect(await h.computer.getFeatures.count == 1)
        #expect(await h.computer.writes.isEmpty)
        #expect(h.store.signingGrantID == nil)
    }

    @Test(arguments: ["session ended", "registration replaced", "reconnected", "no serial", "other computer", "console", "cancelled"])
    func queuedAnswerRequiresTheOriginalRegistrationAndReview(circumstance: String) async throws {
        let wire = try fiveRecords()
        let h = try await setup(wire)
        let write = BatchAnswerGate()
        let id = try #require(h.computer.computerID)
        let otherID = String(repeating: "02", count: 32)
        let other = BatchAnswerComputer(computerID: otherID, status: try Self.status(for: otherID))
        await h.registry.sessionReady(computerID: otherID, client: other)
        try #require(h.registry.registration(computerID: otherID) != nil)
        try await queueApproval(wire, in: h, beforeWrite: write)
        let attempt = Task { await h.store.approveGrant(h.shown) }
        let held = await eventually { await write.waiting }
        do {
            switch circumstance {
            case "session ended": h.registry.sessionEnded(computerID: id)
            case "registration replaced": try await h.register()
            case "reconnected": h.computer.publishSession(2)
            case "no serial": h.computer.publishSession(nil)
            case "other computer": h.registry.sessionEnded(computerID: otherID)
            case "console":
                var atConsole = wire
                atConsole["atConsole"] = "console"
                let current = try Self.show(atConsole, in: h.store)
                try #require(current.atConsole != nil && current.permissionCard != nil)
            default: attempt.cancel()
            }
        } catch {
            await write.open()
            await attempt.value
            throw error
        }
        await write.open()
        await attempt.value
        try #require(held)
        #expect(await h.checks.reasons.count == 1)
        #expect(await h.computer.getFeatures.count == 2)
        let untouched = circumstance == "other computer"
        #expect(await h.computer.writes.count == (untouched ? 1 : 0))
        #expect(await h.computer.vetoes == (untouched ? 0 : 1))
    }

    @Test func secondPermissionCanExpireAfterHandoffWhileTheAnswerIsQueued() async throws {
        let f = try BatchFixtures()
        let permissionExpiry = Self.nowMs + 1_500
        let wire = try f.batch([f.entry(1), f.entry(2) { $0["expires_at_ms"] = permissionExpiry }])
        let h = try await setup(wire)
        let records = try #require(h.shown.permissionCard).permissions.map(\.record)
        try #require(records[0].endsAtMs == nil && records[1].endsAtMs == permissionExpiry)
        try #require(records.allSatisfy { $0.deliverUntilMs > permissionExpiry } && f.deadline > permissionExpiry)
        let write = BatchAnswerGate()
        try await queueApproval(wire, in: h, beforeWrite: write)
        let attempt = Task { await h.store.approveGrant(h.shown) }
        let held = await eventually { await write.waiting }
        h.clock.advanceDispatch(by: .milliseconds(permissionExpiry - Self.nowMs))
        await write.open()
        await attempt.value
        try #require(held)
        #expect(await h.checks.reasons.count == 1)
        #expect(await h.computer.getFeatures.count == 2)
        #expect(await h.computer.vetoes == 1)
        #expect(await h.computer.writes.isEmpty)
    }

    @Test func cancellingAfterTheWriteDoesNotStopSettlement() async throws {
        let wire = try fiveRecords()
        let h = try await setup(wire)
        let reply = BatchAnswerGate()
        try await queueApproval(wire, in: h, afterWrite: reply)
        let attempt = Task { await h.store.approveGrant(h.shown) }
        let held = await eventually { await reply.waiting }
        #expect(await h.computer.writes.count == 1)
        attempt.cancel()
        await reply.open()
        await attempt.value
        try #require(held)
        #expect(h.store.localState(id: h.shown.id) == .answeredHere)
        #expect(await h.computer.writes.count == 1)
        #expect(await h.checks.reasons.count == 1)
    }

    private func answeredWire(_ wire: Object, choice: String) -> Object {
        var answered = wire
        answered["state"] = "answered"
        answered["answeredChoiceId"] = choice
        answered["answeredAtMs"] = Self.nowMs
        return answered
    }

    private func answerReply(_ wire: Object, choice: String, ok: Bool = true) throws -> Data {
        var reply: Object = ["ok": ok, "elicitation": answeredWire(wire, choice: choice)]
        if ok { reply["alreadyAnswered"] = false } else { reply["code"] = "conflict" }
        return try JSONSerialization.data(withJSONObject: reply)
    }

    private func reversedBatch(_ wire: Object) throws -> Object {
        var changed = wire
        var grant = try #require(changed["grant"] as? Object)
        let records = try #require(grant["records"] as? [Object])
        grant["records"] = Array(records.reversed())
        changed["grant"] = grant
        return changed
    }

    private func queueDecline(_ wire: Object, in h: Harness, answer: Data, afterWrite: BatchAnswerGate? = nil) async throws {
        await h.computer.scriptGets([try JSONSerialization.data(withJSONObject: wire)])
        await h.computer.scriptAnswer(answer, afterWrite: afterWrite)
    }

    @Test func declineDoesNotNeedRegistrationAndSendsExactFields() async throws {
        let f = try BatchFixtures()
        let wire = try f.batch(f.pair())
        let h = try await setup(wire, registered: false)
        try await queueDecline(wire, in: h, answer: answerReply(wire, choice: "decline"))
        await h.store.declineGrant(h.shown)
        #expect(await h.checks.reasons.isEmpty)
        #expect(await h.computer.registrations == 0)
        #expect(await h.computer.getFeatures == [CingulateClientFeatures.declared])
        let writes = await h.computer.writes
        try #require(writes.count == 1)
        #expect(Set(writes[0].keys) == ["choiceId", "elicitationId", "clientFeatures"])
        #expect(writes[0]["choiceId"] as? String == "decline")
        #expect(writes[0]["elicitationId"] as? String == h.shown.elicitationID)
        #expect(writes[0]["clientFeatures"] as? [String] == ConsentFixture.answerFeatures(
            GrantAnswer.features))
        #expect(writes[0]["grantSignatures"] == nil && writes[0]["grantListSignature"] == nil)
        #expect(h.store.localState(id: h.shown.id) == .answeredHere)
    }

    /// The card as the person meets it: its two buttons, not the store's methods.
    @Test(arguments: [true, false])
    func theCardsButtonsAnswerForEveryRecordAtOnce(approving: Bool) async throws {
        let wire = try fiveRecords()
        let h = try await setup(wire)
        if approving { try await queueApproval(wire, in: h) }
        else { try await queueDecline(wire, in: h, answer: answerReply(wire, choice: "decline")) }
        let clock = h.clock
        let card = GrantCardBody(record: h.shown, store: h.store, computerName: "Studio", clock: { clock.date })
        let page = UIViewController()
        page.view.addSubview(card)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        try await AppearanceProbe.withWindow(in: scene, make: { page }) { window, _ in
            card.frame = window.bounds
            card.present(in: .foregroundActive)
            window.layoutIfNeeded()
            let review = try #require(card.subviews.compactMap { $0 as? GrantReviewView }.first)
            review.layoutIfNeeded()
            let buttons = buttons(in: review.choicesView)
            try #require(buttons.count == 2 && buttons.allSatisfy(\.isEnabled))
            #expect(buttons[0].accessibilityLabel?.hasPrefix("Keep all 5 permissions") == true)
            #expect(buttons[1].accessibilityLabel == "Decline")
            buttons[approving ? 0 : 1].sendActions(for: .touchUpInside)
            try #require(await eventually { h.store.localState(id: h.shown.id) == .answeredHere })
        }
        #expect(await h.checks.reasons.count == (approving ? 1 : 0))
        let writes = await h.computer.writes
        try #require(writes.count == 1)
        #expect(writes[0]["choiceId"] as? String == (approving ? "approve" : "decline"))
        #expect((writes[0]["grantListSignature"] != nil) == approving && writes[0]["grantSignatures"] == nil)
    }

    /// Only a plain `true` says that the computer takes one signature for the
    /// whole card. Without it nothing can be approved here, and Decline works.
    @Test(arguments: ["missing", "false", #""true""#, "1"])
    func withoutTheListThereIsNoAllow(flag: String) async throws {
        var wire = try fiveRecords()
        wire["signatureList"] = flag == "missing" ? nil
            : try JSONSerialization.jsonObject(with: Data(flag.utf8), options: .fragmentsAllowed)
        let h = try await setup(wire)
        try #require(h.shown.permissionCard != nil && !h.shown.signatureList)
        await h.store.approveGrant(h.shown)
        #expect(await h.checks.reasons.isEmpty)
        #expect(await h.computer.getFeatures.isEmpty)
        #expect(await h.computer.writes.isEmpty)

        try await queueDecline(wire, in: h, answer: answerReply(wire, choice: "decline"))
        let clock = h.clock
        let card = GrantCardBody(record: h.shown, store: h.store, computerName: "Studio", clock: { clock.date })
        let page = UIViewController()
        page.view.addSubview(card)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        try await AppearanceProbe.withWindow(in: scene, make: { page }) { window, _ in
            card.frame = window.bounds
            card.present(in: .foregroundActive)
            window.layoutIfNeeded()
            let review = try #require(card.subviews.compactMap { $0 as? GrantReviewView }.first)
            review.layoutIfNeeded()
            let buttons = buttons(in: review.choicesView)
            try #require(buttons.map(\.accessibilityLabel) == ["Decline"])
            #expect(Set(UIKitComparison.visibleTexts(in: review.statusView))
                == ["Update CortexKit on Studio to approve this here."])
            buttons[0].sendActions(for: .touchUpInside)
            try #require(await eventually { h.store.localState(id: h.shown.id) == .answeredHere })
        }
        #expect(await h.computer.writes.map { $0["choiceId"] as? String } == ["decline"])
        #expect(await h.checks.reasons.isEmpty)
    }

    private func buttons(in root: UIView) -> [AskPageButton] {
        root.subviews.flatMap { ($0 as? AskPageButton).map { [$0] } ?? buttons(in: $0) }
    }

    @Test func anExpiredIndividualPermissionDoesNotBlockDecline() async throws {
        let f = try BatchFixtures()
        let wire = try f.batch([f.entry(1), f.entry(2) { $0["expires_at_ms"] = Self.nowMs - 1 }])
        let h = try await setup(wire, registered: false)
        try #require(h.shown.permissionCard != nil)
        try await queueDecline(wire, in: h, answer: answerReply(wire, choice: "decline"))
        await h.store.declineGrant(h.shown)
        #expect(await h.checks.reasons.isEmpty)
        #expect(await h.computer.writes.count == 1)
        #expect(h.store.localState(id: h.shown.id) == .answeredHere)
    }

    @Test func theOuterDeadlineBlocksDecline() async throws {
        let f = try BatchFixtures()
        let h = try await setup(f.batch(f.pair()), registered: false)
        h.clock.date = Date(timeIntervalSince1970: Double(try #require(h.shown.expiresAtMs)) / 1_000)
        await h.store.declineGrant(h.shown)
        #expect(await h.computer.getFeatures.isEmpty)
        #expect(await h.computer.writes.isEmpty)
    }

    @Test(arguments: ["missing", "changed"])
    func aMissingOrChangedFreshBatchVetoesDecline(_ result: String) async throws {
        let f = try BatchFixtures()
        let wire = try f.batch(f.pair())
        let h = try await setup(wire, registered: false)
        let fresh = result == "changed" ? try JSONSerialization.data(withJSONObject: reversedBatch(wire)) : nil
        await h.computer.scriptGets([fresh])
        await h.computer.scriptAnswer(try answerReply(wire, choice: "decline"))
        await h.store.declineGrant(h.shown)
        #expect(await h.computer.getFeatures == [CingulateClientFeatures.declared])
        #expect(await h.computer.writes.isEmpty)
    }

    @Test(arguments: ["withdrawn", "changed"])
    func aDeclineReadCannotBeRevivedByRestoringTheOriginalCard(_ change: String) async throws {
        let f = try BatchFixtures()
        let wire = try f.batch(f.pair())
        let h = try await setup(wire, registered: false)
        let read = BatchAnswerGate()
        await h.computer.scriptGets([try JSONSerialization.data(withJSONObject: wire)])
        await h.computer.holdNextGet(on: read)
        await h.computer.scriptAnswer(try answerReply(wire, choice: "decline"))
        let attempt = Task { await h.store.declineGrant(h.shown) }
        let held = await eventually { await read.waiting }
        await h.store.approveGrant(h.shown)
        await h.store.declineGrant(h.shown)
        #expect(await h.computer.getFeatures.count == 1)
        if change == "withdrawn" {
            h.store.apply(page: ElicitationListPage(records: [], unreadable: []), completedComputers: [0])
        } else {
            try Self.show(reversedBatch(wire), in: h.store)
        }
        try Self.show(wire, in: h.store)
        await read.open()
        await attempt.value
        try #require(held)
        #expect(await h.computer.getFeatures.count == 1)
        #expect(await h.computer.writes.isEmpty)
        #expect(h.store.signingGrantID == nil)
    }

    @Test(arguments: ["choice", "order", "sequence"], ["timed out", "not found", "attempted choice", "other choice"])
    func anInconsistentBatchReceiptUsesOneFinalReadback(
        _ mismatch: String, _ readback: String
    ) async throws {
        let f = try BatchFixtures()
        let wire = try f.batch(f.pair())
        let h = try await setup(wire, registered: false)
        let returned: Object
        switch mismatch {
        case "choice": returned = wire
        case "order": returned = try reversedBatch(wire)
        default: returned = try f.batch([f.entry(1), f.entry(3)])
        }
        try await queueDecline(
            wire, in: h, answer: answerReply(returned, choice: mismatch == "choice" ? "approve" : "decline"))
        switch readback {
        case "timed out": await h.computer.scriptGet(.timedOut)
        case "not found": await h.computer.scriptGets([nil])
        case "attempted choice":
            await h.computer.scriptGets([try JSONSerialization.data(withJSONObject: answeredWire(wire, choice: "decline"))])
        default:
            await h.computer.scriptGets([try JSONSerialization.data(withJSONObject: answeredWire(wire, choice: "approve"))])
        }
        await h.store.declineGrant(h.shown)
        let expected: ElicitationLocalState = switch readback {
        case "timed out": .settling
        case "not found": .gone
        case "attempted choice": .answeredHere
        default: .alreadySettled
        }
        #expect(h.store.localState(id: h.shown.id) == expected)
        #expect(h.store.canAnswer(h.shown) == false)
        if readback == "timed out" {
            #expect(h.store.failure?.text == "This request is unavailable. Its answer could not be confirmed. Open it again to check.")
        }
        #expect(await h.computer.writes.count == 1)
        #expect(await h.computer.getFeatures.count == 2)
    }

    @Test func aConflictForTheSameSettledBatchNeedsNoReadback() async throws {
        let f = try BatchFixtures()
        let wire = try f.batch(f.pair())
        let h = try await setup(wire, registered: false)
        try await queueDecline(wire, in: h, answer: answerReply(wire, choice: "decline", ok: false))
        await h.store.declineGrant(h.shown)
        #expect(h.store.localState(id: h.shown.id) == .alreadySettled)
        #expect(h.store.failure == nil)
        #expect(await h.computer.writes.count == 1)
        #expect(await h.computer.getFeatures.count == 1)
    }

    @Test func aRecordedLostReplySettlesWithoutAnotherAnswerOrRead() async throws {
        let f = try BatchFixtures()
        let wire = try f.batch(f.pair())
        let h = try await setup(wire, registered: false)
        await h.computer.scriptGets([try JSONSerialization.data(withJSONObject: wire)])
        await h.computer.loseAnswer(effect: "batch-answer")
        await h.computer.scriptSettlement(.body(try answerReply(wire, choice: "decline")))
        await h.store.declineGrant(h.shown)
        await h.store.resolveAwaitedAnswer(id: h.shown.id)
        #expect(h.store.localState(id: h.shown.id) == .answeredHere)
        #expect(await h.computer.writes.count == 1)
        #expect(await h.computer.lookups == 1)
        #expect(await h.computer.getFeatures.count == 1)
    }

    @Test func aFinalDifferentPendingBatchReplacesTheAttemptedReview() async throws {
        let f = try BatchFixtures()
        let wire = try f.batch(f.pair())
        let replacement = try reversedBatch(wire)
        let h = try await setup(wire, registered: false)
        try await queueDecline(wire, in: h, answer: answerReply(wire, choice: "approve"))
        await h.computer.scriptGets([try JSONSerialization.data(withJSONObject: replacement)])
        await h.store.declineGrant(h.shown)
        let current = try #require(h.store.records[h.shown.id])
        #expect(current.permissionCard != nil)
        #expect(!h.shown.sameGrantStatement(as: current))
        #expect(h.store.pending == [current])
        #expect(h.store.canAnswer(current))
        #expect(h.store.localState(id: h.shown.id) == .none)
        #expect(h.store.failure?.text == "Review this request again. The previous answer couldn't be confirmed.")
        #expect(await h.computer.writes.count == 1)
    }

    @Test func aLateFinalReceiptStoresTheHeldReplacementWithoutCreditingIt() async throws {
        let f = try BatchFixtures()
        let wire = try f.batch(f.pair())
        let replacement = try reversedBatch(wire)
        let h = try await setup(wire, registered: false)
        let reply = BatchAnswerGate()
        try await queueDecline(wire, in: h, answer: answerReply(wire, choice: "decline"), afterWrite: reply)
        await h.computer.scriptGets([try JSONSerialization.data(withJSONObject: replacement)])
        let attempt = Task { await h.store.declineGrant(h.shown) }
        let held = await eventually { await reply.waiting }
        let pending = try Self.show(replacement, in: h.store)
        await reply.open()
        await attempt.value
        try #require(held)
        #expect(h.store.records[h.shown.id] == pending)
        #expect(h.store.pending == [pending])
        #expect(h.store.localState(id: h.shown.id) == .none)
        #expect(h.store.canAnswer(pending))
        #expect(h.store.failure?.text == "Review this request again. The previous answer couldn't be confirmed.")
        #expect(await h.computer.writes.count == 1)
    }
    @Test func anUnresolvedLostAnswerKeepsTheReplacementAndBarsBothBatchEntries() async throws {
        let f = try BatchFixtures()
        let wire = try f.batch(f.pair())
        let replacement = try reversedBatch(wire)
        let h = try await setup(wire, registered: false)
        let reply = BatchAnswerGate()
        await h.computer.scriptGets([
            try JSONSerialization.data(withJSONObject: wire),
            try JSONSerialization.data(withJSONObject: replacement),
        ])
        await h.computer.loseAnswer(effect: "batch-answer", afterWrite: reply)
        await h.computer.scriptSettlement(.timedOut)
        let attempt = Task { await h.store.declineGrant(h.shown) }
        let held = await eventually { await reply.waiting }
        let pending = try Self.show(replacement, in: h.store)
        await reply.open()
        await attempt.value
        try #require(held)
        #expect(h.store.records[h.shown.id] == pending)
        #expect(pending.isPending)
        #expect(h.store.localState(id: h.shown.id) == .settling)
        #expect(h.store.failure == nil)
        #expect(!h.store.canAnswer(pending))
        #expect(await h.computer.writes.count == 1)
        #expect(await h.computer.lookups == 1)
        #expect(await h.computer.getFeatures.count == 2)
        await h.store.approveGrant(pending)
        await h.store.declineGrant(pending)
        #expect(await h.computer.writes.count == 1)
        #expect(await h.computer.lookups == 1)
        #expect(await h.computer.getFeatures.count == 2)
    }

    @Test(arguments: ["answered A", "not found", "error"], [true, false])
    func aSupersededAnswerReadbackCannotDisturbTheHeldReplacement(
        _ result: String, _ final: Bool
    ) async throws {
        let f = try BatchFixtures()
        let wire = try f.batch(f.pair())
        let replacement = try reversedBatch(wire)
        let h = try await setup(wire, registered: false)
        let reply = BatchAnswerGate()
        await h.computer.scriptGets([try JSONSerialization.data(withJSONObject: wire)])
        switch result {
        case "answered A":
            await h.computer.scriptGets([try JSONSerialization.data(withJSONObject: answeredWire(wire, choice: "decline"))])
        case "not found": await h.computer.scriptGets([nil])
        default: await h.computer.scriptGet(.timedOut)
        }
        await h.computer.loseAnswer(effect: final ? nil : "batch-answer", afterWrite: reply)
        if !final { await h.computer.scriptSettlement(.timedOut) }
        let attempt = Task { await h.store.declineGrant(h.shown) }
        let held = await eventually { await reply.waiting }
        let pending = try Self.show(replacement, in: h.store)
        await reply.open()
        await attempt.value
        try #require(held)
        #expect(h.store.records[h.shown.id] == pending)
        #expect(h.store.localState(id: h.shown.id) == (final ? .none : .settling))
        #expect(h.store.canAnswer(pending) == final)
        #expect(h.store.failure == nil)
        if final { #expect(h.store.pending == [pending]) }
        #expect(await h.computer.writes.count == 1)
        #expect(await h.computer.getFeatures.count == 2)
    }

    @Test(arguments: [true, false])
    func aSupersededReadErrorCannotDisturbTheHeldReplacement(_ final: Bool) async throws {
        let f = try BatchFixtures()
        let wire = try f.batch(f.pair())
        let replacement = try reversedBatch(wire)
        let h = try await setup(wire, registered: false)
        let reply = BatchAnswerGate()
        let read = BatchAnswerGate()
        await h.computer.scriptGets([
            try JSONSerialization.data(withJSONObject: wire),
            try JSONSerialization.data(withJSONObject: wire),
        ])
        await h.computer.loseAnswer(effect: final ? nil : "batch-answer", afterWrite: reply)
        if !final { await h.computer.scriptSettlement(.timedOut) }
        let attempt = Task { await h.store.declineGrant(h.shown) }
        let answerHeld = await eventually { await reply.waiting }
        await h.computer.holdNextGet(on: read)
        await reply.open()
        let readHeld = await eventually { await read.waiting }
        let pending = try Self.show(replacement, in: h.store)
        await read.open()
        await attempt.value
        try #require(answerHeld && readHeld)
        #expect(h.store.records[h.shown.id] == pending)
        #expect(h.store.localState(id: h.shown.id) == (final ? .none : .settling))
        #expect(h.store.canAnswer(pending) == final)
        #expect(h.store.failure == nil)
        if final { #expect(h.store.pending == [pending]) }
        #expect(await h.computer.writes.count == 1)
    }

    @Test(arguments: [true, false])
    func aLateOutcomeLookupCannotDisturbTheHeldReplacement(_ final: Bool) async throws {
        let f = try BatchFixtures()
        let wire = try f.batch(f.pair())
        let replacement = try reversedBatch(wire)
        let h = try await setup(wire, registered: false)
        let lookup = BatchAnswerGate()
        await h.computer.scriptGets([
            try JSONSerialization.data(withJSONObject: wire),
            try JSONSerialization.data(withJSONObject: answeredWire(wire, choice: "decline")),
        ])
        await h.computer.loseAnswer(effect: "batch-answer")
        await h.computer.scriptSettlement(final ? .indeterminate : .timedOut, on: lookup)
        let attempt = Task { await h.store.declineGrant(h.shown) }
        let held = await eventually { await lookup.waiting }
        let pending = try Self.show(replacement, in: h.store)
        await lookup.open()
        await attempt.value
        try #require(held)
        #expect(h.store.records[h.shown.id] == pending)
        #expect(h.store.localState(id: h.shown.id) == (final ? .none : .settling))
        #expect(h.store.canAnswer(pending) == final)
        #expect(h.store.failure == nil)
        if final { #expect(h.store.pending == [pending]) }
        #expect(await h.computer.writes.count == 1)
        #expect(await h.computer.lookups == 1)
    }

    @Test(arguments: [true, false])
    func aDeadlineOnlyReplacementSurvivesTheOlderSettledReadback(_ final: Bool) async throws {
        let f = try BatchFixtures()
        let wire = try f.batch(f.pair())
        var replacement = wire
        replacement["expiresAtMs"] = f.deadline - 1
        let h = try await setup(wire, registered: false)
        let reply = BatchAnswerGate()
        await h.computer.scriptGets([
            try JSONSerialization.data(withJSONObject: wire),
            try JSONSerialization.data(withJSONObject: answeredWire(wire, choice: "decline")),
        ])
        await h.computer.loseAnswer(effect: final ? nil : "batch-answer", afterWrite: reply)
        if !final { await h.computer.scriptSettlement(.timedOut) }
        let attempt = Task { await h.store.declineGrant(h.shown) }
        let held = await eventually { await reply.waiting }
        let pending = try Self.show(replacement, in: h.store)
        try #require(h.shown.permissionCard?.permissions == pending.permissionCard?.permissions)
        try #require(!h.shown.sameGrantStatement(as: pending))
        await reply.open()
        await attempt.value
        try #require(held)
        #expect(h.store.records[h.shown.id] == pending)
        #expect(h.store.localState(id: h.shown.id) == (final ? .none : .settling))
        #expect(h.store.canAnswer(pending) == final)
        #expect(h.store.failure == nil)
        if final { #expect(h.store.pending == [pending]) }
        #expect(await h.computer.writes.count == 1)
    }
    @Test(arguments: ["refused", "not sent"])
    func aLateFinalTransportVerdictDoesNotWarnOnTheReplacement(_ verdict: String) async throws {
        let f = try BatchFixtures()
        let wire = try f.batch(f.pair())
        let replacement = try reversedBatch(wire)
        let h = try await setup(wire, registered: false)
        let lookup = BatchAnswerGate()
        await h.computer.scriptGets([try JSONSerialization.data(withJSONObject: wire)])
        await h.computer.loseAnswer(effect: "batch-answer")
        await h.computer.scriptSettlement(verdict == "refused" ? .refused("consent_unavailable") : .notSent, on: lookup)
        let attempt = Task { await h.store.declineGrant(h.shown) }
        let held = await eventually { await lookup.waiting }
        let pending = try Self.show(replacement, in: h.store)
        await lookup.open()
        await attempt.value
        try #require(held)
        #expect(h.store.records[h.shown.id] == pending)
        #expect(h.store.pending == [pending])
        #expect(h.store.localState(id: h.shown.id) == .none)
        #expect(h.store.canAnswer(pending))
        #expect(h.store.failure == nil)
        #expect(await h.computer.writes.count == 1)
        #expect(await h.computer.lookups == 1)
        #expect(await h.computer.getFeatures.count == 1)
    }
}
