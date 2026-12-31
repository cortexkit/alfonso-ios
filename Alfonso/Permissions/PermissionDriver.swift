import Foundation
import Observation
import os
import SignedKit
import UIKit

/// The permissions of all paired computers, and everything that the person does with them.
///
/// The shared rules decide: the crate `phone-permissions` of github.com/cortexkit/alfonso-rules, with the sentences of `permission-words`. Here is
/// only what they can't do themselves: every piece of work that a turn names is done once, and its end goes back to them. The pages ask
/// for what they draw, and each change here has them ask again.
///
/// There's one for as long as the pairings stay as they are, because a revoke and signed records go on when their page is closed.
@MainActor
@Observable
final class PermissionDriver {
    typealias Rules = PermissionRules

    struct Computer: Equatable, Sendable {
        /// Its public key in hex.
        let id: String
        let name: String
        /// The id by which computers speak about each other. Nil while the phone doesn't know it.
        var machine: String?
    }

    /// Goes up with every change of what a page can show.
    private(set) var changes: UInt64 = 0
    /// Whether what was kept from the last start is there. Until then nothing says that there's nothing.
    private(set) var hasBegun = false

    @ObservationIgnored private var rules: Rules?
    /// Each failure of the rules begins new ones, and an end that belongs to earlier ones is nobody's.
    @ObservationIgnored private var starts = 0
    @ObservationIgnored private var computers: [Computer] = []
    @ObservationIgnored private var fonsos: [Rules.Fonso] = []
    /// The computers that are being read.
    @ObservationIgnored private var reading: [String: Int] = [:]
    @ObservationIgnored private var readAgain: Set<String> = []
    /// The question of the system that is open, by the number that the rules gave it.
    @ObservationIgnored private var signing: (id: UInt64, work: Task<Void, Never>)?

    @ObservationIgnored private let hands: any PermissionHands
    @ObservationIgnored private let delivery: VaultAnswers?
    @ObservationIgnored private let disk: KeptLists?
    @ObservationIgnored private let now: @Sendable () -> Date
    /// How old a list is goes by the steady part of this clock, which nobody can set.
    @ObservationIgnored private let clock: SendingClock
    /// How many pages read the lists now, and when the rules want to go on reading a computer that has just started.
    @ObservationIgnored private var pagesInFront = 0
    @ObservationIgnored private var wakeAt: Int64?
    @ObservationIgnored private var alarm: (at: Int64, task: Task<Void, Never>)?
    /// How long after one reading the next one begins. Tests shorten it.
    @ObservationIgnored private let readInterval: Duration
    @ObservationIgnored private var following: [Task<Void, Never>] = []
    private static let log = Logger(subsystem: "io.cortexkit.alfonso", category: "permissions")

    /// `delivery` brings signed records to their computer. Without it nothing can be signed.
    init(computers: [Computer], hands: any PermissionHands, delivery: VaultAnswers? = nil, disk: KeptLists? = nil,
         now: @escaping @Sendable () -> Date = { Date() }, clock: SendingClock = .init(),
         readInterval: Duration = .seconds(30)) {
        (self.computers, self.hands, self.delivery, self.disk, self.now) = (computers, hands, delivery, disk, now)
        (self.clock, self.readInterval) = (clock, readInterval)
        begin()
        if let delivery {
            following = [Task { [weak self] in for await news in delivery.recordsNews() { self?.hear(news) } }]
        }
    }

    /// Knows from now on what `names` says, now and after every change of what it reads.
    func follow(_ names: @escaping @MainActor () -> (computers: [Computer], fonsos: [Rules.Fonso])) {
        following.append(Task { [weak self] in
            for await said in Observations({ names() }) {
                guard let self else { return }
                know(said.computers)
                know(said.fonsos)
            }
        })
    }

    isolated deinit {
        following.forEach { $0.cancel() }
        signing?.work.cancel()
        alarm?.task.cancel()
    }

    // MARK: What is drawn

    func page() -> Rules.Page? { ask { (rules) throws(Refusal) in try rules.page(steady: clock.steady()) } }
    func holder(_ key: Rules.HolderKey) -> Rules.HolderPage? { ask { (rules) throws(Refusal) in try rules.holder(key, now: millis) } }
    func search(_ text: String) -> Rules.Search? { ask { (rules) throws(Refusal) in try rules.search(text, now: millis) } }
    /// The question, the sheet or what became of it. `cannotSign` as `blocked(for:)` has said it.
    func asking(cannotSign: Rules.Blocked? = nil) -> Rules.Asking? { ask { (rules) throws(Refusal) in try rules.asking(cannotSign: cannotSign) } ?? nil }
    /// For the page of a connection, which has its own words for its rules.
    func serviceRules(on computer: String) -> [Rules.ServiceRule] { ask { (rules) throws(Refusal) in try rules.serviceRules(computer: computer) } ?? [] }
    /// Why this phone can't sign a sheet for that computer now. Nil if it can.
    func blocked(on computer: String) async -> Rules.Blocked? { await hands.blocked(on: computer) }

