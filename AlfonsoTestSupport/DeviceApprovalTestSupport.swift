import CryptoKit
import Foundation
@testable import Alfonso
import SubcFed
import SubcFedTestSupport

/// The published device-approval vectors, read from their source path.
enum DeviceApprovalVectors {
    static let folder = TestFolders.fixtures
        .appendingPathComponent("device-approval-v1")

    static func data(_ name: String) throws -> Data {
        try Data(contentsOf: folder.appendingPathComponent(name))
    }

    static func phone() throws -> [String: Any] {
        try JSONSerialization.jsonObject(with: data("phone.json")) as? [String: Any] ?? [:]
    }

    /// A valid row of `phone.json` by name.
    static func phoneRow(_ name: String) throws -> [String: Any] {
        let rows = try phone()["valid"] as? [[String: Any]] ?? []
        guard let row = rows.first(where: { $0["name"] as? String == name }) else {
            throw VectorMissing(name: name)
        }
        return row
    }

    /// The challenge object of a valid `phone.json` row.
    static func challenge(_ name: String) throws -> [String: Any] {
        try phoneRow(name)["challenge"] as? [String: Any] ?? [:]
    }

    /// Every line of the notices file, decoded.
    static func notices() throws -> [[String: Any]] {
        let text = String(decoding: try data("device-approval-notices.jsonl"), as: UTF8.self)
        return try text.split(whereSeparator: \.isNewline).map {
            try JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] ?? [:]
        }
    }

    /// The signed frame payload of notice line `index`.
    static func noticePayload(_ index: Int) throws -> [String: Any] {
        let frame = try notices()[index]["frame"] as? [String: Any] ?? [:]
        return frame["payload"] as? [String: Any] ?? [:]
    }

    static func json(_ object: Any) throws -> Data {
        try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }

    struct VectorMissing: Error { let name: String }

    /// The pending rendezvous enrollment the notices file delivers, with its
    /// version set to the one the phone vectors' approval challenges name, so
    /// a challenge matches the card it was asked for.
    static func enrollmentView(version: String = "2", predecessor: Any = NSNull()) throws -> [String: Any] {
        var view = try noticePayload(0)["enrollment"] as? [String: Any] ?? [:]
        view["state_version"] = version
        view["predecessor"] = predecessor
        return view
    }

    /// The pending rendezvous removal from the notices file, with the version
    /// and target generation the phone vectors' removal challenges name.
    static func removalView() throws -> [String: Any] {
        var view = try noticePayload(2)["removal"] as? [String: Any] ?? [:]
        view["state_version"] = "2"
        view["target_approval_generation"] = "3"
        return view
    }

    /// The held merge from the notices file, with the secondary lifecycle
    /// generation the phone vectors' merge challenge names.
    static func mergeView() throws -> [String: Any] {
        var view = try noticePayload(4)["merge"] as? [String: Any] ?? [:]
        view["secondary_lifecycle_generation"] = "9007199254740991"
        return view
    }

    /// The challenge for removing the registering phone itself, and the text
    /// that phone has to sign for it.
    /// With `byDeviceKey` for a phone that has no action key: the account names none, and the text is that of a device.
    static func selfRemovalChallenge(byDeviceKey: Bool = false) -> (json: [String: String], transcript: String) {
        var fields: [String: String] = [
            "account": account, "lifecycle_generation": "0",
            "removal_id": "01ARZ3NDEKTSV4RRFFQ69G5FB1", "removal_version": "1", "kind": "revoke",
            "target_roster": "rendezvous", "target_device_id": registeringDeviceID, "target_approval_generation": "3",
            "target_approval_fingerprint": "8b5391699779104ad11d3b6f1eac7bd57ff27610650560a3177a3da8b9dc8dd9",
            "actor_roster": "rendezvous", "actor_device_id": registeringDeviceID, "actor_approval_generation": "3",
            "actor_key_id": byDeviceKey ? "-" : approverKeyID, "challenge_id": "01ARZ3NDEKTSV4RRFFQ69G5FAX",
            "nonce": "AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8", "expires_at_ms": "2000000000000",
        ]
        // The fields of the self-removal authorization the phone signs, in
        // signing order.
        let order = ["account", "lifecycle_generation", "removal_id", "removal_version", "kind", "target_roster",
                     "target_device_id", "target_approval_generation", "target_approval_fingerprint", "actor_roster",
                     "actor_device_id", "actor_approval_generation", "actor_key_id", "challenge_id", "nonce", "expires_at_ms"]
        let form = byDeviceKey ? "ck-device-removal-authorize-v1" : "ck-phone-device-removal-authorize-v1"
        let transcript = ([form, "account.cortexkit.io"] + order.map { fields[$0]! })
            .joined(separator: "|")
        fields["transcript"] = transcript
        fields["action"] = "authorize"
        fields["ed25519_pubkey_hex"] = "8139770ea87d175f56a35466c34c7ecccb8d8a91b4ee37a25df60f5b8fc9b394"
        fields["x25519_pubkey_hex"] = registeringDeviceID
        return (fields, transcript)
    }

    /// The phone that signs in the phone vectors: its rendezvous id and its
    /// registered action key id.
    static let approverDeviceID = "de9edb7d7b7dc1b4d35b61c2ece435373f8343c85b78674dadfc7e146f882b4f"
    static let approverKeyID = "01ARZ3NDEKTSV4RRFFQ69G5FAW"
    static let account = "01ARZ3NDEKTSV4RRFFQ69G5FAV"
    /// The registering phone in the R vectors.
    static let registeringDeviceID = "8520f0098930a754748b7ddcb43ef75a0dbf3a0d26381af4eba4a98eaa9b4e6a"

    /// The vectors' test-only P-256 action key (private scalar 7).
    static func actionKey() throws -> P256.Signing.PrivateKey {
        let scalar = (try phone()["test_only_p256_scalar"] as? String).flatMap { UInt8($0) } ?? 0
        return try P256.Signing.PrivateKey(rawRepresentation: Data(repeating: 0, count: 31) + [scalar])
    }

    /// The vectors' test-only Ed25519 companion key.
    static func companionKey() throws -> Curve25519.Signing.PrivateKey {
        let seed = try phone()["test_only_ed25519_seed_hex"] as? String ?? ""
        return try Curve25519.Signing.PrivateKey(rawRepresentation: HexEncoding.decode(seed) ?? Data())
    }
}

