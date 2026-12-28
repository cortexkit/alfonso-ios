import Foundation
import SubcFed

/// Magic Context's two app reads the session details page uses, over the raw
/// management seam: what fills one session's context (`session_data.read`,
/// section `token_breakdown`), and why it rebuilt the prompt at the model
/// steps the page names (`context.cache_why`).
///
/// Both go out exactly as built and come back exactly as served
/// (`FedManagementClient.identityFreeOperations`,
/// `verbatimReplyOperations`), because Magic Context refuses any key it
/// doesn't know. Every request names the session as `{runner, harness,
/// session}`. SessionRouteResolver retains the runner returned by the session
/// lookup. A prefrontal chat uses its harness as the runner; an unresolved route
/// cannot start a Magic Context read.
///
/// The shapes decoded here follow Magic Context's published samples: v1 for
/// standalone token breakdowns and v18 for history-view cache reasons.
/// Part names, sources and causes
/// are open strings: a value this build doesn't know is kept as served, so the
/// page can show it generically rather than refuse the reply.
package enum MagicContextReads {
    /// The module that serves both reads.
    package static let moduleID = "magic-context"
    /// Magic Context's own cap on the distinct views one read names.
    package static let maxViewsPerCall = 100
    /// The JSON transport only sends integers that are exact in a double.
    /// Larger versions stay in CacheStepRow but are omitted from cache reason requests.
    package static let maxWireViewVersion: UInt64 = 9_007_199_254_740_991

    /// Requires the runner from SessionRouteResolver, or the harness when that lookup resolves to prefrontal.
    package static func sessionParams(runner: String, harness: String, session: String) -> [String: any Sendable] {
        ["runner": runner, "harness": harness, "session": session]
    }

    /// Whether a read was refused because nobody has written in the chat since it
    /// was imported or moved to this computer. The code alone also stands for
    /// short delays, which name no reason.
    package static func waitsForNextMessage(_ error: any Error) -> Bool {
        guard error.managementCode == "store_unavailable", case let .object(detail)? = error.managementDetail else { return false }
        return detail["reason"] == .string("waits_for_next_message")
    }

    /// `session_data.read` for the `token_breakdown` section. `ifVersion` is
    /// sent only when the last reply named an opaque version.
    package static func tokenBreakdownParams(
        runner: String, harness: String, session: String, ifVersion: String? = nil
    ) -> [String: any Sendable] {
        var params: [String: any Sendable] = [
            "section": "token_breakdown",
            "session": sessionParams(runner: runner, harness: harness, session: session),
        ]
        if let ifVersion { params["if_version"] = ifVersion }
        return params
    }

    /// `context.cache_why` for one nonempty batch of distinct history views.
    /// Reject invalid batches before sending a request the computer would refuse.
    package static func cacheWhyParams(
        runner: String, harness: String, session: String, views: [UInt64]
    ) throws -> [String: any Sendable] {
        let views = views.filter { $0 <= maxWireViewVersion }
        guard !views.isEmpty, views.count <= maxViewsPerCall, Set(views).count == views.count else {
            throw ManagementCallError(message: "A cache reason read needs 1–100 distinct views", code: "invalid_params")
        }
        return [
            "session": sessionParams(runner: runner, harness: harness, session: session),
            "views": views,
        ]
    }

    // MARK: Decoding

    /// Reads a `session_data.read` token-breakdown reply as the transport
    /// hands it over.
    package static func tokenBreakdown(_ data: Data) throws -> TokenBreakdownReply {
        try JSONDecoder().decode(TokenBreakdownReply.self, from: data)
    }

    /// Reads a `context.cache_why` reply as the transport hands it over.
    package static func cacheWhy(_ data: Data) throws -> CacheWhyReply {
        try JSONDecoder().decode(CacheWhyReply.self, from: data)
    }
}

extension ManagementClient {
    /// What fills one session's context, as Magic Context last measured it.
    package func magicContextTokenBreakdown(
        runner: String, harness: String, session: String, ifVersion: String? = nil
    ) async throws -> TokenBreakdownReply {
        let data = try await call(
            method: FedOperation.sessionDataRead.rawValue,
            params: MagicContextReads.tokenBreakdownParams(
                runner: runner, harness: harness, session: session, ifVersion: ifVersion))
        return try MagicContextReads.tokenBreakdown(data)
    }

    /// Why Magic Context built each named history view.
    package func magicContextCacheWhy(
        runner: String, harness: String, session: String, views: [UInt64]
    ) async throws -> CacheWhyReply {
        let data = try await call(
            method: FedOperation.contextCacheWhy.rawValue,
            params: try MagicContextReads.cacheWhyParams(
                runner: runner, harness: harness, session: session, views: views))
        return try MagicContextReads.cacheWhy(data)
    }
}

// MARK: - token_breakdown

/// A `session_data.read` reply for the `token_breakdown` section.
package struct TokenBreakdownReply: Decodable, Equatable, Sendable {
    /// `ready` for a measured breakdown, or `unchanged` when the read named
    /// the version already held. Older producers may omit it.
    package let state: String?
    /// The section's opaque version, to send back as `if_version` when present.
    package let version: String?
    /// The breakdown; absent on an `unchanged` reply.
    package let row: TokenBreakdown?

    package var isUnchanged: Bool { state == "unchanged" }

    package init(state: String?, version: String?, row: TokenBreakdown?) {
        self.state = state
        self.version = version
        self.row = row
    }
}

