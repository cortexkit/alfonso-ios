import Foundation

/// One model step's prompt-cache behaviour, as the usage feed serves it: what
/// the step sent, how much of it the provider served from its cache, and the
/// verdict the provider computed over the step's whole session.
///
/// The same shape arrives two ways. A feed row carries the step's place in the
/// live feed (`cursor`) and its producer (`harness`, `session`, `source`); a
/// history step from `usage.cache.steps` carries its durable cursor and omits
/// those three, because the reply around it already names the session. One
/// type decodes both so a screen never has to hold two kinds of row.
///
/// Decoding follows the contract's versioning rules: members this build does
/// not know are ignored, a value it does not know (`verdict`, `source`,
/// `request_size`) is kept exactly as served, and a count the provider omitted
/// stays nil rather than becoming zero, because a missing count means "not
/// reported" and zero is a real measurement.
///
/// Two cursors exist and are not interchangeable. `cursor` comes from the feed
/// and is an opaque string handed back as `after`; `historyCursor` comes from
/// `usage.cache.steps` and is a number from a different space. Nothing may pass
/// one where the other is expected, so they are separate fields that are never
/// derived from each other.
struct CacheStepRow: Equatable, Sendable {
    /// The feed position, an opaque string the feed orders and never reuses.
    /// Absent on a history step.
    var cursor: String?
    /// The producer: a harness name (`opencode`, `claude-code`, …) or a
    /// runner's module id. Filled from the reply around a history step.
    var harness: String
    /// The producer's session. Filled from the reply around a history step.
    var session: String
    /// `file` for a step read from a harness store or a runner's durable log,
    /// `runner` for one known so far only from a runner's bus event. Open:
    /// a value this build does not know is kept as served. Absent on a history
    /// step.
    var source: String?
    /// The producer's own id for the step. Identity is this, within one session.
    var stepRef: String
    /// When the step happened, Unix milliseconds.
    var occurredAtMs: Int64
    /// The provider's durable cache-step cursor, from `usage.cache.steps` only.
    /// A number from the history store's space, never the feed's.
    var historyCursor: Int64?

    /// Uncached input tokens.
    var input: Int64?
    /// Cached tokens read.
    var cacheRead: Int64?
    /// Cache tokens written, every lifetime summed.
    var cacheWrite: Int64?
    /// Present only when the source split cache writes by lifetime.
    var cacheWrite5m: Int64?
    var cacheWrite1h: Int64?
    /// Output tokens, reasoning included.
    var output: Int64?
    /// The part of `output` the provider reports as reasoning, never an
    /// addition to it.
    var reasoning: Int64?

    /// Wire names of counts estimated rather than reported by the provider.
    var estimated: [String] = []
    static let streamedEstimateCounters: Set<String> = ["output", "reasoning"]
    static let requestEstimateCounters: Set<String> = ["input", "cache_read", "cache_write", "cache_write_5m", "cache_write_1h"]

    var provider: String?
    var model: String?
    /// The producer's finish or stop reason.
    var finish: String?
    var contextLimit: Int64?
    var requestBodyLen: Int64?

    /// Input plus cache read plus cache write: what the step sent.
    var prompt: Int64
    /// This step's cache read divided by the cache it could have expected.
    /// Non-negative and never rounded or clamped, so it can exceed 1. Absent
    /// when the provider had nothing to compare against.
    var retention: Double?
    /// `cold_start`, `stable`, `warning`, `bust`, `full_bust` or `unknown`,
    /// kept as served so a newer verdict reads as itself rather than as
    /// `unknown`, which is a real verdict of its own.
    var verdict: String
    /// Why the prompt was rewritten. Open: a newer producer's value is kept.
    var cause: String?
    /// The version of the applied history view used by this request.
    /// Nil when unknown or when the computer no longer keeps that version.
    var viewVersion: UInt64?
    /// Whether the prompt is at least 15,000 tokens smaller than the previous
    /// step's.
    var promptDropped: Bool
    /// `smaller` or `not_smaller`, on a prompt drop where both steps reported
    /// their body length. Open, like `verdict`.
    var requestSize: String?
    /// Runner steps only.
    var runID: String?

    /// The step's identity within one session: the feed's identity is a
    /// producer plus the producer's own step id.
    var identity: CacheStepIdentity { CacheStepIdentity(harness: harness, stepRef: stepRef) }

    init(
        cause: String? = nil, viewVersion: UInt64? = nil,
        cursor: String? = nil, harness: String, session: String, source: String? = nil,
        stepRef: String, occurredAtMs: Int64, historyCursor: Int64? = nil,
        input: Int64? = nil, cacheRead: Int64? = nil, cacheWrite: Int64? = nil,
        cacheWrite5m: Int64? = nil, cacheWrite1h: Int64? = nil,
        output: Int64? = nil, reasoning: Int64? = nil,
        provider: String? = nil, model: String? = nil, finish: String? = nil,
        contextLimit: Int64? = nil, requestBodyLen: Int64? = nil,
        prompt: Int64, retention: Double? = nil, verdict: String, promptDropped: Bool,
        requestSize: String? = nil, runID: String? = nil
    ) {
        self.cursor = cursor
        self.harness = harness
        self.session = session
        self.source = source
        self.stepRef = stepRef
        self.occurredAtMs = occurredAtMs
        self.historyCursor = historyCursor
        self.input = input
        self.cacheRead = cacheRead
        self.cacheWrite = cacheWrite
        self.cacheWrite5m = cacheWrite5m
        self.cacheWrite1h = cacheWrite1h
        self.output = output
        self.reasoning = reasoning
        self.provider = provider
        self.model = model
        self.finish = finish
        self.contextLimit = contextLimit
        self.requestBodyLen = requestBodyLen
        self.prompt = prompt
        self.retention = retention
        self.verdict = verdict
        self.cause = cause
        self.viewVersion = viewVersion
        self.promptDropped = promptDropped
        self.requestSize = requestSize
        self.runID = runID
    }
}