/// Counts what the software signer did, so tests can assert one prompt per
/// signature and that nothing was signed when it must not be.
final class SignerLog: @unchecked Sendable {
    private let lock = NSLock()
    private var _actionSignatures = 0
    private var _companionSignatures = 0
    private var _createdKeys = 0
    private var _restoredKeyData: [Data] = []
    private var _reasons: [String] = []
    private var _prompts: [String] = []
    private var _cancelledPrompts: Set<String> = []

    var actionSignatures: Int { lock.withLock { _actionSignatures } }
    var companionSignatures: Int { lock.withLock { _companionSignatures } }
    var createdKeys: Int { lock.withLock { _createdKeys } }
    var restoredKeyData: [Data] { lock.withLock { _restoredKeyData } }
    /// The prompts that ended in a signature.
    var reasons: [String] { lock.withLock { _reasons } }
    /// Every prompt, also a cancelled one.
    var prompts: [String] { lock.withLock { _prompts } }
    /// The prompts the person cancels.
    var cancelledPrompts: Set<String> {
        get { lock.withLock { _cancelledPrompts } }
        set { lock.withLock { _cancelledPrompts = newValue } }
    }

    func prompt(_ reason: String) throws {
        let cancelled = lock.withLock { _prompts.append(reason); return _cancelledPrompts.contains(reason) }
        if cancelled { throw CancellationError() }
    }
    func signedAction(reason: String) { lock.withLock { _actionSignatures += 1; _reasons.append(reason) } }
    func signedCompanion() { lock.withLock { _companionSignatures += 1 } }
    func createdKey() { lock.withLock { _createdKeys += 1 } }
    func restoredKey(data: Data) { lock.withLock { _restoredKeyData.append(data) } }
}

