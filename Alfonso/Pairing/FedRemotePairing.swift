import Foundation
import SubcFed

@MainActor protocol RemotePairingDialer {
    func pair(_ target: RdvRegistryRow) async throws -> any RemotePairingAttempt
    func hasReceipt() async throws -> Bool
    func checkStatus() async throws -> RemotePairingOutcome
    func cancelOperation() async
}

@MainActor protocol RemotePairingAttempt {
    var code: String { get }
    var targetName: String { get }
    var confirmerName: String { get }
    func confirmMatch(_ matches: Bool) async throws -> RemotePairingOutcome
    func cancel() async
}

enum RemotePairingOutcome: Equatable {
    case granted(key: Data, name: String)
    case notGranted
    case checkStatus

    fileprivate init(_ outcome: FedRemotePairingOutcome) {
        switch outcome {
        case let .granted(grant): self = .granted(key: grant.computerStaticPublicKey, name: grant.displayName)
        case .notGranted: self = .notGranted
        case .checkStatus: self = .checkStatus
        }
    }
}

struct RemotePairingScope: Hashable {
    let accountID: String
    let phoneKey: Data

    static func accountID(account: FedSettings, token: String? = DeviceTokenStore().load()) -> String {
        token.flatMap { (try? WanMaterial.claims(fromDeviceToken: $0))?.accountId } ?? account.accountULID
    }
}

struct FedRemotePairingDialer: RemotePairingDialer {
    private let client: SubcFedClient
    private let rendezvous: (Bool) async throws -> FedRendezvousClient

    init(
        phoneKey: Data, keyStore: any FedPrivateKeyStore = AppStores.current.keychain.phoneKeys(),
        pairingDialFactory: FedNetworkDialFactory = FedNetworkDialFactory(),
        pairingPins: SubcFedClient.PairingPinsProvider? = nil,
        rendezvous: @escaping (Bool) async throws -> FedRendezvousClient
    ) throws {
        // Pairing never connects through this profile. The SDK takes its target
        // from the signed registry row or from its own authenticated receipt.
        let profile = try FedPeerProfile(
            peerIdentity: "Remote pairing", responderStaticPublicKey: phoneKey,
            enrollmentClass: .human, isVerified: false, candidates: [])
        client = SubcFedClient(
            profile: profile, keyStore: keyStore,
            stateStore: FedMemoryStateStore(), observedNetwork: { ObservedNetwork.snapshot() },
            pairingDialFactory: pairingDialFactory, pairingPins: pairingPins)
        self.rendezvous = rendezvous
    }

    func pair(_ target: RdvRegistryRow) async throws -> any RemotePairingAttempt {
        guard HexEncoding.decode(target.x25519PubkeyHex)?.count == 32 else {
            throw FedRemotePairingError.invalidTarget
        }
        let socket: FedRendezvousClient
        do { socket = try await rendezvous(true) }
        catch { throw FedRemotePairingError.unavailable }
        try Task.checkCancellation()
        return FedRemotePairingAttempt(pending: try await client.pair(remote: target, rendezvous: socket, deviceClass: .phone))
    }

    func hasReceipt() async throws -> Bool {
        let socket = try await rendezvous(false)
        return try await client.hasRemotePairingReceipt(rendezvous: socket)
    }

    func checkStatus() async throws -> RemotePairingOutcome {
        let socket: FedRendezvousClient
        do { socket = try await rendezvous(true) }
        catch { throw FedRemotePairingError.statusUnavailable }
        try Task.checkCancellation()
        return RemotePairingOutcome(try await client.remotePairingStatus(rendezvous: socket))
    }

    func cancelOperation() async { await client.cancelPairing() }

    func checkBatchStatus(_ receipt: PairingBatchReceipt) async throws -> PairingBatchSnapshot.Target.State {
        let socket = try await rendezvous(true)
        do {
            switch try await client.remotePairingStatus(target: receipt.key, rendezvous: socket) {
            case let .granted(grant):
                return PairingBatchSnapshot.granted(grant, target: receipt.key, name: receipt.name, confirmer: receipt.confirmer)
            case .notGranted: return .refused("fed_pairing_failed")
            case .checkStatus: return .resultUnknown
            }
        } catch FedRemotePairingError.wrongTargetKey {
            return .mismatch
        }
    }
}

private struct FedRemotePairingAttempt: RemotePairingAttempt {
    let pending: FedPendingRemotePairing

    var code: String { pending.code }
    var targetName: String { pending.targetName }
    var confirmerName: String { pending.confirmerName }

    func confirmMatch(_ matches: Bool) async throws -> RemotePairingOutcome {
        RemotePairingOutcome(try await pending.confirmMatch(matches))
    }

    func cancel() async { await pending.cancel() }
}
