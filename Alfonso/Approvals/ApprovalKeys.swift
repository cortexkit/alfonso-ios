import Foundation
import Observation
import SignedKit

/// This phone's two keys, as the shared rules of an approval need them: whether they count on the request's computer, and their signatures.
///
/// The first one asks the person each time. The second one asks nobody and signs only single everyday permissions; the first one has to
/// have introduced it.
@MainActor
final class ApprovalKeys {
    typealias Rules = ApprovalMachine

    private let registry: ConfigConsentKeyRegistry
    private let client: (_ computer: String) -> (any ManagementClient)?
    private let clock: (_ computer: String) -> ServedClock?
    private let now: @Sendable () -> Rules.Now
    private let hasPasscode: () -> Bool

    init(registry: ConfigConsentKeyRegistry, client: @escaping (String) -> (any ManagementClient)?, clock: @escaping (String) -> ServedClock?,
         now: @escaping @Sendable () -> Rules.Now, hasPasscode: @escaping () -> Bool = DeviceOwnerCheck.passcodeIsSet) {
        (self.registry, self.client, self.clock) = (registry, client, clock)
        (self.now, self.hasPasscode) = (now, hasPasscode)
    }

    // MARK: Whether this phone may sign

    /// What decides it, without the parts that have to be looked up.
    private struct Standing: Equatable, Sendable {
        let first: ConfigConsentKeyRegistry.Registration?, second: TapKeyRegistry.Registration?, isStopped: Bool
    }

    func follow(_ about: Rules.SignsFor, couldTakeATap: Bool, tell: @escaping @MainActor (Rules.Signing) -> Void) async {
        let registry = registry, computer = about.computer
        let changes = Observations { @MainActor in
            Standing(first: registry.registration(computerID: computer), second: registry.tapKeys?.registration(computerID: computer),
                     isStopped: registry.stopped.contains(computer))
        }
        for await _ in changes {
            if Task.isCancelled { return }
            tell(await signing(about, couldTakeATap: couldTakeATap))
        }
    }

    private func signing(_ about: Rules.SignsFor, couldTakeATap: Bool) async -> Rules.Signing {
        let now = now(), clock = clock(about.computer)?.nowMillis().map { $0 - now.steady }
        func not(_ why: Rules.NotHere) -> Rules.Signing { .init(about: about, here: .not(why: why), clock: clock, second: .not) }
        // Requests that go to a vault first have pages of their own.
        guard about.vault == nil, registry.isEnabled else { return not(.notAccepted) }
        guard hasPasscode() else { return not(.noScreenLock) }
        guard let client = client(about.computer), let registration = await registry.current(computerID: about.computer, client: client),
              let key = try? registry.signer(for: registration)?.publicKeyX963() else {
            return not(registry.stopped.contains(about.computer) ? .notAccepted : .preparing)
        }
        let facts = registration.facts
        let signer = Rules.Signer(key: key, pairing: facts.deviceFingerprint, session: .init(
            computer: facts.computer, pairing: facts.deviceFingerprint, pairingID: facts.pairingID))
        return .init(about: about, here: .ready(signer: signer), clock: clock,
                     second: await second(on: about.computer, client: client, couldTakeATap: couldTakeATap))
    }

    private func second(on computer: String, client: any ManagementClient, couldTakeATap: Bool) async -> Rules.SecondKey {
        guard let tapKeys = registry.tapKeys else { return .not }
        if let held = await tapKeys.current(computerID: computer, client: client), let signer = tapKeys.signer(for: held) {
            return .known(key: signer.publicKey)
        }
        guard couldTakeATap, let key = await tapKeys.keyToIntroduce(to: client) else { return .not }
        return .new(key: key)
    }

    // MARK: Signatures

    /// One signature with the first key. `computer` is the one of the request.
    func sign(_ bytes: Data, reason: String, on computer: String) async -> (end: Rules.SignEnd, at: Int64) {
        guard hasPasscode() else { return (.notPossible(why: .noScreenLock), now().steady) }
        guard let registration = registry.registration(computerID: computer), let signer = registry.signer(for: registration) else {
            return (.keyGone, now().steady)
        }
        do {
            let (signature, at) = try await Self.signed(bytes, by: signer, reason: reason, now: now)
            return (.signature(bytes: signature), at)
        } catch {
            let end: Rules.SignEnd = switch error {
            case _ where Task.isCancelled: .cancelled
            case .signingKeyUnavailable(.authenticationRefused): .cancelled
            case .signingKeyUnavailable(.corruptStoredKey), .signingKeyUnavailable(.notCreatedYet): .keyGone
            default: .notPossible(why: .other)
            }
            return (end, now().steady)
        }
    }

    /// Reads the clock where the signature arrives. On the way to the main thread the app can be stopped, and then an old one would look new.
    private nonisolated static func signed(_ bytes: Data, by signer: any SecretApprovalSigner, reason: String,
                                           now: @Sendable () -> Rules.Now) async throws(SecretFault) -> (Data, Int64) {
        let signature = try await signer.sign(bytes, reason: reason)
        return (signature, now().steady)
    }

    func signByTap(_ bytes: Data, with key: Data) async -> Rules.SignEnd {
        guard let signer = registry.tapKeys?.signer(publicKey: key) else { return .notPossible(why: .keyGone) }
        do { return .signature(bytes: try await signer.signWithoutCheck(bytes)) } catch { return .notPossible(why: .other) }
    }

    func introduce(_ key: Data, statement: Data, signature: Data, to computer: String?) async -> Bool {
        guard let computer, let client = client(computer), let tapKeys = registry.tapKeys else { return false }
        return await tapKeys.introduce(key, statement: statement, signature: signature, to: computer, client: client)
    }
}
