import Foundation
import CryptoKit
import SubcChatAskSupport

/// Canned management replies, for running the app with no paired computer:
/// on a simulator that was never paired, and under the DEBUG demo launch
/// arguments. Ask records are served as prefrontal serves them, camelCase and
/// unconverted, as the live seam passes them on (a form's answers are keyed
/// by question id). Answer submissions mutate in-memory state so the answer →
/// refresh loop behaves like the live daemon. An actor: mutation and reads
/// serialize without manual locking.
actor FixtureManagementClient: ManagementClient {
    private var asks: [[String: Any]]
    /// Serves the Rooms page, so rooms can be opened and written to with no
    /// paired computer, as asks can.
    private let rooms: RoomsFixtureClient
    #if DEBUG
    private let liveDemo: Bool
    #endif

    /// Evidence bytes live only behind the explicit content operation. The ask
    /// records below intentionally carry only matching digests, so fixture list
    /// reads exercise the same summary shape as a daemon projection.
    private static let evidenceBytes: [Int: Data] = [
        0: Data("diff --git a/Config.swift b/Config.swift\n+let retries = 3\n".utf8),
        1: Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAEAAAABACAYAAACqaXHeAAAAZUlEQVR42u3QQREAAAQAMCkklVUdcjh7rMAiq+ezECBAgAABAgQIECBAgAABAgQIECBAgAABAgQIECBAgAABAgQIECBAgAABAgQIECBAgAABAgQIECBAgAABAu5bxBTyLCcNHr0AAAAASUVORK5CYII=")!,
    ]

    init(liveDemo: Bool = false) {
        rooms = RoomsFixtureClient(longRoom: liveDemo)
        #if DEBUG
        self.liveDemo = liveDemo
        #endif
        let now = Int64(Date().timeIntervalSince1970 * 1_000)
        // Ascending askedAt, matching the server contract the client relies on
        // instead of re-sorting.
        asks = [
            [
                "requestID": "ask_fixture_panel",
                "purpose": "decision",
                "question": "The security audit panel can run 3 seats (~$4, 20 min) or 5 seats (~$9, 35 min). Release-gating audit, so seats add real coverage. Which size?",
                "reversibility": 0.9,
                "urgency": "low",
                "defaultDecision": "3 seats",
                "options": [
                    ["label": "3 seats"],
                    ["label": "5 seats"],
                ],
                "askedAt": now - 2 * 3_600_000,
            ],
            [
                "requestID": "ask_fixture_worktree",
                "purpose": "decision",
                "question": "Task bg_x's branch has 2 unmerged commits but the worktree was reclaimed. Keep the branch for manual review, or delete it and lose the commits?",
                "reversibility": 0.3,
                "urgency": "normal",
                "defaultDecision": "Keep branch",
                "options": [
                    ["label": "Keep branch", "recommended": true],
                    ["label": "Delete branch"],
                ],
                "askedAt": now - 38 * 60_000,
            ],
            Self.demoForm(askedAt: now - 6 * 60_000, deadline: now + 20 * 60_000),
            [
                "requestID": "ask_fixture_release",
                "purpose": "decision",
                "question": "Ship the verified ingestion fix to production now? Everything is committed and tested; this replaces the prod binary and restarts the service.",
                "context": "The fix covers the traced failure mode; canary has been quiet for 2 hours.",
                "whyItMatters": "Production stays broken for affected users until this ships.",
                "reversibility": 0.75,
                "urgency": "high",
                "blocking": true,
                "defaultDecision": "Commit and push only; do not touch production until you answer.",
                "options": [
                    ["label": "Ship now", "recommended": true],
                    ["label": "Hold until you review the diff"],
                ],
                "attachments": [
                    [
                        "index": 0,
                        "title": "staged diff",
                        "mime": "text/x-diff",
                        "byteCount": Self.evidenceBytes[0]!.count,
                    ],
                    [
                        "index": 1,
                        "title": "status image",
                        "mime": "image/png",
                        "byteCount": Self.evidenceBytes[1]!.count,
                    ],
                ],
                "thread": [
                    [
                        "who": "user",
                        "text": "Which service does this restart?",
                        "atMs": now - 3 * 60_000,
                    ],
                    [
                        "who": "agent",
                        "text": "Only prefrontal restarts; broca is untouched.",
                        "atMs": now - 2 * 60_000,
                        "attachmentIndexes": [1],
                    ],
                ],
                "askedAt": now - 4 * 60_000,
            ],
        ]
        if liveDemo {
            // Every demo ask comes from one session, as a single agent's
            // would: the home screen and the toasts find an ask's agent by
            // its asking session, so the records carry one.
            for index in asks.indices {
                asks[index]["askerSessionID"] = "session_demo_agent"
            }
            // The schedule starts here rather than from a method call: an
            // actor's init is nonisolated, so the isolated demo steps can only
            // be reached through a task.
            Task { await self.runLiveDemo() }
        }
    }

    /// Changes the fixture state on a schedule, standing in for a live daemon
    /// so the live-update reactions can be watched on a simulator:
    ///
    /// 1. ~20s in, the agent appends to the release ask's clarification
    ///    thread — the in-place refresh of an ask the reader is looking at.
    /// 2. ~60s in, the worktree ask is withdrawn — the auto-leave of an ask
    ///    whose detail is open.
    /// 3. ~110s in, a brand-new ask appears — the toast with a View action
    ///    for a change somewhere else.
    ///
    /// The intervals are generous on purpose: reaching the right screen takes
    /// a few taps, and a mutation that fires before the reader arrives proves
    /// nothing.
    private func runLiveDemo() async {
        try? await Task.sleep(for: .seconds(20))
        appendDemoThreadEntry()
        try? await Task.sleep(for: .seconds(40))
        withdrawDemoAsk()
        try? await Task.sleep(for: .seconds(50))
        appendDemoLateAsk()
    }

    /// A form ask with one question of each kind, shaped like prefrontal's samples
    /// (prefrontal tag `ask-form-v1`), so the form page can be tried with no
    /// paired computer.
    private static func demoForm(askedAt: Int64, deadline: Int64) -> [String: Any] {
        [
            "requestID": "ask_fixture_form",
            "purpose": "decision",
            "answerKind": "form",
            "question": "Plan the beta release",
            "title": "Plan the beta release",
            "whyItMatters": "The plan decides what testers see first.",
            "urgency": "normal",
            "reversibility": 0.6,
            "revision": 1,
            "round": 1,
            "silencePolicy": ["mode": "veto_window", "waitUntil": deadline],
            "rounds": [[
                "round": 1,
                "questions": [
                    [
                        "id": "platforms", "kind": "multi", "title": "Which platforms ship first?",
                        "options": [
                            ["id": "ios", "label": "Phone"],
                            ["id": "ipad", "label": "iPad"],
                            ["id": "web", "label": "Web"],
                        ],
                        "recommended": ["ios", "ipad"],
                    ],
                    [
                        "id": "owner", "kind": "single", "title": "Who owns the release?",
                        "options": [
                            ["id": "project", "label": "The project team",
                             "detail": "Keeps the change inside the project."],
                            ["id": "admin", "label": "The admin team"],
                        ],
                        "recommended": "project",
                    ],
                    ["id": "codename", "kind": "text", "title": "Name the release", "recommended": "Harbor"],
                    [
                        "id": "notes", "kind": "long_text", "title": "Notes for testers",
                        "subtitle": "Testers read these before they start.", "recommended": "",
                    ],
                    [
                        "id": "seats", "kind": "number", "title": "How many beta seats?",
                        "min": 10, "max": 500, "step": 10, "integer": true, "unit": "seats",
                        "recommended": 100,
                    ],
                ],
            ]],
            "askedAt": askedAt,
        ]
    }

    private func appendDemoThreadEntry() {
        guard let index = asks.firstIndex(where: {
            ($0["requestID"] as? String) == "ask_fixture_release"
        }) else { return }
        var thread = asks[index]["thread"] as? [[String: Any]] ?? []
        thread.append([
            "who": "agent",
            "text": "Update: the canary window closed cleanly — no new errors since the fix.",
            "atMs": Int64(Date().timeIntervalSince1970 * 1_000),
        ])
        asks[index]["thread"] = thread
    }

    private func withdrawDemoAsk() {
        guard let index = asks.firstIndex(where: {
            ($0["requestID"] as? String) == "ask_fixture_worktree"
        }) else { return }
        asks[index]["state"] = "canceled"
        asks[index]["canceledAt"] = Int64(Date().timeIntervalSince1970 * 1_000)
    }

    private func appendDemoLateAsk() {
        asks.append([
            "requestID": "ask_fixture_late",
            "purpose": "decision",
            "question": "A dependency published a security patch. Update now and re-run the gate, or hold until the next scheduled release window?",
            "urgency": "high",
            "defaultDecision": "Hold until the next window.",
            "options": [
                ["label": "Update now", "recommended": true],
                ["label": "Hold until the next window"],
            ],
            "askerSessionID": "session_demo_agent",
            "askedAt": Int64(Date().timeIntervalSince1970 * 1_000),
        ])
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        // A small delay keeps loading states honest during UI work.
        try await Task.sleep(for: .milliseconds(250))

        if method.hasPrefix("rooms.") {
            return try await rooms.call(method: method, params: params)
        }
        #if DEBUG
        if liveDemo {
            switch method {
            case FedOperation.agentFleetIdentity.rawValue:
                return try Self.encode(["incarnation": "live-demo", "generation": 1, "token": "demo-identity-1",
                                        "unchanged": false, "agents": HomeFixtureAgent.all.map(\.identity)])
            case FedOperation.fleetStatus.rawValue:
                let agents = HomeFixtureAgent.all.map { agent in
                    // The demo's existing asks come from the first agent.
                    agent.status(session: agent.index == 0 ? "session_demo_agent" : agent.id)
                }
                return try Self.encode(["token": "demo-status-1", "unchanged": false, "agents": agents])
            default: break
            }
        }
        #endif
        let source = FedManagementClient.moduleSource(for: method)
        switch method {
        case FedOperation.agentSessions.rawValue:
            return try Self.encode(["incarnation": "fixture", "sessions": [], "nextCursor": NSNull()])
        case FedOperation.agentSessionForHarness.rawValue:
            throw ManagementCallError(message: "no row", code: "not_found", moduleSource: source)
        case FedOperation.artifactStat.rawValue, FedOperation.artifactReadRange.rawValue:
            guard let requestID = params["requestID"] as? String,
                  asks.contains(where: { ($0["requestID"] as? String) == requestID }),
                  let index = params["index"] as? Int,
                  let bytes = Self.evidenceBytes[index]
            else { throw ManagementCallError(message: "attachment not found", code: "artifact_unknown", moduleSource: source) }
            if method == FedOperation.artifactStat.rawValue {
                return try Self.encode([
                    "size": bytes.count, "sealed": true,
                    "sha256": SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined(),
                    "mime": index == 0 ? "text/x-diff" : "image/png",
                    "title": index == 0 ? "staged diff" : "status image",
                ])
            }
            guard let offset = params["offset"] as? Int, offset >= 0,
                  let length = params["length"] as? Int, length > 0
            else { throw ManagementCallError(message: "invalid range", code: "artifact_range_invalid", moduleSource: source) }
            guard length <= ArtifactRangeReader.maximumRangeLength else {
                throw ManagementCallError(message: "range too large", code: "range_too_large", moduleSource: source)
            }
            let start = min(offset, bytes.count)
            return bytes.subdata(in: start..<(start + min(length, bytes.count - start)))
        case "ask.list_pending_for_user":
            let pending = asks.filter { ($0["state"] as? String) == nil }
            return try Self.encode(["asks": pending])

        case "ask.get":
            guard let requestID = params["requestID"] as? String,
                  let ask = asks.first(where: { ($0["requestID"] as? String) == requestID })
            else { return Data("null".utf8) }
            return try Self.encode(ask)

        case "ask.persist_answer":
            guard let requestID = params["requestID"] as? String,
                  let index = asks.firstIndex(where: { ($0["requestID"] as? String) == requestID })
            else {
                return try Self.encode(["ok": false, "code": "not_found"])
            }
            if asks[index]["state"] != nil {
                return try Self.encode(["ok": false, "code": "conflict", "request": asks[index]])
            }
            if let answers = params["answers"] as? [String: any Sendable] {
                // A form: each answer is recorded under its question in the
                // current round, as the person's own.
                var rounds = asks[index]["rounds"] as? [[String: Any]] ?? []
                guard !rounds.isEmpty else { return try Self.encode(["ok": false, "code": "invalid_answers"]) }
                rounds[rounds.count - 1]["answers"] = answers.mapValues {
                    ["source": "person", "value": $0] as [String: Any]
                }
                asks[index]["rounds"] = rounds
            } else if let answer = params["answer"] as? String {
                asks[index]["answer"] = answer
            } else {
                return try Self.encode(["ok": false, "code": "not_found"])
            }
            asks[index]["state"] = "answered"
            asks[index]["answeredAt"] = Int64(Date().timeIntervalSince1970 * 1_000)
            return try Self.encode(["ok": true, "request": asks[index]])

        case "ask.attachment_content":
            guard let requestID = params["requestID"] as? String,
                  let index = params["index"] as? Int,
                  let bytes = Self.evidenceBytes[index]
            else {
                throw ManagementCallError(message: "attachment not found")
            }
            let title = index == 0 ? "staged diff" : "status image"
            let mime = index == 0 ? "text/x-diff" : "image/png"
            return try Self.encode([
                "requestID": requestID,
                "index": index,
                "title": title,
                "mime": mime,
                "byteCount": bytes.count,
                "contentB64": bytes.base64EncodedString(),
            ])

        case "ask.request_clarification":
            guard let requestID = params["requestID"] as? String,
                  let requestText = params["requestText"] as? String,
                  let index = asks.firstIndex(where: { ($0["requestID"] as? String) == requestID })
            else {
                throw ManagementCallError(message: "ask not found")
            }
            let atMs = (params["atMs"] as? Int64)
                ?? Int64(Date().timeIntervalSince1970 * 1_000)
            var thread = asks[index]["thread"] as? [[String: Any]] ?? []
            thread.append([
                "who": "user",
                "text": requestText,
                "atMs": atMs,
            ])
            asks[index]["thread"] = thread
            return try Self.encode(["requestID": requestID, "thread": thread])

        default:
            throw ManagementCallError(message: "\(method): not supported by fixtures")
        }
    }

    private static func encode(_ value: Any) throws -> Data {
        try JSONSerialization.data(withJSONObject: value)
    }
}
