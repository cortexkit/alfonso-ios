import Foundation
import Observation
import os
import SignedKit
import UIKit

/// What Fonsos can get, what of it is installed on which computer, and the review before something is installed.
///
/// The shared rules decide: the crates `phone-catalog` and `phone-install` of github.com/cortexkit/alfonso-rules, with the sentences of
/// `package-words`. Here is only what they can't do themselves: every piece of work that a turn names is done once, and its end goes back to
/// them. The pages ask for what they draw.
///
/// There's one for as long as the account stays, because an installation goes on when its page is closed, and also after a new start of the app.
@MainActor
@Observable
final class CatalogDriver {
    typealias Rules = CatalogRules

    struct Computer {
        /// Its public key in hex.
        let id: String
        let name: String
        /// The id by which computers speak about each other. Nil while the phone doesn't know it.
        var machine: String?
        /// Nil while the app has no connection for it yet. It's still a paired computer, whose installations under way aren't forgotten.
        let client: (any CatalogConnection)?
        /// The pairing over which a key may be saved there. Nil in a test, and while no account is known.
        var lease: PairedLease?
        /// Whether something may still be changed there. It's asked on any thread, right before a change leaves.
        var isLive: @Sendable () -> Bool = { true }
    }

    struct Names: Equatable {
        /// By their ids.
        var fonsos: [String: String] = [:]
        var projects: [String: String] = [:]
    }

    /// Each goes up when what it names looks different now, so a page is only drawn again for its own news.
    private(set) var listChanges: UInt64 = 0
    private(set) var sheetChanges: UInt64 = 0
    private(set) var reviewChanges: UInt64 = 0
    private(set) var textChanges: UInt64 = 0
    private(set) var packageChanges: [Rules.PackageKey: UInt64] = [:]
    /// Whether the account has been left. Whoever still shows this driver has to go.
    private(set) var hasStopped = false
    /// Whether the rules couldn't begin, or have failed again and again. Nothing can be drawn then, and "Try again" begins anew.
    var hasFailed: Bool {
        _ = listChanges
        return rules == nil && !hasStopped
    }
    /// Whether what was kept from the last start is there. Until then nothing says that there's nothing.
    private(set) var hasBegun = false
    /// The same for the rules that are in use now.
    @ObservationIgnored private var hasRestored = false

    /// A list of some hundred rows is only read from the rules when it has changed.
    @ObservationIgnored private var drawn: Rules.List?
    /// The same goes for a review, which can have hundreds of lines and stays while the person ticks.
    @ObservationIgnored private var drawnReview: Rules.Review??
    @ObservationIgnored private var rules: Rules?
    /// Each failure of the rules begins new ones, and an end that belongs to earlier ones is nobody's.
    @ObservationIgnored private var starts = 0
    /// How often the rules have failed lately. Rules that fail each time would ask the computers without an end.
    @ObservationIgnored private var failures: (count: Int, since: Int64) = (0, 0)
    /// Revoked when the rules that asked for a request are replaced, so that a late request isn't sent any more.
    @ObservationIgnored private var lifetime = RevocableLease()
    @ObservationIgnored private var computers: [Computer] = []
    @ObservationIgnored private var names = Names()
    @ObservationIgnored private var following: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var offers: [String: CatalogOffers] = [:]
    /// What isn't over yet, by the number that the rules gave it. The rules never cancel a change; only a failure of theirs does, and leaving the
    /// account. Nobody knows then whether it has arrived.
    @ObservationIgnored private var work: [UInt64: Task<Void, Never>] = [:]
    @ObservationIgnored private var alarm: (at: Int64, task: Task<Void, Never>)?
    /// The question who is there, by the number of its signature. When the rules don't wait for it any more, iOS takes it off the screen.
    @ObservationIgnored private var signature: (id: UInt64, task: Task<Void, Never>)?
    /// Whether this phone can sign at each computer, while the Catalog is on the screen, and what the rules have heard about it.
    @ObservationIgnored private var signers: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var signingHere: [String: ApprovalMachine.SigningHere] = [:]
    @ObservationIgnored private var toldSigning: [String: Signing] = [:]

