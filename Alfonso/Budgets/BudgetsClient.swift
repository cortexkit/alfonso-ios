import Foundation
import SubcFed

/// A fleet snapshot from one Spending Tracker. Period boundaries, effective
/// limits and the decision that a limit was reached all belong to that tracker.
struct BudgetStatus: Decodable, Sendable {
    let timeZone: String
    let atLimit: String
    let whenUnreachable: String?
    let syncedAtMs: Int64?
    let computers: [Computer]?
    let overall: Row
    let alfonsoDefault: Defaults
    let alfonso: [String: Row]
    let project: [String: Row]
    let signIn: [String: Row]
    let unresolvedUnmatchedMeteredCalls: Int
    let statusRevision: UInt64
    /// Generated-media rules. Nil when the tracker predates them; a reply
    /// whose rules can't be read still decodes, so the other limits show.
    let media: BudgetMediaRules?
    /// Absent when every key used this month has a known payer.
    let unknownPayer: BudgetUncountedKeys?

    /// Whether nothing has a limit in dollars. Rules for generated media are separate.
    var hasNoLimits: Bool {
        alfonsoDefault.dayNanos == nil && alfonsoDefault.monthNanos == nil
            && ([overall] + Array(alfonso.values) + Array(project.values) + Array(signIn.values))
                .allSatisfy { $0.day.limitNanos == nil && $0.month.limitNanos == nil }
    }

    /// Whether this tracker counts what somebody buys on top of a plan. It says so only once there was such a call.
    var countsPaidExtras: Bool { overall.day.spend.paidExtras != nil || overall.month.spend.paidExtras != nil }

    struct Computer: Decodable, Sendable {
        let computer: String
        let name: String?
        let this: Bool
        /// Absent for another computer whose report could never be read. What it spent is unknown then, not zero.
        let timeZone: String?
        let writtenAtMs: Int64?
        let stale: Bool
        let limitsMatch: Bool
        /// Absent when the other computer's tracker is too old to say.
        let differs: [Difference]?
    }

    /// One setting of another computer. A later tracker can name other
    /// settings and other choices, so every member is read as it comes.
    struct Difference: Decodable, Sendable {
        let what: String?
        let here: String?
        let there: String?

        private enum CodingKeys: String, CodingKey { case what, here, there }

        init(from decoder: any Decoder) throws {
            let fields = try? decoder.container(keyedBy: CodingKeys.self)
            what = try? fields?.decode(String.self, forKey: .what)
            here = try? fields?.decode(String.self, forKey: .here)
            there = try? fields?.decode(String.self, forKey: .there)
        }
    }

    struct Defaults: Decodable, Sendable {
        let dayNanos: UInt64?
        let monthNanos: UInt64?
    }

    struct Row: Decodable, Sendable {
        let day: Period
        let month: Period
    }

    struct Spend: Decodable, Sendable {
        let pricedNanos: UInt64
        let heldNanos: UInt64
        let estimatedNanos: UInt64
        /// The part of `pricedNanos` that was bought on top of a plan. It's in there already.
        let paidExtras: PaidExtras?

        var total: Decimal { Decimal(pricedNanos) + Decimal(heldNanos) + Decimal(estimatedNanos) }
    }

    /// Only its presence counts here. Without `nanos` it still says that such calls count.
    struct PaidExtras: Decodable, Sendable {}

    struct Period: Decodable, Sendable {
        let spend: Spend
        let limitNanos: UInt64?
        let reached: Bool
        let source: String?
        let byComputer: [String: Spend]?
        let resetsAtMs: Int64

        private enum CodingKeys: String, CodingKey { case limitNanos, reached, source, byComputer, resetsAtMs }

        init(from decoder: any Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            spend = try Spend(from: decoder)
            limitNanos = try fields.decodeIfPresent(UInt64.self, forKey: .limitNanos)
            reached = try fields.decode(Bool.self, forKey: .reached)
            source = try fields.decodeIfPresent(String.self, forKey: .source)
            byComputer = try fields.decodeIfPresent([String: Spend].self, forKey: .byComputer)
            resetsAtMs = try fields.decode(Int64.self, forKey: .resetsAtMs)
        }
    }
}

/// The API keys whose calls no limit counts, because neither the vault nor the
/// model list says how the key is paid. The most used key comes first. An entry
/// this phone can't read is left out: the other limits must still show.
struct BudgetUncountedKeys: Decodable, Sendable {
    let keys: [Key]

