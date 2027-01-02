import Foundation
import Observation
import SignedKit
import UIKit

/// Owns version readings for one account. Only a visible page can ask a computer for them.
@MainActor @Observable
final class ComputerVersions: ForgetsAccount {
    struct Peer {
        let key: String
        let name: String
        let client: (any ComputerVersionsConnection)?
        let isLive: @Sendable () -> Bool
    }

    private struct Work {
        /// Reads are numbered, so that it's known which answer was asked for after something else.
        let number: UInt64
        let permit: RevocableLease
        let task: Task<Void, Never>

        func cancel() {
            permit.revoke()
            task.cancel()
        }
    }

    private struct Known {
        var peer: Peer
        var offers: ComputerVersionOffers?
        var servicesTooOld = false
        var refused = false
        var watching: Task<Void, Never>?
        var reading: Work?
        var readsAgain = false
        /// When its last answer came, by the steady clock, and the number of its question.
        var answeredAt: Int64?
        var answered: UInt64 = 0
        /// An answer to this question or an earlier one is from before its connection began, or before the app was in front again.
        var staleUpTo: UInt64 = 0
        /// Since when it has said nothing, by the steady clock and by this phone's. A new connection is no word yet: a computer that
        /// connects over and over and never answers is as good as gone.
        var quietSince: (steady: Int64, real: Int64)
        /// By how much its clock was ahead of this phone's in that answer.
        var clockAhead: Int64?
        /// When it was lost after its last answer, by this phone's clock.
        var lostAt: Int64?
        var restored = false
    }

    private struct NoteRead {
        let row: AllComputers.PartUpdate
        let work: Work
    }

    private(set) var pages: AllComputers.Pages?
    private(set) var openNotes: Set<String> = []
    private(set) var loadingNotes: Set<String> = []
    let languages: [String]

    @ObservationIgnored let rules: AllComputers
    @ObservationIgnored private(set) var round: UpdateRound?
    @ObservationIgnored private var following = UUID()
    /// The account's main computer is updated after the others, so that what they get from it is away only once.
    @ObservationIgnored private var mainComputer: String?
    @ObservationIgnored private var findingMain: Task<Void, Never>?
    @ObservationIgnored private(set) var askedSoFar: UInt64 = 0
    @ObservationIgnored private let disk: ComputerReadings
    @ObservationIgnored private let rounds: UpdateRoundStore
    @ObservationIgnored private let accountID: String
    @ObservationIgnored private let account: RevocableLease
    @ObservationIgnored private let clock: SendingClock
    @ObservationIgnored private var known: [String: Known] = [:]
    @ObservationIgnored private var paired: [Peer] = []
    @ObservationIgnored private var order: [String] = []
    @ObservationIgnored private var statuses: [ComputerStatus] = []
    @ObservationIgnored private var times: [String: Int64] = [:]
    @ObservationIgnored private var visits: [UUID: Bool] = [:]
    @ObservationIgnored private var active: Bool
    /// Ends when the app leaves the front, so that nothing is changed on a computer that the person doesn't see any more.
    @ObservationIgnored private var front = RevocableLease()
    @ObservationIgnored private var stopped = false
    @ObservationIgnored private var polling: Task<Void, Never>?
    @ObservationIgnored private var lifecycle: [Task<Void, Never>] = []
    @ObservationIgnored private var notes: [String: NoteRead] = [:]
    @ObservationIgnored private var refusedNotes: [String: Set<String>] = [:]

    init(accountID: String, account: RevocableLease, disk: ComputerReadings, rounds: UpdateRoundStore,
         languages: [String] = Bundle.main.preferredLocalizations, clock: SendingClock = .init(), hands: UpdateRound.Hands? = nil,
         active: Bool = UIApplication.shared.applicationState != .background, followApp: Bool = true) throws {
        rules = try AllComputers()
        self.accountID = accountID
        self.account = account
        self.disk = disk
        self.rounds = rounds
        self.languages = languages
        self.clock = clock
        self.active = active
        if !active { front.revoke() }
        if let hands { round = UpdateRound(versions: self, hands: hands, clock: clock) }
        if followApp {
            lifecycle = [
                Task { [weak self] in
                    for await _ in NotificationCenter.default.notifications(named: UIApplication.willEnterForegroundNotification) {
                        self?.setActive(true)
                    }
                },
                Task { [weak self] in
                    for await _ in NotificationCenter.default.notifications(named: UIApplication.didEnterBackgroundNotification) {
                        self?.setActive(false)
                    }
                },
            ]
        }
    }

    isolated deinit { endWork() }

