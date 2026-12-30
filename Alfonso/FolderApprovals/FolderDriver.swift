import Foundation
import Observation
import os
import SignedKit

/// Owns the shared rules even when nobody is looking. Only a visible page asks for lists;
/// closing it does not cancel an approval or the lookup of its lost reply.
@MainActor @Observable
final class FolderDriver {
    typealias Rules = FolderRules

    struct Computer {
        let key: String
        let name: String
        let client: any FolderConnection
        var isLive: @Sendable () -> Bool = { true }
    }

    struct Visit: Equatable {
        fileprivate let id = UUID()
        fileprivate let computer: String
    }

    private struct Followed {
        var computer: Computer
        let work: Task<Void, Never>
        var session: Rules.Session?
    }

    private(set) var changes: UInt64 = 0
    @ObservationIgnored private var rules: Rules?
    @ObservationIgnored private var starts = 0
    @ObservationIgnored private var visit: Visit?
    @ObservationIgnored private var following: [String: Followed] = [:]
    @ObservationIgnored private var reads: [UInt64: Task<Void, Never>] = [:]
    @ObservationIgnored private var reaching: Task<Void, Never>?
    @ObservationIgnored private let languages: [String]
    private static let log = Logger(subsystem: "io.cortexkit.alfonso", category: "folders")

    init(languages: [String] = Bundle.main.preferredLocalizations) {
        self.languages = languages
        begin()
    }

    isolated deinit {
        for entry in following.values { entry.work.cancel() }
        for read in reads.values { read.cancel() }
        reaching?.cancel()
    }

