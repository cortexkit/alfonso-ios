import Foundation
import Observation

/// The secrets that one computer keeps for itself, as the Secrets page shows
/// and changes them.
///
/// The page reads one vault, which doesn't list what another computer keeps
/// alone. So this also reads the list of every other computer whose vault has
/// the permissions of all computers, and takes only those secrets from it.
/// Each such list has a model of its own, bound to its computer's session, so
/// whatever is done on such a card goes to that computer.
@MainActor
@Observable
final class SecretsOnOneComputer {
    /// A paired computer, named so that two with the same name can be told apart.
    struct Place: Hashable, Sendable {
        let key: String
        let name: String
    }

    /// The button beside "Delete" on a card.
    enum Offer: Hashable {
        /// Only this computer can keep the secret, so the button names it.
        case keep(Place)
        /// Several can, so a sheet asks which.
        case chooseKeeper
        case share(Place)
    }

    /// A secret that another computer than the page's keeps alone, or has just shared again.
    struct Card: Identifiable {
        let place: Place
        let entry: SecretListEntry
        /// The model over that computer's list. Its changes go only there.
        let model: SecretsViewModel
        /// False once the computer has stopped answering: the card stays, and
        /// offers nothing.
        let answers: Bool

        var id: [String] { [place.key, entry.name] }
    }

    /// The computer of a password for a program, as the page names it.
    enum ProgramPlace: Equatable {
        case paired(String)
        /// This phone has no name for the computer, so the first digits of its
        /// id tell it apart from another such computer.
        case unpaired(digits: String)
    }

    /// A password for a program of a computer whose own list isn't on the page.
    struct ProgramCard: Equatable {
        let program: SecretProgramElsewhere
        let place: ProgramPlace
        /// What its Delete button deletes, or nil for a card without one.
        let deletable: SecretPasswordElsewhere?
    }

    struct Target: Hashable {
        let key: String
        let name: String
    }

    private enum Reach { case offers, doesNotOffer, notConnected }

    static let operation = FedOperation.manageSecretSetThisComputerOnly.rawValue

    @ObservationIgnored private weak var page: SecretsViewModel?
    @ObservationIgnored private let kept: KeptOnOneComputer
    @ObservationIgnored private lazy var names = ComputerDisplayNames(
        names: Dictionary(computers.map { ($0.key, $0.name ?? "") }, uniquingKeysWith: { first, _ in first }))
    @ObservationIgnored private weak var choice: SecretKeeperChoice?

    /// Whether each computer lists the operation, once it has been asked.
    private var reach: [String: Reach] = [:]
    private var others: [String: SecretsViewModel] = [:]
    /// Computers that didn't answer the page's check and have since said that
    /// their vault has the permissions of all computers.
    private var lateFleetKeys: Set<String> = []
    /// The change waiting for the vault's answer, which may wait for the person.
    private(set) var sending: Target?
    /// What became of the last change, when it needs words.
    private(set) var notice: TroubleNote?
    /// Changes whose answer was lost. The list decides whether each was made,
    /// so it's read before the same request goes out again: while the vault's
    /// question may still be open, a second one would ask the person twice.
    @ObservationIgnored private var unanswered: [Target: SecretSharingChange] = [:]
    /// What a vault has just confirmed and its last list doesn't show yet, by
    /// computer. It holds until that computer's next list comes.
    private var confirmed: [String: (name: String, only: Bool)] = [:]
    /// Secrets that another computer shares again and the page's own list doesn't have yet. Their cards stay until it does, so
    /// that nothing disappears from the page while the computers hear of it.
    private var onTheirWay: Set<Target> = []

    init(page: SecretsViewModel, kept: KeptOnOneComputer) {
        self.page = page
        self.kept = kept
        page.onListRead = { [weak self] in
            guard let self, let key = homeKey else { return }
            listWasRead(on: key)
        }
    }

    // MARK: Computers

    private var computers: [SecretHomeComputer] { page?.home.computers ?? [] }

    private func computer(_ key: String) -> SecretHomeComputer? { computers.first { $0.key == key } }

