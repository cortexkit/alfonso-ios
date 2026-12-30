import Foundation
import Observation
import SignedKit
import UIKit

/// The one open request of this app: its page, what the shared rules are told about it, and who may close it. The lists of requests belong to
/// `ElicitationStore`, which hands every card on as it came.
///
/// There's one for the whole app. An answer goes on when its page is closed, and is still under way when the page is opened again.
@MainActor @Observable
final class ApprovalDesk {
    typealias Rules = ApprovalMachine

    /// One paired computer, by the key that it was paired with.
    struct Computer {
        let id: String
        let client: any ManagementClient
        let clock: ServedClock
        /// Its vault, for what a vault has to allow first.
        var vault: (@MainActor () -> SecretVaultSession?)? = nil
    }

    /// What this phone calls the things that a request can name.
    struct Names: Equatable {
        /// By the key of the computer.
        var computers: [String: String] = [:]
        /// The machine id of each computer, by its key.
        var machineIDs: [String: String] = [:]
        var fonsos: [String: String] = [:]
        var projects: [String: String] = [:]
        var workspaces: [String: String] = [:]
        /// What the vault's list calls a saved key, by its id.
        var saved: [String: String] = [:]
    }

    /// The things on the open request whose names this phone may not have read yet, each by its id.
    struct Unnamed: Equatable {
        var project: String?, saved: String?
    }

    private(set) var showing = ApprovalDriver.Showing()
    /// The request on the page. The rules change it themselves when a newer one takes its place.
    private(set) var open: Request?

    struct Request: Hashable { let computer: String, id: String }

    /// Called once when an open request is over, so that it leaves the lists at once.
    @ObservationIgnored var onSettled: ((Request) -> Void)?

    /// Called once for each request that names something, so that its name can be read. The page says it as soon as ``Names`` has it.
    @ObservationIgnored var onUnnamed: ((Unnamed) -> Void)?
    @ObservationIgnored private var lookedUp: Unnamed?

    /// The clock of the page and of its rules.
    @ObservationIgnored let now: @Sendable () -> Rules.Now
    @ObservationIgnored private let driver: ApprovalDriver
    @ObservationIgnored private let field: ApprovalField
    @ObservationIgnored private let computers: [Computer]
    @ObservationIgnored private let names: () -> Names
    @ObservationIgnored private let fingerprint: @Sendable () async -> String?
    @ObservationIgnored private var ownDevice: String?
    /// The request that the page was opened for.
    @ObservationIgnored private var asked: Request?
    @ObservationIgnored private var settled = Set<Request>()
    @ObservationIgnored private var proofs: [String: Rules.AppProof] = [:]
    /// The computers whose last reading failed, so that a page that waits for one is read again when it answers.
    @ObservationIgnored private var away = Set<String>()
    /// The computers whose last reading succeeded. What waits to go to a vault goes when its computer answers again.
    @ObservationIgnored private var here = Set<String>()
    /// Brings signed answers and signed records on their way. There's only this one, because it goes on with what the disk has.
    @ObservationIgnored let answers: VaultAnswers?
    @ObservationIgnored private let running = Running()
    @ObservationIgnored private let standings: ApprovalStandings?
    @ObservationIgnored private let standingPage = UUID()

    /// Ends the tasks with the desk.
    private final class Running {
        var tasks: [Task<Void, Never>] = []
        var observers: [any NSObjectProtocol] = []
        deinit {
            tasks.forEach { $0.cancel() }
            observers.forEach(NotificationCenter.default.removeObserver)
        }
    }