/// A step's identity: the producer plus the producer's own id for the step.
/// The feed repeats a row, at a new cursor, whenever anything about the step
/// changes, so a reader replaces the row it already holds rather than adding a
/// second one.
struct CacheStepIdentity: Hashable, Sendable {
    let harness: String
    let stepRef: String
}

extension CacheStepRow: Decodable {
    private enum CodingKeys: String, CodingKey {
        case cause
        case viewVersion = "view_version"
        case cursor, harness, session, source, step_ref, occurred_at_ms
        case input, cache_read, cache_write, cache_write_5m, cache_write_1h
        case output, reasoning, provider, model, finish, context_limit
        case request_body_len, prompt, retention, verdict, prompt_dropped, request_size
        case run_id
        case estimated
    }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // A feed row names its producer, its session and where it came from; a
        // history step is wrapped in a reply that names all three, so they are
        // read here as optional and the reply supplies them.
        harness = try c.decodeIfPresent(String.self, forKey: .harness) ?? ""
        session = try c.decodeIfPresent(String.self, forKey: .session) ?? ""
        // A feed row spells its position as an opaque string; a history step
        // spells astrocyte's durable step cursor the same way, as a number. Both
        // are kept, in the field that belongs to each, so neither is ever used
        // where the other is expected.
        if let position = try? c.decode(String.self, forKey: .cursor) {
            cursor = position
        } else {
            cursor = nil
        }
        source = try c.decodeIfPresent(String.self, forKey: .source)
        stepRef = try c.decode(String.self, forKey: .step_ref)
        occurredAtMs = try c.decode(Int64.self, forKey: .occurred_at_ms)
        input = try c.decodeIfPresent(Int64.self, forKey: .input)
        cacheRead = try c.decodeIfPresent(Int64.self, forKey: .cache_read)
        cacheWrite = try c.decodeIfPresent(Int64.self, forKey: .cache_write)
        cacheWrite5m = try c.decodeIfPresent(Int64.self, forKey: .cache_write_5m)
        cacheWrite1h = try c.decodeIfPresent(Int64.self, forKey: .cache_write_1h)
        output = try c.decodeIfPresent(Int64.self, forKey: .output)
        reasoning = try c.decodeIfPresent(Int64.self, forKey: .reasoning)
        // Estimate marks are optional metadata; a malformed list must not discard the step.
        estimated = ((try? c.decode([String].self, forKey: .estimated)) ?? []).filter {
            Self.streamedEstimateCounters.contains($0) || Self.requestEstimateCounters.contains($0)
        }
        provider = try c.decodeIfPresent(String.self, forKey: .provider)
        model = try c.decodeIfPresent(String.self, forKey: .model)
        finish = try c.decodeIfPresent(String.self, forKey: .finish)
        contextLimit = try c.decodeIfPresent(Int64.self, forKey: .context_limit)
        requestBodyLen = try c.decodeIfPresent(Int64.self, forKey: .request_body_len)
        prompt = try c.decode(Int64.self, forKey: .prompt)
        // Never rounded on the way in: the contract serves the exact quotient,
        // and a screen that rounds does it at the point it draws.
        retention = try c.decodeIfPresent(Double.self, forKey: .retention)
        verdict = try c.decode(String.self, forKey: .verdict)
        cause = try c.decodeIfPresent(String.self, forKey: .cause)
        viewVersion = try c.decodeIfPresent(UInt64.self, forKey: .viewVersion)
        promptDropped = try c.decode(Bool.self, forKey: .prompt_dropped)
        requestSize = try c.decodeIfPresent(String.self, forKey: .request_size)
        runID = try c.decodeIfPresent(String.self, forKey: .run_id)
        historyCursor = cursor == nil
            ? try c.decodeIfPresent(Int64.self, forKey: .cursor) : nil
    }
}

extension CacheStepRow {
    /// Reads one step from the wire. The `cursor` member means the feed's
    /// string cursor, so a history step is read by `historyStep(from:)` instead,
    /// which expects the same members with the durable number spelled
    /// `cursor`.
    static func feedRow(_ data: Data) throws -> CacheStepRow {
        try JSONDecoder().decode(CacheStepRow.self, from: data)
    }

    /// Reads one `usage.cache.steps` step. Its members are the feed row's
    /// without `harness`, `session` and `source`, and its `cursor` is
    /// astrocyte's integer step cursor, which `historyCursor` keeps and which
    /// is never used as the feed's `after`.
    static func historyStep(_ data: Data) throws -> CacheStepRow {
        // Decoding already sorts a string pointer from a numeric one, so the
        // numeric cursor lands in `historyCursor` and nothing lands in the
        // feed's `cursor`.
        try JSONDecoder().decode(CacheStepRow.self, from: data)
    }
}