    /// The computer whose list the page reads. Nil on a page over one vault
    /// alone, which can't say which computers there are, so nothing is offered.
    private var homeKey: String? {
        guard let page, page.home.makeSession != nil, let key = page.home.home?.computerKey, computer(key) != nil else { return nil }
        return key
    }

    var home: Place? { homeKey.map(place) }

    private func place(_ key: String) -> Place {
        Place(key: key, name: names.label(for: key) ?? HiringWords.unnamedComputer)
    }

    private var fleetKeys: Set<String> {
        guard let home = page?.home else { return [] }
        return home.fleetKeys.union(lateFleetKeys.intersection(home.silentKeys))
    }

    private func model(_ key: String) -> SecretsViewModel? { key == homeKey ? page : others[key] }

    private func other(_ computer: SecretHomeComputer) -> SecretsViewModel? {
        if let made = others[computer.key] { return made }
        guard let makeSession = page?.home.makeSession, let memberID = computer.client.vaultMemberID else { return nil }
        let made = SecretsViewModel(home: SecretsHomeModel(
            computers: computers, session: makeSession(computer.client),
            home: SecretHome.Home(computerKey: computer.key, computerName: place(computer.key).name, memberID: memberID)))
        made.onListRead = { [weak self] in self?.listWasRead(on: computer.key) }
        others[computer.key] = made
        return made
    }

    /// Whether the last read of a computer's list and operations came through.
    private func answers(_ key: String) -> Bool {
        guard let model = model(key) else { return false }
        return model.canChange && !model.isShowingStale && reach[key] != .notConnected
    }

    // MARK: Lists

    /// A computer's secrets, with what its vault has confirmed since.
    private func entries(on key: String) -> [SecretListEntry] {
        guard let entries = model(key)?.entries else { return [] }
        guard let change = confirmed[key] else { return entries }
        return entries.map { entry in
            guard entry.name == change.name else { return entry }
            var entry = entry
            entry.sharing.isKeptOnOneComputer = change.only
            return entry
        }
    }

    /// The secrets on the list that the page reads.
    var homeEntries: [SecretListEntry] { homeKey.map { entries(on: $0) } ?? page?.entries ?? [] }

    /// The secrets that each other computer keeps alone, or that work nowhere else, such as its password for `sudo`.
    var cards: [Card] {
        guard let homeKey else { return [] }
        let fleet = fleetKeys
        return computers.flatMap { computer -> [Card] in
            guard computer.key != homeKey, fleet.contains(computer.key), let model = others[computer.key] else { return [] }
            return entries(on: computer.key).filter {
                $0.isForAProgram || $0.sharing.isKeptOnOneComputer || onTheirWay.contains(Target(key: computer.key, name: $0.name))
            }.map { Card(place: place(computer.key), entry: $0, model: model, answers: answers(computer.key)) }
        }
    }

    /// Passwords for programs of computers that have no card above, because this phone isn't paired with them or can't reach them.
    var programsWithoutCard: [SecretProgramElsewhere] {
        let shown = keptNames
        return (page?.programsElsewhere ?? []).filter { shown[$0.memberID]?.contains($0.name) != true }
    }

    /// The cards of those passwords. On a page over one vault alone none can be deleted: that page can't say which computers there
    /// are, so the question before the deletion would call a paired one unpaired.
    var programCards: [ProgramCard] {
        let isOneVault = homeKey == nil
        return programsWithoutCard.map {
            ProgramCard(program: $0, place: programPlace($0.memberID), deletable: isOneVault ? nil : page?.deletable($0))
        }
    }

    /// How the page names the computer whose vault goes by `memberID`.
    func programPlace(_ memberID: String) -> ProgramPlace {
        if let paired = pairedComputer(memberID) { return .paired(place(paired.key).name) }
        let start = Self.digits(of: memberID, 8)
        let hasNamesake = (page?.programsElsewhere ?? []).contains {
            $0.memberID != memberID && Self.digits(of: $0.memberID, 8) == start && pairedComputer($0.memberID) == nil
        }
        return .unpaired(digits: hasNamesake ? Self.digits(of: memberID, 12) : start)
    }

