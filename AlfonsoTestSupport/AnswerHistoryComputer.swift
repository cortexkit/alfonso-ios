import Foundation
import SignedKit
import SubcFed
import Synchronization
@testable import Alfonso

/// A computer whose Approvals keeps a history. It serves it a page at a time
/// and filters it as Approvals does, so a test sees what the phone asked for.
actor AnswerHistoryComputer: ManagementClient {
    struct Question: Equatable, Sendable {
        var answeredBy: String?
        var agentID: String?
        var before: String?
        var limit: Int?
    }

    nonisolated let computerID: String?
    private var entries: [[String: any Sendable]]
    private let names: [String: String]
    private var offers: Bool
    private var isOffline = false
    private var gate: SecretTestGate?
    private(set) var questions: [Question] = []
    enum Deletion { case done, refused, lostAfter, lostUnrecorded }
    private var deletion = Deletion.done
    private var remainder: [String: any Sendable]?
    private var beforeDispatch: SecretTestGate?
    private var beforeReply: SecretTestGate?
    private(set) var deletions: [Data] = []
    private(set) var settlements: [String] = []
    static let servedAt: Int64 = 1_800_000_000_000

    init(_ id: String, _ entries: [[String: any Sendable]], names: [String: String] = [:], offers: Bool = true) {
        computerID = id
        self.entries = entries
        self.names = names
        self.offers = offers
    }

    func setOffline(_ value: Bool) { isOffline = value }
    /// Every read from now on waits for `gate`; nil answers at once again.
    func hold(on gate: SecretTestGate?) { self.gate = gate }
    func deletes(_ outcome: Deletion, leaving entry: [String: any Sendable]? = nil) { (deletion, remainder) = (outcome, entry) }
    func holdDispatch(on gate: SecretTestGate) { beforeDispatch = gate }
    func holdReply(on gate: SecretTestGate) { beforeReply = gate }

    func isOperationAvailable(_ method: String) async -> Bool { offers }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        guard method == FedOperation.consentHistory.rawValue else {
            throw ManagementCallError(message: "\(method) isn't served here")
        }
        let question = Question(answeredBy: params["answered_by"] as? String, agentID: params["agent_id"] as? String,
                                before: params["before"] as? String, limit: params["limit"] as? Int)
        questions.append(question)
        let offline = isOffline
        await gate?.wait()
        if offline { throw ManagementCallError(message: "The connection closed") }
        guard offers else { throw FedFailure.catalogTargetUnavailable }
        let matching = entries.filter { entry in
            let by = (entry["answeredBy"] as? [String: any Sendable])?["kind"] as? String
            let agent = (entry["subject"] as? [String: any Sendable])?["headAgentId"] as? String
            return (question.answeredBy ?? by) == by && (question.agentID ?? agent) == agent
        }
        let start = question.before.flatMap(Int.init) ?? 0
        let end = min(matching.count, start + (question.limit ?? 50))
        var reply: [String: Any] = ["entries": Array(matching[min(start, end)..<end]), "names": names, "servedAtMs": Self.servedAt]
        if end < matching.count { reply["next_before"] = String(end) }
        return try JSONSerialization.data(withJSONObject: reply)
    }

    func callTracked(method: String, params: [String: any Sendable], dispatchAllowed: (@Sendable () -> Bool)?) async throws -> ManagementTrackedReply {
        guard method == FedOperation.consentHistoryDelete.rawValue else { throw ManagementCallError(message: "unexpected change") }
        await beforeDispatch?.wait()
        guard dispatchAllowed?() == true else {
            throw ManagementTrackedCallError(effect: nil, underlying: UndispatchedCallError(ManagementDispatchVeto()))
        }
        deletions.append(try JSONSerialization.data(withJSONObject: params, options: [.sortedKeys]))
        await beforeReply?.wait()
        switch deletion {
        case .refused: throw ManagementCallError(message: "refused", code: "not_allowed")
        case .done, .lostAfter, .lostUnrecorded: break
        }
        entries = [remainder].compactMap { $0 }
        if deletion != .done {
            throw ManagementTrackedCallError(effect: "first-effect", underlying: ManagementCallError(message: "The connection closed"))
        }
        return ManagementTrackedReply(body: Data(#"{"deleted":1}"#.utf8), effect: "first-effect")
    }

    func settledOutcome(ofEffect effect: String, method: String, timeout: Duration) async throws -> Data {
        settlements.append("\(method)/\(effect)")
        guard deletion == .lostAfter else { throw FedSettledOutcomeError.unknownEffect }
        return Data(#"{"deleted":1}"#.utf8)
    }

    static func entry(
        _ id: String, at ms: Int64, title: String? = nil, by kind: String = "person", agent: String = "cedar",
        answer: String = "Allowed once", effect: String = "grant", extra: [String: any Sendable] = [:]
    ) -> [String: any Sendable] {
        let choice: [String: any Sendable] = ["id": "allow_once", "label": "Allow once", "answer": answer, "effect": effect]
        let answeredBy: [String: any Sendable] = kind == "fonso" ? ["kind": kind, "agentId": agent] : ["kind": kind, "surface": "operator_app"]
        let entry: [String: any Sendable] = [
            "id": id, "answeredAtMs": ms, "kind": "tool_permission", "summary": title ?? "Request \(id)", "title": title ?? "Request \(id)",
            "prompt": "May Cedar do it?", "subject": ["agentId": agent, "headAgentId": agent, "label": "Cedar"], "choice": choice,
            "answeredBy": answeredBy,
        ]
        return entry.merging(extra) { _, new in new }
    }
}

/// A clock that advances only when the test says so, both for waits and for the transport's last-write check.
final class HistoryTestClock: Sendable {
    private let time = Mutex<Int64>(1_000)
    func now() -> Int64 { time.withLock { $0 } }
    func advance(_ ms: Int64) { time.withLock { $0 += ms } }

    func sleep(_ duration: Duration) async throws {
        let until = now() + Int64((duration / .milliseconds(1)).rounded(.up))
        while now() < until { try await Task.sleep(for: .milliseconds(2)) }
    }
}

@MainActor
enum HistoryFixture {
    static func driver(_ computers: [AnswerHistoryComputer], clock: HistoryTestClock = .init(),
                       check: @escaping @Sendable (String) async -> HistoryRules.Checked = { _ in .verified }) -> HistoryDriver {
        let clients = Dictionary(uniqueKeysWithValues: computers.compactMap { client in client.computerID.map { ($0, client) } })
        let hands = AppHistoryHands(client: { clients[$0] }, checkOwner: { reason in
            let end = await check(reason)
            return (end, clock.now())
        })
        let sources = computers.compactMap { client in client.computerID.map { PermissionsComputer(id: $0, name: $0.capitalized, client: client) } }
        let driver = HistoryDriver(computers: sources.map { .init(id: $0.id, name: $0.name) }, hands: hands,
                                   now: clock.now, sleep: clock.sleep, languages: ["en"])
        // It reads a computer only once that has said that it keeps a history.
        driver.follow(sources, fingerprint: { nil })
        return driver
    }

    static func titles(_ driver: HistoryDriver) -> [String] {
        let says = PermissionSays(now: .now)
        return driver.page()?.rows.map { says.history($0.title).map(\.text).joined(separator: "\n") } ?? []
    }
}

/// One call of the pinned answer-history sample set and the computer's reply to it.
struct AnswerHistorySampleStep: Sendable {
    let story: String
    let route: String
    let method: String
    let paramsData: Data
    let clockMs: Int64
    let body: Data

    var params: [String: any Sendable] {
        ((try? JSONSerialization.jsonObject(with: paramsData)) as? [String: any Sendable]) ?? [:]
    }
}

enum AnswerHistorySamples {
    static func steps(_ file: String, set: String = "answer-history-v1") throws -> [AnswerHistorySampleStep] {
        let url = TestFolders.fixtures
            .appendingPathComponent("\(set)/\(file).json")
        guard let object = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any],
              let steps = object["steps"] as? [[String: Any]] else {
            throw ManagementCallError(message: "answer-history sample \(file) has no steps", malformedReply: true)
        }
        return try steps.map { step in
            guard let request = step["request"] as? [String: Any], let method = request["method"] as? String,
                  let story = step["story"] as? String, let route = step["route"] as? String,
                  let clockMs = (step["clockMs"] as? NSNumber)?.int64Value, let reply = step["reply"] else {
                throw ManagementCallError(message: "malformed step in answer-history sample \(file)", malformedReply: true)
            }
            return try AnswerHistorySampleStep(story: story, route: route, method: method,
                                              paramsData: JSONSerialization.data(withJSONObject: request["params"] as? [String: Any] ?? [:]),
                                              clockMs: clockMs, body: JSONSerialization.data(withJSONObject: reply))
        }
    }

    /// JSON objects compare equal whatever order their keys were written in.
    static func sameJSON(_ a: Any, _ b: Any) -> Bool {
        guard let left = try? JSONSerialization.data(withJSONObject: a, options: [.sortedKeys]),
              let right = try? JSONSerialization.data(withJSONObject: b, options: [.sortedKeys]) else { return false }
        return left == right
    }
}

/// Answers every call with one recorded reply, after running it through the
/// transport's own reply decoder as a live call does.
actor RecordedHistoryReply: ManagementClient {
    nonisolated let computerID: String? = "studio"
    let body: Data
    private(set) var method: String?
    private(set) var params: [String: any Sendable] = [:]

    init(_ body: Data) { self.body = body }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        self.method = method
        self.params = params
        return try FedManagementClient.decodeReply(body: body, method: method)
    }
}