/// What fills one session's context.
package struct TokenBreakdown: Decodable, Equatable, Sendable {
    package struct AsOf: Decodable, Equatable, Sendable {
        package let stepRef: String?
        package let atMs: Int64?

        private enum CodingKeys: String, CodingKey {
            case stepRef = "step_ref", atMs = "at_ms"
        }

        package init(stepRef: String?, atMs: Int64?) {
            self.stepRef = stepRef
            self.atMs = atMs
        }
    }

    /// A count and where it came from. Either can be null.
    package struct Measure: Decodable, Equatable, Sendable {
        package let tokens: Int64?
        /// `provider` or `estimate` for the total; `usage` or `overflow` for
        /// the context window. Open.
        package let source: String?

        package init(tokens: Int64?, source: String?) {
            self.tokens = tokens
            self.source = source
        }
    }

    package struct Managed: Decodable, Equatable, Sendable {
        package let value: Bool

        package init(value: Bool) {
            self.value = value
        }
    }

    /// One part of the context. `tokens` is null when Magic Context has no
    /// count for the part, which is not the same as zero.
    package struct Part: Decodable, Equatable, Sendable {
        package let part: String
        package let tokens: Int64?
        /// How many items the part holds; only `memory` carries it.
        package let count: Int64?
        package let estimate: Bool

        package init(part: String, tokens: Int64?, count: Int64?, estimate: Bool) {
            self.part = part
            self.tokens = tokens
            self.count = count
            self.estimate = estimate
        }
    }

    package let asOf: AsOf?
    package let managed: Managed
    /// The whole context: null for a session Magic Context doesn't manage.
    package let total: Measure?
    /// The model's window, null for an unmanaged session and an object with
    /// null members when no window is known.
    package let contextWindow: Measure?
    package let parts: [Part]
    /// The share of the total no part accounts for, never below zero.
    package let unattributed: Int64?
    /// How the estimate was made, such as `legacy_estimate`. Open.
    package let estimationSource: String?

    private enum CodingKeys: String, CodingKey {
        case asOf = "as_of", managed, total, contextWindow = "context_window", parts
        case unattributed, estimationSource = "estimation_source"
    }

    package var isManaged: Bool { managed.value }

    package init(asOf: AsOf?, managed: Managed, total: Measure?, contextWindow: Measure?, parts: [Part], unattributed: Int64?, estimationSource: String?) {
        self.asOf = asOf
        self.managed = managed
        self.total = total
        self.contextWindow = contextWindow
        self.parts = parts
        self.unattributed = unattributed
        self.estimationSource = estimationSource
    }
}

// MARK: - context.cache_why

/// A `context.cache_why {session, views}` reply, joined by view version.
package struct CacheWhyReply: Decodable, Equatable, Sendable {
    package let state: String
    package let decisions: [CacheWhyDecision]
    package let missing: [UInt64]
    package let retention: Retention

    package struct Retention: Decodable, Equatable, Sendable {
        package let days: Int
        package let oldestAtMs: Int64?

        private enum CodingKeys: String, CodingKey {
            case days, oldestAtMs = "oldest_at_ms"
        }

        package init(days: Int, oldestAtMs: Int64?) {
            self.days = days
            self.oldestAtMs = oldestAtMs
        }
    }

    package init(state: String, decisions: [CacheWhyDecision], missing: [UInt64], retention: Retention) {
        self.state = state
        self.decisions = decisions
        self.missing = missing
        self.retention = retention
    }
}

/// One of Magic Context's decisions about a session's prompt.
package struct CacheWhyDecision: Decodable, Equatable, Sendable {
    package struct Changes: Decodable, Equatable, Sendable {
        package struct Model: Decodable, Equatable, Sendable {
            package let prev: String?
            package let new: String?

            package init(prev: String?, new: String?) {
                self.prev = prev
                self.new = new
            }
        }

        package let model: Model?
        package let systemPrompt: Bool?
        package let toolSet: Bool?

        private enum CodingKeys: String, CodingKey {
            case model, systemPrompt = "system_prompt", toolSet = "tool_set"
        }

        package init(model: Model?, systemPrompt: Bool?, toolSet: Bool?) {
            self.model = model
            self.systemPrompt = systemPrompt
            self.toolSet = toolSet
        }
    }

    package let viewVersion: UInt64
    package let viewChecksum: String
    package let atMs: Int64
    /// Why Magic Context built the view. Open; unknown values draw neutral words.
    package let cause: String
    /// The latest delivery state: offered, accepted, applied, refused or undelivered. Open.
    package let status: String
    package let changes: Changes?
    package let droppedCount: Int64?
    package let droppedTokens: Int64?
    package let emergency: Bool?
    package let identityDelta: [String]?
    package let inputTokens: Int64?
    package let materialized: Bool?

    private enum CodingKeys: String, CodingKey {
        case viewVersion = "view_version", viewChecksum = "view_checksum", atMs = "at_ms", cause, status
        case changes, droppedCount = "dropped_count"
        case droppedTokens = "dropped_tokens", emergency, identityDelta = "identity_delta"
        case inputTokens = "input_tokens", materialized
    }

    package init(viewVersion: UInt64, viewChecksum: String, atMs: Int64, cause: String, status: String, changes: Changes?, droppedCount: Int64?, droppedTokens: Int64?, emergency: Bool?, identityDelta: [String]?, inputTokens: Int64?, materialized: Bool?) {
        self.viewVersion = viewVersion
        self.viewChecksum = viewChecksum
        self.atMs = atMs
        self.cause = cause
        self.status = status
        self.changes = changes
        self.droppedCount = droppedCount
        self.droppedTokens = droppedTokens
        self.emergency = emergency
        self.identityDelta = identityDelta
        self.inputTokens = inputTokens
        self.materialized = materialized
    }
}