    /// `date` is the phone's time of day.
    convenience init(computers: [Computer], registry: ConfigConsentKeyRegistry, names: @escaping () -> Names, date: @escaping @Sendable () -> Date,
                     kept: VaultAnswerStore = AppStores.current.vaultAnswers, recoveryKeys: RecoveryKeyLog = AppStores.current.recoveryKeys, canCheckOwner: Bool = true,
                     fingerprint: @escaping @Sendable () async -> String?) {
        let byID = Dictionary(computers.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let field = ApprovalField(), now: @Sendable () -> Rules.Now = { AppApprovalHands.moment(date()) }
        let calls = ApprovalCalls(client: { @MainActor in byID[$0]?.client }, clock: { @MainActor in byID[$0]?.clock },
                                  now: now, clockAhead: { PhoneClockCheck.shared.aheadOfPhone() })
        let vaults = ApprovalKeys.Vaults(computer: { vault in computers.first { $0.client.vaultMemberID == vault }?.id }, session: { byID[$0]?.vault.flatMap { $0() } })
        let keys = ApprovalKeys(registry: registry, client: { byID[$0]?.client }, clock: { byID[$0]?.clock }, now: now, vaults: vaults,
                                hasPasscode: { canCheckOwner && DeviceOwnerCheck.passcodeIsSet() })
        let answers = VaultAnswers(hands: AppVaultAnswerHands(calls: calls, keys: keys, moment: now), store: kept, computers: Set(byID.keys))
        self.init(computers: computers, hands: AppApprovalHands(calls: calls, keys: keys, field: field, answers: answers, recoveryKeys: recoveryKeys,
                                                               canCheckOwner: canCheckOwner, now: now), field: field,
                  answers: answers, names: names, now: now, fingerprint: fingerprint, standings: registry.approvalStandings)
    }

    init(computers: [Computer], hands: any ApprovalHands, field: ApprovalField = ApprovalField(), answers: VaultAnswers? = nil, names: @escaping () -> Names,
         now: @escaping @Sendable () -> Rules.Now = { AppApprovalHands.moment() }, fingerprint: @escaping @Sendable () async -> String?,
         standings: ApprovalStandings? = nil) {
        (self.computers, self.names, self.fingerprint, self.field) = (computers, names, fingerprint, field)
        (self.now, self.answers) = (now, answers)
        self.standings = standings
        driver = ApprovalDriver(hands: hands)
        running.tasks = [
            Task { [driver] in await driver.run() },
            Task { [weak self, showings = driver.showings] in
                for await showing in showings { self?.take(showing) }
            },
            Task { [weak self] in
                var said: Names?
                for await names in Observations({ [weak self] in self?.names() }) where names != said {
                    said = names
                    self?.sayNames()
                }
            },
        ]
        if let answers {
            running.tasks += [
                Task { await answers.run() },
                Task { [driver] in for await news in answers.news { driver.tell(.vault(news)) } },
            ]
        }
        if let standings {
            let ids = Set(computers.map(\.id))
            running.tasks.append(Task { [driver] in
                var previous: [String: ApprovalStanding.Standing] = [:]
                for await current in Observations({
                    Dictionary(uniqueKeysWithValues: ids.map { ($0, standings.owners[$0]?.standing ?? .notKnown) })
                }) {
                    for (computer, standing) in current where (previous[computer] ?? .notKnown) != standing {
                        driver.tell(.standing(computer: computer, standing: standing))
                    }
                    previous = current
                }
            })
        }
        // The check of the person makes the app inactive for a moment, which doesn't count as leaving it. Both are told while the notification
        // is posted: a task for each could run after the app was asleep, and then in the wrong order.
        running.observers = [(UIApplication.didEnterBackgroundNotification, false), (UIApplication.willEnterForegroundNotification, true)].map { name, isInFront in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { [driver] _ in
                driver.tell(.inFront(isInFront: isInFront))
                // A request that couldn't be read before the app went away is read again.
                if isInFront { driver.tell(.lookAgain) }
            }
        }
    }

    /// The app can open a request while it's still in the back, and no private text may be fetched there.
    @ObservationIgnored var isInFront: () -> Bool = { UIApplication.shared.applicationState != .background }

    #if DEBUG
    func finishReadingForTest() async { await driver.finishReadingForTest() }
    #endif

    // MARK: The page

    /// Opens a request. With its card the page is there at once; without one it's read first.
    func show(_ request: Request, card: ServedCard?, entry: SealedTextEntry) {
        guard let computer = computers.first(where: { $0.id == request.computer }) else { return }
        field.entry = entry
        settled.remove(request)
        standings?.front(standingPage)
        (open, asked, showing) = (request, request, ApprovalDriver.Showing())
        sayNames()
        sayProof(of: computer)
        driver.tell(.inFront(isInFront: isInFront()))
        let came = card.map { Rules.Came(computer: request.computer, card: $0.json, age: age($0.asked)) }
        guard ownDevice == nil else { return driver.tell(.open(opening(request, came))) }
        Task { [weak self, fingerprint] in
            let own = await fingerprint()
            guard let self else { return }
            // Without an answer it's asked again with the next request.
            ownDevice = own
            if asked == request { driver.tell(.open(opening(request, came))) }
        }
    }

    /// `request` is what the page was opened for, so a page that goes away late doesn't close the next one.
    func close(_ entry: SealedTextEntry) {
        // The next page has already taken the field over when this one is gone, and what was typed here still has to go.
        entry.wipe()
        guard field.entry === entry else { return }
        field.entry = nil
        standings?.front(standingPage)
        (open, asked, showing) = (nil, nil, ApprovalDriver.Showing())
        driver.tell(.close)
    }

    /// Whether the open page is this one's. A page over it, such as one on a sheet, takes its place until that one is closed.
    func isHeld(by entry: SealedTextEntry) -> Bool { field.entry === entry }
    var isFree: Bool { field.entry == nil }

    func tell(_ event: Rules.Event) { driver.tell(event) }

    func name(of computer: String) -> String? { names().computers[computer] }

    private func opening(_ request: Request, _ card: Rules.Came?) -> Rules.Opening {
        .init(computer: request.computer, id: request.id, card: card, names: ruleNames(for: request.computer),
              ownDevice: ownDevice)
    }

    private func take(_ showing: ApprovalDriver.Showing) {
        // What was still on its way when the page was closed, or when another request was opened.
        guard let open, let asked, showing.opened == .init(computer: asked.computer, id: asked.id) else { return }
        let before = self.showing.page
        self.showing = showing
        if let computer = showing.needsStanding, let card = showing.page?.id {
            standings?.front(standingPage, computer: computer, page: .settings(card: card))
        } else { standings?.front(standingPage) }
        guard let page = showing.page else { return }
        if let before, before.id == page.id, let pattern = Self.feedback(from: before.state, to: page.state) { Haptics.play(pattern) }
        let request = Request(computer: open.computer, id: page.id)
        if request != open { self.open = request }
        let unnamed = Unnamed(project: page.what?.spending?.projectID ?? page.what?.media?.projectID, saved: page.what?.spending?.credentialID)
        if unnamed != Unnamed(), unnamed != lookedUp {
            lookedUp = unnamed
            onUnnamed?(unnamed)
        }
        if case .settled = page.state, settled.insert(request).inserted { onSettled?(request) }
    }

    /// What the phone plays when the open request changes. Only an answer that was given on this page is felt: one that is opened when it's over,
    /// or that another device answers, stays still.
    static func feedback(from old: Rules.State, to new: Rules.State) -> Haptics.Pattern? {
        let isLate: Bool
        switch old {
        case .sending, .atTheVault: isLate = false
        // The answer had left, and only now it's known what became of it.
        case .unsure, .notKnown: isLate = true
        default: return nil
        }
        switch new {
        case let .settled(settled): return settled.by == .thisPhone ? .success : .warning
        // The computer has refused it, or the request says something else now.
        case .open where !isLate: return .warning
        default: return nil
        }
    }

    // MARK: What the lists bring

    /// A computer's whole list of waiting requests, also those that this app can't read.
    func listed(_ cards: [Data], asked: ContinuousClock.Instant, on computer: Int) {
        guard let computer = answered(computer), open?.computer == computer.id else { return }
        driver.tell(.listed(.init(computer: computer.id, cards: cards, age: age(asked))))
    }

    /// One request came by itself, also one that is over: only that says later what became of something that was allowed.
    func came(_ card: ServedCard, on computer: Int) {
        guard let computer = answered(computer), open?.computer == computer.id else { return }
        driver.tell(.came(.init(computer: computer.id, card: card.json, age: age(card.asked))))
    }

    /// The computer has answered, whatever it said.
    @discardableResult
    func answered(_ index: Int) -> Computer? {
        guard computers.indices.contains(index) else { return nil }
        let computer = computers[index]
        sayProof(of: computer)
        if here.insert(computer.id).inserted { answers?.tell(computer.id, isHere: true) }
        if away.remove(computer.id) != nil, open?.computer == computer.id { driver.tell(.lookAgain) }
        return computer
    }

    func didNotAnswer(_ index: Int) {
        guard computers.indices.contains(index) else { return }
        let id = computers[index].id
        if here.remove(id) != nil { answers?.tell(id, isHere: false) }
        if away.insert(id).inserted, open?.computer == id { driver.tell(.connectionEnded) }
    }

    private func age(_ asked: ContinuousClock.Instant) -> Rules.Age {
        .init(asked: AppApprovalHands.steady(asked), clockAhead: PhoneClockCheck.shared.aheadOfPhone())
    }

    private func sayProof(of computer: Computer) {
        let proof: Rules.AppProof = switch computer.client.ownProofReading {
        case .noProof, .accepted(sessionProven: .some(false)): .notProven
        case .accepted(sessionProven: .some(true)): .proven
        case .accepted(sessionProven: nil), .unknown, nil: .notKnown
        }
        guard proofs.updateValue(proof, forKey: computer.id) != proof else { return }
        driver.tell(.appProof(computer: computer.id, proof: proof))
    }

    // MARK: Names

    private func sayNames() {
        let names = names()
        driver.tell(Self.appWords(names, vaultIDs: vaultIDs, computerKeys: computers.map(\.id)))
        if let open { driver.tell(.names(ruleNames(for: open.computer))) }
    }

    private var vaultIDs: [String: String] {
        Dictionary(computers.compactMap { computer in computer.client.vaultMemberID.map { (computer.id, $0) } },
                   uniquingKeysWith: { first, _ in first })
    }

    static func appWords(_ names: Names, vaultIDs: [String: String], computerKeys: [String]) -> Rules.App {
        // A signed permission names a computer by its machine id, or by its vault.
        var computers: [String: String] = [:]
        for key in computerKeys {
            guard let name = names.computers[key] else { continue }
            for id in [names.machineIDs[key], vaultIDs[key]].compactMap({ $0 }) { computers[id] = name }
        }
        return Rules.App(languages: Bundle.main.preferredLocalizations, device: UIDevice.current.userInterfaceIdiom == .pad ? .ipad : .iphone,
                         check: DeviceOwnerCheck.current().inWords, computers: computers, fonsos: names.fonsos, projects: names.projects,
                         workspaces: names.workspaces, providers: ProviderNames.byID, saved: names.saved)
    }

    private func ruleNames(for id: String) -> Rules.Names {
        Self.ruleNames(for: id, names: names(), vaultIDs: vaultIDs, computerKeys: computers.map(\.id))
    }

    static func ruleNames(for id: String, names: Names, vaultIDs: [String: String], computerKeys: [String]) -> Rules.Names {
        return .init(
            computer: names.computers[id] ?? "",
            vaults: computerKeys.compactMap { key in
                guard let vault = vaultIDs[key], let name = names.computers[key] else { return nil }
                return .init(id: vault, name: name)
            },
            computers: .init(
                thisComputer: names.machineIDs[id].map { .known(id: $0) } ?? .notKnown, thisVault: vaultIDs[id],
                ownNames: computerKeys.compactMap { key in
                    guard let machine = names.machineIDs[key], let name = names.computers[key] else { return nil }
                    return .init(machineID: machine, name: name)
                },
                ownFonsos: names.fonsos.keys.sorted().compactMap { id in names.fonsos[id].map { .init(agentID: id, name: $0) } }))
    }
}

/// One card exactly as its computer has sent it.
struct ServedCard: Equatable, Sendable {
    let json: Data
    /// When the reading started that has brought it. The computer read its clock after that.
    let asked: ContinuousClock.Instant

    init?(_ wire: Any, asked: ContinuousClock.Instant) {
        guard JSONSerialization.isValidJSONObject(wire),
              let json = try? JSONSerialization.data(withJSONObject: wire, options: [.sortedKeys, .withoutEscapingSlashes]) else { return nil }
        (self.json, self.asked) = (json, asked)
    }

    /// Each reading carries the time at which it was served, so two readings of one unchanged card always differ. Whether a card has changed is
    /// said by what is read from it.
    static func == (_: Self, _: Self) -> Bool { true }
}

extension DeviceOwnerCheck {
    /// Its name in the sentences of the shared rules.
    var inWords: ApprovalMachine.App.Check {
        switch self {
        case .faceID: .faceID
        case .touchID: .touchID
        case .passcode: .screenLock
        }
    }
}
