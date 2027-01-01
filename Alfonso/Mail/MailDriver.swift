import Foundation
import Observation
import SignedKit

/// Serializes events into one rules handle. Only the handle decides what to show or do next.
@MainActor @Observable
final class MailDriver {
    struct Computer: Sendable {
        let key: String
        let client: (any MailConnection)?
        let offers: MailOffers?
        let isLive: @Sendable () -> Bool
        let page: MailPage.Computer
    }

    enum Link {
        case gmail(URL), signIns(String), help([SharedSentence]), close
    }

    private struct ReviewKey: Hashable {
        let computer: String
        let review: MailWire.Review
    }

    private struct Connection: Hashable, Sendable {
        let key: String
        // Keep the reviewed client alive so another client can't reuse both its object address and its session number.
        let client: any MailConnection
        let session: UInt64

        static func == (left: Self, right: Self) -> Bool {
            left.key == right.key && left.client === right.client && left.session == right.session
        }

        func hash(into hasher: inout Hasher) {
            hasher.combine(key)
            hasher.combine(ObjectIdentifier(client))
            hasher.combine(session)
        }
    }

    let fonso: MailPage.Fonso
    private(set) var turn: MailPage.Turn
    private(set) var available = true
    @ObservationIgnored var link: ((Link) -> Void)?
    @ObservationIgnored var onIdle: (() -> Void)?
    @ObservationIgnored private let rules: MailPage
    @ObservationIgnored private let hands: any MailHands
    @ObservationIgnored private let clock: SendingClock
    @ObservationIgnored private let languages: [String]
    @ObservationIgnored private var computers: [String: Computer] = [:]
    @ObservationIgnored private var latestComputers: [Computer] = []
    @ObservationIgnored private let valid = LockedValue<[String: Connection]>([:])
    @ObservationIgnored private var connections: [String: Connection] = [:]
    @ObservationIgnored private var shownComputers: [MailPage.Computer]?
    @ObservationIgnored private var home: String??
    @ObservationIgnored private var names: [MailPage.Fonso]?
    @ObservationIgnored private var standings: [String: ApprovalStanding.Standing] = [:]
    @ObservationIgnored private var standingObservation = UUID()
    @ObservationIgnored private var reviews: [ReviewKey: Set<Connection>] = [:]
    @ObservationIgnored private var usedReviews: Set<ReviewKey> = []
    @ObservationIgnored private var calls: [UInt64: Task<Void, Never>] = [:]
    @ObservationIgnored private var writes: [UInt64: String] = [:]
    @ObservationIgnored private var watches: [UInt64: Task<Void, Never>] = [:]
    @ObservationIgnored private var wake: Task<Void, Never>?
    @ObservationIgnored private var wakesAt: UInt64?
    @ObservationIgnored private var load: Task<Void, Never>?
    @ObservationIgnored private var opened = false
    @ObservationIgnored private var events: [MailPage.Event] = []
    @ObservationIgnored private var handing = false

    init(fonso: MailPage.Fonso, hands: any MailHands, languages: [String], tablet: Bool, clock: SendingClock) throws {
        let rules = try MailPage(fonso, languages: languages, tablet: tablet, now: clock.real())
        self.fonso = fonso
        self.hands = hands
        self.languages = languages
        self.clock = clock
        self.rules = rules
        turn = rules.first
        take(turn)
        load = Task { [weak self] in
            let text = await hands.kept(for: fonso.id)
            guard !Task.isCancelled else { return }
            self?.send(.kept(text: text))
        }
    }

    func know(_ input: [Computer]) {
        latestComputers = input
        let next = Dictionary(uniqueKeysWithValues: input.compactMap { computer -> (String, Connection)? in
            guard let client = computer.client, let offers = computer.offers else { return nil }
            return (computer.page.key, .init(key: computer.key, client: client, session: offers.session))
        })
        valid.withLock { $0 = next }
        // The rules mark calls as possibly delivered as soon as a computer stops answering. Wait for the transport's
        // more precise verdict first, without keeping permission to write or letting a replacement session take the call.
        if writes.values.contains(where: { connections[$0] != next[$0] }) { return }
        let returned = shownComputers != nil && next.contains { key, connection in connections[key] != connection }
        standings = standings.filter { connections[$0.key] == next[$0.key] }
        connections = next
        computers = Dictionary(uniqueKeysWithValues: input.map { ($0.page.key, $0) })
        let page = input.map(\.page)
        if page != shownComputers {
            shownComputers = page
            send(.computers(computers: page))
        }
        if returned { send(.online) }
        observeStanding()
    }

    func homeIs(_ computer: String?) {
        guard home != .some(computer) else { return }
        home = .some(computer)
        send(.home(computer: computer))
    }

    func named(_ fonsos: [MailPage.Fonso]) {
        guard fonsos != names else { return }
        names = fonsos
        send(.named(agents: fonsos))
    }

    func open() {
        guard !opened else { return }
        opened = true
        observeStanding()
        send(.opened)
    }