    private func ask<Answer>(_ question: (Rules) throws(Refusal) -> Answer) -> Answer? {
        // A page that has asked is drawn again after the next change.
        _ = changes
        guard let rules else { return nil }
        do throws(Refusal) { return try question(rules) } catch {
            Self.log.error("the rules for permissions gave no answer to a page")
            return nil
        }
    }

    private var millis: Int64 { Int64((now().timeIntervalSince1970 * 1_000).rounded(.down)) }

    // MARK: What the page and the app say

    /// What the person did. The end of work comes from here and never through this.
    func tell(_ event: Rules.Event) { handle(event) }

    /// Reads each computer that isn't being read, now and every 30 seconds, until the calling task ends. For a page that is on the screen.
    func follow() async {
        pagesInFront += 1
        setAlarm()
        defer {
            pagesInFront -= 1
            setAlarm()
        }
        while !Task.isCancelled {
            read()
            try? await Task.sleep(for: readInterval)
        }
    }

    /// A computer that has just started doesn't have all its parts yet, so it's read again sooner. Behind another page nothing is read.
    private func setAlarm() {
        let next = pagesInFront > 0 ? wakeAt : nil
        guard next != alarm?.at else { return }
        alarm?.task.cancel()
        alarm = next.map { moment in
            (moment, Task { [weak self, clock] in
                guard (try? await clock.sleep(until: moment)) != nil, let self else { return }
                alarm = nil
                handle(.wake(steady: clock.steady()))
            })
        }
    }

    func read() {
        let due = computers.map(\.id).filter { reading[$0, default: 0] == 0 }
        if !due.isEmpty { handle(.read(computers: due)) }
    }

    /// Reads a computer on which something has just changed. An answer that is still on its way can be from before that, so it's read once more
    /// after it.
    func read(only computer: String) {
        guard computers.contains(where: { $0.id == computer }) else { return }
        if reading[computer, default: 0] == 0 { handle(.read(computers: [computer])) } else { readAgain.insert(computer) }
    }

    /// The names of the computers and the machine ids that are known by now.
    func know(_ computers: [Computer]) {
        guard computers != self.computers else { return }
        self.computers = computers
        handle(.computers(computers: said(computers)))
    }

    func know(_ fonsos: [Rules.Fonso]) {
        guard fonsos != self.fonsos else { return }
        self.fonsos = fonsos
        handle(.fonsos(fonsos: fonsos))
    }

    /// The person has read the sheet with this number, and says yes. `reason` is what the system's question says.
    func sign(_ sheet: Rules.Sheet, reason: String) async {
        guard let key = await hands.publicKey(for: sheet.computer) else { return changed() }
        let time = await hands.time(on: sheet.computer)
        guard let turn = handle(.sign(id: sheet.id, publicKey: key, now: time)), let toSign = turn.sign else { return }
        let start = starts, hands = hands
        let work = Task { [weak self] in
            let end = await hands.sign(toSign.bytes, reason: reason, for: sheet.computer)
            self?.ended(start, .signed(id: toSign.id, end: end))
        }
        signing = (toSign.id, work)
        await work.value
    }

    private func hear(_ news: VaultAnswers.RecordsNews) {
        handle(.published(computer: news.computer, about: news.about, state: Rules.Published(news.state)))
    }

    // MARK: The rules

    private func said(_ computers: [Computer]) -> [Rules.Computer] {
        let modules = ModuleNames.names.map { Rules.Module(id: $0, name: $1) }.sorted { $0.id < $1.id }
        return computers.map { .init(key: $0.id, name: $0.name, machine: $0.machine, modules: modules) }
    }