    func know(_ computers: [Computer]) {
        let next = Dictionary(computers.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        for (key, entry) in following where next[key]?.client !== entry.computer.client {
            entry.work.cancel()
            following[key] = nil
            if visit?.computer == key {
                reaching?.cancel()
                reaching = nil
            }
        }
        if let visit, next[visit.computer] == nil { close(visit) }
        for (key, computer) in next {
            if following[key] != nil { following[key]?.computer = computer }
            else { follow(computer) }
        }
        publishComputers()
        if let visit { reach(visit) }
    }

    private func follow(_ computer: Computer) {
        let client = computer.client, key = computer.key
        let work = Task { [weak self] in
            for await _ in await client.reachabilityChanges(includeSessionReplacements: true, includeCatalogChanges: true) {
                let session = await client.folderSession()
                guard !Task.isCancelled, let self, following[key]?.computer.client === client else { return }
                guard following[key]?.session != session else { continue }
                following[key]?.session = session
                publishComputers()
            }
        }
        following[key] = Followed(computer: computer, work: work)
    }

    func open(on computer: String) -> Visit {
        if let visit { close(visit) }
        let visit = Visit(computer: computer)
        self.visit = visit
        handle(.open(computer: computer))
        reach(visit)
        return visit
    }

    /// False once another page has opened its own visit, because there's one at a time.
    func isOpen(_ visit: Visit) -> Bool { self.visit == visit }

    func close(_ visit: Visit) {
        guard self.visit == visit else { return }
        self.visit = nil
        reaching?.cancel()
        reaching = nil
        handle(.close)
        // A list asked for on a former visit can't show up as the list of the next visit.
        for (id, task) in reads {
            task.cancel()
            handle(.heard(id: id, end: .noAnswer))
        }
        reads.removeAll()
    }

    func look(_ visit: Visit) {
        guard self.visit == visit else { return }
        handle(.look)
        reach(visit)
    }

    func press(_ row: String, on visit: Visit) {
        if self.visit == visit { handle(.press(row: row)) }
    }

    func approve(_ id: UInt64, on visit: Visit) {
        if self.visit == visit { handle(.approve(id: id)) }
    }

    func dismiss(on visit: Visit) {
        if self.visit == visit { handle(.dismiss) }
    }

    func page(_ visit: Visit, project: String? = nil) -> Rules.Page? {
        _ = changes
        guard self.visit == visit, following[visit.computer]?.computer.isLive() == true, let rules else { return nil }
        return ask(rules) { (rules) throws(Refusal) -> Rules.Page? in
            try rules.page(now: Int64(Date().timeIntervalSince1970 * 1_000), project: project)
        } ?? nil
    }

    func path(_ root: String) -> [Rules.PathStep] {
        _ = changes
        guard let rules else { return [] }
        return ask(rules) { (rules) throws(Refusal) in try rules.path(root) } ?? []
    }

    private func ask<Answer>(_ rules: Rules, _ read: (Rules) throws(Refusal) -> Answer) -> Answer? {
        do throws(Refusal) {
            return try read(rules)
        } catch {
            // A page is drawn inside observation. Restart outside that drawing, and only if these rules are still in use.
            if case .panicked = error {
                Task { [weak self] in if self?.rules === rules { self?.restart() } }
            }
            return nil
        }
    }

    private func reach(_ visit: Visit) {
        guard reaching == nil, let computer = following[visit.computer]?.computer,
              computer.isLive(), computer.client.presenceSessionSerial() == nil else { return }
        reaching = Task { [weak self] in
            if !Task.isCancelled { await computer.client.reach() }
            if !Task.isCancelled, self?.visit == visit { self?.reaching = nil }
        }
    }

    private func publishComputers() {
        let computers = following.values.sorted { $0.computer.key < $1.computer.key }.filter { $0.computer.isLive() }
        handle(.computers(computers: computers.map {
            .init(key: $0.computer.key, name: $0.computer.name, session: $0.session)
        }))
    }

    private func begin() {
        // If the folder rules fail repeatedly, stop restarting them and rereading the computer.
        guard starts < 4 else { return }
        starts += 1
        do throws(Refusal) {
            let rules = try Rules(start: .init(languages: languages))
            self.rules = rules
            take(rules.firstTurn)
        } catch { Self.log.fault("the rules for folders couldn't begin") }
    }

    private func restart() {
        for read in reads.values { read.cancel() }
        reads.removeAll()
        rules = nil
        begin()
        publishComputers()
        // Only reopen a page. An approval order from the old handle is never replayed.
        if let visit { handle(.open(computer: visit.computer)) }
        changes &+= 1
    }

    private func handle(_ event: Rules.Event) {
        guard let rules else { return }
        do throws(Refusal) {
            take(try rules.handle(event))
            changes &+= 1
        } catch {
            if case .badRequest = error { Self.log.error("the rules for folders refused an event") }
            else {
                Self.log.fault("the rules for folders have failed")
                restart()
            }
        }
    }

    private func take(_ turn: Rules.Turn) {
        let start = starts
        for call in turn.asks {
            let source = following[call.computer]
            reads[call.id] = Task { [weak self] in
                let end: Rules.ReadEnd
                if call.operation == .enumerate, let source, let number = source.session?.number,
                   !Task.isCancelled, source.computer.isLive(), source.computer.client.presenceSessionSerial() == number {
                    end = await RuleManagement.read(source.computer.client, method: call.operation.wireName, params: call.params)
                } else { end = .noAnswer }

                guard let self, start == starts, reads.removeValue(forKey: call.id) != nil else { return }
                // A reply from a former connection cannot become the list of the current one.
                if let source, source.computer.isLive(), source.session?.number == source.computer.client.presenceSessionSerial() {
                    handle(.heard(id: call.id, end: end))
                } else { handle(.heard(id: call.id, end: .noAnswer)) }
            }
        }
        for call in turn.approvals {
            let computer = following[call.computer]?.computer
            Task { [weak self] in
                let end: Rules.CallEnd
                if let computer, call.operation == .approveRootConfirmed || call.operation == .approveWorkspaceRootConfirmed {
                    end = await RuleManagement.change(computer.client, method: call.operation.wireName, params: call.params,
                                                      timeout: PermissionRevokeAttempt.replyAllowance, dispatchAllowed: computer.isLive)
                } else { end = .notSent }
                guard let self, start == starts else { return }
                handle(.ended(id: call.id, end: end))
            }
        }
    }
}
