import Foundation
import SubcFed
import Synchronization
import Testing
@testable import Alfonso

/// A computer serving the usage feed for one session, scripted by a test.
///
/// The feed is a real one in miniature: rows live in cursor order, and a read
/// with the session filter returns the rows strictly after `after` that match the
/// filter, up to `limit`, with `next` and `through` computed the way the
/// provider computes them. So a store that asks for the wrong cursor gets the
/// wrong rows, which is what makes these tests able to catch that.
///
/// Tests budget every read, send notices explicitly, and can hold a reply in
/// flight. Appending rows never sends a notice on the test's behalf.
final class ScriptedFeedClient: ManagementClient, @unchecked Sendable {
    struct Call: Equatable, Sendable {
        let method: String
        /// The params as the transport encodes them, so a test compares a whole
        /// request body without depending on dictionary order.
        let body: String

        var object: [String: Any] {
            (try? JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any]) ?? [:]
        }
    }

    /// One row of the feed.
    struct Row: Sendable {
        let cursor: String
        let harness: String
        let session: String
        let stepRef: String
        let occurredAtMs: Int64
        let prompt: Int64

        init(
            _ cursor: String, _ stepRef: String, at occurredAtMs: Int64 = 1_792_880_000_000,
            prompt: Int64 = 181_200, harness: String = "opencode", session: String = "ses_demo01"
        ) {
            self.cursor = cursor
            self.stepRef = stepRef
            self.occurredAtMs = occurredAtMs
            self.prompt = prompt
            self.harness = harness
            self.session = session
        }

        var json: String {
            """
            {"cursor":"\(cursor)","harness":"\(harness)","source":"file",\
            "step_ref":"\(stepRef)","session":"\(session)",\
            "occurred_at_ms":\(occurredAtMs),"prompt":\(prompt),\
            "verdict":"stable","prompt_dropped":false}
            """
        }
    }

    /// What the computer answers one read with instead of serving the feed.
    enum Refusal: Sendable {
        case code(_ code: String, through: String? = nil)
    }

    enum ContextAnswer: Sendable {
        case reply(Data, gate: ReadGate? = nil)
        case refusal(String)
    }

    /// What the computer answers one subscription attempt with.
    enum SubscribeAnswer: Sendable {
        case watch(any ManagementWatch)
        /// A refusal to open the watch, thrown as the transport throws it.
        case refused(reason: String, code: String? = nil)
    }

    /// Holds a reply after its snapshot has been taken, until the test releases
    /// it. Cancellation also releases the reader.
    final class ReadGate: Sendable {
        private let stream: AsyncStream<Void>
        private let continuation: AsyncStream<Void>.Continuation

        init() { (stream, continuation) = AsyncStream.makeStream(of: Void.self) }

        func release() { continuation.finish() }

        func wait() async throws {
            for await _ in stream {}
            try Task.checkCancellation()
        }
    }

    private struct State {
        var calls: [Call] = []
        var rows: [Row] = []
        var feedRefusals: [Refusal] = []
        var history: [String] = []
        var context: [ContextAnswer]?
        var contextProbes = 0
        var subscribes: [SubscribeAnswer] = []
        var available = true
        var unofferedOperations: Set<String> = []
        var retentionFloor = 0
        /// How many rows one page may hold at most, whatever the read's `limit`
        /// says: a small feed that still spans several pages.
        var pageLimit = Int.max
        var scanLimit = Int.max
        var allowedFeedReads = 0
        var nextReadGate: ReadGate?
        var activeFeedReads = 0
        var completedFeedReads = 0
        var heldFeedReads = 0
        var maximumConcurrentFeedReads = 0
    }

    private let state = Mutex(State())

    init() {}

    // MARK: Scripting

    /// Commits in cursor order. Tokens are opaque: their position in this list,
    /// not a lexical comparison of their spelling, defines their order.
    func script(feed rows: [Row]) {
        state.withLock {
            precondition($0.rows.isEmpty)
            precondition(Set(rows.map(\.cursor)).count == rows.count)
            $0.rows = rows
        }
    }

    /// Rows committed to the feed after the test started following it.
    func append(feed rows: [Row]) {
        state.withLock {
            let cursors = ($0.rows + rows).map(\.cursor)
            precondition(Set(cursors).count == cursors.count, "Each commit needs a fresh cursor")
            $0.rows.append(contentsOf: rows)
        }
    }

    func allowFeedReads(_ count: Int = 1) { state.withLock { $0.allowedFeedReads += count } }

    func holdNextFeedRead() -> ReadGate {
        let gate = ReadGate()
        state.withLock { $0.nextReadGate = gate }
        return gate
    }

    /// Refusals for the feed's reads, in order; reads past the queue serve the
    /// feed.
    func script(feedRefusals refusals: [Refusal]) { state.withLock { $0.feedRefusals = refusals } }

    /// The history read's reply bodies, in order. Exhausting the queue is an
    /// unexpected read, not an implicit empty history.
    func script(history replies: [String]) { state.withLock { $0.history = replies } }

    func script(context answers: [ContextAnswer]) { state.withLock { $0.context = answers } }

    /// Caps how many rows one page holds, so a small feed can still span
    /// several pages.
    func setPageLimit(_ rows: Int) { state.withLock { $0.pageLimit = rows } }

    /// Also permits pages bounded by scanning work, including empty pages with
    /// `next`. The wire contract does not promise that every page has a match.
    func setScanLimit(_ rows: Int) { state.withLock { $0.scanLimit = rows } }

    /// Drops the retained prefix without losing the ordering of issued tokens.
    func setKeepsFrom(_ cursor: String) {
        state.withLock {
            let index = $0.rows.firstIndex { $0.cursor == cursor }!
            precondition(index >= $0.retentionFloor)
            $0.retentionFloor = index
        }
    }

    func script(subscribes answers: [SubscribeAnswer]) { state.withLock { $0.subscribes = answers } }

    func setAvailable(_ available: Bool) { state.withLock { $0.available = available } }

    /// Makes the computer's catalog leave out one operation.
    func setNotOffered(_ operation: FedOperation) {
        state.withLock { _ = $0.unofferedOperations.insert(operation.rawValue) }
    }

    // MARK: Recorded

    var calls: [Call] { state.withLock { $0.calls } }

    func calls(_ operation: FedOperation) -> [Call] {
        calls.filter { $0.method == operation.rawValue }
    }

    var feedReads: [Call] { calls(FedOperation.usageStepsRead) }
    var historyReads: [Call] { calls(FedOperation.usageCacheSteps) }
    var contextReads: [Call] { calls(FedOperation.usageStepsContext) }
    var contextProbes: Int { state.withLock { $0.contextProbes } }
    var subscribeAttempts: Int { calls(FedOperation.usageStepsSubscribe).count }
    var activeFeedReads: Int { state.withLock { $0.activeFeedReads } }
    var completedFeedReads: Int { state.withLock { $0.completedFeedReads } }
    var heldFeedReads: Int { state.withLock { $0.heldFeedReads } }
    var maximumConcurrentFeedReads: Int { state.withLock { $0.maximumConcurrentFeedReads } }

    /// The `after` member of each feed read, in order, with nil where the read
    /// named none.
    var feedReadCursors: [String?] {
        feedReads.map { $0.object["after"] as? String }
    }

    // MARK: ManagementClient

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        record(method: method, params: params)
        switch method {
        case FedOperation.usageStepsRead.rawValue:
            let gate = state.withLock { state in
                state.activeFeedReads += 1
                state.maximumConcurrentFeedReads = max(state.maximumConcurrentFeedReads, state.activeFeedReads)
                defer { state.nextReadGate = nil }
                return state.nextReadGate
            }
            defer {
                state.withLock {
                    $0.activeFeedReads -= 1
                    $0.completedFeedReads += 1
                }
            }
            let answer = try answerFeed(params)
            if let gate {
                state.withLock { $0.heldFeedReads += 1 }
                defer { state.withLock { $0.heldFeedReads -= 1 } }
                try await gate.wait()
            }
            return answer
        case FedOperation.usageCacheSteps.rawValue:
            return try answerHistory()
        case FedOperation.usageStepsContext.rawValue:
            let answer: ContextAnswer? = state.withLock {
                guard $0.context?.isEmpty == false else { return nil }
                return $0.context?.removeFirst()
            }
            switch answer {
            case let .reply(data, gate):
                try await gate?.wait()
                return data
            case let .refusal(code):
                throw Self.refusal(code: code, through: nil)
            case nil:
                Issue.record("Unexpected joined context read")
                throw ScriptedFeedError.broken
            }
        default:
            throw ManagementCallError(message: "\(method) is not scripted")
        }
    }

    func isOperationAvailable(_ method: String) async -> Bool {
        state.withLock {
            if method == FedOperation.usageStepsContext.rawValue {
                $0.contextProbes += 1
                if $0.context == nil { return false }
            }
            return $0.available && !$0.unofferedOperations.contains(method)
        }
    }

    func watch(method: String, params: [String: any Sendable]) async throws -> any ManagementWatch {
        record(method: method, params: params)
        let answer: SubscribeAnswer? = state.withLock {
            $0.subscribes.isEmpty ? nil : $0.subscribes.removeFirst()
        }
        switch answer {
        case let .watch(watch):
            return watch
        case let .refused(reason, code):
            throw ManagementWatchEnd(reason: reason, moduleErrorCode: code)
        case nil:
            // Past the script: a watch that stays open and says nothing, which
            // is what a quiet computer does.
            return ScriptedWatch()
        }
    }

    private func record(method: String, params: [String: any Sendable]) {
        let body = (try? FedManagementClient.wireParams(
            params, harness: "ck-app", sessionID: "ckios-x", callerDirectory: "/ambient",
            method: method).jsonData()).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        state.withLock { $0.calls.append(Call(method: method, body: body)) }
    }

    /// Serves one read from the feed: the rows strictly after `after` that match
    /// the request's session, up to the limit, with `next` set while pages
    /// remain and `through` the newest cursor in the feed.
    private func answerFeed(_ request: [String: any Sendable]) throws -> Data {
        let answer: Result<Data, any Error> = state.withLock { state in
            Result { try Self.answerFeed(request, state: &state) }
        }
        return try answer.get()
    }

    private static func answerFeed(_ request: [String: any Sendable], state: inout State) throws -> Data {
        guard state.allowedFeedReads > 0 else {
            Issue.record("Unexpected feed read: \(request)")
            throw ScriptedFeedError.broken
        }
        state.allowedFeedReads -= 1
        if !state.feedRefusals.isEmpty,
           case let .code(code, through) = state.feedRefusals.removeFirst() {
            throw Self.refusal(code: code, through: through)
        }
        let rows = state.rows
        guard let through = rows.last?.cursor else {
            Issue.record("Seed at least one committed cursor before reading the fake feed")
            throw ScriptedFeedError.broken
        }
        let after = request["after"] as? String
        var start = state.retentionFloor
        if let after {
            guard let index = rows.firstIndex(where: { $0.cursor == after }) else {
                Issue.record("Read used a cursor the feed never issued: \(after)")
                throw ScriptedFeedError.broken
            }
            guard index >= state.retentionFloor else {
                throw Self.refusal(code: "cursor_expired", through: through)
            }
            start = index + 1
        }
        let harness = request["harness"] as? String
        let session = request["session"] as? String
        guard (harness == nil) == (session == nil) else {
            throw Self.refusal(code: "invalid_request", through: nil)
        }
        let limit = min(request["limit"] as? Int ?? UsageStepsRequest.defaultLimit, state.pageLimit)
        precondition(limit > 0 && state.scanLimit > 0)
        var page: [Row] = []
        var scanned = 0
        var position = start
        while position < rows.count && page.count < limit && scanned < state.scanLimit {
            let row = rows[position]
            if harness == nil || (row.harness == harness && row.session == session) {
                page.append(row)
            }
            position += 1
            scanned += 1
        }
        let next = position < rows.count ? rows[position - 1].cursor : nil
        return Data(Self.page(rows: page, next: next, through: through).utf8)
    }

    private func answerHistory() throws -> Data {
        let reply: String? = state.withLock {
            $0.history.isEmpty ? nil : $0.history.removeFirst()
        }
        guard let reply else {
            Issue.record("Unexpected history read")
            throw ScriptedFeedError.broken
        }
        return Data(reply.utf8)
    }

    /// A refusal as the live seam raises one: a `ManagementCallError` carrying
    /// the provider's code as a value, or a module failure when the contract
    /// gives the refusal a detail.
    static func refusal(code: String, through: String?) -> any Error {
        guard let through else {
            return ManagementCallError(message: "refused: \(code)", code: code)
        }
        return FedFailure.moduleError(
            code: code, message: "refused: \(code)",
            detail: .object(["through": .string(through)]))
    }

    static func page(rows: [Row], next: String?, through: String) -> String {
        let nextMember = next.map { "\"\($0)\"" } ?? "null"
        return #"{"rows":[\#(rows.map(\.json).joined(separator: ","))],"next":\#(nextMember),"through":"\#(through)"}"#
    }

    static func emptyHistory(harness: String, session: String, earlier: Bool) -> String {
        """
        {"harness":"\(harness)","session":"\(session)","steps":[],\
        "earlier_steps":\(earlier),"undated_steps":0}
        """
    }
}

/// A failure with no provider code, as a lost connection raises.
enum ScriptedFeedError: Error, CustomStringConvertible {
    case broken

    var description: String { "broken" }
}