    private func begin() {
        // Rules that fail each time would ask the computers without an end.
        guard starts < 4 else { return }
        starts += 1
        (reading, readAgain) = ([:], [])
        let check: Rules.Check = switch DeviceOwnerCheck.current() {
        case .faceID: .faceID
        case .touchID: .touchID
        case .passcode: .screenLock
        }
        do throws(Refusal) {
            let begun = try Rules(start: .init(languages: Bundle.main.preferredLocalizations, device: UIDevice.current.userInterfaceIdiom == .pad ? .iPad : .iPhone,
                                               check: check))
            rules = begun
            take(begun.firstTurn)
        } catch { return Self.log.fault("the rules for permissions couldn't begin") }
        handle(.computers(computers: said(computers)))
        handle(.fonsos(fonsos: fonsos))
        guard let disk else { return hasBegun = true }
        let start = starts, ids = computers.map(\.id)
        Task { [weak self] in
            let kept = await disk.found(ids)
            guard let self, start == starts else { return }
            // One that has answered meanwhile keeps its answer; the rules see to that.
            for (computer, bytes) in kept { handle(.restore(computer: computer, bytes: bytes)) }
            if !hasBegun { hasBegun = true }
        }
    }

    @discardableResult
    private func handle(_ event: Rules.Event) -> Rules.Turn? {
        guard let rules else { return nil }
        do throws(Refusal) {
            let turn = try rules.handle(event)
            take(turn)
            changed()
            return turn
        } catch {
            if case let .badRequest(part) = error {
                Self.log.error("the rules for permissions refused a \(part, privacy: .public)")
            } else {
                Self.log.fault("the rules for permissions have failed")
                signing?.work.cancel()
                (self.rules, signing) = (nil, nil)
                begin()
                changed()
            }
            return nil
        }
    }

    /// An end belongs to the rules that asked for it.
    private func ended(_ start: Int, _ event: Rules.Event) { if start == starts { handle(event) } }
    private func changed() { changes &+= 1 }

    /// Does everything that a turn names, once.
    private func take(_ turn: Rules.Turn) {
        let start = starts, hands = hands
        wakeAt = turn.wakeAt
        setAlarm()
        for call in turn.asks {
            reading[call.computer, default: 0] += 1
            Task { [weak self] in
                let end = await hands.read(call)
                self?.heard(start, call, end)
            }
        }
        for call in turn.calls {
            Task { [weak self] in
                let end = await hands.end(call)
                self?.ended(start, .ended(id: call.id, end: end))
            }
        }
        if let call = turn.prepare {
            Task { [weak self] in
                let end = await hands.prepare(call)
                self?.ended(start, .prepared(id: call.id, end: end))
            }
        }
        // The system's question stays open only for the sheet that the rules still have.
        if let open = signing, turn.signing != open.id {
            open.work.cancel()
            signing = nil
        }
        if let records = turn.publish {
            delivery?.take(.init(computer: records.computer, ids: records.ids, params: records.params, about: records.about, until: records.deliverUntilMs))
        }
        if let note = turn.seen {
            Task { [weak self] in
                let answered = await hands.putAway(note)
                self?.ended(start, .wentBackSeenEnded(computer: note.computer, noticedAtMs: note.noticedAtMs, answered: answered))
            }
        }
        if let disk, let rules {
            for computer in turn.keep {
                if let bytes = (try? rules.toKeep(computer: computer)) ?? nil { disk.keep(bytes, for: computer) }
            }
        }
        for unexpected in turn.unexpected { hands.note(unexpected) }
    }

    private func heard(_ start: Int, _ call: Rules.Call, _ end: Rules.ReadEnd) {
        guard start == starts else { return }
        reading[call.computer, default: 1] -= 1
        handle(.heard(id: call.id, end: end, now: .init(steady: clock.steady(), real: millis)))
        if reading[call.computer] == 0, readAgain.remove(call.computer) != nil { read(only: call.computer) }
        guard case .answer = end else { return }
        // A computer says what it offers together with its first answer.
        Task { [weak self, hands] in
            var able: [String] = []
            for computer in self?.computers.map(\.id) ?? [] where await hands.offers(.permissionsWentBackSeen, on: computer) { able.append(computer) }
            guard let self, start == starts, able != canPutAway else { return }
            canPutAway = able
            handle(.canDismissWentBack(computers: able))
        }
    }

    @ObservationIgnored private var canPutAway: [String] = []

    #if DEBUG
    func readForTest() async {
        read()
        while !hasBegun || reading.values.contains(where: { $0 > 0 }) { try? await Task.sleep(for: .milliseconds(5)) }
    }
    #endif
}

private extension PermissionRules.Published {
    init(_ state: SignedAnswers.RecordsState) {
        self = switch state {
        case .underWay: .underWay
        case .unsure: .unsure
        case .taken: .taken
        case let .refused(code): .refused(code: code)
        case .notSent: .notSent
        case .maybeSent: .maybeSent
        }
    }
}
