import DeviceCheck
import Foundation
import os
import Security
import SubcFed
import Synchronization
import Testing
@testable import Alfonso

struct PhoneAppAttestTests {
    @Test func eachComputerGetsAFreshKeyAndRelaunchUsesItsStoredID() async throws {
        let serviceName = "io.cortexkit.alfonso.tests.attest.\(UUID().uuidString)"
        let keys = KeychainPhoneAppAttestKeys(service: serviceName)
        let a = Data(repeating: 1, count: 32)
        let b = Data(repeating: 2, count: 32)
        defer { try? keys.delete(computerKey: a); try? keys.delete(computerKey: b) }
        let apple = FakePhoneAppAttestService()
        let pairingHash = Data(repeating: 3, count: 32)
        let sessionHash = Data(repeating: 4, count: 32)
        let first = PhoneAppAttestProvider(computerKey: a, service: apple, keys: keys)
        let second = PhoneAppAttestProvider(computerKey: b, service: apple, keys: keys)
        let evidenceA = try await first.attestPairing(clientDataHash: pairingHash, target: a)
        let evidenceB = try await second.attestPairing(clientDataHash: pairingHash, target: b)
        // Nothing is stored until the computer has granted the pairing.
        #expect(try keys.load(computerKey: a) == nil)
        try await first.commitPairingKey()
        try await second.commitPairingKey()
        #expect(evidenceA.keyID == Data([1]))
        #expect(evidenceB.keyID == Data([2]))
        #expect(evidenceA.attestation == Data([9]))

        let reopened = KeychainPhoneAppAttestKeys(service: serviceName)
        let relaunched = PhoneAppAttestProvider(computerKey: a, service: apple, keys: reopened)
        _ = try await relaunched.sessionAssertion(clientDataHash: sessionHash)
        _ = try await second.sessionAssertion(clientDataHash: sessionHash)
        #expect(await apple.assertions.map(\.id) == [Data([1]).base64EncodedString(), Data([2]).base64EncodedString()])
        #expect(await apple.assertions.allSatisfy { $0.hash == sessionHash })
        #expect(await apple.attestations.allSatisfy { $0.hash == pairingHash })
        #expect(await apple.generated == 2)

        // Re-pairing cannot attest the old key a second time. The new key
        // replaces the old reference only when committed.
        let replacement = try await first.attestPairing(clientDataHash: pairingHash, target: a)
        #expect(replacement.keyID == Data([3]))
        #expect(try reopened.load(computerKey: a) == Data([1]).base64EncodedString())
        try await first.commitPairingKey()
        #expect(try reopened.load(computerKey: a) == Data([3]).base64EncodedString())
        #expect(try reopened.load(computerKey: b) == Data([2]).base64EncodedString())

        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: HexEncoding.encode(a),
            kSecUseDataProtectionKeychain as String: true,
            kSecReturnAttributes as String: true,
        ]
        query[kSecAttrSynchronizable as String] = false
        var result: CFTypeRef?
        #expect(SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess)
        let attributes = try #require(result as? [String: Any])
        #expect(attributes[kSecAttrAccessible as String] as? String == kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String)
        #expect((attributes[kSecAttrSynchronizable as String] as? Bool) != true)
    }

    @Test func unsupportedMissingKeyAndDeviceCheckErrorsThrow() async throws {
        let keys = MemoryPhoneAppAttestKeys()
        let computer = Data(repeating: 5, count: 32)
        let unsupported = PhoneAppAttestProvider(
            computerKey: computer, service: FakePhoneAppAttestService(isSupported: false), keys: keys)
        await #expect(throws: PhoneAppAttestError.unsupported) {
            try await unsupported.attestPairing(clientDataHash: Data(), target: computer)
        }
        await #expect(throws: FedAppAttestProviderError(kind: .notSupported)) {
            try await unsupported.sessionAssertion(clientDataHash: Data())
        }
        let supported = PhoneAppAttestProvider(computerKey: computer, service: FakePhoneAppAttestService(), keys: keys)
        await #expect(throws: FedAppAttestProviderError(kind: .keyMissing)) {
            try await supported.sessionAssertion(clientDataHash: Data())
        }
        let throwing = PhoneAppAttestProvider(
            computerKey: computer, service: FakePhoneAppAttestService(fails: true), keys: keys)
        await #expect(throws: FakePhoneAppAttestService.Failure.self) {
            try await throwing.attestPairing(clientDataHash: Data(), target: computer)
        }
        try keys.save("AQ==", computerKey: computer)
        await #expect(throws: FedAppAttestProviderError(kind: .unclassified)) {
            try await throwing.sessionAssertion(clientDataHash: Data())
        }
    }
    /// A session that goes ahead without an assertion is unproven on the
    /// computer, so the phone keeps why: the provider reports each failure, and
    /// the connection log keeps its kind and code, never its text.
    @Test func aFailedSessionAssertionIsReportedByKindAndCode() async throws {
        let reported = FailureBox()
        let provider = PhoneAppAttestProvider(
            computerKey: Data(repeating: 7, count: 32), service: FakePhoneAppAttestService(),
            keys: MemoryPhoneAppAttestKeys(), assertionFailed: { reported.add($0) })
        await #expect(throws: FedAppAttestProviderError(kind: .keyMissing)) {
            try await provider.sessionAssertion(clientDataHash: Data())
        }
        #expect(reported.errors.map { $0 as? PhoneAppAttestError } == [.missingKey])

        func logged(_ error: any Error) -> String? {
            guard case let .sessionProof(computer, failure, code) = ConnectionLog.Event.sessionProof(
                computer: "home-mac", error: error), computer == "home-mac" else { return nil }
            return failure.rawValue + (code.map { ":\($0)" } ?? "")
        }
        #expect(logged(PhoneAppAttestError.missingKey) == "missingKey")
        #expect(logged(PhoneAppAttestError.unsupported) == "unsupported")
        #expect(logged(PhoneAppAttestError.keychain(errSecInteractionNotAllowed)) == "keychain:-25308")
        #expect(logged(DCError(.serverUnavailable)) == "appAttest:\(DCError.Code.serverUnavailable.rawValue)")
        #expect(logged(FakePhoneAppAttestService.Failure()) == "other")

        // SubcFed puts the same kind and code in the session's setup.
        func reportedToSubcFed(_ error: any Error) -> FedAppAttestProviderError {
            FedAppAttestProviderError(sessionAssertion: error)
        }
        #expect(reportedToSubcFed(PhoneAppAttestError.unsupported) == .init(kind: .notSupported))
        #expect(reportedToSubcFed(PhoneAppAttestError.missingKey) == .init(kind: .keyMissing))
        #expect(reportedToSubcFed(PhoneAppAttestError.invalidKeyID) == .init(kind: .keyInvalid))
        #expect(reportedToSubcFed(PhoneAppAttestError.keychain(errSecInteractionNotAllowed))
                    == .init(kind: .keychainUnavailable, code: Int(errSecInteractionNotAllowed)))
        #expect(reportedToSubcFed(DCError(.serverUnavailable))
                    == .init(kind: .serviceUnavailable, code: DCError.Code.serverUnavailable.rawValue))
        #expect(reportedToSubcFed(DCError(.invalidKey)) == .init(kind: .keyInvalid, code: DCError.Code.invalidKey.rawValue))
        #expect(reportedToSubcFed(DCError(.unknownSystemFailure))
                    == .init(kind: .unclassified, code: DCError.Code.unknownSystemFailure.rawValue))
        #expect(reportedToSubcFed(FakePhoneAppAttestService.Failure()) == .init(kind: .unclassified))
    }

    /// A pairing the computer didn't grant leaves the stored reference alone,
    /// so later sessions still assert the key the computer recorded.
    @Test func aDiscardedPairingKeepsTheStoredReference() async throws {
        let keys = MemoryPhoneAppAttestKeys()
        let computer = Data(repeating: 6, count: 32)
        try keys.save("old", computerKey: computer)
        let provider = PhoneAppAttestProvider(computerKey: computer, service: FakePhoneAppAttestService(), keys: keys)
        _ = try await provider.attestPairing(clientDataHash: Data(), target: computer)
        await provider.discardPairingKey()
        try await provider.commitPairingKey()
        #expect(try keys.load(computerKey: computer) == "old")
    }

    /// A pairing made through one computer to another attests for the other
    /// one, so its key is kept under the target's static key, and only an
    /// accepted target stores it. The computer it was made through keeps its
    /// own reference.
    @Test func aPairingThroughAnotherComputerStoresTheKeyForItsTargetOnlyWhenAccepted() async throws {
        let keys = MemoryPhoneAppAttestKeys()
        let via = Data(repeating: 8, count: 32)
        let accepted = Data(repeating: 9, count: 32)
        let refused = Data(repeating: 10, count: 32)
        let dropped = Data(repeating: 11, count: 32)
        try keys.save("via", computerKey: via)
        let reconnects = Mutex<[Data]>([])
        let provider = PhoneAppAttestProvider(
            computerKey: via, service: FakePhoneAppAttestService(), keys: keys,
            pairingProofStored: { target in
                #expect((try? keys.load(computerKey: target)) != nil, "reconnected before storing the key")
                reconnects.withLock { $0.append(target) }
            })
        let first = try await provider.attestPairing(clientDataHash: Data(), target: accepted)
        _ = try await provider.attestPairing(clientDataHash: Data(), target: refused)
        _ = try await provider.attestPairing(clientDataHash: Data(), target: dropped)
        #expect(try keys.load(computerKey: accepted) == nil, "a key was stored before its target accepted")

        await provider.pairingAttestationSettled(target: accepted, outcome: .accepted)
        await provider.pairingAttestationSettled(target: refused, outcome: .refused)
        await provider.pairingAttestationSettled(target: dropped, outcome: .unknown)
        #expect(try keys.load(computerKey: accepted) == first.keyID.base64EncodedString())
        #expect(try keys.load(computerKey: refused) == nil)
        #expect(try keys.load(computerKey: dropped) == nil)
        #expect(try keys.load(computerKey: via) == "via")

        // A settle that comes again, or the QR flow's own commit after it,
        // changes nothing.
        await provider.pairingAttestationSettled(target: accepted, outcome: .accepted)
        try await provider.commitPairingKey()
        #expect(try keys.load(computerKey: accepted) == first.keyID.base64EncodedString())
        #expect(try keys.load(computerKey: via) == "via")

        let qr = try await provider.attestPairing(clientDataHash: Data(), target: via)
        await provider.pairingAttestationSettled(target: via, outcome: .accepted)
        #expect(try keys.load(computerKey: via) == qr.keyID.base64EncodedString())
        #expect(reconnects.withLock { $0 } == [accepted], "only the accepted remote target should reconnect, once")
    }

    @Test @MainActor func storingPairingProofReconnectsOnlyTheMatchingExistingClient() async throws {
        let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
        let gate = AccountDeletionGate(defaults: defaults)
        let account = FedSettings()
        let link = PhoneLink(stateStoreNamespace: account.stateStoreNamespace, deletionGate: gate)
        let via = PairedComputer(peerPublicKeyHex: String(repeating: "08", count: 32), name: "Via")
        let target = PairedComputer(peerPublicKeyHex: String(repeating: "AB", count: 32), name: "Target")
        let transport = AppEnvironment.transport(account: account, computers: [via, target], reusing: link)
        let environment = AppEnvironment(
            managementClient: transport.client, transportDescription: transport.description,
            enrollmentService: FixtureEnrollmentService(), localNetworkWarmer: FixtureLocalNetworkPermissionWarmer(),
            pairingStateStore: InMemoryPairingStateStore(), computerClients: transport.computers,
            link: transport.link, deletionGate: gate)
        let viaClient = try #require(environment.computerClients.first { $0.computer == via }?.client)
        let targetClient = try #require(environment.computerClients.first { $0.computer == target }?.client)
        let viaSession = try DisconnectDuringDialTests.makeSession()
        let targetSession = try DisconnectDuringDialTests.makeSession()
        try #require(await viaClient.installClientForTesting(viaSession))
        try #require(await targetClient.installClientForTesting(targetSession))

        await link.pairingProofStored(target: Data(repeating: 0xcd, count: 32))
        #expect(await viaClient.installedClientForTesting === viaSession)
        #expect(await targetClient.installedClientForTesting === targetSession)
        #expect(environment.computerClients.map(\.computer) == [via, target])

        await link.pairingProofStored(target: Data(repeating: 0xab, count: 32))
        #expect(await targetClient.installedClientForTesting == nil)
        #expect(await viaClient.installedClientForTesting === viaSession)
        await viaClient.disconnect()
    }
}

