import CryptoKit
import Foundation
import Security
import SubcFed
import Testing
@testable import Alfonso

/// The tap key's statement and Callosum's replies, written from the contract's
/// text with fixed software keys. Everything another set of samples would
/// replace is here.
@MainActor
enum TapKeySamples {
    /// The first key that `SoftwareTapKeyMaker` makes.
    static let seed = Data(repeating: 0x21, count: 32)
    static let publicKey =
        "BEYtuhrk_BqWi02s8gzdbb4frjSqlxUUpj00BcPRz9ODtYu7CMEzg0KMWFPHHEyFHhNLBWgh5Gj-Cpd6v0MT3eE"
    static let fingerprint = "bda0d9c448579dfbc45eeaaa0907d682b915f7831366128abe7173d4d1baad55"
    /// The consent samples' key.
    static let approvalFingerprint = "d12fb2a6953f71ca1db2bb3853709e1afa1835b83c0dd113b64eeadeddeb4913"
    static let statement = #"{"approval_key_fingerprint":"d12fb2a6953f71ca1db2bb3853709e1afa1835b83c0dd113b64eeadeddeb4913","#
        + #""tap_public_key_b64url":"BEYtuhrk_BqWi02s8gzdbb4frjSqlxUUpj00BcPRz9ODtYu7CMEzg0KMWFPHHEyFHhNLBWgh5Gj-Cpd6v0MT3eE","#
        + #""v":"ck-tap-key/v1"}"#

    static func object(_ state: String, fingerprint: String? = TapKeySamples.fingerprint) throws -> [String: Any] {
        let facts = try ConfigConsentKeyTestsHelpers.facts("status_registered")
        var reply: [String: Any] = ["state": state, "computer": facts.computer,
                                    "device_fingerprint": facts.deviceFingerprint, "pairing_id": facts.pairingID]
        if state != "none" { reply["fingerprint"] = fingerprint }
        return reply
    }

    static func reply(_ state: String, fingerprint: String = TapKeySamples.fingerprint) throws -> ConfigConsentClient.Reply {
        .body(ConfigConsentSamples.bare(try object(state, fingerprint: fingerprint)))
    }
}

/// Software tap keys, another one each time, in place of the Secure Enclave.
final class SoftwareTapKeyMaker: TapKeyMaker, @unchecked Sendable {
    private let lock = NSLock()
    private let firstSeed: UInt8
    private var made = 0
    private var opens = true
    private var refusal: SecretSigningKeyState?

    init(firstSeed: UInt8 = TapKeySamples.seedByte) { self.firstSeed = firstSeed }

    var keysMade: Int { lock.withLock { made } }
    func refuse(_ state: SecretSigningKeyState) { lock.withLock { refusal = state } }
    /// Whether stored bytes open to a key, as an enclave sometimes won't.
    func setOpens(_ value: Bool) { lock.withLock { opens = value } }

    func makeKey() throws(SecretFault) -> (keyData: Data, publicKey: Data) {
        if let refusal = lock.withLock({ refusal }) { throw .signingKeyUnavailable(refusal) }
        let seed = lock.withLock {
            made += 1
            return Data(repeating: firstSeed + UInt8(made - 1), count: 32)
        }
        return (seed, try SecretSoftwareSigner(seed: seed).publicKeyX963())
    }

    func publicKey(keyData: Data) -> Data? { lock.withLock { opens } ? softwarePublicKey(keyData) : nil }

    func sign(_ bytes: Data, keyData: Data) throws(SecretFault) -> Data {
        do { return try P256.Signing.PrivateKey(rawRepresentation: keyData).signature(for: bytes).derRepresentation }
        catch { throw .signingKeyUnavailable(.corruptStoredKey) }
    }
}

extension TapKeySamples {
    nonisolated static let seedByte: UInt8 = 0x21
}