    private func pairedComputer(_ memberID: String) -> SecretHomeComputer? {
        computers.first { $0.client.vaultMemberID == memberID }
    }

    /// The first `count` digits of a member id, after its `fed-computer:`.
    private static func digits(of memberID: String, _ count: Int) -> String {
        String(memberID.dropFirst("fed-computer:".count).prefix(count))
    }

    /// The names that other computers keep alone, by the id of their vault.
    var keptNames: [String: Set<String>] {
        Dictionary(cards.compactMap { card in computer(card.place.key)?.client.vaultMemberID.map { ($0, [card.entry.name]) } },
                   uniquingKeysWith: { $0.union($1) })
    }

    /// The permissions on those cards, by the vault's member id: the ones the
    /// page has from the computer itself.
    var keptGrants: [String: Set<String>] {
        Dictionary(cards.compactMap { card in
            computer(card.place.key)?.client.vaultMemberID.map { ($0, Set(card.entry.fleetGrants.map(\.grantID))) }
        }, uniquingKeysWith: { $0.union($1) })
    }

    /// Reads the other computers for as long as the page can be seen, each as
    /// soon as it's known that its vault lists its own secrets. `asksSilent`
    /// also asks the ones that didn't answer the page's check; without a new
    /// check nobody else would.
    func follow(asksSilent: Bool) async {
        var started: Set<String> = []
        await withTaskGroup(of: Void.self) { group in
            for await keys in Observations({ @MainActor [weak self] () -> Set<String> in
                guard let self, let page, homeKey != nil else { return [] }
                return asksSilent ? fleetKeys.union(page.home.silentKeys) : fleetKeys
            }) {
                guard !Task.isCancelled else { break }
                for key in keys where started.insert(key).inserted {
                    group.addTask { [weak self] in await self?.read(key) }
                }
            }
            group.cancelAll()
        }
    }

    /// Reads every other computer again, after the person asked for the list.
    func readAll() async {
        guard homeKey != nil else { return }
        await withTaskGroup(of: Void.self) { group in
            for key in fleetKeys { group.addTask { [weak self] in await self?.read(key) } }
        }
    }

    /// Reads one computer's list, unless it's the page's own, and whether the
    /// computer lists the operation.
    private func read(_ key: String) async {
        guard let page, let computer = computer(key) else { return }
        if key != homeKey {
            if !fleetKeys.contains(key) {
                guard await SecretVaultSession.offersHome(by: computer.client),
                      let answer = try? await computer.client.secretHome(), answer.isFleetHome else { return }
                lateFleetKeys.insert(key)
            }
            guard key != homeKey, let model = other(computer) else { return }
            await model.refresh()
        }
        let listed = await computer.client.listsOperation(Self.operation)
        // A read that was given up, as when the page went away, says nothing.
        guard !Task.isCancelled, page.home.computers.contains(where: { $0.key == key }) else { return }
        reach[key] = listed.map { $0 ? .offers : .doesNotOffer } ?? .notConnected
        updateChoice(key)
    }

    private func listWasRead(on key: String) {
        confirmed[key] = nil
        let entries = model(key)?.entries ?? []
        if key == homeKey { onTheirWay = onTheirWay.filter { target in !entries.contains { $0.name == target.name } } }
        for item in kept.items {
            guard case let .secret(name) = item else { continue }
            kept.read(item, on: key, copy: entries.first { $0.name == name }?.keptCopy)
        }
        for (target, change) in unanswered where target.key == key {
            guard entries.first(where: { $0.name == target.name })?.sharing.isKeptOnOneComputer == change.only else { continue }
            unanswered[target] = nil
            settle(change, on: key)
            if notice?.text == SignInsWords.unconfirmedChange { notice = nil }
        }
    }

    /// Reads one list again and says whether it came.
    private func readList(_ key: String) async -> Bool {
        guard let model = model(key) else { return false }
        let before = model.listsRead
        await model.refresh()
        return model.listsRead > before && !model.isShowingStale
    }

