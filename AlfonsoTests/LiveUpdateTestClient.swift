import Foundation
import SubcChatAskSupport
@testable import Alfonso

/// A scripted management double for the live-update tests.
///
/// Serves `ask.get` from a settable record so a test can play the server's
/// part in each race — pending now, settled a moment later, gone after that —
/// without a daemon. Counts its reads so a test can tell a refetch happened,
/// and that no more happened after they must stop.
actor LiveUpdateTestClient: ManagementClient {
    private var recordJSON: Data
    private var recordsByID: [String: Data] = [:]
    private var pendingJSON: Data
    private(set) var getCalls = 0
    private(set) var lastGetID: String?
    var failGets = false
    private var failLists = false
    /// When set, `ask.persist_answer` parks until this is resumed, so a test can
    /// observe the daemon's settle landing while the answer's own reply is
    /// still on its way back — the window a real round trip always has.
    private var persistHold: CheckedContinuation<Void, Never>?
    private var persistHeld = false
    private(set) var persistCalls = 0
    /// When set, every `ask.get` parks until `releaseGets`, so a test can hold a
    /// fetch in flight and observe what else happens meanwhile.
    private var getsHeld = false
    private var heldGets: [CheckedContinuation<Void, Never>] = []
    private var firstGetWaiter: CheckedContinuation<Void, Never>?
    /// How many of the next `ask.get` calls fail, decided when each call arrives.
    private var failingGets = 0
    /// Reads of an ask in progress right now, and the most seen at once.
    private var getsInProgress = 0
    private(set) var maxConcurrentGets = 0

    func holdGets() {
        getsHeld = true
    }

    func waitForFirstGet() async {
        if getCalls == 0 { await withCheckedContinuation { firstGetWaiter = $0 } }
    }

    func releaseGets() {
        getsHeld = false
        let held = heldGets
        heldGets = []
        for continuation in held { continuation.resume() }
    }

    func failNextGets(_ count: Int) {
        failingGets = count
    }

    init(recordJSON: String = "null", pendingJSON: String = #"{"asks":[]}"#) {
        self.recordJSON = Data(recordJSON.utf8)
        self.pendingJSON = Data(pendingJSON.utf8)
    }

    func setRecord(_ json: String) {
        recordJSON = Data(json.utf8)
    }

    /// Serves a specific record for one ask id, so a test can play several
    /// asks against one another.
    func setRecord(_ json: String, forRequestID requestID: String) {
        recordsByID[requestID] = Data(json.utf8)
    }

    func setFailGets(_ value: Bool) {
        failGets = value
    }

    func setPendingList(_ json: String) {
        pendingJSON = Data(json.utf8)
    }

    func setFailLists(_ value: Bool) {
        failLists = value
    }

    func holdPersistReplies() {
        persistHeld = true
    }

    func releasePersistReply() {
        persistHeld = false
        persistHold?.resume()
        persistHold = nil
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        switch method {
        case "ask.get":
            getCalls += 1
            firstGetWaiter?.resume()
            firstGetWaiter = nil
            let failThisOne = failingGets > 0
            if failThisOne { failingGets -= 1 }
            getsInProgress += 1
            maxConcurrentGets = max(maxConcurrentGets, getsInProgress)
            defer { getsInProgress -= 1 }
            if getsHeld {
                await withCheckedContinuation { heldGets.append($0) }
            }
            if failThisOne { throw ManagementCallError(message: "ask.get failed") }
            if failGets { throw ManagementCallError(message: "ask.get failed") }
            let requestedID = (params["requestID"] as? String) ?? ""
            lastGetID = requestedID
            return recordsByID[requestedID] ?? recordJSON
        case "ask.list_pending_for_user":
            if failLists { throw ManagementCallError(message: "ask list failed") }
            return pendingJSON
        case "rooms.list_for_user":
            // An honest empty board projection: the Projects refresh needs a
            // successful boards read to anchor on, and needs nothing else.
            return Data("{\"rooms\":[]}".utf8)
        case "ask.persist_answer":
            persistCalls += 1
            if persistHeld {
                await withCheckedContinuation { persistHold = $0 }
            }
            let requestID = (params["requestID"] as? String) ?? ""
            let answer = (params["answer"] as? String) ?? ""
            let reply: [String: Any] = [
                "ok": true,
                "request": [
                    "requestID": requestID, "askerSessionID": "ses_asker",
                    "question": "q", "askedAt": 1_000, "answeredAt": 5_000,
                    "answer": answer,
                ],
            ]
            return try JSONSerialization.data(withJSONObject: reply)
        case "ask.request_clarification":
            let requestID = (params["requestID"] as? String) ?? ""
            let text = (params["requestText"] as? String) ?? ""
            let reply: [String: Any] = [
                "requestID": requestID,
                "thread": [["who": "user", "text": text, "atMs": 1_000]],
            ]
            return try JSONSerialization.data(withJSONObject: reply)
        default:
            throw ManagementCallError(message: "\(method): not supported by LiveUpdateTestClient")
        }
    }

    func isOperationAvailable(_ method: String) async -> Bool {
        method != FedOperation.askKeepForLater.rawValue
    }
}

/// Ask record JSON the seam decodes, the same shape the daemon serves.
enum LiveUpdateTestRecords {
    static func pending(
        id: String,
        askedAt: Int64 = 1_000,
        session: String? = "session_agent",
        thread: [Int64] = []
    ) -> String {
        var fields: [String: Any] = [
            "requestID": id,
            "question": "A test ask.",
            "askedAt": askedAt,
        ]
        if let session { fields["askerSessionID"] = session }
        if !thread.isEmpty {
            fields["thread"] = thread.map { atMs in
                ["who": "agent", "text": "A follow-up.", "atMs": atMs]
            }
        }
        return encode(fields)
    }

    static func resolved(
        id: String,
        askedAt: Int64 = 1_000,
        answeredAt: Int64? = nil,
        canceledAt: Int64? = nil,
        autoProceededAt: Int64? = nil
    ) -> String {
        var fields: [String: Any] = [
            "requestID": id,
            "question": "A test ask.",
            "askedAt": askedAt,
        ]
        if let answeredAt {
            fields["answeredAt"] = answeredAt
            fields["answer"] = "An answer."
        }
        if let canceledAt { fields["canceledAt"] = canceledAt }
        if let autoProceededAt { fields["autoProceededAt"] = autoProceededAt }
        return encode(fields)
    }

    /// Decodes a record through the same seam the app uses, so tests build
    /// values the way the wire produces them.
    static func decode(_ json: String) -> AskRequest {
        let data = Data(json.utf8)
        return try! JSONDecoder().decode(AskRequest.self, from: data)
    }

    private static func encode(_ fields: [String: Any]) -> String {
        let data = try! JSONSerialization.data(withJSONObject: fields)
        return String(data: data, encoding: .utf8)!
    }
}