/// Signs with the vectors' software keys through SubcFed's own decision
/// builder, standing in for the Secure Enclave. Each action-key signature
/// is one user-presence prompt on a phone.
struct SoftwareDeviceApprovalSigner: DeviceApprovalSigning {
    let software: SubcFedTestSupport.SoftwareDeviceApprovalSigner
    let companionKeys: FedMemoryPrivateKeyStore
    let log: SignerLog
    var restorationError: DeviceApprovalError?

    static func vectors(log: SignerLog = SignerLog()) throws -> SoftwareDeviceApprovalSigner {
        try SoftwareDeviceApprovalSigner(
            software: SubcFedTestSupport.SoftwareDeviceApprovalSigner(
                rawRepresentation: DeviceApprovalVectors.actionKey().rawRepresentation),
            companionKeys: FedMemoryPrivateKeyStore(
                noisePrivateKey: Data(repeating: 3, count: 32),
                companionSigningPrivateKey: DeviceApprovalVectors.companionKey().rawRepresentation), log: log)
    }

    var publicKeyHex: String { software.actionKey.p256PublicKeyHex }

    func createActionKey() throws -> DeviceApprovalActionKey {
        log.createdKey()
        return software.actionKey
    }

    func restoreActionKey(dataRepresentation: Data) throws -> DeviceApprovalActionKey {
        log.restoredKey(data: dataRepresentation)
        if let restorationError { throw restorationError }
        return try SubcFedTestSupport.SoftwareDeviceApprovalSigner(rawRepresentation: dataRepresentation).actionKey
    }

    func sign(_ decision: DeviceApprovalDecision, actionKeyData: Data, reason: String) async throws
        -> DeviceApprovalDecisionRequest
    {
        let restored = try SubcFedTestSupport.SoftwareDeviceApprovalSigner(rawRepresentation: actionKeyData)
        try log.prompt(reason)
        log.signedAction(reason: reason)
        return try await restored.sign(decision, companionKeyStore: LoggedCompanionKeys(keys: companionKeys, log: log))
    }

    func sign(_ decision: DeviceApprovalDecision, actionKeyData: Data, check: DeviceApprovalCheck) async throws -> DeviceApprovalDecisionRequest {
        try await sign(decision, actionKeyData: actionKeyData, reason: "one look for several")
    }

    func signWithDeviceKey(_ decision: DeviceApprovalDecision, reason: String) async throws -> DeviceApprovalDecisionRequest {
        try log.prompt(reason)
        return try await DeviceApprovalRequests.sign(
            decision, credentials: DeviceApprovalSigningCredentials(companionKeyStore: LoggedCompanionKeys(keys: companionKeys, log: log)), reason: reason)
    }

    private struct LoggedCompanionKeys: FedPrivateKeyStore {
        let keys: FedMemoryPrivateKeyStore
        let log: SignerLog

        func staticPublicKey() async throws -> Data { try await keys.staticPublicKey() }
        func staticPrivateKey() async throws -> Data { try await keys.staticPrivateKey() }
        func companionSigningPrivateKey() async throws -> Data? {
            log.signedCompanion()
            return try await keys.companionSigningPrivateKey()
        }
    }
}

/// A stand-in for the rendezvous service's device-approval routes: records
/// every request exactly as sent and answers from a script.
actor FakeDeviceApprovalService: DeviceApprovalTransport {
    struct Request: Equatable, Sendable {
        let method: String
        let path: String
        let body: String?
        let bearer: String?
    }

    enum Reply: Sendable {
        case json(String, status: Int = 200)
        case failure(DeviceApprovalTransportError)
    }

    private(set) var requests: [Request] = []
    private var script: [String: [Reply]] = [:]
    private var replyGates: [String: SecretTestGate] = [:]

    func holdNextReply(_ method: String, _ path: String, on gate: SecretTestGate) {
        replyGates["\(method) \(path)"] = gate
    }

    /// Queues `reply` for the next `method path` request. Requests with
    /// nothing queued fail as not sent.
    func reply(_ method: String, _ path: String, _ reply: Reply) {
        script["\(method) \(path)", default: []].append(reply)
    }

    func reply(_ method: String, _ path: String, json object: Any, status: Int = 200) throws {
        let text = String(decoding: try DeviceApprovalVectors.json(object), as: UTF8.self)
        reply(method, path, .json(text, status: status))
    }

    func requests(to path: String) -> [Request] {
        requests.filter { $0.path == path }
    }

    func exchange(method: String, path: String, body: Data?, bearer: String?, provesAccountKey: Bool) async throws -> (body: Data, status: Int) {
        requests.append(Request(method: method, path: path, body: body.map { String(decoding: $0, as: UTF8.self) }, bearer: bearer))
        let key = "\(method) \(path)"
        guard var queue = script[key], !queue.isEmpty else { throw DeviceApprovalTransportError.notSent }
        let next = queue.removeFirst()
        script[key] = queue
        if let gate = replyGates.removeValue(forKey: key) { await gate.wait() }
        switch next {
        case let .json(text, status): return (Data(text.utf8), status)
        case let .failure(error): throw error
        }
    }
}