    private struct Signing: Equatable {
        let place: ApprovalMachine.Computers
        let here: ApprovalMachine.SigningHere
    }
    /// Which pages are open, for rules that take the place of broken ones.
    @ObservationIgnored private var openPackages: [Rules.PackageKey: Int] = [:]
    @ObservationIgnored private var view = View()
    @ObservationIgnored private var isOnScreen = false

    private struct View: Equatable {
        var filter = Rules.Filter.all
        var search = ""
        var top: Rules.PackageKey?
    }

    @ObservationIgnored private let hands: any CatalogHands
    @ObservationIgnored private let lists: KeptLists?
    @ObservationIgnored private let requests: CatalogRequestStore?
    @ObservationIgnored private let clock: SendingClock
    /// How far the clock of a computer is ahead of this phone's, as its cards have said it.
    @ObservationIgnored private let clockAhead: (_ computer: String) -> Int64?
    @ObservationIgnored private let languages: [String]
    private static let log = Logger(subsystem: "io.cortexkit.alfonso", category: "catalog")

    init(computers: [Computer], hands: any CatalogHands, lists: KeptLists? = nil, requests: CatalogRequestStore? = nil, clock: SendingClock = .init(),
         clockAhead: @escaping (_ computer: String) -> Int64? = { _ in nil }, languages: [String] = Bundle.main.preferredLocalizations) {
        (self.computers, self.hands, self.lists, self.requests) = (computers, hands, lists, requests)
        (self.clock, self.clockAhead, self.languages) = (clock, clockAhead, languages)
        begin()
        for computer in computers { follow(computer) }
    }

    isolated deinit { endWork() }

    /// For leaving the account. What has left the phone already can't be called back, and a page that is still open shows nothing any more.
    func stop() {
        endWork()
        hasStopped = true
        changed([.list, .sheet, .review, .text], packages: Array(openPackages.keys))
    }

    private func endWork() {
        lifetime.revoke()
        for task in following.values { task.cancel() }
        for task in work.values { task.cancel() }
        for task in signers.values { task.cancel() }
        alarm?.task.cancel()
        signature?.task.cancel()
        (following, work, signers, alarm, signature, rules) = ([:], [:], [:], nil, nil, nil)
    }

    // MARK: What is drawn

    var list: Rules.List? {
        _ = listChanges
        if drawn == nil { drawn = ask { (rules, now) throws(Refusal) in try rules.list(now: now) } }
        return drawn
    }

    func package(_ key: Rules.PackageKey) -> Rules.Package? {
        _ = packageChanges[key]
        return ask { (rules, now) throws(Refusal) in try rules.package(key, now: now) }
    }

    /// The open review of an installation, an update or an approval, without what the computer has found out.
    var sheet: Rules.Sheet? {
        _ = sheetChanges
        return ask { (rules, now) throws(Refusal) in try rules.sheet(now: now) } ?? nil
    }

    /// What the computer has found out for it. It's only read again when it has changed.
    var review: Rules.Review? {
        _ = reviewChanges
        if let drawnReview { return drawnReview }
        guard let read = ask({ (rules, now) throws(Refusal) in try rules.review(now: now) }) else { return nil }
        drawnReview = .some(read)
        return read
    }

    /// The sign-ins of the open review, for a question to its computer.
    func needs() -> Rules.Needs? { ask { (rules, now) throws(Refusal) in try rules.needs(now: now) } ?? nil }

    /// What this phone has asked for or shows about that package and that isn't settled for the person.
    func underWay(_ key: Rules.PackageKey) -> [Rules.UnderWay] {
        _ = packageChanges[key]
        return ask { (rules, _) throws(Refusal) in try rules.underWay(key) } ?? []
    }

    /// Whether something that the person has said yes to may still be under way.
    private var hasRequests: Bool { requests?.holdsAny == true }

    func picture(of key: Rules.PackageKey) -> String? {
        if let row = list?.rows.first(where: { $0.key == key }) { return row.picture }
        // Under the categories the list has no rows of its own.
        guard case let .page(page) = package(key) else { return nil }
        return page.picture
    }

    var clockNow: Int64 { clock.steady() }
    var hasSeveralComputers: Bool { computers.count > 1 }
    func computer(_ id: String) -> Computer? { computers.first { $0.id == id } }

    /// The plugins of one category.
    func shelf(_ code: String) -> [Rules.Row]? {
        _ = listChanges
        return ask { (rules, now) throws(Refusal) in try rules.shelf(code, now: now) } ?? nil
    }

