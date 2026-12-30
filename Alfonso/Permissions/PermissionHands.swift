import AlfonsoBase
import Foundation
import os
import SignedKit
import SubcFed

/// What the shared rules for permissions can't do themselves: calls and this phone's signature. Each of these ends once.
protocol PermissionHands: Sendable {
    /// Reads the whole list of a computer.
    func read(_ call: PermissionRules.Call) async -> PermissionRules.ReadEnd
    /// Asks a computer what has to be signed. It changes nothing there.
    func prepare(_ call: PermissionRules.Prepare) async -> PermissionRules.ReadEnd
    /// Ends a permission or a refusal, once. A lost answer is looked for, and the call doesn't go again.
    func end(_ call: PermissionRules.Call) async -> PermissionRules.CallEnd
    /// Ends the note about restored permissions on a computer. False if it hasn't said so.
    func putAway(_ note: PermissionRules.Seen) async -> Bool
    /// Whether that computer offers this to this phone. False as long as it hasn't said so.
    func offers(_ operation: FedOperation, on computer: String) async -> Bool

    /// Why this phone can't sign for that computer now. Nil if it can.
    func blocked(on computer: String) async -> PermissionRules.Blocked?
    /// The key that signs for that computer.
    func publicKey(for computer: String) async -> Data?
    /// The system asks whether it's the person, with `reason`. A cancelled task closes that question.
    func sign(_ bytes: Data, reason: String, for computer: String) async -> PermissionRules.SignEnd
    /// The time there, or this phone's own while the computer hasn't said it.
    func time(on computer: String) async -> PermissionRules.SignTime

    /// For the app's own record. It holds no word of an answer.
    func note(_ unexpected: PermissionRules.Unexpected)
}

/// The hands of the shared rules for permissions in this app.
struct AppPermissionHands: PermissionHands {
    private typealias Rules = PermissionRules
    private static let log = Logger(subsystem: "io.cortexkit.alfonso", category: "permissions")

    /// Nil when this phone isn't paired with that computer any more.
    let client: @MainActor @Sendable (_ computer: String) -> (any ManagementClient)?
    /// The computer's own clock.
    let clock: @MainActor @Sendable (_ computer: String) -> ServedClock?
    let registry: ConfigConsentKeyRegistry
    var hasPasscode: @MainActor @Sendable () -> Bool = { DeviceOwnerCheck.passcodeIsSet() }
    var now: @Sendable () -> Date = { Date() }

    // MARK: Calls

    func read(_ call: PermissionRules.Call) async -> PermissionRules.ReadEnd {
        guard call.operation == .listAll else { return .noAnswer }
        return await ask(.permissionsListAll, call.params, on: call.computer)
    }

    func prepare(_ call: PermissionRules.Prepare) async -> PermissionRules.ReadEnd {
        await ask(.permissionsPrepare, call.params, on: call.computer)
    }

    private func ask(_ operation: FedOperation, _ params: String, on computer: String) async -> PermissionRules.ReadEnd {
        guard let client = await client(computer) else { return .noAnswer }
        return await RuleManagement.read(client, method: operation.rawValue, params: params)
    }

    func end(_ call: PermissionRules.Call) async -> PermissionRules.CallEnd {
        guard call.operation == .revoke, let client = await client(call.computer) else { return .notSent }
        // The request can wait long for a connection. If the computer is unpaired or the account changes until then, it isn't sent.
        let pairing = (client as? FedManagementClient)?.pairingLifetime
        // The computer can wait minutes for the person's check before it answers, so a lost answer is looked for that long, too.
        return await RuleManagement.change(client, method: FedOperation.permissionsRevoke.rawValue, params: call.params,
                                           timeout: PermissionRevokeAttempt.replyAllowance,
                                           dispatchAllowed: { pairing?.isCurrent ?? true })
    }

    func putAway(_ note: PermissionRules.Seen) async -> Bool {
        guard let client = await client(note.computer), let params = RuleManagement.object(note.params) else { return false }
        return (try? await client.callTracked(method: FedOperation.permissionsWentBackSeen.rawValue, params: params)) != nil
    }

    func offers(_ operation: FedOperation, on computer: String) async -> Bool {
        await client(computer)?.listsOperation(operation.rawValue) == true
    }

    // MARK: The signature

    func blocked(on computer: String) async -> PermissionRules.Blocked? {
        guard await hasPasscode() else { return .noScreenLock }
        guard await registry.isEnabled, await !registry.stopped.contains(computer) else { return .notAccepted }
        return await signer(for: computer) == nil ? .preparing : nil
    }

    func publicKey(for computer: String) async -> Data? { await signer(for: computer).flatMap { try? $0.publicKeyX963() } }

    func sign(_ bytes: Data, reason: String, for computer: String) async -> PermissionRules.SignEnd {
        guard await hasPasscode(), let signer = await signer(for: computer) else { return .notPossible }
        do { return .signature(bytes: try await signer.sign(bytes, reason: reason)) } catch {
            guard case .signingKeyUnavailable(.authenticationRefused) = error, !Task.isCancelled else {
                return Task.isCancelled ? .notVerified : .notPossible
            }
            return .notVerified
        }
    }

    func time(on computer: String) async -> PermissionRules.SignTime {
        if let there = await clock(computer)?.nowMillis() { return .init(ms: there, clock: .computer) }
        return .init(ms: Int64(now().timeIntervalSince1970 * 1_000), clock: .phone)
    }

    /// The key that asks the person, once that computer knows it in the session that is open now.
    private func signer(for computer: String) async -> (any SecretApprovalSigner)? {
        guard await registry.isEnabled, let client = await client(computer),
              let registration = await registry.current(computerID: computer, client: client) else { return nil }
        return await registry.signer(for: registration)
    }

    func note(_ unexpected: PermissionRules.Unexpected) {
        Self.log.error("a computer's answer about permissions couldn't be read: \(unexpected.part, privacy: .public) \(unexpected.code, privacy: .public)")
    }
}
