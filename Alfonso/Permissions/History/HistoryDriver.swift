import Foundation
import Observation
import os
import SignedKit
import UIKit

/// Owns the history rules while the pairings stay the same. Closing the page drops reads, not a deletion already handed over.
@MainActor
@Observable
final class HistoryDriver {
    typealias Rules = HistoryRules

    private(set) var changes: UInt64 = 0
    var isOffered: Bool {
        _ = changes
        return computers.contains { offers[$0.id] != false }
    }

    @ObservationIgnored private let hands: any HistoryHands
    @ObservationIgnored private let now: @Sendable () -> Int64
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void
    @ObservationIgnored private let start: Rules.Start
    @ObservationIgnored private var rules: Rules?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var computers: [PermissionDriver.Computer]
    @ObservationIgnored private var offers: [String: Bool] = [:]
    @ObservationIgnored private var fonsos: [Rules.Fonso] = []
    @ObservationIgnored private var ownDevice: String?
    @ObservationIgnored private var opened: OpenPage?
    @ObservationIgnored private var readings: [UInt64: Task<Void, Never>] = [:]
    @ObservationIgnored private var checks: [UInt64: Task<Void, Never>] = [:]
    @ObservationIgnored private var wake: Task<Void, Never>?
    @ObservationIgnored private var following: [Task<Void, Never>] = []
    private static let log = Logger(subsystem: "io.cortexkit.alfonso", category: "history")

    init(computers: [PermissionDriver.Computer], hands: any HistoryHands,
         now: @escaping @Sendable () -> Int64 = { AppApprovalHands.steady(.now) },
         sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
         languages: [String] = Bundle.main.preferredLocalizations) {
        (self.computers, self.hands, self.now, self.sleep) = (computers, hands, now, sleep)
        let check: PermissionRules.Check = switch DeviceOwnerCheck.current() {
        case .faceID: .faceID
        case .touchID: .touchID
        case .passcode: .screenLock
        }
        start = .init(languages: languages, device: UIDevice.current.userInterfaceIdiom == .pad ? .iPad : .iPhone, check: check)
        begin()
    }

    isolated deinit {
        following.forEach { $0.cancel() }
        readings.values.forEach { $0.cancel() }
        checks.values.forEach { $0.cancel() }
        wake?.cancel()
    }

    func follow(_ names: @escaping @MainActor () -> (computers: [PermissionDriver.Computer], fonsos: [Rules.Fonso])) {
        following.append(Task { [weak self] in
            for await names in Observations({ names() }) {
                guard let self else { return }
                if computers != names.computers {
                    computers = names.computers
                    sendComputers()
                }
                if fonsos != names.fonsos {
                    fonsos = names.fonsos
                    handle(.fonsos(fonsos: fonsos))
                }
            }
        })
    }

    func follow(_ sources: [PermissionsComputer], fingerprint: @escaping @Sendable () async -> String?) {
        following.append(Task { [weak self] in
            let id = await fingerprint()
            guard let self, id != ownDevice else { return }
            ownDevice = id
            handle(.ownDevice(id: id))
        })
        for source in sources {
            following.append(Task { [weak self] in
                let method = Rules.Operation.history.wireName
                guard let client = source.client as? FedManagementClient else {
                    let offered = await source.client.isOperationAvailable(method)
                    self?.knowOffer(offered, on: source.id)
                    return
                }
                var previous: String?
                for await _ in await client.reachabilityChanges(includeSessionReplacements: true) {
                    let session = await client.installedPairingSession()?.id
                    guard let session else { previous = nil; continue }
                    guard session != previous else { continue }
                    previous = session
                    let offered = await client.listsOperation(method)
                    guard let self else { return }
                    if let offered { knowOffer(offered, on: source.id) }
                    handle(.isThere(computer: source.id, now: now()))
                }
            })
        }
    }

    private func knowOffer(_ offered: Bool, on computer: String) {
        guard offers[computer] != offered else { return }
        offers[computer] = offered
        sendComputers()
    }

    func page() -> Rules.Page? { ask { (rules) throws(Refusal) in try rules.page(now: now()) } }
    func answer() -> Rules.Answer? { ask { (rules) throws(Refusal) in try rules.answer(now: now()) } }
    func question() -> Rules.QuestionWords? { ask { (rules) throws(Refusal) in try rules.question(now: now()) } }

