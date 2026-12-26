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
    private var quantity: String { "\(count) \(count == 1 ? "computer" : "computers")" }

    var title: String {
        switch snapshot.phase {
        case .offered: "Pair with \(count) more \(count == 1 ? "computer" : "computers")?"
        case .pairing: "Pairing with \(quantity)"
        case .finished:
            count > 0 && pairedCount == count ? "Paired with your \(quantity)" : "Paired with \(pairedCount) of \(quantity)"
        case .ended, .declined, .noEligible: "This offer ended. Nothing was paired."
        }
    }

    var introduction: String? {
        switch snapshot.phase {
        case .offered: "\(confirmer) confirmed these computers on its own screen."
        case .finished where count > 0 && pairedCount == count: "Their Fonsos now show on this phone."
        default: nil
        }
    }

    var footnote: String? {
        switch snapshot.phase {
        case .offered: "Each computer gives this phone its standard phone access. Its vault actions wait for confirmation on each computer."
        case .pairing: "Keep Alfonso open until it finishes."
        default: nil
        }
    }

    var primaryAction: String? {
        switch snapshot.phase {
        case .offered: "Pair with \(quantity)"
        case .pairing: nil
        case .finished, .ended, .declined, .noEligible: "Done"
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
            let claimed = target.offeredName.map { "“\(VisibleCodes.display($0))”" } ?? "a computer"
            return "\(confirmer) offered \(claimed) (key \(target.fingerprint)), but your account's list doesn't show that key, so it was left out."
        }
    }

    var alarms: [String] {
        guard snapshot.phase != .ended, snapshot.phase != .declined else { return [] }
        return snapshot.targets.compactMap { target in
            guard target.state == .mismatch, let name = target.name.map(VisibleCodes.display) else { return nil }
            return "The connection to \(name) may have been intercepted. It wasn't paired. Don't pair with it until you know why."
        }
    }

    func status(_ target: PairingBatchSnapshot.Target) -> String? {
        switch target.state {
        case .eligible: snapshot.phase == .pairing ? "Waiting" : nil
        case .alreadyPaired: pinnedKeys.contains(target.key) ? "Already paired" : "Earlier pairing not finished"
        case .waiting: "Waiting"
        case .pairing: "Pairing…"
        case .paired: "Paired"
        case .refused, .expired, .mismatch, .resultUnknown, .unknown: "Not paired"
        case .keyDisagrees, .declined: nil
        }
    }

    static func detail(_ target: PairingBatchSnapshot.Target, confirmer: String) -> String? {
        switch target.state {
        case .mismatch: return "Its connection didn't match what this phone saw."
        case .unknown: return "Couldn't finish."
        default: break
        }
        guard let name = target.name.map(VisibleCodes.display) else {
            return target.attempted ? "Couldn't finish." : nil
        }
        func expired() -> String { "\(name) ran out of time. Start again on \(confirmer)." }
        switch target.state {
        case .expired: return expired()
        case .resultUnknown: return "\(name)'s answer didn't arrive."
        case let .refused(code):
            return switch code {
            case "fed_not_allowed": "\(name) doesn't let \(confirmer) add phones for it. On \(name), turn on \"Add phones\" for \(confirmer) in Computers, then try again."
            case "fed_class_not_allowed": "\(name) doesn't accept phones."
            case "fed_target_unavailable": "\(confirmer) couldn't reach \(name)."
            case "fed_pairing_expired": expired()
            default: "Pairing with \(name) failed. Nothing was saved."
            }
        default: return nil
        }
    }
}
