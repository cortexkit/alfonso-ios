import Foundation

/// The request members `usage.steps.read` and `usage.steps.subscribe` accept.
///
/// A request object is closed: a provider refuses any member it does not know
/// with `malformed`, so this type exists to keep a request to exactly the
/// members the contract publishes. The session filter is all or nothing —
/// naming `harness` without `session`, or the other way round, is refused
/// `invalid_request` — and the type refuses to build such a request at all.
struct UsageStepsRequest: Equatable, Sendable {
    /// The page size, defaulting to the contract's 200. One read takes at most
    /// 1,000 rows.
    static let defaultLimit = 200
    static let maxLimit = 1_000

    let harness: String?
    let session: String?
    let after: String?
    let limit: Int?

    private init(harness: String?, session: String?, after: String?, limit: Int?) {
        self.harness = harness
        self.session = session
        self.after = after
        self.limit = limit
    }

    /// A read of one session's rows, from `after` when the caller holds a feed
    /// cursor. `after` is the feed's opaque cursor, never a history step's
    /// number.
    static func session(
        _ harness: String, _ session: String, after: String? = nil, limit: Int? = defaultLimit
    ) -> UsageStepsRequest {
        UsageStepsRequest(harness: harness, session: session, after: after, limit: limit)
    }

    /// The same filter with no `after`: the oldest rows the feed still holds.
    func fromOldest() -> UsageStepsRequest {
        UsageStepsRequest(harness: harness, session: session, after: nil, limit: limit)
    }

    /// The request's members as the wire object. Absent members are left out
    /// rather than sent as null, so a body carries only what it means.
    var params: [String: any Sendable] {
        var params: [String: any Sendable] = [:]
        if let harness { params["harness"] = harness }
        if let session { params["session"] = session }
        if let after { params["after"] = after }
        if let limit { params["limit"] = limit }
        return params
    }

    func withAfter(_ after: String?) -> UsageStepsRequest {
        UsageStepsRequest(harness: harness, session: session, after: after, limit: limit)
    }
}

/// One `usage.cache.steps` request: one session's stored steps, the newest
/// `limit` of them, oldest first.
///
/// `after_cursor` is astrocyte's durable step cursor, the number a history step
/// carries, and lives in a different space from the feed's opaque cursor: this
/// type never carries a feed cursor, and the feed's requests never carry this.
struct UsageCacheStepsRequest: Equatable, Sendable {
    let harness: String
    let session: String
    let afterCursor: Int64?
    let limit: Int?

    private init(harness: String, session: String, afterCursor: Int64?, limit: Int?) {
        self.harness = harness
        self.session = session
        self.afterCursor = afterCursor
        self.limit = limit
    }

    /// The newest steps by time: a default page of them, or `limit`.
    static func newest(_ harness: String, _ session: String, limit: Int? = nil) -> UsageCacheStepsRequest {
        UsageCacheStepsRequest(harness: harness, session: session, afterCursor: nil, limit: limit)
    }

    /// The default page size the store reads history with, which the module
    /// serves when it reads history on its own.
    static let defaultLimit = UsageStepsRequest.defaultLimit

    /// The members as the wire object. Without a `limit` the module serves its
    /// default page.
    var params: [String: any Sendable] {
        var params: [String: any Sendable] = ["harness": harness, "session": session]
        if let afterCursor { params["after_cursor"] = afterCursor }
        if let limit { params["limit"] = limit }
        return params
    }
}

/// A page of joined context steps. `before` comes from a context page's `next`,
/// never from a history step or from the live feed.
struct UsageStepsContextRequest: Equatable, Sendable {
    static let newestLimit = 200
    static let earlierLimit = 500

    let harness: String
    let session: String
    let limit: Int?
    var before: String? = nil

    var params: [String: any Sendable] {
        var params: [String: any Sendable] = ["harness": harness, "session": session]
        if let limit { params["limit"] = limit }
        if let before { params["before"] = before }
        return params
    }
}
