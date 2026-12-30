import Foundation
import Observation
import os
import SignedKit

/// The open reviews of the paired computers, one at most for each. A computer that hasn't answered has none here, which says nothing
/// about its automations.
///
/// The rules that all Alfonso apps share decide what is asked, what a press means and what the card says (`AutomationReviewRules`).
/// Each computer has its own, for as long as the app runs: a choice whose reply was lost is looked up when the page opens again.
@MainActor @Observable
final class AutomationReviews {
    typealias Rules = AutomationReviewRules

    private(set) var open: [String: AutomationReview] = [:]
    /// The automations that a review holds back, by computer and automation.
    private(set) var held: [String: [String: AutomationReview.Held]] = [:]
    /// The names of the person's Fonsos by id, for the sentences about their reminders.
    @ObservationIgnored var fonsos: [String: String] = [:]

    private struct Followed {
        let name: String
        let connection: any RestoreConnection
        var rules: Rules?
        var starts = 0
        var offers: RestoreOffers?
        var following: Task<Void, Never>?
        /// What each automation's row says about the review, as the computer has sent it.
        var restores: [String: Data] = [:]
        /// How many reminders there were when more were asked for, so that a page that never comes isn't asked for again and again.
        var remindersAsked: Int?
        var changes: [UInt64: SendPermit] = [:]
    }

    @ObservationIgnored private var computers: [String: Followed] = [:]
    @ObservationIgnored private var isInView = false
    @ObservationIgnored private let languages: [String]
    private static let log = Logger(subsystem: "io.cortexkit.alfonso", category: "review")

    init(computers: [FlowsModel.Computer] = [], languages: [String] = Bundle.main.preferredLocalizations) {
        self.languages = languages
        for computer in computers {
            guard let connection = computer.client as? any RestoreConnection else { continue }
            self.computers[computer.id] = Followed(name: computer.name, connection: connection)
        }
    }

    isolated deinit {
        for computer in computers.values { computer.following?.cancel() }
    }

    /// Whether a page with automations is in sight. Only then the computers are asked.
    func setInView(_ inView: Bool) {
        guard isInView != inView else { return }
        isInView = inView
        for id in computers.keys {
            if inView {
                if computers[id]?.rules == nil { begin(id) }
                handle(.open, on: id)
                follow(id)
            } else {
                computers[id]?.following?.cancel()
                computers[id]?.following = nil
                handle(.close, on: id)
            }
        }
    }

    /// A list of `id`'s automations has come. The review is read again when it moved with it.
    func listed(_ flows: [FlowSummary], on id: String) {
        let restores = Dictionary(flows.compactMap { flow in flow.restore.map { (flow.flowId, $0) } }, uniquingKeysWith: { first, _ in first })
        guard let computer = computers[id], computer.restores != restores else { return }
        computers[id]?.restores = restores
        handle(.refresh, on: id)
    }

    func press(_ button: AutomationReview.Button, on id: String) { handle(.choose(key: button.key, choice: button.choice), on: id) }
    func checkAgain(on id: String) { handle(.check, on: id) }

    func openDetail(_ part: AutomationReview.Part, _ row: AutomationReview.Row, on id: String) {
        computers[id]?.remindersAsked = 0
        handle(part == .canGoOn ? .openCanGoOn(key: row.key) : .openReminders(key: row.key), on: id)
    }

    /// The sentence below a list that has only `listed` of the `count` automations that the choice counts for.
    func notListed(_ listed: Int, of count: Int, on id: String) -> String? {
        do throws(Refusal) {
            return try computers[id]?.rules?.notListed(listed: listed, count: count).map(CauseText().string)
        } catch { return nil }
    }

    /// For a page that only shows something.
    func show(_ review: AutomationReview?, held flows: [String: AutomationReview.Held] = [:], on id: String) {
        if open[id] != review { open[id] = review }
        if held[id, default: [:]] != flows { held[id] = flows }
    }