/// Serves recorded pages to the history driver, each recorded step at
/// most once, matching the method, the `before` cursor and the filters a step
/// names. `limit` is the caller's own choice (the model asks in pages of 50).
actor RecordedHistoryPages: ManagementClient {
    struct Request: Equatable, Sendable {
        let method: String
        let answeredBy: String?
        let agentID: String?
        let before: String?
        let limit: Int?
    }

    nonisolated let computerID: String?
    private var remaining: [AnswerHistorySampleStep]
    private(set) var requests: [Request] = []

    init(_ steps: [AnswerHistorySampleStep], computerID: String = "studio") {
        self.remaining = steps
        self.computerID = computerID
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        let answeredBy = params["answered_by"] as? String, agentID = params["agent_id"] as? String, before = params["before"] as? String
        requests.append(Request(method: method, answeredBy: answeredBy, agentID: agentID, before: before, limit: params["limit"] as? Int))
        let match = remaining.firstIndex { step in
            guard step.method == method, (step.params["before"] as? String) == before else { return false }
            for (key, asked) in [("answered_by", answeredBy), ("agent_id", agentID)] {
                if let served = step.params[key] as? String, served != asked { return false }
            }
            return true
        }
        guard let index = match else {
            throw ManagementCallError(message: "unrecorded history question: \(method) before \(before ?? "nil")", malformedReply: true)
        }
        let step = remaining.remove(at: index)
        return try FedManagementClient.decodeReply(body: step.body, method: method)
    }
}
