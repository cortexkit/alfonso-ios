import Foundation
import Observation

/// A value that may not decode. One unreadable entry stays out of the way of
/// its neighbours instead of failing the whole reply.
struct BudgetLossy<Value: Decodable & Sendable>: Decodable, Sendable {
    let value: Value?

    init(from decoder: any Decoder) throws {
        value = try? Value(from: decoder)
    }
}

/// One generated-media rule as the Spending Tracker serves it, in the status
/// list or as a limit in a media check. Amounts are nanodollars.
struct BudgetMediaRule: Decodable, Sendable {
    let ruleId: String?
    let scope: String
    let id: String?
    let covers: String
    let mode: String
    let period: String?
    let limitNanos: UInt64?
    let spentNanos: UInt64?
    /// Served by the media check only; the status list leaves it out.
    let remainingNanos: UInt64?
    /// Only the status list reports contributors. A damaged breakdown must
    /// not hide the computer's own allowance or its reported balance.
    var byComputer: BudgetLossy<[String: BudgetStatus.Spend]>?
}

/// The status reply's `media` list. A list that isn't a list, or entries
/// that don't decode, are counted rather than dropped silently, so the page
/// never presents a partial list as the whole set of rules.
struct BudgetMediaRules: Decodable, Sendable {
    let rules: [BudgetMediaRule]
    let unreadable: Int
    let listUnreadable: Bool

    /// One contributor is enough: the other computers may not have reported
    /// in this period. With no computer ID the tracker sends an empty map.
    var countsAcrossComputers: Bool? {
        guard !listUnreadable, unreadable == 0 else { return nil }
        var result: Bool?
        for rule in rules where rule.mode == "limit" {
            let shared: Bool
            if let breakdown = rule.byComputer {
                guard let entries = breakdown.value else { return nil }
                shared = !entries.isEmpty
            } else {
                shared = false
            }
            if let result, result != shared { return nil }
            result = shared
        }
        return result
    }

    init(rules: [BudgetMediaRule], unreadable: Int = 0, listUnreadable: Bool = false) {
        self.rules = rules
        self.unreadable = unreadable
        self.listUnreadable = listUnreadable
    }

    init(from decoder: any Decoder) throws {
        guard let entries = try? decoder.singleValueContainer().decode([BudgetLossy<BudgetMediaRule>].self) else {
            self.init(rules: [], listUnreadable: true)
            return
        }
        let rules = entries.compactMap(\.value)
        self.init(rules: rules, unreadable: entries.count - rules.count)
    }
}

/// `spend.limits.media_check`: for each kind of media, the rule that decides
/// it (or the default) and every media limit that applies, as one computer's
/// Spending Tracker resolved them.
struct BudgetMediaCheck: Decodable, Sendable {
    let media: [String: BudgetLossy<Decision>]
    let workspaceId: String?

    struct Decision: Decodable, Sendable {
        let mode: String
        let ruleId: String?
        let `default`: Bool?
        let limits: [BudgetLossy<BudgetMediaRule>]?
    }
}

extension ManagementClient {
    /// Sends `agent_id`, and `project_id` only when a project is chosen. The
    /// tracker refuses unknown members, so a blank id is never sent.
    func budgetMediaCheck(agentID: String, projectID: String?) async throws -> BudgetMediaCheck {
        var params: [String: any Sendable] = ["agent_id": agentID]
        if let projectID, !projectID.isEmpty { params["project_id"] = projectID }
        let data = try await call(method: FedOperation.spendLimitsMediaCheck.rawValue, params: params)
        return try BudgetWire.decode(BudgetMediaCheck.self, from: data)
    }
}

/// Runs the read-only media check against the computer whose snapshot the
/// Budgets page shows. A reply counts only if the Alfonso, project and
/// computer it was asked for are still the ones selected.
@MainActor @Observable
final class BudgetMediaCheckModel {
    enum State {
        case idle
        case checking
        case checked(BudgetMediaCheck)
        case unreadable
        case failed(BudgetUnavailable)
    }

    let budgets: BudgetsModel
    private(set) var agentID: String?
    private(set) var projectID: String?
    private(set) var state: State = .idle
    /// The computer the current state belongs to.
    private(set) var computerKey: String?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var ticket = 0
    #if DEBUG
    /// A test can await a held reply without the page retaining past checks.
    var currentCheckForTesting: Task<Void, Never>? { task }
    #endif

    init(budgets: BudgetsModel, agentID: String? = nil, projectID: String? = nil) {
        self.budgets = budgets
        self.agentID = Self.usable(agentID)
        self.projectID = Self.usable(projectID)
    }

    isolated deinit { task?.cancel() }

    func select(agent id: String?) {
        let id = Self.usable(id)
        guard id != agentID else { return }
        agentID = id
        start()
    }

    func select(project id: String?) {
        let id = Self.usable(id)
        guard id != projectID else { return }
        projectID = id
        start()
    }

    /// Checks again when the Budgets snapshot now comes from another
    /// computer; a newer snapshot from the same computer changes nothing.
    func follow() {
        let key = budgets.reading?.computer.key
        guard key != computerKey || (key != nil && agentID != nil && isIdle) else { return }
        start()
    }

    private var isIdle: Bool { if case .idle = state { true } else { false } }

    private func start() {
        ticket += 1
        let current = ticket
        task?.cancel()
        task = nil
        let computer = budgets.reading?.computer
        computerKey = computer?.key
        guard let computer, let agentID else {
            state = .idle
            return
        }
        let projectID = projectID
        state = .checking
        task = Task { [weak self] in
            let outcome: State
            do {
                outcome = .checked(try await computer.client.budgetMediaCheck(agentID: agentID, projectID: projectID))
            } catch is DecodingError {
                outcome = .unreadable
            } catch {
                outcome = .failed(BudgetUnavailable(error: error))
            }
            guard let self, !Task.isCancelled, ticket == current else { return }
            state = outcome
        }
    }

    private static func usable(_ id: String?) -> String? {
        guard let id, !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return id
    }
}