    // MARK: What a card offers

    /// Whether another computer has just been asked to keep this secret alone
    /// and `key` still lists its copy from before. "Keep only on …" there would
    /// leave the secret on both, and "Delete" would act on a copy that goes by
    /// itself, so such a row offers neither.
    func isOldCopy(_ entry: SecretListEntry, on key: String?) -> Bool {
        guard let key else { return false }
        return kept.isOldCopy(.secret(entry.name), on: key, copy: entry.keptCopy)
    }

    /// The button for a secret on the page's own list.
    func offer(for entry: SecretListEntry) -> Offer? {
        guard let homeKey, let change = entry.changeComputers, !isOldCopy(entry, on: homeKey) else { return nil }
        guard change.only else { return reach[homeKey] == .offers ? .share(place(homeKey)) : nil }
        let keepers = keepers(of: entry)
        guard let first = keepers.first else { return nil }
        return keepers.count == 1 && !mayFindMoreKeepers(of: entry) ? .keep(place(first)) : .chooseKeeper
    }

    /// The button on another computer's card.
    func offer(for card: Card) -> Offer? {
        guard card.answers, reach[card.place.key] == .offers, card.entry.changeComputers?.only == false else { return nil }
        return .share(card.place)
    }

    /// The computers that can keep a secret of the page's own list alone.
    private func keepers(of entry: SecretListEntry) -> [String] {
        computers.map(\.key).filter { key in
            guard reach[key] == .offers else { return false }
            return key == homeKey || (fleetKeys.contains(key) && answers(key) && keepableRow(on: key, for: entry) != nil)
        }
    }

    /// A computer's own row for the secret on a card, if it can be kept there.
    private func keepableRow(on key: String, for entry: SecretListEntry) -> SecretListEntry? {
        entries(on: key).first { $0.name == entry.name && (key == homeKey || $0.isSameSecret(as: entry)) }.flatMap { row in
            row.changeComputers?.only == true && !isOldCopy(row, on: key) ? row : nil
        }
    }

    /// Whether a computer that hasn't been read yet may have the secret, too.
    private func mayFindMoreKeepers(of entry: SecretListEntry) -> Bool {
        guard let page, entry.sharing.versions != nil else { return false }
        let fleet = fleetKeys
        return computers.contains { $0.key != homeKey && reach[$0.key] == nil
            && (fleet.contains($0.key) || page.home.pendingKeys.contains($0.key)) }
    }

    // MARK: The sheet

    /// The sheet's question for a secret on the page's own list. It shows the
    /// computers at once and reads each one's list anew (`fill`): a request
    /// carries only what its own computer has said since the sheet opened.
    func chooseKeeper(for entry: SecretListEntry) -> SecretKeeperChoice? {
        guard let page, let homeKey, sending == nil, offer(for: entry) == .chooseKeeper else { return nil }
        let fleet = fleetKeys
        let rows = computers.compactMap { computer -> SecretKeeperChoice.Row? in
            let key = computer.key
            guard reach[key] != .doesNotOffer else { return nil }
            if key != homeKey {
                guard fleet.contains(key) || page.home.silentKeys.contains(key) || page.home.pendingKeys.contains(key) else { return nil }
            }
            return .init(place: place(key), state: .reading)
        }
        let session = page.session
        let made = SecretKeeperChoice(entry: entry, rows: rows) { [weak page] in page?.session === session }
        choice = made
        return made
    }

    func fill(_ choice: SecretKeeperChoice) async {
        await withTaskGroup(of: Void.self) { group in
            for row in choice.rows {
                let key = row.place.key
                group.addTask { [weak self, weak choice] in
                    guard let self else { return }
                    if await key == homeKey { _ = await readList(key) }
                    await read(key)
                    guard let choice else { return }
                    await choice.set(state(of: key, for: choice.entry), for: key)
                }
            }
        }
    }