/// One phone: the production stores and registries over a keychain in memory,
/// with software keys.
@MainActor
final class TapPhone {
    let keychain = FakeKeychain()
    let approvalMaker: SoftwareApprovalKeyMaker
    let tapMaker: SoftwareTapKeyMaker
    let approvalKeys: ConfigConsentKeyStore
    let tapStore: TapKeyStore
    let registry: ConfigConsentKeyRegistry
    let log: ConnectionLog
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)

    var tap: TapKeyRegistry { registry.tapKeys! }
    static let computer = ConfigConsentKeyTestsHelpers.computer

    init(enabled: Bool = true, tapSeed: UInt8 = TapKeySamples.seedByte) throws {
        tapMaker = SoftwareTapKeyMaker(firstSeed: tapSeed)
        approvalMaker = SoftwareApprovalKeyMaker(seed: try ConfigConsentSamples.testKeySeed())
        let appKeychain = ConfigConsentKeychain(calls: keychain)
        let production = ConfigConsentKeyStore.using(appKeychain)
        approvalKeys = ConfigConsentKeyStore(
            keychain: production.keychain, maker: approvalMaker, derivePublicKey: softwarePublicKey,
            deleteStored: production.deleteStored, deleteTapKey: production.deleteTapKey)
        let tapProduction = TapKeyStore.using(appKeychain)
        tapStore = TapKeyStore(keychain: tapProduction.keychain, maker: tapMaker, approvalKeys: approvalKeys,
                               deleteStored: tapProduction.deleteStored)
        log = ConnectionLog(process: .app, container: { [root] in root })
        registry = ConfigConsentKeyRegistry(
            keys: approvalKeys, enabled: enabled, phoneFingerprint: { ConfigConsentKeyTestsHelpers.samplePhone },
            log: log, computerName: { _ in "Studio" }, tapKeys: TapKeyRegistry(keys: tapStore))
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    func approvalSigner() throws -> any SecretApprovalSigner { try approvalKeys.loadOrCreate() }

    /// Makes the tap key the way a card does.
    @discardableResult
    func make(_ signer: (any SecretApprovalSigner)? = nil) async throws -> TapKey {
        let check = CardOwnerCheck(reason: "Test")
        defer { check.end() }
        return try await tap.make(approvalKey: try signer ?? approvalSigner(), under: check)
    }

    /// The stored bytes, read past the store.
    var storedItem: Data? {
        keychain.data(group: AppPrivateKeychain.group, service: TapKeyStore.service, account: TapKeyStore.account)
    }
    var storedApprovalKey: Data? {
        keychain.data(group: AppPrivateKeychain.group, service: ConfigConsentKeyStore.service,
                      account: ConfigConsentKeyStore.account)
    }
    func plant(_ bytes: Data) {
        keychain.plant(bytes, group: AppPrivateKeychain.group, service: TapKeyStore.service, account: TapKeyStore.account)
    }
    func deleteApprovalKey() { approvalKeys.deleteStored() }

    /// One new session, through the registry's own listener.
    func follow(_ client: ConfigConsentClient) async {
        await client.installSession()
        await client.finishEvents()
        await registry.followSessions(computerID: Self.computer, client: client)
    }

    /// Another call for the same or a later session, as a listener makes it.
    func again(_ client: ConfigConsentClient) async {
        await tap.sessionReady(computerID: Self.computer, client: client)
    }

    func registration() -> TapKeyRegistry.Registration? { tap.registration(computerID: Self.computer) }

    /// The tap key's log lines, as "step" or "step reason".
    func lines() async throws -> [String] {
        let text = String(decoding: try await log.rawRowsForTesting(), as: UTF8.self)
        return try text.split(separator: "\n").compactMap { line in
            try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
        }.filter { $0["event"] as? String == "tapKey" }.compactMap { $0["fields"] as? [String: Any] }.map { fields in
            #expect(fields["computer"] as? String == "Studio")
            return [fields["step"], fields["reason"]].compactMap { $0 as? String }.joined(separator: " ")
        }
    }
}