    func know(_ peers: [Peer]) {
        guard !stopped, account.isLive else { return }
        paired = peers
        let ended = Set(statuses.filter { $0.state == .unpaired }.map(\.key))
        let peers = peers.filter { !ended.contains($0.key) }
        let keys = Set(peers.map(\.key))
        if keys != Set(order) {
            let gone = order.filter { !keys.contains($0) }
            for key in gone {
                known[key]?.watching?.cancel()
                known[key]?.reading?.cancel()
                known[key] = nil
                times[key] = nil
            }
            if !gone.isEmpty { try? rules.forget(.ids(gone)) }
        }
        disk.retain(only: keys, account: accountID)
        order = peers.map(\.key)
        for peer in peers {
            if let former = known[peer.key], former.peer.client === peer.client {
                known[peer.key]?.peer = peer
            } else {
                let former = known[peer.key]
                former?.watching?.cancel()
                former?.reading?.cancel()
                known[peer.key] = Known(peer: peer, reading: former?.reading, answeredAt: former?.answeredAt, answered: former?.answered ?? 0,
                                        quietSince: former?.quietSince ?? now, clockAhead: former?.clockAhead, lostAt: former?.lostAt, restored: former?.restored ?? false)
                expectAnew(peer.key)
            }
        }
        if isReading { for key in order { follow(key) } }
        round?.load()
        followStandings()
    }

    /// Whether what the person confirms on this phone counts on a computer can change there at any time.
    private func followStandings() {
        let ticket = UUID()
        following = ticket
        if let round {
            withObservationTracking { for key in order { _ = round.hands.countsThere(key) } } onChange: { [weak self] in
                Task { @MainActor in
                    guard let self, self.following == ticket, !self.stopped else { return }
                    self.followStandings()
                }
            }
        }
        publish()
    }

    func report(_ statuses: [ComputerStatus]) {
        guard self.statuses != statuses, !stopped else { return }
        let previouslyAnswering = Set(self.statuses.filter { Self.answers($0.state) }.map(\.key))
        self.statuses = statuses
        let ended = Set(statuses.filter { $0.state == .unpaired }.map(\.key))
        if Set(paired.map(\.key)).subtracting(ended) != Set(order) { know(paired) }
        for key in order where !answers(key) {
            known[key]?.reading?.cancel()
            if previouslyAnswering.contains(key), known[key]?.lostAt == nil { known[key]?.lostAt = clock.now().real }
        }
        for key in order where answers(key) && !previouslyAnswering.contains(key) { read(key) }
        publish()
    }

    func followStatus(_ model: ComputersModel) {
        guard !stopped else { return }
        let statuses = withObservationTracking { model.computers } onChange: { [weak self, weak model] in
            Task { @MainActor in
                guard let self, let model else { return }
                self.followStatus(model)
            }
        }
        report(statuses)
    }

    func appear(_ visit: UUID, updates: Bool = false) {
        guard !stopped, account.isLive, visits[visit] == nil else { return }
        visits[visit] = updates
        if updates {
            round?.hands.wantStandings(true)
            findMain()
        }
        begin()
    }

    func leave(_ visit: UUID) {
        guard visits.removeValue(forKey: visit) != nil else { return }
        if !visits.values.contains(true) {
            clearNotes()
            round?.hands.wantStandings(false)
        }
        if visits.isEmpty { endReads() }
    }

    func setActive(_ active: Bool) {
        guard self.active != active, !stopped else { return }
        self.active = active
        if active {
            front = RevocableLease()
            for key in order {
                expectAnew(key)
                known[key]?.quietSince = now
            }
            begin()
        } else {
            front.revoke()
            endReads()
            clearNotes()
        }
    }

    func refresh() {
        guard isReading else { return }
        for key in order { read(key) }
    }

    func forgetAccount() {
        guard !stopped else { return }
        stopped = true
        round?.stop()
        endWork()
        clearNotes()
        try? rules.forget(.all)
        known.removeAll()
        paired.removeAll()
        times.removeAll()
        visits.removeAll()
        pages = nil
        disk.clear()
        rounds.clear()
    }

    private var isReading: Bool { active && !visits.isEmpty && !stopped && account.isLive }

    private func begin() {
        guard isReading else { return }
        for key in order { follow(key) }
        // Nobody was asked before, so nobody could say anything.
        if polling == nil { for key in order { known[key]?.quietSince = now } }
        // From page to page, an answer of the last ten seconds is new enough.
        let steady = clock.steady()
        for key in order where known[key]?.answeredAt.map({ steady - $0 >= 10_000 }) != false || !isCurrent(key) { read(key) }
        guard polling == nil else { return }
        let clock = self.clock
        polling = Task { [weak self] in
            while !Task.isCancelled {
                do { try await clock.sleep(until: clock.steady() + 60_000) } catch { break }
                self?.refresh()
            }
        }
    }