    /// A read that comes while the sheet is open changes its rows, so that a
    /// computer that went away isn't picked any more.
    private func updateChoice(_ key: String) {
        guard let choice, choice.rows.contains(where: { $0.place.key == key && $0.state != .reading }) else { return }
        choice.set(state(of: key, for: choice.entry), for: key)
    }

    /// What the sheet shows for a computer, or nil for one that it leaves out:
    /// it has no such secret, or can't keep it.
    private func state(of key: String, for entry: SecretListEntry) -> SecretKeeperChoice.State? {
        if reach[key] == .doesNotOffer { return nil }
        guard answers(key), reach[key] == .offers else { return .notConnected }
        return keepableRow(on: key, for: entry).map { .ready($0) }
    }

    /// The person's pick: the request goes to that computer, with that
    /// computer's own row.
    func keep(_ choice: SecretKeeperChoice) async {
        guard choice.isLive(), let (place, entry) = choice.review else { return }
        await change(entry, on: place.key, only: true)
    }

    // MARK: Changes

    /// "Keep only on …", for the computer whose name stood on the button.
    func keep(_ entry: SecretListEntry, on place: Place) async {
        guard place.key != homeKey else { return await change(entry, on: place.key, only: true) }
        // The card shows the page's own row; the request needs that computer's.
        await read(place.key)
        guard let row = keepableRow(on: place.key, for: entry), answers(place.key) else {
            notice = TroubleNote(SignInsWords.changedMeanwhile)
            return
        }
        await change(row, on: place.key, only: true)
    }

    func share(_ entry: SecretListEntry, on place: Place) async { await change(entry, on: place.key, only: false) }

    func clearNotice() { notice = nil }

    /// Sends one change to `key` and reads the lists again whatever the answer.
    /// The vault asks the person itself, so nothing is asked here. `entry` is
    /// the row that was on screen or read for the sheet: when the computer's
    /// list has another by now, nothing is sent.
    private func change(_ entry: SecretListEntry, on key: String, only: Bool) async {
        guard sending == nil, let computer = computer(key) else { return }
        let target = Target(key: key, name: entry.name)
        sending = target
        notice = nil
        defer { sending = nil }
        if unanswered[target] != nil {
            guard await readList(key) else {
                notice = TroubleNote(SignInsWords.unconfirmedChange)
                return
            }
            if unanswered[target] == nil { return }
        }
        guard reach[key] == .offers, model(key)?.canChange == true,
              let row = entries(on: key).first(where: { $0.name == entry.name }), row.keptCopy == entry.keptCopy,
              let change = row.changeComputers, change.only == only, !isOldCopy(row, on: key) else {
            notice = TroubleNote(SignInsWords.changedMeanwhile)
            return
        }
        let result = await SignInsClient(client: computer.client).send(change)
        unanswered[target] = nil
        switch result {
        case .done:
            Haptics.play(.success)
            settle(change, on: key)
            confirmed[key] = (entry.name, only)
        case let .refused(refusal):
            Haptics.play(.error)
            notice = refusal.note(SignInsWords.oneComputerRefusal(refusal, name: entry.name, computer: place(key).name),
                                  isChange: true, on: place(key).name)
        case .stale:
            notice = TroubleNote(SignInsWords.changedMeanwhile)
        case let .notSent(problem):
            Haptics.play(.error)
            notice = TroubleNote(SignInsWords.problem(problem))
        case .failed:
            Haptics.play(.error)
            unanswered[target] = change
            notice = TroubleNote(SignInsWords.unconfirmedChange)
        }
        async let came = readList(key)
        if let homeKey, key != homeKey { _ = await readList(homeKey) }
        if await !came, result == .done { notice = TroubleNote(SignInsWords.savedChange) }
    }

    private func settle(_ change: SecretSharingChange, on key: String) {
        let target = Target(key: key, name: change.name)
        if !change.only, key != homeKey, !homeEntries.contains(where: { $0.name == change.name }) { onTheirWay.insert(target) }
        else { onTheirWay.remove(target) }
        if change.only { kept.kept(.secret(change.name), on: key, versions: change.items) } else { kept.shared(.secret(change.name)) }
    }
}

