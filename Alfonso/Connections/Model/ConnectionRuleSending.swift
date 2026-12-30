import Foundation
import SignedKit
import SubcFed

/// A signed rule has no local equivalent. A lost answer can only be settled or retried with the same container.
@MainActor
final class ConnectionRuleSending {
    enum Result {
        case accepted(id: String, unchanged: Bool)
        case acceptedHereOnly(id: String, unchanged: Bool)
        case changed, held, unconfirmed
        case retryable(uncertain: Bool)
        case refused(any Error)
    }

    private let computer: PermissionsComputer
    private let rule: ConnectionWire.RuleAdd
    private let signature: RecordSigning.Signed
    private let now: @Sendable () -> Date
    private var receipt: (id: String, unchanged: Bool)?
    private var isPublished = false
    private var effect: String?
    private var mayHaveArrived = false
    private var repeated = false
    private var serviceAskedForRetry = false

    init(_ rule: ConnectionWire.RuleAdd, on computer: PermissionsComputer, signature: RecordSigning.Signed,
         now: @escaping @Sendable () -> Date) {
        (self.rule, self.computer, self.signature) = (rule, computer, signature)
        self.now = now
    }

    func send(gate: () async -> (@Sendable () -> Bool)?) async -> Result {
        // Once Plexus has taken the rule, retry only the step that shares it with the other computers.
        if let receipt { return await publish(receipt) }
        guard let container = signature.publish.containers.first, signature.publish.containers.count == 1,
              let params = try? ConnectionWire.Request.addSharedRule(rule, container: container).checkedParams() else { return .held }
        let method = FedOperation.rulesAdd.rawValue
        while true {
            if let effect {
                switch await computer.client.settledMutation(effect: effect, method: method) {
                case .reply(let body):
                    self.effect = nil
                    if let taken = await accepted(body) { return taken }
                    mayHaveArrived = true
                case .refused(let error):
                    self.effect = nil
                    return await refused(error)
                case .notSent:
                    self.effect = nil
                    return mayHaveArrived ? .unconfirmed : .held
                case .indeterminate:
                    self.effect = nil
                    mayHaveArrived = true
                case .unknown:
                    // This try may still be on its way. The list can prove it, but a second try must wait.
                    return await listed() ?? .unconfirmed
                }
            }
            if mayHaveArrived {
                if let taken = await listed() { return taken }
                guard !repeated || serviceAskedForRetry else { return .unconfirmed }
            }
            guard let allowed = await gate(), allowed() else { return mayHaveArrived ? .unconfirmed : .held }
            serviceAskedForRetry = false
            if mayHaveArrived { repeated = true }
            do {
                let reply = try await computer.client.callTracked(method: method, params: params, dispatchAllowed: allowed)
                if let taken = await accepted(reply.body) { return taken }
                mayHaveArrived = true
            } catch {
                let tracked = error as? ManagementTrackedCallError
                let error = tracked?.underlying ?? error
                if error.provedNotSent {
                    return mayHaveArrived ? .unconfirmed : .held
                }
                if error.managementCode != nil { return await refused(error) }
                if SendFailureDisposition(error) == .notEnqueued { return mayHaveArrived ? .unconfirmed : .held }
                effect = tracked?.lostReplyEffect
                if effect == nil { mayHaveArrived = true }
            }
        }
    }

    private func refused(_ error: any Error) async -> Result {
        switch ConnectionWire.Refusal(error)?.code {
        case "grant_changed": return .changed
        case "signer_unknown", "resync_pending", "state_full":
            // These are temporary only when the service says it can take the same signature later.
            if case .object(let detail)? = error.managementDetail, case .boolean(true)? = detail["retryable"] {
                serviceAskedForRetry = true
                return .retryable(uncertain: mayHaveArrived)
            }
        case "stopped_by_deny": return .refused(error)
        default: break
        }
        if mayHaveArrived { return await listed() ?? .unconfirmed }
        return .refused(error)
    }

    private func accepted(_ body: Data) async -> Result? {
        guard let receipt = try? JSONDecoder().decode(ConnectionWire.SharedRuleReceipt.self, from: body),
              let result = receipt.accepted else { return nil }
        return await publish(result)
    }

    private func listed() async -> Result? {
        guard let grantID = signature.publish.ids.first, let digest = signature.digests.first,
              let body = try? await computer.client.call(method: FedOperation.permissionsListAll.rawValue, params: [:]),
              let id = ConnectionWire.SharedRuleList.inPermissionsList(body)?.acceptedID(grantID: grantID, digest: digest) else { return nil }
        return await publish((id, false))
    }

    private enum Publication { case taken, lost, stopped }

    private func publish(_ receipt: (id: String, unchanged: Bool)) async -> Result {
        self.receipt = receipt
        let accepted = Result.accepted(id: receipt.id, unchanged: receipt.unchanged)
        if isPublished { return accepted }
        let here = Result.acceptedHereOnly(id: receipt.id, unchanged: receipt.unchanged)
        guard let id = signature.publish.ids.first, let digest = signature.digests.first else { return here }
        // A lost answer can cost one more write. The fleet treats the same container as the same record.
        for _ in 0..<2 {
            switch await publishOnce(id: id, digest: digest) {
            case .taken: isPublished = true; return accepted
            case .stopped: return here
            case .lost: continue
            }
        }
        return here
    }

    private func publishOnce(id: String, digest: String) async -> Publication {
        let allowed: @Sendable () -> Bool = { [source = computer, now, until = signature.publish.deliverUntilMs] in
            source.isCurrentRuleSource && now().timeIntervalSince1970 * 1_000 <= Double(until)
        }
        guard allowed() else { return .stopped }
        func read(_ body: Data) -> Publication {
            RecordPublishing.taken([(id: id, digest: digest)], body).contains(0) ? .taken : .lost
        }
        do {
            let reply = try await computer.client.publishRecords(signature.publish.params, dispatchAllowed: allowed)
            return read(reply.body)
        } catch {
            let tracked = error as? ManagementTrackedCallError
            let error = tracked?.underlying ?? error
            if error.provedNotSent || error.managementCode != nil || SendFailureDisposition(error) == .notEnqueued { return .stopped }
            guard let effect = tracked?.lostReplyEffect else { return .lost }
            switch await computer.client.settledMutation(effect: effect, method: FedOperation.fleetRecordPublish.rawValue) {
            case .reply(let body): return read(body)
            case .refused, .notSent: return .stopped
            case .indeterminate, .unknown: return .lost
            }
        }
    }
}
