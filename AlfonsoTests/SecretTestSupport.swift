import CryptoKit
import Foundation
import LocalAuthentication
import Security
import SubcFed
import Testing
@testable import Alfonso

/// A keychain held in memory, for tests.
final class InMemorySecretKeychain: SecretKeychain, @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String: Data] = [:]

    init() {}

    func read(service: String, account: String) throws(SecretFault) -> Data? {
        lock.lock()
        defer { lock.unlock() }
        return items["\(service)/\(account)"]
    }

    func addIfAbsent(_ data: Data, service: String, account: String) -> OSStatus {
        lock.lock()
        defer { lock.unlock() }
        let key = "\(service)/\(account)"
        guard items[key] == nil else { return errSecDuplicateItem }
        items[key] = data
        return errSecSuccess
    }

    /// Removes one item, so a test can stand for a phone that lost a key.
    func remove(service: String, account: String) {
        lock.lock()
        defer { lock.unlock() }
        items["\(service)/\(account)"] = nil
    }
}

/// The checks a test's signer would have asked the phone's owner for: one for
/// each signature made by itself, and one for all that share a context.
final class OwnerCheckLog: @unchecked Sendable {
    private let lock = NSLock()
    private var alone = 0
    private var shared: [ApprovalAuthenticationContext] = []

    func note(_ context: ApprovalAuthenticationContext?) {
        lock.withLock {
            guard let context else { alone += 1; return }
            if !shared.contains(where: { $0 === context }) { shared.append(context) }
        }
    }

    var asked: Int { lock.withLock { alone + shared.count } }

    /// Whether every shared check was ended, so no later signature can use it.
    var allEnded: Bool {
        lock.withLock { shared }.allSatisfy {
            var error: NSError?
            return !$0.value.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error)
                && error?.code == LAError.invalidContext.rawValue
        }
    }
}

/// A software approval key in place of the Secure Enclave, counting every
/// signature so a test can prove one was never asked for.
final class SoftwareApprovalKeyMaker: SecretApprovalKeyMaker, @unchecked Sendable {
    private let lock = NSLock()
    private var made = 0
    private var signed = 0
    private var reason: String?
    /// When set, making a key fails the way the enclave does on a simulator.
    var refusal: SecretSigningKeyState?
    /// When set, every signature fails this way (a cancelled Face ID).
    var signingRefusal: SecretSigningKeyState?
    var onSignature: (@Sendable () -> Void)?
    /// When set, signs with this key instead of the registered one.
    var strayKeySeed: Data?
    let ownerChecks = OwnerCheckLog()
    /// The seed every made key uses; the vault's vector seed by default, so a
    /// signature verifies under the vector's public key. Another one makes the next key another one.
    var seed: Data

    init(seed: Data = Data(repeating: 0x07, count: 32)) {
        self.seed = seed
    }

    var keysMade: Int { lock.withLock { made } }
    var signatures: Int { lock.withLock { signed } }
    var signingReason: String? { lock.withLock { reason } }

    func makeKey() throws(SecretFault) -> (keyData: Data, publicKey: Data) {
        if let refusal { throw .signingKeyUnavailable(refusal) }
        lock.withLock { made += 1 }
        let key = try SecretSoftwareSigner(seed: seed)
        return (seed, try key.publicKeyX963())
    }

    func signer(keyData: Data, publicKey: Data) -> any SecretApprovalSigner {
        CountingSigner(maker: self, seed: keyData)
    }

    fileprivate func noteSignature(reason: String, context: ApprovalAuthenticationContext? = nil) throws(SecretFault) {
        ownerChecks.note(context)
        if let signingRefusal { throw .signingKeyUnavailable(signingRefusal) }
        lock.withLock { signed += 1; self.reason = reason }
        onSignature?()
    }
}

private struct CountingSigner: ContextualApprovalSigner {
    let maker: SoftwareApprovalKeyMaker
    let seed: Data

    func publicKeyX963() throws(SecretFault) -> Data {
        try SecretSoftwareSigner(seed: seed).publicKeyX963()
    }

    func sign(_ bytes: Data, reason: String) async throws(SecretFault) -> Data {
        try maker.noteSignature(reason: reason)
        return try await SecretSoftwareSigner(seed: maker.strayKeySeed ?? seed).sign(bytes, reason: reason)
    }