    func text(_ id: UInt64, offset: UInt64 = 0) -> Rules.Text? {
        _ = textChanges
        return ask { (rules, _) throws(Refusal) in try rules.text(id, offset: offset) } ?? nil
    }

    private func ask<Answer>(_ question: (Rules, Rules.Now) throws(Refusal) -> Answer) -> Answer? {
        guard let rules else { return nil }
        do throws(Refusal) { return try question(rules, now) } catch {
            Self.log.error("the rules for the Catalog gave no answer to a page: \(String(describing: error), privacy: .public)")
            // A page is drawn inside observation, so new rules begin outside of it, and only if these are still in use.
            if case .panicked = error { Task { [weak self] in if self?.rules === rules { self?.beginAnew() } } }
            return nil
        }
    }

    private var now: Rules.Now {
        let real = Int64((clock.real().timeIntervalSince1970 * 1_000).rounded(.down))
        return .init(steady: clock.steady(), real: real, lasting: real)
    }

    // MARK: What the person does

    /// The Catalog comes to the screen, or the app comes back to the front with it.
    func appears() {
        guard !isOnScreen else { return }
        isOnScreen = true
        beginAgainIfNeeded()
        tellThatItIsOpen()
        followSigners()
        reach()
    }

    /// Whoever looks at the Catalog wants to know what is installed, also on a computer that nothing else asks at the moment. An installation
    /// under way has to be asked about as well.
    private func reach() {
        guard isOnScreen || hasRequests else { return }
        for computer in computers where offers[computer.id] == nil {
            if let client = computer.client { Task { await client.reach() } }
        }
    }

    func leaves() {
        guard isOnScreen else { return }
        isOnScreen = false
        handle(.closes)
        for task in signers.values { task.cancel() }
        signers = [:]
    }

    func tryAgain() {
        beginAgainIfNeeded()
        reach()
        handle(.tryAgain)
    }

    func look(filter: Rules.Filter? = nil, search: String? = nil, top: Rules.PackageKey?? = nil) {
        var next = view
        if let filter { next.filter = filter }
        if let search { next.search = search }
        if let top { next.top = top }
        guard next != view else { return }
        view = next
        handle(.looks(filter: next.filter, search: next.search, top: next.top))
    }

    /// `seen` is what stood on the switch that the person has tapped.
    func setAutomaticUpdates(_ on: Bool, seen: UInt64) { handle(.tapSwitch(seen: seen, on: on, requestKey: UUID().uuidString)) }

    /// The page of a package. Each opening needs its closing.
    func opens(_ key: Rules.PackageKey) {
        openPackages[key, default: 0] += 1
        handle(.packageOpens(key: key))
    }

    func closes(_ key: Rules.PackageKey) {
        guard let visits = openPackages[key] else { return }
        openPackages[key] = visits > 1 ? visits - 1 : nil
        handle(.packageCloses(key: key))
    }

    /// Opens the review that a button on this package's page has offered. Nothing opens when the page looks different by now.
    func review(_ key: Rules.PackageKey, _ tap: Rules.Tap) { handle(.open(key: key, version: tap.version, command: tap.command)) }
    func closeReview() { handle(.closeSheet) }

    /// Installs what is on this page, and nothing else.
    func yes(_ sheet: Rules.Sheet) {
        guard let review = sheet.reviewID, let digest = sheet.reviewDigest else { return }
        handle(.yes(version: sheet.version, choices: sheet.choices, review: review, digest: digest, key: UUID().uuidString.lowercased()))
    }

    func choose(_ choice: String, in list: String, on: Bool, version: UInt64) { handle(.choose(version: version, list: list, choice: choice, on: on)) }
    func allow(_ access: Rules.Access, _ on: Bool) { handle(.tickAccess(version: access.version, package: access.package, on: on)) }
    /// The last one of these rows was on the screen.
    func rowsWereRead(_ id: UInt64) { handle(.rowsWereRead(id: id)) }
    func readTicksAgain() { handle(.readTicksAgain) }
    func checkAgain() {
        reach()
        handle(.checkAgain)
    }
    func openSource(_ tap: Rules.TextTap) { handle(.openSource(version: tap.version, package: tap.package)) }
    func openFiles(_ tap: Rules.TextTap) { handle(.openFiles(version: tap.version, package: tap.package)) }
    func readTextAgain() { handle(.readAgain) }
    func closeText() { handle(.closeText) }

