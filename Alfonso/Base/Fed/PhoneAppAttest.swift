import DeviceCheck
import Foundation
import Security
import SubcFed

package protocol PhoneAppAttestService: Sendable {
    var isSupported: Bool { get }
    func generateKey() async throws -> String
    func attestKey(_ keyID: String, clientDataHash: Data) async throws -> Data
    func generateAssertion(_ keyID: String, clientDataHash: Data) async throws -> Data
}

package struct AppleAppAttestService: PhoneAppAttestService {
    package var isSupported: Bool { DCAppAttestService.shared.isSupported }

    package func generateKey() async throws -> String {
        try await DCAppAttestService.shared.generateKey()
    }

    package func attestKey(_ keyID: String, clientDataHash: Data) async throws -> Data {
        try await DCAppAttestService.shared.attestKey(keyID, clientDataHash: clientDataHash)
    }

    package func generateAssertion(_ keyID: String, clientDataHash: Data) async throws -> Data {
        try await DCAppAttestService.shared.generateAssertion(keyID, clientDataHash: clientDataHash)
    }

    package init() {}
}

package protocol PhoneAppAttestKeyStoring: Sendable {
    func load(computerKey: Data) throws -> String?
    func save(_ keyID: String, computerKey: Data) throws
    func delete(computerKey: Data) throws
}

package enum PhoneAppAttestError: Error, Equatable {
    case unsupported, missingKey, invalidKeyID
    case keychain(OSStatus)
}

extension ConnectionLog.Event {
    /// A session assertion `PhoneAppAttestProvider` couldn't make, by kind
    /// and code only.
    package static func sessionProof(computer: String, error: any Error) -> Self {
        switch error {
        case PhoneAppAttestError.unsupported: .sessionProof(computer: computer, failure: .unsupported, code: nil)
        case PhoneAppAttestError.missingKey: .sessionProof(computer: computer, failure: .missingKey, code: nil)
        case PhoneAppAttestError.invalidKeyID: .sessionProof(computer: computer, failure: .invalidKeyID, code: nil)
        case let PhoneAppAttestError.keychain(status):
            .sessionProof(computer: computer, failure: .keychain, code: Int(status))
        case let error as DCError: .sessionProof(computer: computer, failure: .appAttest, code: error.code.rawValue)
        default: .sessionProof(computer: computer, failure: .other, code: nil)
        }
    }
}

extension FedAppAttestProviderError {
    /// What SubcFed reports in a session's setup for a session assertion the
    /// provider couldn't make (`FedSessionEstablishmentTimings.appAttest`):
    /// the kind of failure and its code, never the error's text.
    package init(sessionAssertion error: any Error) {
        switch error {
        case PhoneAppAttestError.unsupported: self.init(kind: .notSupported)
        case PhoneAppAttestError.missingKey: self.init(kind: .keyMissing)
        case PhoneAppAttestError.invalidKeyID: self.init(kind: .keyInvalid)
        case let PhoneAppAttestError.keychain(status): self.init(kind: .keychainUnavailable, code: Int(status))
        case let error as DCError:
            let kind: FedAppAttestFailure.Kind = switch error.code {
            case .featureUnsupported: .notSupported
            case .invalidKey: .keyInvalid
            case .serverUnavailable: .serviceUnavailable
            default: .unclassified
            }
            self.init(kind: kind, code: error.code.rawValue)
        default: self.init(kind: .unclassified)
        }
    }
}

package enum PhoneAppAttestKeys {
    @TaskLocal package static var injected: (any PhoneAppAttestKeyStoring)?
    package static var current: any PhoneAppAttestKeyStoring { injected ?? KeychainPhoneAppAttestKeys() }
}

/// App-only, non-synchronizing references, kept in the app-only keychain group
/// (`AppPrivateKeychain`) so the share extension can neither read nor delete
/// them. Apple owns the private keys; a reference restored onto another
/// device could not address those keys. Earlier versions kept them under
/// `legacyService` in the default group; `PrivateKeychainMigration` moves
/// each computer's reference.
package struct KeychainPhoneAppAttestKeys: PhoneAppAttestKeyStoring {
    package var service = "io.cortexkit.alfonso.private.app-attest"
    package var legacyService = "io.cortexkit.alfonso.app-attest"
    package var keychain: AppPrivateKeychain = .device

    /// One item per computer, named by the computer's key in hex. Locked or
    /// background dials still need the reference for their session assertion
    /// after the phone has been unlocked once since restarting.
    package var family: PrivateKeychainFamily {
        PrivateKeychainFamily(
            service: service, legacyService: legacyService, accessibility: .afterFirstUnlock,
            check: AppPrivateKeychain.checkText)
    }

    package func load(computerKey: Data) throws -> String? {
        let data: Data?
        do {
            data = try keychain.load(item(computerKey))
        } catch let .keychain(status) {
            throw PhoneAppAttestError.keychain(status)
        } catch {
            throw PhoneAppAttestError.invalidKeyID
        }
        guard let data else { return nil }
        guard let id = String(data: data, encoding: .utf8), !id.isEmpty else {
            throw PhoneAppAttestError.invalidKeyID
        }
        return id
    }

    package func save(_ keyID: String, computerKey: Data) throws {
        do {
            try keychain.store(Data(keyID.utf8), item(computerKey))
        } catch let .keychain(status) {
            throw PhoneAppAttestError.keychain(status)
        } catch {
            throw PhoneAppAttestError.invalidKeyID
        }
    }

    package func delete(computerKey: Data) throws {
        do {
            try keychain.delete(item(computerKey))
        } catch let .keychain(status) {
            throw PhoneAppAttestError.keychain(status)
        } catch {
            throw PhoneAppAttestError.invalidKeyID
        }
    }

    private func item(_ computerKey: Data) -> PrivateKeychainItem {
        family.item(account: HexEncoding.encode(computerKey))
    }

    package init(service: String = "io.cortexkit.alfonso.private.app-attest", legacyService: String = "io.cortexkit.alfonso.app-attest", keychain: AppPrivateKeychain = .device) {
        self.service = service
        self.legacyService = legacyService
        self.keychain = keychain
    }
}