    private func endWork() {
        for task in lifecycle { task.cancel() }
        findingMain?.cancel()
        endReads()
        for read in notes.values { read.work.cancel() }
    }

    private func endReads() {
        polling?.cancel()
        polling = nil
        for key in order {
            known[key]?.reading?.cancel()
            known[key]?.watching?.cancel()
            known[key]?.watching = nil
        }
    }

    private func follow(_ key: String) {
        guard let one = known[key], one.watching == nil else { return }
        let client = one.peer.client, disk = self.disk, accountID = self.accountID
        known[key]?.watching = Task { [weak self] in
            if !one.restored {
                let bytes = await disk.kept(for: key, account: accountID)
                guard !Task.isCancelled else { return }
                self?.restore(bytes, for: key)
            }
            guard let client else { return }
            for await _ in await client.reachabilityChanges(includeSessionReplacements: true, includeCatalogChanges: true) {
                let offers = await client.computerVersionOffers()
                guard !Task.isCancelled else { break }
                self?.update(offers, for: key, client: client)
            }
        }
    }

    private func restore(_ bytes: Data?, for key: String) {
        guard isReading, known[key]?.restored == false else { return }
        if let bytes { _ = accept(bytes, for: key) }
        known[key]?.restored = true
        publish()
    }

    private func update(_ offers: ComputerVersionOffers?, for key: String, client: any ComputerVersionsConnection) {
        guard isReading, let one = known[key], one.peer.client === client else { return }
        let offers = offers.flatMap { $0.session == client.presenceSessionSerial() ? $0 : nil }
        guard one.offers != offers else { return }
        known[key]?.offers = offers
        if one.offers?.session != offers?.session || one.offers?.read != offers?.read {
            one.reading?.cancel()
            known[key]?.servicesTooOld = false
            known[key]?.refused = false
            if one.offers?.session != offers?.session { expectAnew(key) }
            read(key)
        }
        if visits.values.contains(true) { findMain() }
        publish()
    }

    private func read(_ key: String) {
        guard isReading, answers(key), let one = known[key], one.restored, one.reading == nil,
              one.peer.isLive(), let client = one.peer.client, let offers = one.offers, offers.read,
              offers.session == client.presenceSessionSerial() else { return }
        let permit = RevocableLease(), account = self.account
        let peerIsLive = one.peer.isLive
        askedSoFar += 1
        let current: @Sendable () -> Bool = { permit.isLive && account.isLive && peerIsLive() }
        let task = Task { [weak self] in
            let reply = await client.readComputerVersion(.read, session: offers.session, whileCurrent: current)
            self?.finish(reply, for: key, client: client, session: offers.session, permit: permit,
                         current: current, cancelled: Task.isCancelled)
        }
        known[key]?.reading = .init(number: askedSoFar, permit: permit, task: task)
    }

    private func finish(_ reply: ComputerVersionReply, for key: String, client: any ComputerVersionsConnection,
                        session: UInt64, permit: RevocableLease, current: @escaping @Sendable () -> Bool, cancelled: Bool) {
        guard let reading = known[key]?.reading, reading.permit === permit else { return }
        known[key]?.reading = nil
        defer {
            if known[key]?.readsAgain == true {
                known[key]?.readsAgain = false
                read(key)
            }
        }
        guard !cancelled, current(), isReading, answers(key), known[key]?.peer.client === client,
              client.presenceSessionSerial() == session else {
            if isReading && (!permit.isLive || known[key]?.offers?.session != session) { read(key) }
            return
        }
        switch reply {
        case .answer(let bytes):
            guard accept(bytes, for: key) else { return }
            known[key]?.answeredAt = clock.steady()
            known[key]?.answered = reading.number
            known[key]?.quietSince = now
            known[key]?.lostAt = nil
            known[key]?.clockAhead = times[key].map { $0 - clock.now().real }
            known[key]?.servicesTooOld = false
            known[key]?.refused = false
            let live: @Sendable () -> Bool = { current() && client.presenceSessionSerial() == session }
            disk.keep(bytes, for: key, account: accountID, whileCurrent: live)
        case .tooOld: known[key]?.servicesTooOld = true
        case .refused: known[key]?.refused = true
        case .noAnswer, .noUpdate: return
        }
        publish()
    }

    private func accept(_ bytes: Data, for key: String) -> Bool {
        guard bytes.count <= ComputerReadings.maximum, let text = String(data: bytes, encoding: .utf8),
              let reading = try? rules.answer(id: key, body: text), reading.isReadable else { return false }
        times[key] = reading.readAtMs
        return true
    }