    func close() {
        guard opened else { return }
        opened = false
        reviews.removeAll()
        link = nil
        send(.closed)
    }

    func stop() {
        guard available else { return }
        available = false
        valid.withLock { $0.removeAll() }
        for task in calls.values { task.cancel() }
        for task in watches.values { task.cancel() }
        wake?.cancel()
        load?.cancel()
        calls.removeAll()
        watches.removeAll()
        writes.removeAll()
        reviews.removeAll()
        events.removeAll()
        link = nil
    }

    func send(_ event: MailPage.Event) {
        guard available else { return }
        events.append(event)
        guard !handing else { return }
        handing = true
        defer { handing = false }
        while available, !events.isEmpty {
            let event = events.removeFirst()
            guard let next = try? rules.handle(event, at: UInt64(clamping: clock.steady()), now: clock.real()) else {
                stop()
                onIdle?()
                return
            }
            take(next)
        }
    }

    private func take(_ next: MailPage.Turn) {
        let oldAsks = turn.asks
        if next != turn { turn = next }
        for order in next.do {
            switch order {
            case .ask(let ask): start(ask)
            case .watch(let watch): start(watch)
            case .unwatch(let number): watches[number]?.cancel()
            case .keep(let text): hands.keep(text, for: fonso.id)
            case .forget: hands.keep(nil, for: fonso.id)
            case .openGmail(let address): if let url = MailWire.gmailURL(address) { link?(.gmail(url)) }
            case .openSignIns(let machine, _): if let computer = computers[machine], computer.page.signsIn { link?(.signIns(computer.key)) }
            case .openHelp: if let text = try? MailPage.help(fonso, languages: languages) { link?(.help(text)) }
            case .close: link?(.close)
            case .other: break
            }
        }
        if oldAsks != next.asks { observeStanding() }
        schedule(next.wakesAt)
        if !next.isChanging { onIdle?() }
    }

    private func start(_ ask: MailPage.Ask) {
        let op = FedOperation(rawValue: ask.operation)
        let write = op.map(MailWire.changes.contains) == true
        guard let computer = computers[ask.computer], let client = computer.client, let connection = connections[ask.computer] else {
            send(.answer(number: ask.number, answer: .notSent))
            return
        }
        if op == .mailCommit {
            guard let (_, params) = MailWire.request(operation: ask.operation, part: ask.part, body: ask.body, watch: false),
                  let review = MailWire.Review(params) else {
                send(.answer(number: ask.number, answer: .notSent))
                return
            }
            let key = ReviewKey(computer: ask.computer, review: review)
            // A review with two possible connections cannot prove which one is the connection of this press.
            guard !usedReviews.contains(key), reviews.removeValue(forKey: key) == Set([connection]) else {
                send(.answer(number: ask.number, answer: .notSent))
                return
            }
            usedReviews.insert(key)
        }
        if write { writes[ask.number] = ask.computer }
        let valid = valid
        let mayLeave: @Sendable () -> Bool = {
            (!write || computer.isLive()) && valid.withLock { $0[ask.computer] == connection }
        }
        calls[ask.number] = Task { [weak self, hands] in
            let answer = await hands.ask(ask, on: client, computerKey: computer.key, session: connection.session, mayLeave: mayLeave)
            guard let self, available else { return }
            if op == .mailPrepare, opened, let review = MailWire.Review.inAnswer(answer) {
                reviews[.init(computer: ask.computer, review: review), default: []].insert(connection)
            }
            calls[ask.number] = nil
            // Give the precise send verdict before publishing any connection loss the rules would otherwise infer from it.
            send(.answer(number: ask.number, answer: answer))
            if write {
                writes[ask.number] = nil
                know(latestComputers)
            }
        }
    }

    private func start(_ watch: MailPage.Watch) {
        guard let client = computers[watch.computer]?.client, computers[watch.computer]?.offers != nil else {
            send(.changed(watch: .ended(number: watch.number)))
            return
        }
        watches[watch.number] = Task { [weak self, hands] in
            await hands.watch(watch, on: client) { [weak self] in self?.send(.changed(watch: .new(number: watch.number))) }
            self?.watches[watch.number] = nil
            self?.send(.changed(watch: .ended(number: watch.number)))
        }
    }

    private func schedule(_ at: UInt64?) {
        guard at != wakesAt else { return }
        wake?.cancel()
        wakesAt = at
        guard let at else { return }
        wake = Task { [weak self, clock] in
            do { try await clock.sleep(until: Int64(clamping: at)) } catch { return }
            self?.wakesAt = nil
            self?.send(.woke)
        }
    }

    private func observeStanding() {
        let observation = UUID()
        standingObservation = observation
        standings = standings.filter { $0.key == turn.asks }
        guard let machine = turn.asks, let computer = computers[machine] else { return }
        let value = withObservationTracking {
            hands.standing(on: computer.key)
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.available, self.standingObservation == observation else { return }
                self.observeStanding()
            }
        }
        guard value != standings[machine] else { return }
        standings[machine] = value
        send(.standing(computer: machine, standing: value))
    }
}