/// An action-key store in memory.
final class MemoryActionKeyStore: DeviceApprovalActionKeyStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var key: DeviceApprovalStoredActionKey?
    private(set) var saves = 0
    var failLoad = false
    var failSave = false
    var failDelete = false

    init(_ key: DeviceApprovalStoredActionKey? = nil) { self.key = key }

    func load() throws -> DeviceApprovalStoredActionKey? {
        try lock.withLock {
            if failLoad { throw DeviceApprovalActionKeyStoreError.unreadable }
            return key
        }
    }
    func save(_ key: DeviceApprovalStoredActionKey) throws {
        try lock.withLock {
            if failSave { throw DeviceApprovalActionKeyStoreError.unreadable }
            self.key = key
            saves += 1
        }
    }
    func delete() throws {
        try lock.withLock {
            if failDelete { throw DeviceApprovalActionKeyStoreError.unreadable }
            key = nil
        }
    }
}

@MainActor
enum DeviceApprovalHarness {
    /// A center over the fake service, the software signer and in-memory
    /// stores, acting as the vectors' approving phone.
    static func center(
        service: FakeDeviceApprovalService,
        signer: SoftwareDeviceApprovalSigner,
        keys: MemoryActionKeyStore = registeredKeys(),
        model: DeviceApprovalModel = DeviceApprovalModel(),
        deviceID: String = DeviceApprovalVectors.approverDeviceID,
        control: DeviceApprovalControlState = DeviceApprovalControlState(capabilities: nil, noticesHandled: false),
        interactions: AgentInteractions = AgentInteractions(deleteAll: {}),
        confirmsRemoval: Bool = false,
        leaveAccount: @escaping @Sendable () async -> Void = {},
        knowsAddedComputers: @escaping @MainActor () -> Bool = { false },
        forgetTapKey: @escaping @MainActor () -> Void = {}
    ) -> DeviceApprovalCenter {
        DeviceApprovalCenter(
            model: model,
            calls: DeviceApprovalCalls(transport: service, bearer: { "device-token" }),
            signer: signer, keys: keys,
             identity: { DeviceApprovalIdentity(account: DeviceApprovalVectors.account, deviceID: deviceID) },
            interactions: interactions,
            confirmsRemoval: { confirmsRemoval },
            leaveAccount: leaveAccount,
            knowsAddedComputers: knowsAddedComputers,
            forgetTapKey: forgetTapKey,
            connectControl: { control })
    }

    static func registeredKeys() -> MemoryActionKeyStore {
        MemoryActionKeyStore(DeviceApprovalStoredActionKey(
            keyData: Data(repeating: 0, count: 31) + Data([7]),
            publicKeyHex: "048e533b6fa0bf7b4625bb30667c01fb607ef9f8b8a80fef5b300628703187b2a373eb1dbde03318366d069f83a6f5900053c73633cb041b21c55e1a86c1f400b4",
            phoneKeyID: DeviceApprovalVectors.approverKeyID))
    }

    static func enrollmentCard(_ view: [String: Any], model: DeviceApprovalModel) throws -> DeviceApprovalEnrollmentCard {
        model.replaceEnrollments([try DeviceApprovalEnrollmentView(json: DeviceApprovalVectors.json(view))])
        guard let card = model.enrollments.first else { throw DeviceApprovalVectors.VectorMissing(name: "card") }
        return card
    }
}