    private func follow(_ id: String) {
        guard let connection = computers[id]?.connection else { return }
        computers[id]?.following = Task { [weak self] in
            for await _ in await connection.reachabilityChanges(includeSessionReplacements: true, includeCatalogChanges: true) {
                let offers = await connection.restoreOffers()
                guard !Task.isCancelled, let self else { return }
                guard computers[id]?.offers != offers else { continue }
                computers[id]?.offers = offers
                handle(offers.map { .connected(status: $0.reviews, resume: $0.choices) } ?? .disconnected, on: id)
            }
        }
    }

    private func begin(_ id: String) {
        // Rules that fail again and again aren't started for ever.
        guard let computer = computers[id], computer.starts < 4 else { return }
        computers[id]?.starts += 1
        do throws(Refusal) {
            let rules = try Rules(start: .init(languages: languages))
            computers[id]?.rules = rules
            carryOut(rules.firstTurn, on: id)
        } catch { Self.log.fault("the rules for a review of automations couldn't begin") }
    }

    private func handle(_ event: Rules.Event, on id: String) {
        guard let rules = computers[id]?.rules else { return }
        do throws(Refusal) {
            carryOut(try rules.handle(event), on: id)
            for (number, permit) in computers[id]?.changes ?? [:] where try !rules.mayDispatch(number) { permit.revoke() }
            try draw(id, by: rules)
        } catch {
            if case .badRequest = error {
                Self.log.error("the rules for a review of automations refused an event")
                return
            }
            Self.log.fault("the rules for a review of automations have failed")
            for permit in computers[id]?.changes.values ?? [:].values { permit.revoke() }
            computers[id]?.changes = [:]
            computers[id]?.rules = nil
            show(nil, on: id)
            guard isInView else { return }
            begin(id)
            if let offers = computers[id]?.offers { handle(.connected(status: offers.reviews, resume: offers.choices), on: id) }
            handle(.open, on: id)
        }
    }

    private func draw(_ id: String, by rules: Rules) throws(Refusal) {
        guard let computer = computers[id] else { return }
        let now = Int64(Date().timeIntervalSince1970 * 1_000)
        let page = try rules.card(now: now, computer: computer.name, names: .init(fonsos: fonsos))
        var flows: [String: AutomationReview.Held] = [:]
        for (flow, restore) in computer.restores {
            let row = try rules.row(restore: restore, computer: computer.name)
            if row.restorePending { flows[flow] = .init(row) }
        }
        show(AutomationReview(page, on: id), held: flows, on: id)
        // The person sees one list, so the next page of it is read right away.
        if case let .reminders(list)? = page.card?.detail, let key = list.nextKey, let next = list.nextOffset,
           next > computer.remindersAsked ?? 0 {
            computers[id]?.remindersAsked = next
            handle(.nextReminders(key: key), on: id)
        }
    }

    private func carryOut(_ turn: Rules.Turn, on id: String) {
        guard let computer = computers[id] else { return }
        let connection = computer.connection, start = computer.starts
        for call in turn.asks {
            Task { [weak self] in
                let end = await RuleManagement.read(connection, method: call.operation.wireName, params: call.params)
                guard let self, start == computers[id]?.starts else { return }
                handle(.answer(id: call.id, end: .init(end)), on: id)
            }
        }
        for call in turn.changes {
            let permit = SendPermit()
            computers[id]?.changes[call.id] = permit
            Task { [weak self] in
                let end = await RuleManagement.change(connection, method: call.operation.wireName, params: call.params,
                                                      dispatchAllowed: { permit.isValid })
                guard let self, start == computers[id]?.starts else { return }
                computers[id]?.changes[call.id] = nil
                handle(.answer(id: call.id, end: .init(end)), on: id)
            }
        }
    }
}

private extension AutomationReviewRules.End {
    init(_ end: PermissionRules.ReadEnd) {
        self = switch end {
        case let .answer(body): .answer(body: body)
        case let .refused(code, detail): .refused(code: code, detail: detail)
        case .noAnswer: .mayHaveRun
        }
    }

    init(_ end: PermissionRules.CallEnd) {
        self = switch end {
        case let .answer(body): .answer(body: body)
        case let .refused(code, detail): .refused(code: code, detail: detail)
        case .notSent: .notSent()
        case .notKnown: .mayHaveRun
        }
    }
}
