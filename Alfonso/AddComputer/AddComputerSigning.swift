import Foundation
import LocalAuthentication
import SubcFed

/// Signs a yes to a new computer. The account and the other computers each know another key of this phone, and the person says yes once, so
/// one look covers both signatures. A phone that has never approved anything makes and registers its key for the account under the same look.
struct AddComputerSigning: Sendable {
    enum End: Sendable {
        /// The finished approval, which isn't sent before the new computer has confirmed that it stored the yes, and the signature over the
        /// text for the other computers. Each is nil if there's nothing to sign.
        case signed(approval: DeviceAddCall<DeviceAddView>?, statement: Data?)
        /// The person closed the check or didn't pass it. The question stands there again.
        case cancelled
        /// The service refused, or this phone can't approve anything for the account.
        case refused(String, retryAfterSeconds: UInt64? = nil)
        case noAnswer
        case noPasscode
        /// Nobody was asked, because the page that asks for it isn't in front of the person any more.
        case notAsked
    }

    enum AccountKey: Sendable {
        case key(Data)
        case ended(End)
    }

    /// `device_approval_required`: the word that the service has for a phone without a key.
    static let noKey = End.refused("device_approval_required")

    let hasPasscode: @Sendable () -> Bool
    let accountKey: @Sendable (DeviceApprovalCheck) async -> AccountKey
    let computersKey: @Sendable () -> (any ContextualApprovalSigner)?
    /// Whether the service wants the signature of this phone and of the key that the account has for it.
    let isForThisPhone: @Sendable (DeviceAddChallenge) async -> Bool
    var signs: @Sendable (DeviceAddChallenge, Data, DeviceApprovalCheck) throws -> DeviceAddCall<DeviceAddView> = {
        try DeviceAdds.sign($0, keyData: $1, check: $2)
    }
    /// `reason` is the app's own sentence and never has a name from the new computer.
    var context: @Sendable (_ reason: String) -> ApprovalAuthenticationContext = { ApprovalAuthenticationContext(reason: $0) }

    /// `approval` asks the service what to sign, or has it already. It's nil when the account has nothing to approve.
    /// `mayAsk` is asked right before each step that can bring up the check, because the service's answers take time.
    func sign(approval: (@Sendable () async -> AddComputerAnswer<DeviceAddChallenge>)?, statement: Data?, reason: String,
              mayAsk: @Sendable () async -> Bool) async -> End {
        guard hasPasscode() else { return .noPasscode }
        let computers = statement == nil ? nil : computersKey()
        guard statement == nil || computers != nil else { return Self.noKey }
        let context = context(reason)
        // A finger from a moment ago was for something else.
        context.value.touchIDAuthenticationAllowableReuseDuration = 0
        defer { context.invalidate() }
        return await withTaskCancellationHandler {
            var signed: DeviceAddCall<DeviceAddView>?
            if let approval {
                switch await account(approval, DeviceApprovalCheck(context: context.value), mayAsk) {
                case let .success(call): signed = call
                case let .failure(end): return end.end
                }
            }
            guard let statement, let computers else {
                if signed == nil {
                    guard await mayAsk() else { return .notAsked }
                    // Nothing needs a key, but it's the person's yes all the same.
                    let passed = try? await context.value.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
                    guard passed == true else { return .cancelled }
                }
                return .signed(approval: signed, statement: nil)
            }
            // After the first signature the person has passed the check already.
            if signed == nil { guard await mayAsk() else { return .notAsked } }
            do {
                return .signed(approval: signed, statement: try await computers.sign(statement, context: context))
            } catch SecretFault.signingKeyUnavailable(.authenticationRefused) {
                return .cancelled
            } catch {
                return Self.noKey
            }
        } onCancel: { context.invalidate() }
    }

    private struct Ended: Error { let end: End }

    private func account(_ approval: @Sendable () async -> AddComputerAnswer<DeviceAddChallenge>,
                         _ check: DeviceApprovalCheck, _ mayAsk: @Sendable () async -> Bool) async -> Result<DeviceAddCall<DeviceAddView>, Ended> {
        // A phone without a key makes one under the check.
        guard await mayAsk() else { return .failure(Ended(end: .notAsked)) }
        let key: Data
        switch await accountKey(check) {
        case let .key(data): key = data
        case let .ended(end): return .failure(Ended(end: end))
        }
        let challenge: DeviceAddChallenge
        switch await approval() {
        case let .done(value): challenge = value
        case let .refused(refusal): return .failure(Ended(end: .refused(refusal.code, retryAfterSeconds: refusal.retryAfterSeconds)))
        case .notSent, .unknown: return .failure(Ended(end: .noAnswer))
        }
        // Nobody is asked for a signature that names another device.
        guard await isForThisPhone(challenge) else { return .failure(Ended(end: .refused("exchange_failed"))) }
        guard await mayAsk() else { return .failure(Ended(end: .notAsked)) }
        do {
            // The enclave blocks until the person has answered.
            return .success(try await Task.detached { [signs] in try signs(challenge, key, check) }.value)
        } catch let error as DeviceApprovalError where error.code == .keyRestorationFailed || error.code == .secureEnclaveUnavailable {
            return .failure(Ended(end: Self.noKey))
        } catch {
            return .failure(Ended(end: .cancelled))
        }
    }
}

extension AddComputerSigning {
    @MainActor static func live(_ center: DeviceApprovalCenter, computersKey: @escaping @Sendable () -> (any ContextualApprovalSigner)?) -> Self {
        Self(hasPasscode: { DeviceOwnerCheck.passcodeIsSet() }, accountKey: { [weak center] check in
            guard let center else { return .ended(.noAnswer) }
            let (key, outcome) = await center.actionKey(check: check)
            if let key { return .key(key) }
            let end: End = switch outcome {
            case .notSigned: .cancelled
            case let .refused(.retryLater(seconds)): .refused("rate_limited", retryAfterSeconds: seconds)
            case .refused(.notAuthenticated): .refused("auth_failed")
            case .outcomeUnknown, .failed: .noAnswer
            case .ready, .successorRequired, .contextMismatch, .keyUnavailable, .refused: noKey
            }
            return .ended(end)
        }, computersKey: computersKey, isForThisPhone: { [weak center] challenge in
            await center?.isThisPhone(device: challenge.signerDeviceID, key: challenge.signerKeyID) ?? false
        })
    }
}