    struct Key: Decodable, Sendable {
        let credentialId: String
        let callsThisMonth: Int
    }

    init(from decoder: any Decoder) throws {
        let entries = try? decoder.singleValueContainer().decode([BudgetLossy<Key>].self)
        keys = (entries ?? []).compactMap(\.value)
    }
}

struct BudgetEvents: Decodable, Sendable {
    let rows: [Event]
    let through: String

    struct Event: Decodable, Sendable {
        let atMs: Int64
        let cursor: String
        let decision: String
        let limit: Limit
        let cardId: String?
        let agentId: String?
        let projectId: String?
    }

    struct Limit: Decodable, Sendable {
        let scope: String
        let id: String?
        let period: String
        let limitNanos: UInt64
    }
}

struct BudgetNotice: Decodable, Sendable {
    let statusRevision: UInt64
    let eventsCursor: String
}

enum BudgetWire {
    /// Astrocyte accepts only the operations' own parameters and serves
    /// snake-case fields. Keeping this group together applies both rules to
    /// the reads and the watch.
    static let operations = Set([FedOperation.spendLimitsStatus, .spendLimitsEvents, .spendLimitsSubscribe,
                                 .spendLimitsMediaCheck].map(\.rawValue))
    /// The Spending Tracker serves all four. The routing scan in
    /// ModuleRoutingTests looks for each operation spelled out here.
    static let moduleOverrides = [
        FedOperation.spendLimitsStatus.rawValue: "astrocyte",
        FedOperation.spendLimitsEvents.rawValue: "astrocyte",
        FedOperation.spendLimitsSubscribe.rawValue: "astrocyte",
        FedOperation.spendLimitsMediaCheck.rawValue: "astrocyte",
    ]

    /// A tracker that says this answers `spend.limits.status` with what this page shows, and `spend.limits.events` with the newest ones.
    static let screenReads = "budget-screen/v1"
    /// How many decisions the page keeps. It has no way further back.
    static let shownEvents = 50

    static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        // The transport unwraps unary replies. The archived frame still has
        // its envelope; both paths decode exactly the same payload.
        return if let envelope = try? decoder.decode(Reply<T>.self, from: data) {
            envelope.result
        } else {
            try decoder.decode(type, from: data)
        }
    }

    private struct Reply<T: Decodable>: Decodable { let result: T }
}

extension ManagementClient {
    func hasBudgetScreenReads() async -> Bool { await moduleProvides(BudgetWire.screenReads, module: "astrocyte") }

    func budgetStatus() async throws -> BudgetStatus {
        let params: [String: any Sendable] = await hasBudgetScreenReads() ? ["view": "budgets"] : [:]
        let data = try await call(method: FedOperation.spendLimitsStatus.rawValue, params: params)
        return try BudgetWire.decode(BudgetStatus.self, from: data)
    }

    func budgetEvents(after cursor: String?) async throws -> BudgetEvents {
        var params: [String: any Sendable] = [:]
        if let cursor { params["after"] = cursor }
        let data = try await call(method: FedOperation.spendLimitsEvents.rawValue, params: params)
        return try BudgetWire.decode(BudgetEvents.self, from: data)
    }

    /// The last ones, oldest first. `through` is where to go on, also when there are none.
    func newestBudgetEvents() async throws -> BudgetEvents {
        let data = try await call(method: FedOperation.spendLimitsEvents.rawValue, params: ["newest": true, "limit": BudgetWire.shownEvents])
        return try BudgetWire.decode(BudgetEvents.self, from: data)
    }
}

enum BudgetUnavailable: Equatable, Sendable {
    case notAnswering, trackerDown, older, notOffered

    init(error: any Error) {
        if case .catalogTargetUnavailable? = error.unwrappingUndispatched as? FedFailure {
            self = .older
            return
        }
        switch error.managementCode {
        case "fed_target_unavailable", "fed_unknown_module", "fed_busy": self = .trackerDown
        case "fed_unknown_operation", "unknown_method": self = .older
        case "fed_not_exposed", "not_exposed", "not_permitted", "caller_not_admitted", "forbidden", "unauthorized":
            self = .notOffered
        default: self = .notAnswering
        }
    }
}
