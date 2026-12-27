import Foundation

/// One page of the live feed, from `usage.steps.read`. `rows` are oldest first
/// and may repeat a step a later page repeats too: a reader keeps the last row
/// per identity.
struct UsageStepsReply: Decodable, Equatable, Sendable {
    /// The page's rows, oldest first.
    let rows: [CacheStepRow]
    /// The cursor to pass as `after` for the next page, or nil when this page
    /// reached `through`. A reply that omits the member means the same as null:
    /// the page is the last one.
    let next: String?
    /// The newest cursor committed to the feed. A filtered read's `through` is
    /// the whole feed's newest commit, not the newest matching row, so a
    /// subscriber resumes exactly as an unfiltered one does.
    let through: String

    init(rows: [CacheStepRow], next: String?, through: String) {
        self.rows = rows
        self.next = next
        self.through = through
    }

    private enum CodingKeys: String, CodingKey {
        case rows, next, through
    }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        rows = try c.decode([CacheStepRow].self, forKey: .rows)
        next = try c.decodeIfPresent(String.self, forKey: .next)
        through = try c.decode(String.self, forKey: .through)
    }
}

/// One `usage.steps.subscribe` notice: the newest cursor committed to the
/// whole feed. It carries no rows, so a subscriber answers it with a read.
struct UsageStepsNotice: Decodable, Equatable, Sendable {
    let through: String

    /// The notice in the shape a reply's page would describe it, so a store can
    /// treat "a notice arrived" and "a page came back" the same way.
    var page: UsageStepsNoticePage { UsageStepsNoticePage(through: through) }

    private enum CodingKeys: String, CodingKey {
        case through
    }
}

/// A notice's `through` alone, without the JSON.
struct UsageStepsNoticePage: Equatable, Sendable {
    let through: String
}

/// One page of a session's stored history, from `usage.cache.steps`: the
/// newest steps of the session, oldest first, and whether the session holds
/// older ones than this window.
struct UsageCacheStepsReply: Decodable, Equatable, Sendable {
    let harness: String
    let session: String
    let steps: [CacheStepRow]
    /// Whether the session has older steps than the window this reply covers.
    let earlierSteps: Bool
    /// How many steps of the session carry no time. They are not placed on the
    /// timeline, but they are in `steps` and in the read's count.
    let undatedSteps: Int

    init(
        harness: String, session: String, steps: [CacheStepRow], earlierSteps: Bool,
        undatedSteps: Int
    ) {
        self.harness = harness
        self.session = session
        self.steps = steps
        self.earlierSteps = earlierSteps
        self.undatedSteps = undatedSteps
    }

    private enum CodingKeys: String, CodingKey {
        case harness, session, steps, earlier_steps, undated_steps
    }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        harness = try c.decode(String.self, forKey: .harness)
        session = try c.decode(String.self, forKey: .session)
        // A history step's `cursor` is astrocyte's integer step cursor, a
        // different space from the feed's, so it is kept in `historyCursor`
        // and never in the feed's `cursor`.
        let stepHarness = harness
        let stepSession = session
        steps = try c.decode([HistoryStep].self, forKey: .steps)
            .map { step in
                var row = step.row
                row.harness = stepHarness
                row.session = stepSession
                return row
            }
        earlierSteps = try c.decodeIfPresent(Bool.self, forKey: .earlier_steps) ?? false
        undatedSteps = try c.decodeIfPresent(Int.self, forKey: .undated_steps) ?? 0
    }

    /// A history step, read for the one member its cursor collides on: the
    /// feed row spells an opaque string `cursor` that a read hands back as
    /// `after`, while a history step spells astrocyte's durable integer step
    /// cursor the same way. Row reading happens inside this type so the two
    /// keys can never be confused.
    fileprivate struct HistoryStep: Decodable, Sendable {
        let row: CacheStepRow

        init(from decoder: any Decoder) throws {
            let cursor = try decoder.container(keyedBy: HistoryCursorKey.self)
            var row = try CacheStepRow(from: decoder)
            row.historyCursor = try cursor.decodeIfPresent(Int64.self, forKey: .cursor)
            row.cursor = nil
            self.row = row
        }

        private enum HistoryCursorKey: String, CodingKey {
            case cursor
        }
    }
}

/// A page of joined context steps, oldest first. `next` belongs to the history
/// page; only the newest page's `through` is used to start the live read.
struct UsageStepsContextReply: Decodable, Equatable, Sendable {
    let harness: String
    let session: String
    let steps: [CacheStepRow]
    let earlierSteps: Bool
    let next: String?
    let through: String
    let latestPrompt: LatestPrompt?

    /// A size reported by a step outside the opening page. It does not become
    /// a held step or contribute to the cache figures.
    struct LatestPrompt: Decodable, Equatable, Sendable {
        let stepRef: String
        let occurredAtMs: Int64
        let prompt: Int64
        let estimated: [String]?

        private enum CodingKeys: String, CodingKey {
            case stepRef = "step_ref", occurredAtMs = "occurred_at_ms", prompt, estimated
        }
    }

    private enum CodingKeys: String, CodingKey {
        case harness, session, steps, next, through
        case earlierSteps = "earlier_steps", latestPrompt = "latest_prompt"
    }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let harness = try c.decode(String.self, forKey: .harness)
        let session = try c.decode(String.self, forKey: .session)
        self.harness = harness
        self.session = session
        steps = try c.decode([UsageCacheStepsReply.HistoryStep].self, forKey: .steps).map { step in
            var row = step.row
            row.harness = harness
            row.session = session
            return row
        }
        earlierSteps = try c.decode(Bool.self, forKey: .earlierSteps)
        next = try c.decodeIfPresent(String.self, forKey: .next)
        through = try c.decode(String.self, forKey: .through)
        latestPrompt = try c.decodeIfPresent(LatestPrompt.self, forKey: .latestPrompt)
    }
}

/// What a store learns about a refusal. The feed's refusals are decided by
/// code, never by the text the provider writes beside them.
enum UsageStepsRefusal: String, Equatable, Sendable {
    /// The request did not decode, or carried a member the operation does not
    /// know. On a read that named a session, this also means the provider
    /// predates the session filter and cannot narrow a read at all.
    case malformed
    /// `limit` is 0, `after` is not a cursor the provider issued, or the
    /// request named `harness` without `session` or the other way round.
    case invalidRequest = "invalid_request"
    /// `limit` is above 1,000.
    case rangeTooLarge = "range_too_large"
    /// `after` is older than the feed holds, though `detail.through` still says
    /// where the feed now stands.
    case cursorExpired = "cursor_expired"
    /// The caller is not one the provider admits: this computer does not
    /// accept the phone's attested route as one it may read the feed through.
    case notPermitted = "not_permitted"
    /// `usage.cache.steps` was asked about a harness the module does not read.
    /// The feed's operations, which the harnesses publish their steps through,
    /// do not refuse this way.
    case unknownHarness = "unknown_harness"
    /// More than sixteen subscriptions are open.
    case subscriptionCapacity = "subscription_capacity"
    /// The provider is stopping. A subscription reopens later; a read is
    /// retried while the screen stays open.
    case draining
    /// The subscriber fell behind its queue bound.
    case lagged
    /// The provider answered a request the caller had already cancelled.
    case cancelled

    init?(code: String?) {
        guard let code, let refusal = Self(rawValue: code) else { return nil }
        self = refusal
    }
}