    func sign(_ bytes: Data, context: ApprovalAuthenticationContext) async throws(SecretFault) -> Data {
        try maker.noteSignature(reason: context.value.localizedReason, context: context)
        return try await SecretSoftwareSigner(seed: seed).sign(bytes, reason: "")
    }
}

/// A computer's vault, scripted per operation, recording every request body
/// exactly as the phone handed it to the transport.
actor SecretFakeVault: ManagementClient {
    enum Reply: Sendable {
        /// The unwrapped `result` body.
        case body(String)
        /// A result-body refusal, `{error: {code, class}}`.
        case refusal(String, String)
        /// A transport error frame with a code and no class.
        case errorFrame(String)
        /// The transport can prove the write never left the phone.
        case notDispatched
        /// No answer: the reply was lost on the way back.
        case lost
        /// No answer for a long while, so a screen stays in its loading state.
        case hang
    }

    struct Call: Sendable, Equatable {
        let method: String
        let params: [String: String]
        var rules: [[String: String]]? = nil
        var origins: [String]? = nil
        var targets: [[String: String]]? = nil
        /// The call's `clientFeatures`, when it named a list of strings.
        var clientFeatures: [String]? = nil
        /// Every parameter name the call carried, whatever its value's type.
        var keys: Set<String> = []
    }

    static let memberID = "fed-computer:22222222222222222222222222222222"

    private(set) var calls: [Call] = []
    private var scripted: [String: [Reply]] = [:]
    /// The answer once a method's script runs out.
    private var standing: [String: Reply] = [
        "secret.phone_keys_register": .body(#"{"status":"stored"}"#),
        "secret.deposit_keys": .body(
            #"{"member_id":"fed-computer:22222222222222222222222222222222","keys":[{"state":"current","key_id":"0123456789abcdef","pub":"57db4b359f23ae5e146e4e2512056704722506348c150c14753d0c933d04d421"}]}"#),
        "secret.list": .body(#"{"secrets":[]}"#),
        "secret.deposit": .body(#"{"status":"stored","incarnation":"0123456789abcdef0123456789abcdef"}"#),
        "secret.revoke_grant": .body(#"{"outcome":"revoked"}"#),
    ]
    var offered = true
    /// Operations missing from the computer's list although `offered` is true.
    private var withheld: Set<String> = []
    /// What the vault module says that it can do beyond its operations.
    private var provided: Set<String> = []

    /// When true, every tracked call is given a new effect id, as SubcFed
    /// gives a mutation one; otherwise tracked calls carry none.
    private(set) var tracksEffects = false
    private var effectCount = 0
    /// The recorded outcome each effect id reads back as.
    private var settledOutcomes: [String: Settled] = [:]
    /// Every effect id whose outcome was asked for, in order.
    private(set) var settledLookups: [String] = []

    /// What `settledOutcome` gives back for one effect id.
    enum Settled: Sendable {
        /// The recorded result body.
        case body(String)
        /// A recorded refusal sent as a module error frame.
        case moduleError(String)
        /// Reconciliation proved the call never reached the computer.
        case notSent
        /// Reconciliation could only conclude the call may have arrived.
        case indeterminate
        /// The lookup itself failed.
        case lookupFailed(FedSettledOutcomeError)
    }

    func setTracksEffects(_ value: Bool) { tracksEffects = value }

    /// Answers `settledOutcome` for `effect` with `outcome`.
    func settle(_ effect: String, _ outcome: Settled) { settledOutcomes[effect] = outcome }

    func callTracked(method: String, params: [String: any Sendable]) async throws -> ManagementTrackedReply {
        var effect: String?
        if tracksEffects {
            effectCount += 1
            effect = "fedeffect1:\(effectCount):test"
        }
        do {
            return ManagementTrackedReply(body: try await call(method: method, params: params), effect: effect)
        } catch {
            throw ManagementTrackedCallError(effect: effect, underlying: error)
        }
    }

    private var beforeTrackedWrite: (@Sendable () -> Void)?

    func setBeforeTrackedWrite(_ work: @escaping @Sendable () -> Void) { beforeTrackedWrite = work }

    func callTracked(
        method: String, params: [String: any Sendable], dispatchAllowed: (@Sendable () -> Bool)?
    ) async throws -> ManagementTrackedReply {
        beforeTrackedWrite?()
        guard dispatchAllowed?() != false else {
            throw ManagementTrackedCallError(effect: nil, underlying: UndispatchedCallError(ManagementDispatchVeto()))
        }
        return try await callTracked(method: method, params: params)
    }

    func settledOutcome(ofEffect effect: String, method: String, timeout: Duration) async throws -> Data {
        settledLookups.append(effect)
        switch settledOutcomes[effect] ?? .lookupFailed(.unknownEffect) {
        case let .body(text): return Data(text.utf8)
        case let .moduleError(code):
            throw FedManagementClient.moduleSource(for: method).attributing(FedFailure.moduleError(code: code))
        case .notSent: throw FedFailure.mutationNotSent(code: "not_sent")
        case .indeterminate: throw FedFailure.indeterminateMutation
        case let .lookupFailed(error): throw error
        }
    }

    nonisolated let computerID: String?
    /// The member id this computer's vault goes by. The vault's samples name
    /// made-up member ids that no real key hashes to, so the fake states its
    /// own rather than deriving it from `computerID` as a paired computer's
    /// client does (`SecretVaultMembers.memberID(computerID:)`).
    nonisolated let vaultMemberID: String?
    private let consentCards: [String: String]

    /// A computer whose vault is `memberID`, the samples' vault by default.
    init(computerID: String? = "computer-a", memberID: String? = SecretFakeVault.memberID,
         standingReplies: [String: Reply] = [:], consentCards: [String: String] = [:]) {
        self.computerID = computerID
        self.vaultMemberID = memberID
        self.consentCards = consentCards
        standing.merge(standingReplies) { _, override in override }
    }

    /// Answers the next calls of `method` with `replies`, in order.
    func script(_ method: FedOperation, _ replies: Reply...) {
        scripted[method.rawValue, default: []].append(contentsOf: replies)
    }

    /// Answers every later call of `method` with `reply`.
    func always(_ method: FedOperation, _ reply: Reply) {
        standing[method.rawValue] = reply
    }

    func setOffered(_ value: Bool) { offered = value }
    func withhold(_ method: FedOperation) { withheld.insert(method.rawValue) }
    func provide(_ capabilities: Set<String>) { provided = capabilities }

    func calls(_ method: FedOperation) -> [Call] {
        calls.filter { $0.method == method.rawValue }
    }

    private var catalogGate: SecretTestGate?
    private var callGates: [String: SecretTestGate] = [:]
    private var cancellationAware = Set<String>()

    func holdCatalog(on gate: SecretTestGate) { catalogGate = gate }
    func hold(_ method: FedOperation, on gate: SecretTestGate) { callGates[method.rawValue] = gate }
    func checkCancellationOnReply(_ method: FedOperation) { cancellationAware.insert(method.rawValue) }

    func isOperationAvailable(_ method: String) async -> Bool {
        await catalogGate?.wait()
        return offered && !withheld.contains(method)
    }

    func moduleProvides(_ capability: String, module: String) async -> Bool {
        module == SecretModule.moduleID && provided.contains(capability)
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        calls.append(Call(method: method, params: params.compactMapValues { $0 as? String },
                          rules: params["rules"] as? [[String: String]], origins: params["origins"] as? [String],
                          targets: params["targets"] as? [[String: String]],
                          clientFeatures: params["clientFeatures"] as? [String], keys: Set(params.keys)))
        await callGates[method]?.wait()
        if cancellationAware.contains(method) { try Task.checkCancellation() }
        let reply: Reply
        if var queue = scripted[method], !queue.isEmpty {
            reply = queue.removeFirst()
            scripted[method] = queue
        } else if method == FedOperation.consentGet.rawValue, let id = params["elicitationId"] as? String,
                  let card = consentCards[id] {
            reply = .body(card)
        } else if let standingReply = standing[method] {
            reply = standingReply
        } else {
            throw ManagementCallError(message: "\(method): not scripted")
        }
        switch reply {
        case let .body(text):
            return Data(text.utf8)
        case let .refusal(code, codeClass):
            return Data(#"{"error":{"code":"\#(code)","class":"\#(codeClass)"}}"#.utf8)
        case let .errorFrame(code):
            throw ManagementCallError(message: "\(method): \(code)", isPermanent: true, code: code,
                moduleSource: FedManagementClient.moduleSource(for: method))
        case .notDispatched:
            throw UndispatchedCallError(ManagementDispatchVeto())
        case .lost:
            throw ManagementCallError(message: "\(method): the connection closed")
        case .hang:
            try await Task.sleep(for: .seconds(60))
            throw ManagementCallError(message: "\(method): no answer")
        }
    }
}

/// Holds a fake operation until the test releases it, even if its caller cancels.
actor SecretTestGate {
    private var opened = false
    private var entered = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var entryWaiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        entered = true
        entryWaiters.forEach { $0.resume() }
        entryWaiters.removeAll()
        if !opened { await withCheckedContinuation { waiters.append($0) } }
    }

    func waitUntilEntered() async {
        if !entered { await withCheckedContinuation { entryWaiters.append($0) } }
    }

    func release() {
        opened = true
        waiters.forEach { $0.resume() }
        waiters.removeAll()
    }
}

/// A session over a fake vault, with keys held in memory.
struct SecretSessionFixture {
    let vault = SecretFakeVault()
    let keychain = InMemorySecretKeychain()
    let maker = SoftwareApprovalKeyMaker()
    /// A folder of its own for the journal of lost approvals. Every session
    /// opens a new journal over it, as the app does after a relaunch.
    let journalFolder = FileManager.default.temporaryDirectory
        .appendingPathComponent("secret-journal-\(UUID().uuidString)", isDirectory: true)
    var journal: SecretApprovalJournal { SecretApprovalJournal(folder: journalFolder) }
    /// The phone fingerprint the vault's vectors sign with.
    static let phoneFingerprint = "11111111111111111111111111111111"
    /// The moment the vectors' envelopes were issued.
    static let issuedAt = Date(timeIntervalSince1970: 1_700_000_000)

    var keyStore: SecretPhoneKeyStore { SecretPhoneKeyStore(keychain: keychain, maker: maker) }

    func session(
        fingerprint: String? = SecretSessionFixture.phoneFingerprint,
        depositIDs: [String] = ["01ARZ3NDEKTSV4RRFFQ69G5FAV", "01ARZ3NDEKTSV4RRFFQ69G5FAW"],
        over client: SecretFakeVault? = nil,
        pairedComputers: [PairedComputer] = []
    ) -> SecretVaultSession {
        let ids = IDQueue(depositIDs)
        return SecretVaultSession(
            client: client ?? vault, keyStore: keyStore, deviceFingerprint: { fingerprint }, journal: journal,
            clock: { SecretSessionFixture.issuedAt }, mintID: { ids.next() }, pairedComputers: { pairedComputers })
    }
}

/// Most tests delete a secret of the vault's own, named by its list entry.
extension SecretVaultSession {
    func proposeDelete(of entry: SecretListEntry) async throws(SecretCallFailure) -> SecretDeleteProposal {
        try await proposeDelete(of: .own(entry))
    }
}

extension SecretsViewModel {
    func reviewDelete(_ entry: SecretListEntry, on reviewed: SecretVaultSession?) async -> DeleteReview? {
        await reviewDelete(.own(entry), on: reviewed)
    }

    func delete(_ entry: SecretListEntry, on reviewed: SecretVaultSession?) async {
        await delete(.own(entry), on: reviewed)
    }
}

extension SecretDeleteProposal {
    /// The statement for a secret of the vault's own, or nil for another
    /// computer's password.
    var ownStatement: SecretDeleteStatement? {
        guard case let .own(_, statement) = subject else { return nil }
        return statement
    }
}

enum SignedAllowOptionVariant: String, CaseIterable {
    case noOptions, unknownGroup, danger, multipleOrdinaryGrants

    func apply(to card: inout [String: Any]) throws {
        var options = try #require(card["options"] as? [[String: Any]])
        let grant = try #require(options.firstIndex { $0["effect"] as? String == "grant" })
        switch self {
        case .noOptions: options = []
        case .unknownGroup: options[grant]["group"] = "future-group"
        case .danger: options[grant]["group"] = "danger"
        case .multipleOrdinaryGrants:
            options.append(["id": "another-grant", "effect": "grant", "label": "Another grant"])
        }
        card["options"] = options
    }
}

enum SignedApprovalSample: String, CaseIterable {
    case secretUse, flowSecrets

    func object() throws -> [String: Any] {
        switch self {
        case .secretUse: try SecretUseSamples.singleObject()
        case .flowSecrets: try FlowSecretsSamples.phoneObject()
        }
    }

    func grantedResults() throws -> String {
        var ids = [SecretUseSamples.firstID]
        if self == .flowSecrets { ids.append(FlowSecretsSamples.secondID) }
        let data = try JSONSerialization.data(withJSONObject: ["results": ids.map {
            ["request_id": $0, "outcome": "granted"]
        }])
        return String(decoding: data, as: UTF8.self)
    }

    @MainActor
    func allow(_ record: ElicitationRecord, in store: ElicitationStore) async {
        switch self {
        case .secretUse:
            let model = store.secretUseModel(for: record)
            model.chosenDuration = .hour
            await model.allow(record, store: store, computer: "Studio", now: SecretSessionFixture.issuedAt)
        case .flowSecrets:
            await store.flowSecretsModel(for: record)
                .allow(record, store: store, computer: "Studio", now: SecretSessionFixture.issuedAt)
        }
    }

    @MainActor
    func unconfirmed(_ record: ElicitationRecord, in store: ElicitationStore) -> SecretUnconfirmedApproval? {
        switch self {
        case .secretUse: store.secretUseModel(for: record).unconfirmed
        case .flowSecrets: store.flowSecretsModel(for: record).unconfirmed
        }
    }

    @MainActor
    func heldEnvelope(_ record: ElicitationRecord, in store: ElicitationStore) -> Data? {
        switch self {
        case .secretUse: store.secretUseModel(for: record).heldEnvelope
        case .flowSecrets: store.flowSecretsModel(for: record).heldEnvelope
        }
    }
}

extension SecretSessionFixture {
    @MainActor
    func expectSignedAllowRefused(_ record: ElicitationRecord, in store: ElicitationStore) async {
        // Recovery can submit a saved signed approval without a new Allow tap.
        let settled = await store.answerSecretUse(record, envelope: Data())
        #expect(!settled)
        #expect(store.canAnswer(record))
        #expect(store.pending.contains(record))
        #expect(maker.signatures == 0)
        let calls = await vault.calls
        #expect(calls.filter { $0.method.hasPrefix("secret.") }.count == 0)
        #expect(calls.filter { $0.method == FedOperation.consentAnswer.rawValue }.count == 0)
    }
}

extension SecretVaultMembers {
    /// One paired computer, at index 0, whose vault is the samples' vault
    /// (`SecretFakeVault.memberID`): what a store over one `SecretFakeVault`
    /// reads its cards against.
    static let oneFakeVault = SecretVaultMembers(memberIDs: [SecretFakeVault.memberID])
}

/// Hands out fixed ids in order, so a test knows the deposit id in advance.
final class IDQueue: @unchecked Sendable {
    private let lock = NSLock()
    private var ids: [String]
    init(_ ids: [String]) { self.ids = ids }
    func next() -> String {
        lock.withLock { ids.isEmpty ? "01ARZ3NDEKTSV4RRFFQ69G5FZZ" : ids.removeFirst() }
    }
}

/// The golden examples of the contract's §15, as JSON text, for comparing a
/// request body with what the vault's own tests pin.
enum SecretGolden {
    static func object(_ text: String) throws -> [String: String] {
        let parsed = try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        return try parsed.mapValues { try #require($0 as? String) }
    }

    static let registerRequest = #"{"deposit_pub":"5dfedd3b6bd47f6fa28ee15d969d5bb0ea53774d488bdaf9df1c6e0124b3ef22","approval_pub":"046b17d1f2e12c4247f8bce6e563a440f277037d812deb33a0f4a13945d898c2964fe342e2fe1a7f9b8ee7eb4a7c0f9e162bce33576b315ececbb6406837bf51f5"}"#
    static let depositAPIKeyRequest = #"{"deposit_id":"01ARZ3NDEKTSV4RRFFQ69G5FAV","member_id":"fed-computer:22222222222222222222222222222222","name":"key","kind":"agent_api_key","host":"x.test","path_prefix":"/repos/a","location":"header:X-Api-Key","enc_b64url":"AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA","ciphertext_b64url":"AA"}"#
    static let depositLoginRequest = #"{"deposit_id":"01ARZ3NDEKTSV4RRFFQ69G5FAW","member_id":"fed-computer:22222222222222222222222222222222","name":"login","kind":"site_login","origin":"https://x.test","enc_b64url":"AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA","ciphertext_b64url":"AA"}"#
    static let approveRequest = #"{"envelope_b64url":"eyJkZWNpc2lvbiI6ImFsbG93IiwiZGV2aWNlX2ZpbmdlcnByaW50IjoiMTExMTExMTExMTExMTExMTExMTExMTExMTExMTExMTEiLCJkdXJhdGlvbiI6ImhvdXIiLCJncmFudF9leHBpcmVzX2F0X21zIjoxNzAwMDAzNjAwMDAwLCJpc3N1ZWRfYXRfbXMiOjE3MDAwMDAwMDAwMDAsIml0ZW1zIjpbeyJyZXF1ZXN0X2lkIjoiMDFIRjdZQVQwMDAwMDAwMDAwMDAwMDAwMDEiLCJzdGF0ZW1lbnRfc2hhMjU2IjoiZGUzMTc0ZmViMTRjZjJlMjllYzczMDgwZGY3ODVlZTYxNTc0OWQ2MzhjYzgxYmVkOWFhZTQ4MDc5ZDBjYjgxYiJ9XSwidiI6ImNrLXNlY3JldC11c2UtZW52ZWxvcGUvdjEifQ","signature_b64url":"MEUCIQDKRJk3gvG7EYBPT0xIKvcZn5bmJpnOEmY3t5fkhlkPtAIgBxhQIWr_XOuoTrazb1NrM-ZJ4FLMQhENmjQPQyuSlZw","card_ref":"card-1"}"#
    static let deleteSignedRequest = #"{"envelope_b64url":"eyJkZWNpc2lvbiI6ImRlbGV0ZSIsImRldmljZV9maW5nZXJwcmludCI6IjExMTExMTExMTExMTExMTExMTExMTExMTExMTExMTExIiwiZHVyYXRpb24iOiJub25lIiwiZ3JhbnRfZXhwaXJlc19hdF9tcyI6MTcwMDAwMDYwMDAwMCwiaXNzdWVkX2F0X21zIjoxNzAwMDAwMDAwMDAwLCJpdGVtcyI6W3sicmVxdWVzdF9pZCI6IjAxSEY3WUFUMDAwMDAwMDAwMDAwMDAwMDAxIiwic3RhdGVtZW50X3NoYTI1NiI6ImRmNjVhZDhjZDYzYjVlYmVlODBkNTg3ZDMwNWM4ZTE5NjExMjFhMzY3MWYxZDY2NTg0MjQyNTJhZTdiZmE1ZjIifV0sInYiOiJjay1zZWNyZXQtdXNlLWVudmVsb3BlL3YxIn0","signature_b64url":"MEUCIDo_hfKhCP8-j278u87PM-UKFEFb_AoGvVbbrjXugL8YAiEA6rbPE4zDISfvxqLF96TioYQoQ__NMZZ3mLqxLZdJyoU"}"#
    static let deleteStatementResult = #"{"status":"approval_required","request_id":"01HF7YAT000000000000000001","statement_b64url":"eyJtZW1iZXJfaWQiOiJmZWQtY29tcHV0ZXI6MjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIiLCJyZXF1ZXN0X2V4cGlyZXNfYXRfbXMiOjE3MDAwMDA2MDAwMDAsInJlcXVlc3RfaWQiOiIwMUhGN1lBVDAwMDAwMDAwMDAwMDAwMDAwMSIsInNlY3JldCI6eyJpbmNhcm5hdGlvbiI6IjAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMTQ5Iiwia2luZCI6ImFnZW50X2FwaV9rZXkiLCJuYW1lIjoia2V5In0sInYiOiJjay1zZWNyZXQtZGVsZXRlLXN0YXRlbWVudC92MSJ9","expires_at_ms":1700000600000}"#
    static let listResult = #"{"secrets":[{"name":"key","kind":"agent_api_key","incarnation":"0123456789abcdef0123456789abcdef","state":"active","host":"x.test","path_prefix":"/repos/a","location":"header:X-Api-Key","grants":[{"grant_id":"01HF7YB0000000000000000001","scope":{"owner":"reserved:prefrontal","kind":"head","ref":"H"},"coverage":"scope","duration":"permanent","last_use_ms":1700000001000}]},{"name":"login","kind":"site_login","incarnation":"fedcba9876543210fedcba9876543210","state":"active","origin":"https://x.test","grants":[{"grant_id":"01HF7YB0000000000000000002","scope":{"owner":"reserved:prefrontal","kind":"worker","ref":"W"},"coverage":"scope","duration":"hour","expires_at_ms":1700003600000,"last_use_ms":1700000002000}]}]}"#
    static let depositKeysResult = #"{"member_id":"fed-computer:22222222222222222222222222222222","keys":[{"state":"current","key_id":"0123456789abcdef","pub":"57db4b359f23ae5e146e4e2512056704722506348c150c14753d0c933d04d421"}]}"#
    static let deleteResult = #"{"results":[{"request_id":"01HF7YAT000000000000000001","outcome":"granted"}]}"#
    static let approveResult = #"{"results":[{"request_id":"01HF7YAT000000000000000001","outcome":"granted"},{"request_id":"00000000000000000000000000","outcome":"refused","code":"approval_invalid"}]}"#

    /// The listed secret the golden delete statement names: incarnation
    /// `…0149`, as the delete statement's.
    static let deletableEntry = SecretListEntry(
        name: "key", kind: "agent_api_key", incarnation: "00000000000000000000000000000149",
        state: "active",
        scope: .apiKey(host: "x.test", pathPrefix: "/repos/a", location: "header:X-Api-Key"),
        grants: [])
}

/// Records the full production parameter object, including feature arrays, while
/// delegating scripted transport behavior and effect settlement to the shared fake.
actor VaultAccessTestClient: ManagementClient {
    let vault: SecretFakeVault
    nonisolated let computerID: String?
    nonisolated let vaultMemberID: String?
    private(set) var requests: [(String, Data)] = []

    init(_ vault: SecretFakeVault = SecretFakeVault()) {
        self.vault = vault
        computerID = vault.computerID
        vaultMemberID = vault.vaultMemberID
    }
    func isOperationAvailable(_ method: String) async -> Bool { await vault.isOperationAvailable(method) }
    func moduleProvides(_ capability: String, module: String) async -> Bool {
        await vault.moduleProvides(capability, module: module)
    }
    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        requests.append((method, try #require(SecretCanonicalJSON.encode(params))))
        return try await vault.call(method: method, params: params)
    }
    func callTracked(method: String, params: [String: any Sendable]) async throws -> ManagementTrackedReply {
        try await callTracked(method: method, params: params, dispatchAllowed: nil)
    }
    func callTracked(method: String, params: [String: any Sendable],
                     dispatchAllowed: (@Sendable () -> Bool)?) async throws -> ManagementTrackedReply {
        guard dispatchAllowed?() != false else {
            throw ManagementTrackedCallError(effect: nil, underlying: UndispatchedCallError(ManagementDispatchVeto()))
        }
        if method == FedOperation.consentAnswer.rawValue {
            let wire = try FedManagementClient.wireParams(params, harness: "unused", sessionID: "unused",
                                                          callerDirectory: "/unused", method: method)
            #expect(try wire == FedJSONObject.snapshot(params))
        }
        requests.append((method, try #require(SecretCanonicalJSON.encode(params))))
        return try await vault.callTracked(method: method, params: params)
    }
    func settledOutcome(ofEffect effect: String, method: String, timeout: Duration) async throws -> Data {
        try await vault.settledOutcome(ofEffect: effect, method: method, timeout: timeout)
    }
    func bodies(_ operation: FedOperation) -> [Data] { requests.filter { $0.0 == operation.rawValue }.map(\.1) }
}