private final class FailureBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [any Error] = []
    var errors: [any Error] { lock.withLock { stored } }
    func add(_ error: any Error) { lock.withLock { stored.append(error) } }
}

extension StoredFedSettingsTests {
    @MainActor struct PhoneAppAttestUnpairingTests {
        @Test func unpairingDeletesOnlyThatComputersReference() async throws {
            let keys = MemoryPhoneAppAttestKeys()
            let a = Data(repeating: 1, count: 32)
            let b = Data(repeating: 2, count: 32)
            try keys.save("AQ==", computerKey: a)
            try keys.save("Ag==", computerKey: b)
            let environment = AppEnvironment(
                managementClient: FixtureManagementClient(), transportDescription: "test",
                enrollmentService: FixtureEnrollmentService(),
                localNetworkWarmer: FixtureLocalNetworkPermissionWarmer(),
                pairingStateStore: InMemoryPairingStateStore())
            PairedComputerList.save([
                PairedComputer(peerPublicKeyHex: HexEncoding.encode(a), name: "A"),
                PairedComputer(peerPublicKeyHex: HexEncoding.encode(b), name: "B"),
            ])
            let cleared = OSAllocatedUnfairLock(initialState: 0)
            environment.clearCopies = { cleared.withLock { $0 += 1 } }
            await PhoneAppAttestKeys.$injected.withValue(keys) {
                _ = await environment.removePairedComputer(key: HexEncoding.encode(a))
            }
            #expect(cleared.withLock { $0 } == 1, "the removed computer's chats would stay on the phone")
            #expect(try keys.load(computerKey: a) == nil)
            #expect(try keys.load(computerKey: b) == "Ag==")
            let provider = PhoneAppAttestProvider(computerKey: a, service: FakePhoneAppAttestService(), keys: keys)
            await #expect(throws: FedAppAttestProviderError(kind: .keyMissing)) {
                try await provider.sessionAssertion(clientDataHash: Data())
            }
        }
    }
}

