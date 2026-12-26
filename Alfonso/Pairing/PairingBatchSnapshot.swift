import Foundation
import SubcFed

struct PairingBatchSnapshot: Equatable, Sendable {
    enum Phase: Equatable, Sendable { case offered, pairing, finished, ended, declined, noEligible }

    struct Target: Equatable, Sendable, Identifiable {
        enum State: Equatable, Sendable {
            case eligible, alreadyPaired, keyDisagrees, declined, waiting, pairing
            case paired(PairedComputer)
            case refused(String), expired, mismatch, resultUnknown, unknown
        }

        let key: Data
        let fingerprint: String
        let name: String?
        let offeredName: String?
        var state: State
        var id: Data { key }
        var attempted: Bool {
            switch state {
            case .alreadyPaired, .keyDisagrees, .declined: false
            default: true
            }
        }
    }

    let id: String
    var phase: Phase
    var targets: [Target]
    let offerEndsBy: Date
    var eligibleKeys: Set<Data> { Set(targets.filter { $0.state == .eligible }.map(\.key)) }

    init(id: String, phase: Phase, targets: [Target], offerEndsBy: Date) {
        self.id = id
        self.phase = phase
        self.targets = targets
        self.offerEndsBy = offerEndsBy
    }

    init(_ batch: FedPairingBatch, confirmer: String) {
        let phase: Phase = switch batch.state {
        case .offered: .offered
        case .pairing: .pairing
        case .ended(.completed): .finished
        case .ended(.declined): .declined
        case .ended(.cancelled): .ended
        }
        self.init(id: batch.id, phase: phase, targets: batch.targets.map { target in
            let state: Target.State = switch target.state {
            case .willPair: .eligible
            case .alreadyPaired: .alreadyPaired
            case .keyDisagrees: .keyDisagrees
            case .declined: .declined
            case .waiting: .waiting
            case .pairing: .pairing
            case let .paired(grant):
                PairingBatchSnapshot.granted(grant, target: target.key, name: target.name, confirmer: confirmer)
            case let .notGranted(code), let .skipped(code): .refused(code)
            case .expired: .expired
            case .mismatch: .mismatch
            case .resultUnknown: .resultUnknown
            @unknown default: .unknown
            }
            return Target(key: target.key, fingerprint: target.shortFingerprint, name: target.name,
                          offeredName: target.offeredName, state: state)
        }, offerEndsBy: batch.offerEndsBy)
    }

    static func granted(_ grant: FedPairingGrant, target: Data, name: String?, confirmer: String) -> Target.State {
        guard target.count == 32, grant.computerStaticPublicKey == target else { return .mismatch }
        guard let name else { return .unknown }
        return .paired(PairedComputer(peerPublicKeyHex: HexEncoding.encode(target), name: name, confirmedOn: confirmer))
    }
}
