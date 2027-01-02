import Foundation

/// A key save and its outcome lookup on the same paired computer.
struct KeyDepositClient: Sendable {
    let management: any ManagementClient

    struct SetupRequired: Error, Equatable {}
    /// The computer didn't answer: no connection or a lost reply. A reply this
    /// build couldn't read is still an answer, so it means setup instead.
    struct Unreachable: Error, Equatable {}

    enum Refusal: Equatable, Sendable {
        /// Another key has the name; a different name helps.
        case exists
        /// The connection the key is for already has one; no name helps.
        case connectionHasKey
        case conflict
        /// This key needs something only the computer's own form can give.
        case setupOnComputer
        /// The phone or the vault isn't set up for saving keys yet.
        case notReady
        /// The vault can't take what was sent.
        case invalid
        case other

        fileprivate init(code: String?) {
            switch code {
            case "exists": self = .exists
            case "connect_ref_bound": self = .connectionHasKey
            case "deposit_conflict": self = .conflict
            case "account_id_required", "wrong_provider_mode", "unknown_provider": self = .setupOnComputer
            case "phone_not_registered", "secret_home_elsewhere", "secret_setup_incomplete": self = .notReady
            case "invalid_field", "invalid_fields", "invalid_params", "limit_exceeded": self = .invalid
            default: self = .other
            }
        }

        /// Whether this answer to an identical resend also settles a first send
        /// whose answer was lost. The vault gives these only when it has no key
        /// saved for the request. The others can come before it looks for one.
        var settlesResend: Bool {
            switch self {
            case .exists, .connectionHasKey, .conflict, .setupOnComputer, .invalid: true
            case .notReady, .other: false
            }
        }
    }

    enum Outcome: Equatable, Sendable {
        case saved(id: String)
        case checkable(effect: String)
        case unconfirmed
        case notSent
        case refused(Refusal)
    }

    enum ReceiptOutcome: Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
        case saved(id: String, incarnation: String)
        case invalidField(String)
        case other(Outcome)

        var description: String { "KeyDepositClient.ReceiptOutcome" }
        var debugDescription: String { description }
        var customMirror: Mirror { Mirror(self, children: [:]) }

        var ordinary: Outcome {
            switch self {
            case .saved(let id, _): .saved(id: id)
            case .invalidField: .refused(.invalid)
            case .other(let outcome): outcome
            }
        }
    }

    /// Throws `Unreachable` when the read got no answer and `SetupRequired`
    /// for any answer that doesn't name this computer's key.
    func depositTarget(computerID: String) async throws -> SecretDepositTarget {
        guard management.computerID == computerID,
              let memberID = ComputerFingerprint.vaultMember(computerID: computerID) else { throw SetupRequired() }
        let keys: SecretReply.DepositKeys
        do { keys = try await management.secretDepositKeys() }
        catch {
            if case .transport = error { throw Unreachable() }
            throw SetupRequired()
        }
        guard keys.memberID == memberID, let target = try? SecretDepositTarget(keys) else { throw SetupRequired() }
        return target
    }

    func deposit(
        _ prepared: SealedKey.Prepared, dispatchAllowed: @escaping @Sendable () -> Bool
    ) async -> Outcome {
        await depositWithReceipt(prepared, dispatchAllowed: dispatchAllowed).ordinary
    }

    func depositWithReceipt(
        _ prepared: SealedKey.Prepared, dispatchAllowed: @escaping @Sendable () -> Bool
    ) async -> ReceiptOutcome {
        do {
            let reply = try await management.callTracked(
                method: FedOperation.keyDeposit.rawValue, params: prepared.request, dispatchAllowed: dispatchAllowed)
            return Self.decodeReply(reply.body)
        } catch {
            let tracked = error as? ManagementTrackedCallError
            let underlying = tracked?.underlying ?? error
            if underlying.provedNotSent { return .other(.notSent) }
            return Self.outcome(SettledMutation(failure: underlying), effect: tracked?.effect)
        }
    }

    /// Looks up the outcome for this deposit without sending it again.
    func checkStatus(effect: String) async -> Outcome {
        await checkReceipt(effect: effect).ordinary
    }

    func checkReceipt(effect: String) async -> ReceiptOutcome {
        let settled = await management.settledMutation(effect: effect, method: FedOperation.keyDeposit.rawValue)
        return Self.outcome(settled, effect: effect)
    }

    private static func outcome(_ settled: SettledMutation, effect: String?) -> ReceiptOutcome {
        switch settled {
        case .reply(let body): decodeReply(body)
        case .refused(let error): .other(.refused(Refusal(code: error.managementCode)))
        case .notSent: .other(.notSent)
        case .indeterminate: .other(.unconfirmed)
        case .unknown: .other(effect.flatMap { $0.isEmpty ? nil : .checkable(effect: $0) } ?? .unconfirmed)
        }
    }

    static func decodeReply(_ data: Data) -> ReceiptOutcome {
        guard let fields = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return .other(.unconfirmed) }
        if fields.count == 1, let refusal = SecretRefusal(reply: data) {
            if refusal.code == "invalid_field", let error = fields["error"] as? [String: Any],
               let field = error["field"] as? String, ["bot_token", "user_token", "app_token"].contains(field) {
                return .invalidField(field)
            }
            return .other(.refused(Refusal(code: refusal.code)))
        }
        // A newer vault may add members beside these two. That's no reason to call a saved key unconfirmed.
        guard fields["error"] == nil, let id = fields["id"] as? String, !id.isEmpty,
              let incarnation = fields["incarnation"] as? String, incarnation.utf8.count == 32,
              incarnation.utf8.allSatisfy({ (0x30...0x39).contains($0) || (0x61...0x66).contains($0) })
        else { return .other(.unconfirmed) }
        return .saved(id: id, incarnation: incarnation)
    }
}