    private static func answers(_ state: ComputerStatus.State) -> Bool {
        switch state {
        case .answering, .comingBack, .unconfirmed: true
        case .checking, .notAnswering, .unpaired: false
        }
    }

    private func answers(_ key: String) -> Bool {
        statuses.first { $0.key == key }.map { Self.answers($0.state) } == true
    }

    func reach(for key: String) -> AllComputers.Reach {
        guard answers(key), let one = known[key], one.peer.isLive() else { return .off(sinceMs: times[key]) }
        // It answers, and what it offers is read in a moment. Until then it isn't off, and the page doesn't say so for a blink.
        guard let offers = one.offers, one.peer.client?.presenceSessionSerial() == offers.session else { return .connected }
        if one.servicesTooOld { return .tooOld }
        if one.refused { return .refused }
        return offers.reach
    }

    private func publish() {
        guard account.isLive, !stopped else { return }
        let computers = facts(forRound: false), goesOn = round.map { !$0.takesTicks } ?? false
        let cannotReadNotes = order.filter { known[$0]?.offers?.notes != true }
        let first = try? rules.pages(languages: languages, computers: computers, notesRefused: [:], roundGoesOn: goesOn)
        let exclusions = (first?.updates.parts ?? []).reduce(into: [String: [String]]()) { result, part in
            let excluded = (refusedNotes[part.id] ?? []).union(cannotReadNotes)
            if !excluded.isEmpty { result[part.id] = Array(excluded) }
        }
        let next = exclusions.isEmpty ? first
            : try? rules.pages(languages: languages, computers: computers, notesRefused: exclusions, roundGoesOn: goesOn)
        for (part, read) in notes where next?.updates.parts.first(where: { $0.id == part }) != read.row { closeNotes(part) }
        for part in openNotes where next?.updates.parts.contains(where: { $0.id == part && $0.notes != nil }) != true
            && notes[part] == nil { openNotes.remove(part) }
        if pages != next { pages = next }
        round?.factsChanged()
    }
}

/// What a round of updates asks of the computers.
extension ComputerVersions {
    var isInFront: Bool { active && !stopped && account.isLive }

    func name(of key: String) -> String {
        statuses.first { $0.key == key }?.title ?? known[key]?.peer.name ?? ""
    }

    /// A page says since when a computer's facts are old, by that computer's own clock. A round needs to know for how long it has been gone, by
    /// this phone's clock.
    func facts(forRound: Bool) -> [AllComputers.Computer] {
        order.compactMap { key in
            guard let one = known[key] else { return nil }
            let reach = forRound ? reachForRound(key, one) : reach(for: key)
            return .init(id: key, name: name(of: key), main: mainComputer != nil && mainComputer == Self.fingerprint(key), reach: reach,
                         updatesFromHere: one.offers?.updates ?? .notKnown, countsThere: round?.hands.countsThere(key) ?? .notKnown,
                         clockAheadMs: one.clockAhead, isCurrent: isCurrent(key))
        }
    }

    func isConnected(_ key: String) -> Bool {
        guard answers(key), let one = known[key], one.peer.isLive(), let offers = one.offers else { return false }
        return one.peer.client?.presenceSessionSerial() == offers.session
    }

    var computers: [String] { order }

    private func reachForRound(_ key: String, _ one: Known) -> AllComputers.Reach {
        let reach = reach(for: key)
        if case .off = reach {
            // As long as the phone is still finding out whether the computer can be reached, it isn't gone.
            if [nil, .checking].contains(statuses.first(where: { $0.key == key })?.state) { return .connected }
            // After a restart of the app that's only known roughly, from the computer's last answer.
            return .off(sinceMs: one.lostAt ?? times[key])
        }
        // Connected without a word for three minutes is as good as gone. Otherwise the round would wait for it forever.
        if reach == .connected, clock.steady() - one.quietSince.steady > 180_000 { return .off(sinceMs: one.lostAt ?? one.quietSince.real) }
        return reach
    }

    /// Whether what's known of a computer is from its present connection, from after the app was last opened, and not older than a minute and a
    /// half. Every computer is asked once a minute, so an older answer means that it didn't give the next one.
    func isCurrent(_ key: String) -> Bool {
        guard let one = known[key], let answeredAt = one.answeredAt else { return false }
        return one.answered > one.staleUpTo && clock.steady() - answeredAt <= 90_000
    }

    private func expectAnew(_ key: String) { known[key]?.staleUpTo = askedSoFar }

    private var now: (steady: Int64, real: Int64) { (clock.steady(), clock.now().real) }

