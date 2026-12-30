import Foundation
import Observation
import os
import SignedKit

/// Follows one computer's return while its page is in sight. The rules that all Alfonso apps share decide what is read and when, what
/// a tick means and every sentence (`ReturnRules`); this class tells them what happens and does what they order.
@MainActor @Observable
final class ComputerReturnVisit {
    typealias Rules = ReturnRules

    private(set) var page: ComputerReturn?

    @ObservationIgnored private let computer: String
    @ObservationIgnored private let connection: (any RestoreConnection)?
    @ObservationIgnored private let timing: WorkerControl.Timing
    @ObservationIgnored private let languages: [String]
    @ObservationIgnored private var visible: Set<ObjectIdentifier> = []
    @ObservationIgnored private var rules: Rules?
    @ObservationIgnored private var starts = 0
    @ObservationIgnored private var session: UInt64?
    @ObservationIgnored private var isConnected = false
    @ObservationIgnored private var following: Task<Void, Never>?
    @ObservationIgnored private var reading: Task<Void, Never>?
    @ObservationIgnored private var waking: Task<Void, Never>?
    /// The ticks that are on their way.
    @ObservationIgnored private var ticks: [UInt64: SendPermit] = [:]
    private static let log = Logger(subsystem: "io.cortexkit.alfonso", category: "return")

    /// `connection` is nil for a computer that this phone isn't connected with, and for a page that only shows something.
    init(computer: String = "", connection: (any RestoreConnection)? = nil, page: ComputerReturn? = nil,
         timing: WorkerControl.Timing = .steady, languages: [String] = Bundle.main.preferredLocalizations) {
        self.computer = computer
        self.connection = connection
        self.page = page
        self.timing = timing
        self.languages = languages
    }

    isolated deinit { stop() }

    func appear(_ page: AnyObject) {
        visible.insert(ObjectIdentifier(page))
        if following == nil { follow() }
    }

    func disappear(_ page: AnyObject) {
        visible.remove(ObjectIdentifier(page))
        stopIfUnseen()
    }

    /// A tick that the person has made goes out also when the page closes right after it, so it's followed until its end.
    private func stopIfUnseen() {
        if visible.isEmpty, ticks.isEmpty { stop() }
    }

    private func stop() {
        for work in [following, reading, waking] { work?.cancel() }
        following = nil
        reading = nil
        waking = nil
        // What the page shows stays for the way back to it. The next look starts afresh.
        rules = nil
        session = nil
    }

    func tick(_ task: ComputerReturn.Task, _ isDone: Bool) {
        if let key = task.key { handle(.tick(key: key, done: isDone)) }
    }

    func show(_ page: ComputerReturn?) {
        if self.page != page { self.page = page }
    }

    private func follow() {
        guard let connection, begin() else { return }
        following = Task { [weak self] in
            for await _ in await connection.reachabilityChanges(includeSessionReplacements: true, includeCatalogChanges: true) {
                let offers = await connection.restoreOffers()
                guard !Task.isCancelled, let self else { return }
                take(offers)
            }
        }
    }

    private func take(_ offers: RestoreOffers?) {
        isConnected = offers != nil
        guard let offers else {
            // Without a connection nobody knows what the computer offers, so what it said last stays.
            handle(.connection(source: nil, readWithdrawn: false, canTick: false, newSession: false))
            return
        }
        let isNew = offers.session != session
        session = offers.session
        handle(.connection(source: offers.watches ? .watch : offers.reads ? .read : nil,
                           readWithdrawn: !offers.watches && !offers.reads, canTick: offers.ticks, newSession: isNew))
    }

    private func begin() -> Bool {
        // Rules that fail again and again aren't started for ever.
        guard starts < 4 else { return false }
        starts += 1
        do throws(Refusal) {
            let rules = try Rules(start: .init(languages: languages))
            self.rules = rules
            carryOut(rules.firstTurn)
            return true
        } catch {
            Self.log.fault("the rules for a computer's return couldn't begin")
            return false
        }
    }

    private func handle(_ event: Rules.Event) {
        guard let rules else { return }
        do throws(Refusal) {
            carryOut(try rules.handle(event))
            for (number, permit) in ticks where try !rules.mayDispatch(number) { permit.revoke() }
            show(ComputerReturn(try rules.page(now: Int64(Date().timeIntervalSince1970 * 1_000), computer: computer)))
        } catch {
            if case .badRequest = error {
                Self.log.error("the rules for a computer's return refused an event")
                return
            }
            Self.log.fault("the rules for a computer's return have failed")
            for permit in ticks.values { permit.revoke() }
            ticks.removeAll()
            stop()
            if !visible.isEmpty { follow() }
        }
    }

    private func carryOut(_ turn: Rules.Turn) {
        guard let connection else { return }
        if turn.stop {
            reading?.cancel()
            reading = nil
        }
        if let number = turn.read { reading = Task { [weak self] in await self?.read(number, from: connection) } }
        if let number = turn.watch {
            reading = Task { [weak self] in
                await Self.watch(connection) { self?.handle(.frame(number: number, body: $0)) }
                guard !Task.isCancelled, let self else { return }
                handle(.watchEnded(number: number, now: timing.now()))
            }
        }
        for tick in turn.ticks { send(tick, to: connection) }
        waking?.cancel()
        waking = turn.wakeAt.map { at in
            Task { [weak self, timing] in
                do { try await timing.wait(at) } catch { return }
                self?.handle(.wake(now: timing.now()))
            }
        }
    }

    private func read(_ number: UInt64, from connection: any RestoreConnection) async {
        let end = await RuleManagement.read(connection, method: FedOperation.restoreRead.rawValue, params: "{}")
        guard !Task.isCancelled else { return }
        handle(.answered(number: number, end: end, now: timing.now()))
    }

    /// Comes back when the watch has ended, or at once when it couldn't be opened.
    private static func watch(_ connection: any RestoreConnection, frame: @MainActor (Data) -> Void) async {
        guard let watch = try? await connection.watch(method: FedOperation.restoreWatch.rawValue, params: [:]) else { return }
        for await event in watch.events {
            guard !Task.isCancelled, case let .notice(body) = event else { return }
            frame(body)
        }
    }

    private func send(_ tick: Rules.Tick, to connection: any RestoreConnection) {
        let permit = SendPermit(), start = starts
        ticks[tick.number] = permit
        // This holds on to the visit until the computer has answered.
        Task {
            let end = await RuleManagement.change(connection, method: FedOperation.restoreTodoSet.rawValue, params: tick.params,
                                                  dispatchAllowed: { permit.isValid })
            guard start == starts else { return }
            ticks[tick.number] = nil
            handle(.tapped(number: tick.number, end: told(end, permit)))
            stopIfUnseen()
        }
    }

    private func told(_ end: PermissionRules.CallEnd, _ permit: SendPermit) -> Rules.End {
        switch end {
        case .answer: .answer
        case let .refused(code, detail): .refused(code: code, detail: detail)
        // With a connection, only a list that isn't the one any more in which the person ticked takes the permit back.
        case .notSent: permit.isValid || !isConnected ? .notSent : .stale
        case .notKnown: .mayHaveRun
        }
    }
}
