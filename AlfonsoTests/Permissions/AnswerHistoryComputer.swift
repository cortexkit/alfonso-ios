import Foundation
import SubcFed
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
    /// What becomes of a deletion. `lostBefore` never took place, and
    /// `lostAndOffline` did, but the computer can't be read either.
    enum Deletion { case done, refused, notSent, lostAfter, lostBefore, lostAndOffline }
    private var deletion = Deletion.done
    private var remainder: [String: any Sendable]?
    private(set) var deletions = 0

    init(_ id: String, _ entries: [[String: any Sendable]], names: [String: String] = [:], offers: Bool = true) {
        computerID = id
        self.entries = entries
        self.names = names
        self.offers = offers
    }

    func setOffline(_ value: Bool) { isOffline = value }
    /// Every read from now on waits for `gate`; nil answers at once again.
    func hold(on gate: SecretTestGate?) { self.gate = gate }
    func deletes(_ outcome: Deletion, leaving entry: [String: any Sendable]) { (deletion, remainder) = (outcome, entry) }
    func add(_ entry: [String: any Sendable]) { entries.insert(entry, at: 0) }

    func isOperationAvailable(_ method: String) async -> Bool { offers }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        if method == FedOperation.consentHistoryDelete.rawValue { return try delete() }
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
        var reply: [String: Any] = ["entries": Array(matching[min(start, end)..<end]), "names": names, "servedAtMs": 1]
        if end < matching.count { reply["next_before"] = String(end) }
        return try JSONSerialization.data(withJSONObject: reply)
    }

    private func delete() throws -> Data {
        deletions += 1
        switch deletion {
        case .refused: throw ManagementCallError(message: "refused", code: "not_allowed")
        case .notSent: throw UndispatchedCallError(ManagementCallError(message: "not sent"))
        case .lostBefore: throw ManagementCallError(message: "The connection closed")
        case .done, .lostAfter, .lostAndOffline: break
        }
        entries = [remainder].compactMap { $0 }
        if deletion == .lostAndOffline { isOffline = true }
        if deletion != .done { throw ManagementCallError(message: "The connection closed") }
        return Data(#"{"ok":true}"#.utf8)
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

/// A time limit that ends only when the test says so, for every read there is then.
actor AnswerHistoryPatience {
    private var isOver = false
    func end() { isOver = true }

    func wait() async throws {
        while !isOver { try await Task.sleep(for: .milliseconds(5)) }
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
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/\(set)/\(file).json")
        guard let object = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any],
              let steps = object["steps"] as? [[String: Any]] else {
            throw ManagementCallError(message: "answer-history sample \(file) has no steps", malformedReply: true)
        }
        return try steps.map { step in
            guard let request = step["request"] as? [String: Any], let method = request["method"] as? String,
                  let story = step["story"] as? String, let route = step["route"] as? String,
                  let clockMs = PermissionsReplyParser.integer(step["clockMs"]), let reply = step["reply"] else {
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

/// Serves recorded pages to the real `AnswerHistoryModel`, each recorded step at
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