    /// The number of the last question that it has answered.
    func answered(_ key: String) -> UInt64 { known[key]?.answered ?? 0 }
    func hasAnswered(_ key: String, after number: UInt64) -> Bool { answered(key) > number }

    /// Asks it now, and once more if an older question is still under way.
    func readAnew(_ key: String) {
        if known[key]?.reading != nil { known[key]?.readsAgain = true } else { read(key) }
    }

    func send(_ step: ComputerUpdateStep, to key: String, whileCurrent: @escaping @Sendable () -> Bool) async -> ComputerUpdateReply {
        guard isInFront, isConnected(key), let one = known[key], let client = one.peer.client, let session = one.offers?.session else { return .noAnswer }
        let account = self.account, front = self.front, peerIsLive = one.peer.isLive
        return await client.sendComputerUpdate(step, session: session) { whileCurrent() && front.isLive && account.isLive && peerIsLive() }
    }

    private static func fingerprint(_ key: String) -> String? { HexEncoding.decode(key).map { ComputerFingerprint.of($0) } }

    /// Every computer knows it, so one answer is enough.
    private func findMain() {
        guard findingMain == nil, mainComputer == nil else { return }
        let clients = order.filter { answers($0) }.compactMap { known[$0]?.peer.client }
        findingMain = Task { [weak self] in
            for client in clients {
                if let main = await client.mainComputer() {
                    self?.mainComputer = main
                    break
                }
            }
            self?.findingMain = nil
            self?.publish()
        }
    }

    func roundChanged() { publish() }

    func keptRound() async -> UpdateRoundStore.Kept { await rounds.kept(account: accountID) }

    func keepRound(_ round: String?, stored: @escaping @MainActor (Bool) -> Void) {
        let account = self.account
        rounds.keep(round, account: accountID, whileCurrent: { account.isLive }) { isStored in Task { @MainActor in stored(isStored) } }
    }
}

extension ComputerVersions {
    func toggleNotes(_ part: String) {
        if openNotes.contains(part) {
            closeNotes(part)
        } else {
            askNotes(part)
        }
    }

    private var mayAskNotes: Bool { isReading && visits.values.contains(true) }

    private func askNotes(_ part: String) {
        guard mayAskNotes, let row = pages?.updates.parts.first(where: { $0.id == part }) else { return }
        if row.notes != nil {
            openNotes.insert(part)
            return
        }
        guard let key = row.askNotes, reach(for: key) == .connected,
              let one = known[key], let client = one.peer.client, let offers = one.offers, offers.notes else { return }
        let permit = RevocableLease(), account = self.account, peerIsLive = one.peer.isLive
        let current: @Sendable () -> Bool = {
            permit.isLive && account.isLive && peerIsLive() && client.presenceSessionSerial() == offers.session
        }
        let task = Task { [weak self] in
            let reply = await client.readComputerVersion(.notes(part: part), session: offers.session, whileCurrent: current)
            guard !Task.isCancelled, current() else {
                self?.finishNote(.noAnswer, for: part, from: key, permit: permit)
                return
            }
            self?.finishNote(reply, for: part, from: key, permit: permit)
        }
        askedSoFar += 1
        notes[part] = .init(row: row, work: .init(number: askedSoFar, permit: permit, task: task))
        openNotes.insert(part)
        loadingNotes.insert(part)
    }

    private func finishNote(_ reply: ComputerVersionReply, for part: String, from key: String, permit: RevocableLease) {
        guard notes[part]?.work.permit === permit else { return }
        closeNotes(part)
        guard mayAskNotes else { return }
        switch reply {
        case .answer(let bytes):
            guard bytes.count <= ComputerReadings.maximum, let text = String(data: bytes, encoding: .utf8),
                  let checking = try? AllComputers(), let reading = try? checking.notes(body: text), reading.isReadable,
                  reading.part == part, (try? rules.notes(body: text))?.isReadable == true else { return }
            publish()
            if pages?.updates.parts.contains(where: { $0.id == part && $0.notes != nil }) == true {
                openNotes.insert(part)
            }
        case .tooOld, .refused, .noUpdate:
            refusedNotes[part, default: []].insert(key)
            publish()
            askNotes(part)
        case .noAnswer: break
        }
    }

    private func closeNotes(_ part: String) {
        notes.removeValue(forKey: part)?.work.cancel()
        loadingNotes.remove(part)
        openNotes.remove(part)
    }

    private func clearNotes() {
        for part in Array(openNotes) { closeNotes(part) }
        refusedNotes.removeAll()
        try? rules.forgetNotes()
        publish()
    }
}