/// One instance belongs to one computer, including before a pairing handshake.
/// A new pairing always generates a new key: Apple attests each key only once.
///
/// The key a pairing attests is held in memory, under the computer it was
/// attested for, until that computer accepts the pairing. A pairing made
/// through this computer to another one (remote pairing, or pairing several at
/// once) attests for the other computer, so its key is kept under that
/// computer's static key, not this one's. Only an accepted pairing stores the
/// key as the reference later session assertions to that computer use. A
/// pairing the target refuses, or one that ends without a verdict, leaves the
/// stored reference as it was, so a failed attempt can't replace the key the
/// computer already knows with one it never recorded.
package actor PhoneAppAttestProvider: FedAppAttestProvider {
    private let computerKey: Data
    private let service: any PhoneAppAttestService
    private let keys: any PhoneAppAttestKeyStoring
    private let pairingProofStored: @Sendable (Data) async -> Void
    /// Told why a session assertion couldn't be made. The session then goes
    /// ahead without one, and the computer treats it as unproven, so the
    /// reason is the only trace of it on the phone.
    private let assertionFailed: @Sendable (any Error) -> Void
    /// Keys attested for pairings that have no verdict yet, by the target
    /// computer's static key.
    private var pendingKeyIDs: [Data: String] = [:]

    package init(
        computerKey: Data,
        service: any PhoneAppAttestService = AppleAppAttestService(),
        keys: any PhoneAppAttestKeyStoring = PhoneAppAttestKeys.current,
        pairingProofStored: @escaping @Sendable (Data) async -> Void = { _ in },
        assertionFailed: @escaping @Sendable (any Error) -> Void = { _ in }
    ) {
        self.computerKey = computerKey
        self.service = service
        self.keys = keys
        self.pairingProofStored = pairingProofStored
        self.assertionFailed = assertionFailed
    }

    package func attestPairing(clientDataHash: Data, target: Data) async throws -> FedPairingAttestation {
        guard service.isSupported else { throw PhoneAppAttestError.unsupported }
        let id = try await service.generateKey()
        guard let rawID = Data(base64Encoded: id), !rawID.isEmpty else {
            throw PhoneAppAttestError.invalidKeyID
        }
        let attestation = try await service.attestKey(id, clientDataHash: clientDataHash)
        guard !attestation.isEmpty else { throw PhoneAppAttestError.invalidKeyID }
        pendingKeyIDs[target] = id
        return FedPairingAttestation(keyID: rawID, attestation: attestation)
    }

    /// SubcFed calls this once per attested target, on every pairing path. An
    /// accepted target's key is stored; any other outcome forgets it. A store
    /// that fails leaves the target without a key, which its next session
    /// reports as missing in the connection log.
    package func pairingAttestationSettled(target: Data, outcome: FedPairingAttestationOutcome) async {
        guard outcome == .accepted else {
            pendingKeyIDs[target] = nil
            return
        }
        guard (try? commitPairingKey(target: target)) == true, target != computerKey else { return }
        // The phone may have already dialed the target without the key. QR
        // proof reconnects explicitly and must not also reconnect here.
        await pairingProofStored(target)
    }

    /// Stores the key a pairing with this provider's own computer attested,
    /// replacing that computer's earlier reference. The QR pairing calls it
    /// once the computer has granted the pairing, so it can report a key that
    /// couldn't be stored; when SubcFed's settle stored the key first, it does
    /// nothing.
    package func commitPairingKey() throws {
        try commitPairingKey(target: computerKey)
    }

    /// Forgets the key a pairing with this provider's own computer attested.
    /// The stored reference, if any, stays as it was.
    package func discardPairingKey() {
        pendingKeyIDs[computerKey] = nil
    }

    @discardableResult
    private func commitPairingKey(target: Data) throws -> Bool {
        guard let id = pendingKeyIDs[target] else { return false }
        try keys.save(id, computerKey: target)
        pendingKeyIDs[target] = nil
        return true
    }

    package func sessionAssertion(clientDataHash: Data) async throws -> Data {
        do {
            guard service.isSupported else { throw PhoneAppAttestError.unsupported }
            guard let id = try keys.load(computerKey: computerKey) else { throw PhoneAppAttestError.missingKey }
            return try await service.generateAssertion(id, clientDataHash: clientDataHash)
        } catch {
            assertionFailed(error)
            throw FedAppAttestProviderError(sessionAssertion: error)
        }
    }
}
