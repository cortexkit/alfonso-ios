import Foundation

struct PairingBatchCopy {
    let snapshot: PairingBatchSnapshot
    let confirmer: String
    var attemptedCount: Int? = nil
    var pinnedKeys: Set<Data> = []

    private var pairedCount: Int {
        snapshot.targets.count { if case .paired = $0.state { true } else { false } }
    }
    private var count: Int {
        if snapshot.phase == .offered { return snapshot.eligibleKeys.count }
        return attemptedCount ?? snapshot.targets.count(where: \.attempted)
    }

    var title: String {
        switch snapshot.phase {
        case .offered: String(localized: .Pairing.batchTitle(count: count))
        case .pairing: String(localized: .Pairing.batchPairs(count: count))
        case .finished:
            count > 0 && pairedCount == count ? String(localized: .Pairing.batchAll(count: count))
                : String(localized: .Pairing.batchSome(paired: String(pairedCount), count: count))
        case .ended, .declined, .noEligible: String(localized: .Pairing.batchEnded)
        }
    }

    var introduction: String? {
        switch snapshot.phase {
        case .offered: String(localized: .Pairing.batchFrom(confirmer: confirmer))
        case .finished where count > 0 && pairedCount == count: String(localized: .Pairing.batchAllText)
        default: nil
        }
    }

    var footnote: String? {
        switch snapshot.phase {
        case .offered: String(localized: .Pairing.batchAccess)
        case .pairing: String(localized: .Pairing.batchKeepOpen)
        default: nil
        }
    }

    var primaryAction: String? {
        switch snapshot.phase {
        case .offered: String(localized: .Pairing.batchYes(count: count))
        case .pairing: nil
        case .finished, .ended, .declined, .noEligible: String(localized: .Pairing.doneCommand)
        }
    }

    var rows: [PairingBatchSnapshot.Target] {
        guard snapshot.phase != .ended, snapshot.phase != .declined else { return [] }
        return snapshot.targets.filter { $0.state != .keyDisagrees }
    }

    var leftOut: [String] {
        guard snapshot.phase != .declined else { return [] }
        return snapshot.targets.compactMap { target in
            guard target.state == .keyDisagrees else { return nil }
            guard let claimed = target.offeredName else {
                return String(localized: .Pairing.batchLeftOutUnnamed(confirmer: confirmer, fingerprint: target.fingerprint))
            }
            return String(localized: .Pairing.batchLeftOut(confirmer: confirmer, claimed: VisibleCodes.display(claimed),
                                                           fingerprint: target.fingerprint))
        }
    }

    var alarms: [String] {
        guard snapshot.phase != .ended, snapshot.phase != .declined else { return [] }
        return snapshot.targets.compactMap { target in
            guard target.state == .mismatch, let name = target.name.map(VisibleCodes.display) else { return nil }
            return String(localized: .Pairing.batchIntercepted(name: name))
        }
    }

    func status(_ target: PairingBatchSnapshot.Target) -> String? {
        switch target.state {
        case .eligible: snapshot.phase == .pairing ? String(localized: .Pairing.batchWaiting) : nil
        case .alreadyPaired: pinnedKeys.contains(target.key) ? String(localized: .Pairing.batchAlreadyPaired) : String(localized: .Pairing.batchEarlierUnfinished)
        case .waiting: String(localized: .Pairing.batchWaiting)
        case .pairing: String(localized: .Pairing.batchPairing)
        case .paired: String(localized: .Pairing.batchPaired)
        case .refused, .expired, .mismatch, .resultUnknown, .unknown: String(localized: .Pairing.accountNotPaired)
        case .keyDisagrees, .declined: nil
        }
    }

    static func detail(_ target: PairingBatchSnapshot.Target, confirmer: String) -> String? {
        switch target.state {
        case .mismatch: return String(localized: .Pairing.batchMismatch)
        case .unknown: return String(localized: .Pairing.batchUnfinished)
        default: break
        }
        guard let name = target.name.map(VisibleCodes.display) else {
            return target.attempted ? String(localized: .Pairing.batchUnfinished) : nil
        }
        func expired() -> String { String(localized: .Pairing.batchOutOfTime(computer: name, confirmer: confirmer)) }
        switch target.state {
        case .expired: return expired()
        case .resultUnknown: return String(localized: .Pairing.batchAnswerLost(computer: name))
        case let .refused(code):
            return switch code {
            case "fed_not_allowed": String(localized: .Pairing.batchNotPermitted(computer: name, confirmer: confirmer, again: name, confirmerAgain: confirmer))
            case "fed_class_not_allowed": String(localized: .Pairing.computerNoPhones(computer: name))
            case "fed_target_unavailable": String(localized: .Pairing.batchNotReached(confirmer: confirmer, computer: name))
            case "fed_pairing_expired": expired()
            default: String(localized: .Pairing.pairingFailed(computer: name))
            }
        default: return nil
        }
    }
}