    private func ask<Value>(_ read: (Rules) throws(Refusal) -> Value?) -> Value? {
        _ = changes
        guard let rules else { return nil }
        do throws(Refusal) { return try read(rules) } catch {
            // A page asks while it is being drawn. So the rules begin anew only after that, and their change has the page drawn once more.
            let generation = generation
            Task { [weak self] in
                guard let self, generation == self.generation else { return }
                failed(error)
            }
            return nil
        }
    }

    private struct OpenPage { let about: String? }

    func open(about: String? = nil) {
        opened = OpenPage(about: about)
        handle(.open(about: about, now: now()))
    }

    func close() {
        opened = nil
        handle(.close)
        checks.values.forEach { $0.cancel() }
    }

    func cameBack() { handle(.cameBack(now: now())) }
    func refresh() { handle(.refresh(now: now())) }
    func more() { handle(.more(now: now())) }
    func choose(_ by: Rules.Whose) { handle(.chooseBy(by: by, now: now())) }
    func choose(fonso: String?) { handle(.chooseFonso(fonso: fonso, now: now())) }
    func showAll() { handle(.showAll(now: now())) }
    func tell(_ event: Rules.Event) { handle(event) }

    private func sendComputers() {
        handle(.computers(computers: computers.map { .init(key: $0.id, name: $0.name, machine: $0.machine, keepsHistory: offers[$0.id]) },
                          now: now()))
    }

    private func begin() {
        // A persistent failure of the shared rules must not keep starting fresh reads.
        generation += 1
        guard generation <= 4 else { return }
        do throws(Refusal) {
            let rules = try Rules(start: start)
            self.rules = rules
            take(rules.firstTurn)
        } catch {
            Self.log.fault("the rules for history couldn't begin")
            return begin()
        }
        let started = generation
        sendComputers()
        guard started == generation else { return }
        handle(.fonsos(fonsos: fonsos))
        guard started == generation else { return }
        handle(.ownDevice(id: ownDevice))
        guard started == generation else { return }
        if let opened { handle(.open(about: opened.about, now: now())) }
    }

    private func handle(_ event: Rules.Event) {
        guard let rules else { return }
        do throws(Refusal) {
            take(try rules.handle(event))
            changes &+= 1
        } catch { failed(error) }
    }

    private func failed(_ error: Refusal) {
        if case let .badRequest(part) = error {
            Self.log.error("the rules for history refused a \(part, privacy: .public)")
            return
        }
        Self.log.fault("the rules for history have failed")
        rules = nil
        readings.values.forEach { $0.cancel() }
        checks.values.forEach { $0.cancel() }
        readings.removeAll()
        checks.removeAll()
        wake?.cancel()
        wake = nil
        begin()
        changes &+= 1
    }

    private func take(_ turn: Rules.Turn) {
        let generation = generation, hands = hands, now = now
        for id in turn.forget { readings.removeValue(forKey: id)?.cancel() }
        for call in turn.asks {
            readings[call.id] = Task { [weak self] in
                guard !Task.isCancelled else { return }
                let end = await hands.read(call)
                guard let self, generation == self.generation, readings.removeValue(forKey: call.id) != nil else { return }
                handle(.heard(id: call.id, end: end, now: now()))
            }
        }
        for check in turn.checks {
            let reason = PermissionSays(now: .now)(check.reason).text
            checks[check.id] = Task { [weak self] in
                let (end, at) = await hands.check(reason: reason)
                guard let self, generation == self.generation, let task = checks.removeValue(forKey: check.id) else { return }
                handle(.checked(id: check.id, end: task.isCancelled ? .cancelled : end, now: at))
            }
        }
        for call in turn.deletes {
            // The transport can wait for a session, so it checks the deadline again when the call can actually leave.
            Task { [weak self] in
                let end = await hands.delete(call, dispatchAllowed: { now() < call.until })
                guard let self, generation == self.generation else { return }
                handle(.ended(id: call.id, end: end, now: now()))
            }
        }
        wake?.cancel()
        wake = turn.wakeAt.map { due in
            Task { [weak self, sleep] in
                do { try await sleep(.milliseconds(max(0, due - now()))) } catch { return }
                guard !Task.isCancelled, let self, generation == self.generation else { return }
                wake = nil
                handle(.tick(now: now()))
            }
        }
        for note in turn.unexpected {
            Self.log.error("a computer's answer about history couldn't be read: \(note.reason, privacy: .public)")
        }
    }
}
