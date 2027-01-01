import Foundation
import Observation
import SignedKit

/// What the Secrets page knows about the paired computers, and the home it
/// reads and writes through (`SecretHome`).
///
/// The page is the one place the person's agent secrets are listed, and they
/// live on one home computer. Every secret-list and change call goes through
/// the home resolved here and waits while it is unknown: a call to a vault
/// that doesn't keep the secrets is refused at best.
@MainActor
@Observable
final class SecretsHomeModel {
    enum Phase: Equatable {
        /// The computers haven't been asked yet.
        case checking
        /// The home is known; `home` keeps the secrets.
        case found(SecretHome.Home, unasked: [SecretHome.Dropout] = [])
        /// No paired computer keeps agent secrets.
        case noVault
        /// No paired computer shows a vault, and these keep theirs from this
        /// phone until somebody there allows it. `phone` is the fingerprint
        /// by which they know it.
        case vaultHeld([RemotePairingVaultHold], phone: String?)
        /// The computers disagree about where the secrets are.
        case disagreement([SecretHome.Line])
        /// Some computer couldn't be asked and no home is known, so nothing
        /// can be read or changed yet.
        case incomplete([SecretHome.Line])
        /// The home this phone had resolved before didn't answer.
        case homeUnreachable(SecretHome.Home, [SecretHome.Line])
    }

    /// The one sentence a wrong-vault refusal leaves: where the secrets are,
    /// and that nothing was sent.
    static func wrongVaultLine(_ computer: String) -> String {
        String(localized: .Secrets.secretsNothingSent(computer: computer))
    }

    private(set) var phase: Phase = .checking
    /// A page over the vault named by an approval card's statement, which
    /// identifies the computer holding the grants. The page uses that vault's
    /// list and session without asking the paired computers again.
    static func fixed(
        session: SecretVaultSession, memberID: String, computerName: String?
    ) -> SecretsHomeModel {
        let home = SecretHome.Home(
            computerKey: computerName ?? memberID, computerName: computerName, memberID: memberID)
        return SecretsHomeModel(computers: [], session: session, home: home)
    }

    /// A model over one computer and the session to it, already resolved.
    init(computers: [SecretHomeComputer], session: SecretVaultSession, home: SecretHome.Home) {
        self.computers = computers
        self.makeSession = nil
        self.fixedHome = home
        self.deadline = SecretHomeProbe.waitForDeadline
        headStart = SecretHomeProbe.headStart
        self.session = session
        self.sessionComputerKey = home.computerKey
        phase = .found(home)
        remembered = home
    }

    /// The home the last check found, kept while a later check can't reach
    /// every computer for `SecretHome`'s rules; see `SecretHome.Snapshot`.
    private(set) var remembered: SecretHome.Home?
    /// Why the last check ended as it did, when it needs a sentence.
    private(set) var notice: String?

    /// The computers whose vault has the permissions of all computers (`mode:
    /// "fleet"`), by what each said last. Each of them lists its own secrets,
    /// so one that is kept there alone can be shown. A computer that has
    /// stopped answering stays.
    private(set) var fleetKeys: Set<String> = []
    /// The computers that didn't answer the last check.
    private(set) var silentKeys: Set<String> = []

    /// What each vault said about where changes belong. Silence does not replace an answer.
    private(set) var keyEditHomeBlocks: [String: KeyEditRules.Changes] = [:]

    let computers: [SecretHomeComputer]
    /// The vault session over the home's client, made once the home is known.
    /// It is what the page's controls are built against, so the same object
    /// outlives each new check of the same home.
    private(set) var session: SecretVaultSession?
    /// Makes the session with a computer's vault, or nil for a page over one
    /// vault, which knows no other.
    let makeSession: (@MainActor (any ManagementClient) -> SecretVaultSession)?
    /// The home a card already named, which no check may replace: the page
    /// over it reads that computer's list as the card read it, without asking
    /// the paired computers anything.
    private let fixedHome: SecretHome.Home?
    @ObservationIgnored private var checkInFlight: Task<SecretHome.Home?, Never>?
    private let deadline: SecretHomeProbe.Deadline
    private let headStart: Duration
    /// The computers whose answer the running check still waits for.
    private(set) var pendingKeys: Set<String> = []

