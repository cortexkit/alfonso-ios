import Foundation
import Observation
import SignedKit

/// This phone's keys, as the shared rules of an approval need them: whether they count on the request's computer, and their signatures.
///
/// The first one asks the person each time. The second one asks nobody and signs only single everyday permissions; the first one has to
/// have introduced it. A third one is for the vaults that know this phone by its pairing. It asks the person, too.
@MainActor
final class ApprovalKeys {
    typealias Rules = ApprovalMachine

    private let registry: ConfigConsentKeyRegistry
    private let client: (_ computer: String) -> (any ManagementClient)?
    private let clock: (_ computer: String) -> ServedClock?
    private let now: @Sendable () -> Rules.Now
    private let hasPasscode: () -> Bool
    private let vaults: Vaults

    /// The vaults of this phone's computers.
    @MainActor struct Vaults {
        /// The computer whose vault goes by that id. Nil if this phone isn't paired with it.
        let computer: (_ vault: String) -> String?
        let session: (_ computer: String) -> SecretVaultSession?

        static let none = Self(computer: { _ in nil }, session: { _ in nil })
    }

    init(registry: ConfigConsentKeyRegistry, client: @escaping (String) -> (any ManagementClient)?, clock: @escaping (String) -> ServedClock?,
         now: @escaping @Sendable () -> Rules.Now, vaults: Vaults = .none, hasPasscode: @escaping () -> Bool = DeviceOwnerCheck.passcodeIsSet) {
        (self.registry, self.client, self.clock) = (registry, client, clock)
        (self.now, self.vaults, self.hasPasscode) = (now, vaults, hasPasscode)
    }

    /// The computer that checks a signature first: the one of the vault if a vault hears it first, and else the one of the request.
    func checker(of about: Rules.SignsFor) -> String? { checker(vault: about.vault?.vault, computer: about.computer) }

    /// A vault that doesn't know its own id is the one of the request's computer.
    func checker(vault: String?, computer: String) -> String? { vault.map(vaults.computer) ?? computer }

    // MARK: Whether this phone may sign

    /// What decides it, without the parts that have to be looked up.
    private struct Standing: Equatable, Sendable {
        let first: ConfigConsentKeyRegistry.Registration?, second: TapKeyRegistry.Registration?, isStopped: Bool
        /// What has to be added to this phone's steady clock to have the computer's time.
        let clock: Int64?

        /// Every reply moves the estimate of the computer's time a little, by how long it was on its way. Only a larger move means that
        /// somebody has set a clock, or that the estimate was wrong.
        func saysTheSame(as last: Self) -> Bool {
            guard first == last.first, second == last.second, isStopped == last.isStopped else { return false }
            guard let clock, let before = last.clock else { return clock == last.clock }
            return abs(clock - before) < 2_000
        }
    }