    // MARK: Computers and names

    func know(_ next: [Computer]) {
        let before = Dictionary(computers.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let after = Dictionary(next.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        computers = next
        for (id, computer) in before where after[id]?.client !== computer.client {
            following.removeValue(forKey: id)?.cancel()
            // With another connection everything that was asked over the old one is over.
            if offers.removeValue(forKey: id) != nil, after[id] != nil { handle(.sessionDown(computer: id)) }
        }
        if said != toldComputers { tellComputers() }
        for computer in next where following[computer.id] == nil { follow(computer) }
        if next.contains(where: { $0.client != nil && before[$0.id]?.client !== $0.client }) { reach() }
        for (id, computer) in before where after[id]?.client !== computer.client {
            signers.removeValue(forKey: id)?.cancel()
            (signingHere[id], toldSigning[id]) = (nil, nil)
        }
        if isOnScreen { followSigners() }
        tellSigning()
    }

    func know(_ names: Names) {
        guard names != self.names else { return }
        self.names = names
        tellNames()
        tellSigning()
    }

    @ObservationIgnored private var toldComputers: [Rules.Computer] = []

    private var said: [Rules.Computer] {
        let modules = ModuleNames.names.map { Rules.Named(id: $0, name: $1) }.sorted { $0.id < $1.id }
        return computers.map { .init(key: $0.id, name: $0.name, machine: $0.machine, modules: modules) }
    }

    private func tellComputers() {
        toldComputers = said
        handle(.computers(computers: toldComputers))
    }

    private func tellNames() {
        func named(_ names: [String: String]) -> [Rules.Named] { names.map { .init(id: $0, name: $1) }.sorted { $0.id < $1.id } }
        handle(.names(fonsos: named(names.fonsos), projects: named(names.projects)))
    }

    private func followSigners() {
        for computer in computers where signers[computer.id] == nil {
            let id = computer.id, states = hands.signing(on: id)
            signers[id] = Task { [weak self] in
                for await here in states {
                    guard let self else { return }
                    signingHere[id] = here
                    tellSigning()
                }
            }
        }
    }

    /// The permissions behind the ticks name computers and Fonsos, and the rules show them by the names that this phone has for them.
    private func tellSigning() {
        let vaults = Dictionary(computers.compactMap { computer in computer.client?.vaultMemberID.map { (computer.id, $0) } }, uniquingKeysWith: { first, _ in first })
        let known = ApprovalDesk.Names(computers: Dictionary(computers.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first }),
                                       machineIDs: Dictionary(computers.compactMap { one in one.machine.map { (one.id, $0) } }, uniquingKeysWith: { first, _ in first }),
                                       fonsos: names.fonsos)
        for (id, here) in signingHere {
            let place = ApprovalDesk.ruleNames(for: id, names: known, vaultIDs: vaults, computerKeys: computers.map(\.id)).computers
            let next = Signing(place: place, here: here)
            guard next != toldSigning[id] else { continue }
            toldSigning[id] = next
            handle(.signing(computer: id, place: place, signing: here))
        }
    }

    private func follow(_ computer: Computer) {
        guard let client = computer.client else { return }
        let id = computer.id
        following[id] = Task { [weak self] in
            // The first one comes at once.
            for await _ in await client.reachabilityChanges(includeSessionReplacements: true, includeCatalogChanges: true) {
                let offers = await client.catalogOffers()
                guard !Task.isCancelled, let self else { return }
                take(offers, of: id)
            }
        }
    }

    private func take(_ now: CatalogOffers?, of computer: String) {
        let before = offers[computer]
        guard now != before else { return }
        offers[computer] = now
        guard let now else {
            handle(.sessionDown(computer: computer))
            return reach()
        }
        if before?.session != now.session { handle(.sessionUp(computer: computer)) }
        handle(.offers(computer: computer, review: now.reviews, switch: now.changesSwitch))
    }

    // MARK: The rules

    private func begin() {
        starts += 1
        lifetime = RevocableLease()
        toldComputers = said
        let app = Rules.App(languages: languages, device: UIDevice.current.userInterfaceIdiom == .pad ? .iPad : .iPhone,
                            check: DeviceOwnerCheck.current().inWords)
        do throws(Refusal) {
            // Before the first unlock nothing can be read, so this driver is only made for the screen.
            let now = now, begun = try Rules(start: .init(now: now, computers: toldComputers, records: requests?.found() ?? [], app: app))
            rules = begun
            take(begun.firstTurn, at: now)
        } catch { return Self.log.fault("the rules for the Catalog couldn't begin") }
        if names != Names() { tellNames() }
        hasRestored = lists == nil
        guard let lists else { return hasBegun = true }
        let start = starts, wanted = [Self.publicList] + computers.map { Self.list(of: $0.id) }
        Task { [weak self] in
            let kept = await lists.found(wanted)
            guard let self, start == starts else { return }
            // One that has answered meanwhile keeps its answer; the rules see to that.
            for (name, bytes) in kept { handle(.restore(name: name, bytes: bytes)) }
            hasRestored = true
            if !hasBegun { hasBegun = true }
            tellThatItIsOpen()
        }
    }

    /// What was kept only counts until the first reading begins. So the rules hear that somebody looks at the Catalog after it's back.
    private func tellThatItIsOpen() {
        if isOnScreen, hasRestored { handle(.opens) }
    }

    /// The names that the rules give to what they keep.
    private static let publicList = "public"
    private static func list(of computer: String) -> String { "computer-\(computer)" }

    /// After a failure the new rules hear how things stand. A request that was on its way is asked about, as after a new start of the app.
    private func beginAnew() {
        lifetime.revoke()
        for task in work.values { task.cancel() }
        alarm?.task.cancel()
        signature?.task.cancel()
        (work, alarm, signature, rules) = ([:], nil, nil, nil)
        changed([.list, .sheet, .review, .text], packages: Array(openPackages.keys))
        if clock.steady() - failures.since > 60_000 { failures = (0, clock.steady()) }
        failures.count += 1
        guard failures.count < 4 else { return }
        beginWithTheSameView()
    }

    /// Whoever comes back to the Catalog after its rules have given up, or presses "Try again", begins anew.
    private func beginAgainIfNeeded() {
        guard rules == nil, !hasStopped else { return }
        failures = (0, clock.steady())
        beginWithTheSameView()
    }

    private func beginWithTheSameView() {
        begin()
        toldSigning = [:]
        tellSigning()
        for (computer, now) in offers {
            handle(.sessionUp(computer: computer))
            handle(.offers(computer: computer, review: now.reviews, switch: now.changesSwitch))
        }
        if view != View() { handle(.looks(filter: view.filter, search: view.search, top: view.top)) }
        for (key, visits) in openPackages { for _ in 0..<visits { handle(.packageOpens(key: key)) } }
        tellThatItIsOpen()
        changed([.list, .sheet, .review, .text], packages: Array(openPackages.keys))
    }

    private func handle(_ event: Rules.Event) {
        guard let rules else { return }
        let now = now
        do throws(Refusal) { take(try rules.handle(event, now: now), at: now) } catch {
            guard case let .badRequest(part) = error else {
                Self.log.fault("the rules for the Catalog have failed")
                return beginAnew()
            }
            // A tap on something that looks different by now is refused like this, too.
            Self.log.notice("the rules for the Catalog refused a \(part, privacy: .public)")
        }
    }

    private func changed(_ what: [Rules.Change], packages: [Rules.PackageKey]) {
        for one in what {
            switch one {
            case .list: (drawn, listChanges) = (nil, listChanges &+ 1)
            case .sheet: sheetChanges &+= 1
            case .review: (drawnReview, reviewChanges) = (nil, reviewChanges &+ 1)
            case .text: textChanges &+= 1
            case .package, .project, .other: break
            }
        }
        for key in packages where openPackages[key] != nil { packageChanges[key, default: 0] &+= 1 }
    }

    // MARK: Doing what a turn names

    /// `now` is the moment that the rules have heard with the event.
    private func take(_ turn: Rules.Turn, at now: Rules.Now) {
        for id in turn.forget + turn.close { work.removeValue(forKey: id)?.cancel() }
        let hands = hands
        for fetch in turn.fetches { run(fetch.id) { .fetched(id: fetch.id, end: await hands.fetch(fetch)) } }
        for ask in turn.asks {
            let asked = clock.steady(), client = client(ask.computer)
            run(ask.id) { [weak self] in
                let end = if let client { await hands.read(ask, at: client) } else { Rules.ReadEnd.noAnswer }
                return .heard(id: ask.id, end: end, asked: asked, clockAhead: self?.clockAhead(ask.computer))
            }
        }
        for watch in turn.open { open(watch) }
        for call in turn.calls { send(call, decidedAt: now.steady) }
        sign(turn)
        wake(at: turn.wakeAt)
        for unexpected in turn.unexpected { hands.note(unexpected) }
        changed(turn.changed, packages: turn.packages)
        // Last, because each of its ends is the next event.
        keep(turn)
    }

    private func client(_ id: String) -> (any CatalogConnection)? { computer(id)?.client ?? nil }

    /// Its end counts only while the rules still wait for it.
    private func run(_ id: UInt64, _ job: @escaping @MainActor () async -> Rules.Event) {
        let start = starts
        work[id] = Task { [weak self] in
            let end = await job()
            guard let self, start == starts, work.removeValue(forKey: id) != nil else { return }
            handle(end)
        }
    }

    private func open(_ watch: Rules.Watch) {
        let start = starts, client = client(watch.computer), hands = hands
        run(watch.id) {
            if let client {
                await hands.watch(watch, at: client) { [weak self] body in
                    guard let self, start == starts, work[watch.id] != nil else { return }
                    handle(.noticed(id: watch.id, body: body))
                }
            }
            return .watchEnded(id: watch.id)
        }
    }

    private func send(_ call: Rules.Call, decidedAt decided: Int64) {
        guard let computer = computer(call.computer), let client = computer.client else { return run(call.id) { .ended(id: call.id, end: .notSent) } }
        let steady = clock.steady, isLive = computer.isLive, hands = hands, lifetime = lifetime
        run(call.id) {
            // iOS can have stopped the app right before it leaves, for hours. An installation that nobody expects any more doesn't begin then.
            let end = await hands.change(call, at: client) {
                lifetime.isLive && isLive() && call.beginWithinMs.map { steady() - decided < $0 } ?? true
            }
            return .ended(id: call.id, end: end)
        }
    }

    private func sign(_ turn: Rules.Turn) {
        if let signature, turn.signing != signature.id {
            signature.task.cancel()
            self.signature = nil
        }
        guard let toSign = turn.sign else { return }
        let start = starts, hands = hands, sheet = sheet
        let task = Task { [weak self] in
            let reason = sheet.map { CauseText().string($0.title) } ?? ""
            let end = if let sheet { await hands.sign(toSign.bytes, reason: reason, on: sheet.computer) } else { ApprovalMachine.SignEnd.keyGone }
            guard let self, start == starts else { return }
            if signature?.id == toSign.id { signature = nil }
            handle(.signed(id: toSign.id, end: end))
        }
        signature = (toSign.id, task)
    }

    private func keep(_ turn: Rules.Turn) {
        if let lists, let rules {
            for item in turn.store {
                // Nothing to keep under this name means that what is there goes.
                do { lists.keep(try rules.toStore(item.name), for: item.name) } catch { Self.log.error("a list of the Catalog wasn't kept") }
            }
        }
        guard let requests else { return turn.records.forEach { handle(.notKept(key: $0.key)) } }
        let start = starts
        var ends = turn.records.map { requests.write($0) ? Rules.Event.kept(key: $0.key) : .notKept(key: $0.key) }
        ends += turn.unseal.map { .found(key: $0, bytes: requests.signed($0)) }
        for key in turn.drop { requests.delete(key) }
        for end in ends where start == starts { handle(end) }
    }

    private func wake(at moment: Int64?) {
        guard moment != alarm?.at else { return }
        alarm?.task.cancel()
        alarm = moment.map { moment in
            (moment, Task { [weak self, clock] in
                guard (try? await clock.sleep(until: moment)) != nil else { return }
                // iOS has stopped the app in between. What came for it meanwhile is handled first, because a tick ends what is overdue.
                if clock.steady() - moment > 1_000, (try? await clock.sleep(until: clock.steady() + 1_000)) == nil { return }
                guard !Task.isCancelled, let self else { return }
                alarm = nil
                handle(.tick)
            })
        }
    }
}