    /// A model over `computers`, whose home's session is made by `makeSession`
    /// the first time a home is resolved.
    init(
        computers: [SecretHomeComputer],
        deadline: @escaping SecretHomeProbe.Deadline = SecretHomeProbe.waitForDeadline,
        headStart: Duration = SecretHomeProbe.headStart,
        makeSession: @escaping @MainActor (any ManagementClient) -> SecretVaultSession
    ) {
        self.computers = computers
        self.makeSession = makeSession
        self.fixedHome = nil
        self.deadline = deadline
        self.headStart = headStart
    }


    /// The home found, when one is.
    var home: SecretHome.Home? {
        if case let .found(home, _) = phase { return home }
        return nil
    }

    /// The name the page uses in its sentences, once the home is known: the
    /// computer's saved name, or nil when this phone has none for it. A member
    /// id is not a name, so one never stands in here; `SecretHome.Home.displayName`
    /// is the fallback for the page's lines that must show some words either way.
    var homeName: String? { home?.computerName }

    /// The line under the page's title, naming the computer that keeps the
    /// secrets. Nil while nothing keeps them or the computers disagree: the
    /// page's own state says that instead.
    var keptLine: String? { home?.keptLine }

    /// A quiet reminder that the home answered, but some other computers didn't.
    var unaskedLine: String? {
        guard case let .found(_, unasked) = phase, !unasked.isEmpty else { return nil }
        // Keep the original pairing order across timeouts and declined queries.
        let keys = Set(unasked.map(\.computerKey))
        let pending = computers.filter { keys.contains($0.key) && pendingKeys.contains($0.key) }
        let dropped = computers.filter { keys.contains($0.key) && !pendingKeys.contains($0.key) }
        var sentences: [String] = []
        if !pending.isEmpty {
            let names = pending.map { $0.name ?? $0.key }
            sentences.append(String(localized: .Secrets.secretsAsking(names: ListFormatter.localizedString(byJoining: names))))
        }
        if !dropped.isEmpty {
            let names = dropped.map { $0.name ?? $0.key }
            sentences.append(String(localized: .Secrets.secretsSilent(names: ListFormatter.localizedString(byJoining: names))))
        }
        return sentences.joined(separator: " ")
    }

    /// Asks the computers where the secrets are again, and answers whether a
    /// home is known now. Checks are serialized, so a check started by Try
    /// again never settles on a host name a later one replaced.
    @discardableResult
    func check(
        onFound: @escaping @MainActor @Sendable (SecretHome.Home) -> Void = { _ in }
    ) async -> SecretHome.Home? {
        let previous = checkInFlight
        let task = Task { [weak self] in
            _ = await previous?.value
            guard let self else { return nil as SecretHome.Home? }
            await self.performCheck(onFound: onFound)
            return self.home
        }
        checkInFlight = task
        return await task.value
    }

    /// Join the current lookup without asking the computers a second time.
    func waitForCheck() async {
        _ = await checkInFlight?.value
    }

    private func performCheck(onFound: @escaping @MainActor @Sendable (SecretHome.Home) -> Void) async {
        // A home a card named is not asked again: its page reads that
        // computer's list as the card read it. Asking with no computers to
        // ask would resolve no vault and drop the session the page reads.
        guard fixedHome == nil else {
            if let home { onFound(home) }
            return
        }
        let previous = remembered
        phase = .checking
        var announced = false
        let publish: @MainActor @Sendable (SecretHome.Resolution, SecretHomeProbe.Reading) -> Void = {
            [self] resolution, reading in
            apply(resolution, reading: reading, previous: previous)
            if let home, !announced {
                announced = true
                onFound(home)
            }
        }
        let (resolution, reading) = await SecretHomeProbe.resolve(
            computers, remembered: previous, deadline: deadline, headStart: headStart
        ) { resolution, reading in
            // Whether that's the whole answer is asked below.
            if case .noVault = resolution { return }
            await publish(resolution, reading)
        }
        guard case .noVault = resolution else { return publish(resolution, reading) }
        let held = await RemotePairingVaultHold.computers(among: computers)
        let phone = held.isEmpty ? nil : await SecretVaultSession.thisPhoneFingerprint()
        publish(resolution, reading)
        if !held.isEmpty, case .noVault = phase {
            phase = .vaultHeld(held.map { .init(computer: $0.name ?? HiringWords.unnamedComputer) }, phone: phone)
        }
    }