/// The question which computer keeps a secret, while its sheet is open.
/// Nothing is picked before the person has done so.
@MainActor
@Observable
final class SecretKeeperChoice {
    enum State: Equatable {
        case reading
        /// The computer's own row, from a list read since the sheet opened.
        case ready(SecretListEntry)
        case notConnected
    }

    struct Row: Equatable {
        let place: SecretsOnOneComputer.Place
        fileprivate(set) var state: State

        var canBePicked: Bool { if case .ready = state { true } else { false } }
    }

    let entry: SecretListEntry
    private(set) var rows: [Row]
    private var pickedKey: String?
    /// Whether the page still reads the vault whose card opened the sheet.
    let isLive: @MainActor () -> Bool

    init(entry: SecretListEntry, rows: [Row], isLive: @escaping @MainActor () -> Bool) {
        self.entry = entry
        self.rows = rows
        self.isLive = isLive
    }

    var picked: SecretsOnOneComputer.Place? { rows.first { $0.place.key == pickedKey }?.place }

    /// What goes out: the picked computer with its own row.
    var review: (place: SecretsOnOneComputer.Place, entry: SecretListEntry)? {
        guard let row = rows.first(where: { $0.place.key == pickedKey }), case let .ready(entry) = row.state else { return nil }
        return (row.place, entry)
    }

    func pick(_ key: String) {
        guard rows.contains(where: { $0.place.key == key && $0.canBePicked }) else { return }
        pickedKey = key
    }

    /// Shows what a computer said. A pick ends when its computer went away,
    /// can't keep the secret, or has another row by now. Nil takes the
    /// computer off the sheet.
    func set(_ state: State?, for key: String) {
        guard let index = rows.firstIndex(where: { $0.place.key == key }) else { return }
        if pickedKey == key {
            guard case let .ready(old) = rows[index].state, case let .ready(new)? = state, old.keptCopy == new.keptCopy else {
                pickedKey = nil
                return apply(state, at: index)
            }
        }
        apply(state, at: index)
    }

    private func apply(_ state: State?, at index: Int) {
        if let state { rows[index].state = state } else { rows.remove(at: index) }
    }
}

extension SecretsOnOneComputer {
    /// Everything the page draws from here, to notice when it changes.
    struct Drawing: Equatable {
        struct Row: Equatable {
            let place: Place?
            let entry: SecretListEntry
            let offer: Offer?
            let isOldCopy: Bool
            let answers: Bool
        }

        /// What another computer's cards show of its own model.
        struct Work: Equatable {
            let revoking: Set<String>
            let revokedElsewhere: Set<String>
            let deleting: SecretDeleteTarget.ID?
            let checkingDelete: SecretDeleteTarget.ID?
            let fleet: SecretFleetPage?
        }

        let rows: [Row]
        let work: [String: Work]
        let keptNames: [String: Set<String>]
        let programs: [ProgramCard]
        let notices: [TroubleNote]
        let sending: Target?
    }

    var drawing: Drawing {
        let cards = cards
        return Drawing(
            rows: homeEntries.map { .init(place: home, entry: $0, offer: offer(for: $0), isOldCopy: isOldCopy($0, on: home?.key), answers: true) }
                + cards.map { .init(place: $0.place, entry: $0.entry, offer: offer(for: $0), isOldCopy: isOldCopy($0.entry, on: $0.place.key),
                                    answers: $0.answers) },
            work: Dictionary(cards.map { card in
                (card.place.key, .init(revoking: card.model.revoking, revokedElsewhere: card.model.revokedElsewhere,
                                       deleting: card.model.deleting, checkingDelete: card.model.checkingDelete,
                                       fleet: card.model.fleetPage))
            }, uniquingKeysWith: { first, _ in first }),
            keptNames: keptNames, programs: programCards, notices: notices, sending: sending)
    }

    /// What became of the last changes here and on the other computers' cards.
    var notices: [TroubleNote] {
        guard home != nil else { return [] }
        return others.sorted { $0.key < $1.key }.compactMap(\.value.notice) + [notice].compactMap { $0 }
    }
}
