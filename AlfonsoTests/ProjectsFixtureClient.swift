import Foundation
import SubcChatAskSupport
@testable import Alfonso

/// Fixture management double for the fleet model's tests. Serves the pending
/// asks, with the answer round-trip, from two agents' sessions and one
/// session no agent runs.
actor ProjectsFixtureClient: ManagementClient {
    private var asks: [[String: Any]]

    init() {
        let now = Int64(Date().timeIntervalSince1970 * 1_000)
        let minute: Int64 = 60_000
        // Ascending askedAt, matching the server order the model preserves.
        asks = [
            Self.ask(id: "ask_a1", session: "sess_a1", question: "Alpha decision one?", askedAt: now - 3 * 60 * minute),
            Self.ask(id: "ask_a2", session: "sess_a1", question: "Alpha decision two?", askedAt: now - 2 * 60 * minute),
            Self.ask(id: "ask_b1", session: "sess_b1", question: "Beta decision?", askedAt: now - 60 * minute),
            Self.ask(id: "ask_unknown", session: "sess_unknown", question: "Orphan ask?", askedAt: now - 30 * minute),
        ]
    }

    /// Operations this double refuses, so a test can fail ONE read while the
    /// others still succeed — the shape the live daemon produces when a single
    /// operation is briefly unavailable.
    private var failingMethods: Set<String> = []

    func failMethod(_ method: String) { failingMethods.insert(method) }

    /// How many times one method reached this double, so a test can assert that
    /// a read ran, or that it did not.
    private var callCounts: [String: Int] = [:]

    func callCount(for method: String) -> Int { callCounts[method] ?? 0 }

    /// Every request id `ask.get` was asked for, in order, so a test can tell
    /// WHICH ask a screen read and not only that one was read.
    private(set) var askGetRequestIDs: [String] = []

    func clearFailures() { failingMethods.removeAll() }

    /// Raises a new pending ask, as the daemon does when an alfonso asks after
    /// the phone last read the list.
    func addAsk(id: String, session: String, question: String) {
        let now = Int64(Date().timeIntervalSince1970 * 1_000)
        asks.append(Self.ask(id: id, session: session, question: question, askedAt: now))
    }

    /// Settles an ask the way an answer given elsewhere does: it leaves the
    /// pending list, and `ask.get` still returns it with its outcome.
    func settleAsk(id: String) {
        guard let index = asks.firstIndex(where: { ($0["requestID"] as? String) == id }) else { return }
        asks[index]["state"] = "answered"
        asks[index]["answer"] = "Answered on another device"
        asks[index]["answeredAt"] = Int64(Date().timeIntervalSince1970 * 1_000)
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        callCounts[method, default: 0] += 1
        if failingMethods.contains(method) {
            throw ManagementCallError(message: "\(method) refused by the fixture")
        }
        switch method {
        case FedOperation.agentSessions.rawValue:
            return try Self.encode(["incarnation": "fixture", "sessions": [], "nextCursor": NSNull()])
        case FedOperation.agentSessionForHarness.rawValue:
            throw ManagementCallError(message: "no row", code: "not_found")
        case "ask.list_pending_for_user":
            let pending = asks.filter { ($0["state"] as? String) == nil }
            return try Self.encode(JSONKeyNormalizer.camelize(["asks": pending]))

        case "ask.get":
            if let requestID = params["requestID"] as? String { askGetRequestIDs.append(requestID) }
            guard let requestID = params["requestID"] as? String,
                  let ask = asks.first(where: { ($0["requestID"] as? String) == requestID })
            else { return Data("null".utf8) }
            return try Self.encode(JSONKeyNormalizer.camelize(ask))

        case "ask.persist_answer":
            guard let requestID = params["requestID"] as? String,
                  let answer = params["answer"] as? String,
                  let index = asks.firstIndex(where: { ($0["requestID"] as? String) == requestID })
            else {
                return try Self.encode(["ok": false, "code": "not_found"])
            }
            if asks[index]["state"] != nil {
                return try Self.encode(JSONKeyNormalizer.camelize([
                    "ok": false, "code": "conflict", "request": asks[index],
                ]))
            }
            asks[index]["state"] = "answered"
            asks[index]["answer"] = answer
            asks[index]["answeredAt"] = Int64(Date().timeIntervalSince1970 * 1_000)
            return try Self.encode(JSONKeyNormalizer.camelize(["ok": true, "request": asks[index]]))

        default:
            throw ManagementCallError(message: "\(method): not supported by the fleet model fixture")
        }
    }

    private static func ask(id: String, session: String, question: String, askedAt: Int64) -> [String: Any] {
        [
            "requestID": id, "purpose": "decision", "askerSessionID": session,
            "question": question, "urgency": "normal", "askedAt": askedAt,
        ]
    }

    private static func encode(_ value: Any) throws -> Data {
        try JSONSerialization.data(withJSONObject: value)
    }
}