    private func apply(
        _ resolution: SecretHome.Resolution, reading: SecretHomeProbe.Reading, previous: SecretHome.Home?
    ) {
        pendingKeys = Set(reading.pending.map(\.computerKey))
        for report in reading.reports {
            let block: KeyEditRules.Changes?
            switch report.result {
            case .answer(let answer): block = !answer.isHome && answer.namedMemberID != nil ? .elsewhere : nil
            case .refused(let refusal):
                switch refusal.known {
                case .secretHomeElsewhere: block = .elsewhere
                case .remoteSetupIncomplete, .secretSetupIncomplete: block = .missingSetup
                default: continue
                }
            }
            keyEditHomeBlocks[report.computerKey] = block
        }
        silentKeys = Set(reading.dropouts.map(\.computerKey))
        fleetKeys = fleetKeys.intersection(pendingKeys.union(silentKeys)).union(reading.reports.compactMap { report in
            if case let .answer(answer) = report.result, answer.isFleetHome { report.computerKey } else { nil }
        })
        // An existing session can be reused while the home is still being
        // asked, but not after it has declined this check.
        if case .incomplete = resolution, !reading.pending.isEmpty {
            phase = .checking
            guard let previous, reading.reports.contains(where: {
                $0.computerKey == previous.computerKey && $0.declinedLookup
            }) else { return }
        } else {
            let unreachableHome = previous.flatMap { home in
                reading.dropouts.contains(where: { $0.computerKey == home.computerKey }) ? home : nil
            }
            phase = Self.phase(resolution, unreachableHome: unreachableHome)
        }
        // Disagreement or no vault clears the remembered home. An
        // incomplete check then keeps whatever is still remembered, which is
        // nothing after the computers argued the home away.
        remembered = Self.remembered(resolution)
        // Without a home there is nothing to read or change, so the session
        // goes: the next home resolved makes one afresh, over that computer's
        // client as it is then.
        guard let home = Self.home(resolution) else {
            session = nil
            sessionComputerKey = nil
            return
        }
        if home.computerKey != sessionComputerKey { adopt(home) }
    }

    /// The computer whose client the page's session was made over, so a check
    /// that resolves the same home keeps the session, and with it the phone's
    /// registered keys on that computer.
    private var sessionComputerKey: String?

    private static func phase(
        _ resolution: SecretHome.Resolution, unreachableHome: SecretHome.Home?
    ) -> Phase {
        switch resolution {
        case let .found(home, unasked):
            .found(home, unasked: unasked)
        case .noVault:
            .noVault
        case let .disagreement(lines):
            .disagreement(lines)
        case let .incomplete(_, lines):
            if let unreachableHome { .homeUnreachable(unreachableHome, lines) } else { .incomplete(lines) }
        }
    }

    private static func home(_ resolution: SecretHome.Resolution) -> SecretHome.Home? {
        if case let .found(home, _) = resolution { return home }
        return nil
    }

    private static func remembered(_ resolution: SecretHome.Resolution) -> SecretHome.Home? {
        switch resolution {
        case let .found(home, _):
            home
        case let .incomplete(previous, _):
            previous
        case .noVault, .disagreement:
            nil
        }
    }

    private func adopt(_ home: SecretHome.Home) {
        guard let makeSession, let computer = computers.first(where: { $0.key == home.computerKey }) else {
            session = nil
            sessionComputerKey = nil
            return
        }
        session = makeSession(computer.client)
        sessionComputerKey = home.computerKey
    }

    // MARK: Wrong-vault recovery

    /// A call reached a vault that doesn't keep the secrets: it was refused, so
    /// nothing ran. This checks the home again and names it if found; otherwise
    /// it says the phone still can't tell which computer keeps the secrets.
    /// It doesn't resend the refused call or read the list; the person starts
    /// the next read.
    func recoverFromWrongVault() async {
        notice = nil
        let home = await check()
        guard let home else {
            notice = String(localized: .Secrets.secretsNothingSentUnknown)
            return
        }
        notice = Self.wrongVaultLine(home.displayName)
    }
}