    func follow(_ about: Rules.SignsFor, couldTakeATap: Bool, tell: @escaping @MainActor (Rules.Signing) -> Void) async {
        let registry = registry, checker = checker(of: about), computer = checker ?? about.computer
        let changes = Observations { @MainActor [self] in
            Standing(first: registry.registration(computerID: computer), second: registry.tapKeys?.registration(computerID: computer),
                     isStopped: registry.stopped.contains(computer), clock: ahead(of: checker))
        }
        var told: Standing?
        for await standing in changes {
            if let told, standing.saysTheSame(as: told) { continue }
            told = standing
            while !Task.isCancelled {
                let signing = await signing(about, couldTakeATap: couldTakeATap)
                if Task.isCancelled { return }
                tell(signing)
                // Nothing here changes when that computer comes back, so it's asked again.
                guard case .not(.vaultIsAway) = signing.here else { break }
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    private func ahead(of computer: String?) -> Int64? {
        computer.flatMap(clock)?.nowMillis().map { $0 - now().steady }
    }

    private func signing(_ about: Rules.SignsFor, couldTakeATap: Bool) async -> Rules.Signing {
        let checker = checker(of: about), clock = ahead(of: checker)
        func says(_ here: Rules.SigningHere, second: Rules.SecondKey = .not) -> Rules.Signing { .init(about: about, here: here, clock: clock, second: second) }
        guard let checker else { return says(.not(why: .vaultIsElsewhere)) }
        guard hasPasscode() else { return says(.not(why: .noScreenLock)) }
        if about.vault != nil, about.namesThePairing { return says(await atAVault(checker, cardChecksToo: about.cardChecksToo)) }

        let isElsewhere = checker != about.computer
        func not(_ computer: String) -> Rules.Signing {
            guard registry.isEnabled, !registry.stopped.contains(computer) else {
                return says(.not(why: isElsewhere && computer == checker ? .notAcceptedAtTheVault : .notAccepted))
            }
            return says(.not(why: .preparing))
        }
        guard let client = client(checker), let (key, facts) = await approvalKey(on: checker) else { return not(checker) }
        if isElsewhere, about.cardChecksToo {
            // One signature for two computers, so both have to know the key that makes it.
            guard let there = await approvalKey(on: about.computer) else { return not(about.computer) }
            guard there.key == key else { return says(.not(why: .notAcceptedAtTheVault)) }
        }
        return says(.ready(signer: Self.signer(key, facts)),
                    second: about.vault == nil ? await second(on: checker, client: client, couldTakeATap: couldTakeATap) : .not)
    }

    /// Whether this phone can sign at a computer outside of a request, such as for what an installation allows for good. It says so once at the
    /// beginning, and again whenever its key or the computer's answer to it changes.
    func follow(_ computer: String, tell: @escaping @MainActor (Rules.SigningHere) -> Void) async {
        let registry = registry
        let changes = Observations { @MainActor in
            Standing(first: registry.registration(computerID: computer), second: nil, isStopped: registry.stopped.contains(computer), clock: nil)
        }
        for await _ in changes {
            let here = await signingHere(on: computer)
            if Task.isCancelled { return }
            tell(here)
        }
    }

    private func signingHere(on computer: String) async -> Rules.SigningHere {
        guard hasPasscode() else { return .not(why: .noScreenLock) }
        guard registry.isEnabled, !registry.stopped.contains(computer) else { return .not(why: .notAccepted) }
        guard let (key, facts) = await approvalKey(on: computer) else { return .not(why: .preparing) }
        return .ready(signer: Self.signer(key, facts))
    }

    private static func signer(_ key: Data, _ facts: ConfigConsentComputerFacts) -> Rules.Signer {
        .init(key: key, pairing: facts.deviceFingerprint, session: .init(
            computer: facts.computer, pairing: facts.deviceFingerprint, pairingID: facts.pairingID))
    }

    private func approvalKey(on computer: String) async -> (key: Data, facts: ConfigConsentComputerFacts)? {
        guard registry.isEnabled, let client = client(computer), let registration = await registry.current(computerID: computer, client: client),
              let key = try? registry.signer(for: registration)?.publicKeyX963() else { return nil }
        return (key, registration.facts)
    }

    /// Whether a vault takes the key by which it knows this phone's pairing. The vault gets the key first if it doesn't have it.
    private func atAVault(_ computer: String, cardChecksToo: Bool) async -> Rules.SigningHere {
        // The request's computer knows this phone by its other key, and there's only one signature for both.
        guard !cardChecksToo, let session = vaults.session(computer) else { return .not(why: .vaultRefusesThisPhone) }
        switch await session.prepare() {
        case .ready:
            guard let identity = await session.approvalIdentity() else { return .not(why: .preparing) }
            return .ready(signer: .init(key: identity.key, pairing: identity.pairing, session: nil))
        case .keyConflict, .cannotHoldKeys: return .not(why: .vaultRefusesThisPhone)
        case let .notRegistered(.refused(refusal)):
            if session.remotePairingHold(for: refusal) != nil {
                return .not(why: await session.approvalIdentity().map { .vaultWantsAWord(phone: $0.pairing) } ?? .vaultRefusesThisPhone)
            }
            if refusal.known?.isRetryable == true { return .not(why: .vaultIsAway) }
            let takesNoPhones = ["not_found", "phone_access_off", "unknown_method"].contains(refusal.code)
            return .not(why: takesNoPhones ? .vaultTakesNoPhones : .vaultRefusesThisPhone)
        case .notRegistered: return .not(why: .vaultIsAway)
        }
    }

    /// Whether that computer has this phone's key in the session that is open now. It gets the key first if it doesn't.
    func isKnown(on computer: String) async -> Bool { await approvalKey(on: computer) != nil }

    /// The vault has said that it doesn't know this phone's key.
    func registerAgain(on computer: String) async { await vaults.session(computer)?.registerAgain() }

    private func second(on computer: String, client: any ManagementClient, couldTakeATap: Bool) async -> Rules.SecondKey {
        guard let tapKeys = registry.tapKeys else { return .not }
        if let held = await tapKeys.current(computerID: computer, client: client), let signer = tapKeys.signer(for: held) {
            return .known(key: signer.publicKey)
        }
        guard couldTakeATap, let key = await tapKeys.keyToIntroduce(to: client) else { return .not }
        return .new(key: key)
    }

    // MARK: Signatures

    /// One signature with the key that the checking computer knows.
    func sign(_ bytes: Data, reason: String, for about: Rules.SignsFor) async -> (end: Rules.SignEnd, at: Int64) {
        guard let checker = checker(of: about) else { return (.keyGone, now().steady) }
        if about.vault != nil, about.namesThePairing {
            guard let session = vaults.session(checker) else { return (.keyGone, now().steady) }
            return await sign { () async throws(SecretFault) in try await session.signApproval(bytes, reason: reason) }
        }
        return await sign(bytes, reason: reason, on: checker)
    }

    /// The same for something that no request asks for.
    func sign(_ bytes: Data, reason: String, on computer: String) async -> (end: Rules.SignEnd, at: Int64) {
        guard let registration = registry.registration(computerID: computer), let signer = registry.signer(for: registration) else {
            return (.keyGone, now().steady)
        }
        return await sign { () async throws(SecretFault) in try await signer.sign(bytes, reason: reason) }
    }

    private func sign(_ sign: @Sendable () async throws(SecretFault) -> Data) async -> (end: Rules.SignEnd, at: Int64) {
        guard hasPasscode() else { return (.notPossible(why: .noScreenLock), now().steady) }
        do {
            let (signature, at) = try await Self.timed(sign, now: now)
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
    private nonisolated static func timed(_ sign: @Sendable () async throws(SecretFault) -> Data,
                                          now: @Sendable () -> Rules.Now) async throws(SecretFault) -> (Data, Int64) {
        let signature = try await sign()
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