actor FakePhoneAppAttestService: PhoneAppAttestService {
    struct Failure: Error {}
    struct Call { let id: String; let hash: Data }
    nonisolated let isSupported: Bool
    let fails: Bool
    private(set) var generated = 0
    private(set) var attestations: [Call] = []
    private(set) var assertions: [Call] = []

    init(isSupported: Bool = true, fails: Bool = false) {
        self.isSupported = isSupported
        self.fails = fails
    }

    func generateKey() throws -> String {
        generated += 1
        return Data([UInt8(generated)]).base64EncodedString()
    }

    func attestKey(_ keyID: String, clientDataHash: Data) throws -> Data {
        if fails { throw Failure() }
        attestations.append(Call(id: keyID, hash: clientDataHash))
        return Data([9])
    }

    func generateAssertion(_ keyID: String, clientDataHash: Data) throws -> Data {
        if fails { throw Failure() }
        assertions.append(Call(id: keyID, hash: clientDataHash))
        return Data([8])
    }
}

final class MemoryPhoneAppAttestKeys: PhoneAppAttestKeyStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var ids: [Data: String] = [:]
    func load(computerKey: Data) throws -> String? { lock.withLock { ids[computerKey] } }
    func save(_ keyID: String, computerKey: Data) throws { lock.withLock { ids[computerKey] = keyID } }
    func delete(computerKey: Data) throws { _ = lock.withLock { ids.removeValue(forKey: computerKey) } }
}
