import Foundation
import SubcChatAskSupport

/// Canned board replies for building and testing the Boards surface before the
/// LAN-direct fed path exists. Scripted with several boards across two projects:
/// one rich (status + artifacts + pending asks), one stale, one whose
/// board.state call fails (to exercise degradation), plus one ordinary board.
/// Board discovery uses the same nested projection rows as the live daemon;
/// `board.state` replies remain the already-folded snapshots that operation serves.
actor BoardsFixtureClient: ManagementClient {
    private let projectionRows: [[String: Any]]
    private let states: [String: [String: Any]]

    init() {
        let now = Int64(Date().timeIntervalSince1970 * 1_000)
        let minute: Int64 = 60_000
        let day: Int64 = 24 * 60 * minute

        // This is fixture project-directory data, not a daemon module identifier.
        let alfonsoRoot = "/Users/dev/Work/alfonso-core"
        let subcRoot = "/Users/dev/Work/subconscious"

        projectionRows = [
            // Richest board, most recent overall -> its project sorts first.
            Self.projectionRow(
                harness: "opencode", session: "sess_rich", displayName: "ALE",
                projectRoot: alfonsoRoot, updatedAt: now - 2 * minute,
                statusText: "Auditing the ingestion path", statusState: "working",
                headSeq: 12),
            // Stale board in the same project: last updated days ago.
            Self.projectionRow(
                harness: "opencode", session: "sess_stale", displayName: "MO",
                projectRoot: alfonsoRoot, updatedAt: now - 3 * day,
                statusText: "Idle", statusState: "done", headSeq: 1),
            // board.state fails for this one; the projection still lists it.
            Self.projectionRow(
                harness: "opencode", session: "sess_failing", displayName: "SUKI",
                projectRoot: subcRoot, updatedAt: now - 10 * minute,
                statusText: "Connecting…", statusState: "working", headSeq: 0),
            // Ordinary board in the second project.
            Self.projectionRow(
                harness: "claude", session: "sess_suki", displayName: "ATH",
                projectRoot: subcRoot, updatedAt: now - 30 * minute,
                statusText: "Drafting spec", statusState: "working", headSeq: 3),
        ]

        states = [
            "agent_sess_rich": Self.richState(nowMs: now),
            "agent_sess_stale": Self.staleState(),
            "agent_sess_suki": Self.subcState(),
        ]
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        switch method {
        case "rooms.list_for_user":
            guard (params["kind"] as? String) == "board" else {
                throw ManagementCallError(message: "rooms.list_for_user: expected board kind")
            }
            return try Self.encode(JSONKeyNormalizer.camelize(projectionRows))

        case "board.state":
            guard let agentID = params["agentId"] as? String else {
                throw ManagementCallError(message: "board.state: missing agentId")
            }
            guard var state = states[agentID] else {
                throw ManagementCallError(message: "board.state: no fixture board for \(agentID)")
            }
            state["agentId"] = agentID
            return try Self.encode(JSONKeyNormalizer.camelize(state))

        default:
            throw ManagementCallError(message: "\(method): not supported by board fixtures")
        }
    }

    private static func projectionRow(
        harness: String,
        session: String,
        displayName: String,
        projectRoot: String,
        updatedAt: Int64,
        statusText: String,
        statusState: String,
        headSeq: Int
    ) -> [String: Any] {
        [
            "room": [
                "createdBy": ["harness": harness, "sessionId": session],
                "updatedAt": updatedAt,
                "projectRoot": projectRoot,
                "title": displayName,
            ],
            "headSeq": headSeq,
            "memberCount": 1,
            "displayName": displayName,
            "statusText": statusText,
            "statusState": statusState,
        ]
    }

    // MARK: Scripted states

    /// A board exercising every block kind, including two revisions of the same
    /// status block (the fold must keep rev 2) and three asks (two pending, one
    /// answered -> the summary's openAsks badge reads 2).
    private static func richState(nowMs: Int64) -> [String: Any] {
        let blocks: [[String: Any]] = [
            statusBlock(id: "status.main", rev: 1, text: "Starting audit", state: "working"),
            showBlock(id: "art_diff", title: "ingest.diff", language: "diff",
                      body: "@@ -1,3 +1,4 @@\n+trace the ingestion failure"),
            showBlock(id: "art_notes", title: "Audit notes", language: nil,
                      body: "Traced the failure to the retry loop."),
            askBlock(id: "ask_panel", requestId: "ask_fixture_panel",
                     question: "Which panel size?", status: "pending",
                     options: ["3 seats", "5 seats"], answer: nil, askedAt: nowMs - 5 * 60_000),
            askBlock(id: "ask_release", requestId: "ask_fixture_release",
                     question: "Ship the fix now?", status: "pending",
                     options: ["Ship now", "Hold"], answer: nil, askedAt: nowMs - 60_000),
            askBlock(id: "ask_branch", requestId: "ask_done",
                     question: "Keep the branch?", status: "answered",
                     options: nil, answer: "Keep branch", askedAt: nowMs - 600_000),
            textBlock(id: "chat_1", text: "Reading the trace…"),
            // Newer revision of status.main posted last; the fold keeps this one.
            statusBlock(id: "status.main", rev: 2, text: "Auditing the ingestion path",
                        state: "working", progressDone: 3, progressTotal: 5),
        ]
        return [
            "roomId": "room_rich", "sessionId": "sess_rich",
            "vocabulary": "board.v1", "servedSeq": 42,
            "lanes": ["status", "artifacts", "asks", "chat"],
            "blocks": blocks,
        ]
    }

    private static func staleState() -> [String: Any] {
        [
            "roomId": "room_stale", "sessionId": "sess_stale",
            "vocabulary": "board.v1", "servedSeq": 5,
            "lanes": ["status"],
            "blocks": [statusBlock(id: "status.main", rev: 1, text: "Idle", state: "done")],
        ]
    }

    private static func subcState() -> [String: Any] {
        [
            "roomId": "room_suki", "sessionId": "sess_suki",
            "vocabulary": "board.v1", "servedSeq": 9,
            "lanes": ["status", "artifacts"],
            "blocks": [
                statusBlock(id: "status.main", rev: 1, text: "Drafting spec", state: "working"),
                showBlock(id: "art_spec", title: "spec.md", language: "markdown", body: "# Spec"),
            ],
        ]
    }

    // MARK: Block builders

    private static func statusBlock(
        id: String, rev: Int, text: String, state: String,
        progressDone: Int? = nil, progressTotal: Int? = nil
    ) -> [String: Any] {
        var props: [String: Any] = ["text": text, "state": state]
        if let done = progressDone, let total = progressTotal {
            props["progress"] = ["done": done, "total": total]
        }
        return [
            "blockId": id, "lane": "status", "kind": "status", "rev": rev,
            "props": props,
            "digest": ["title": text, "badge": state],
        ]
    }

    private static func showBlock(id: String, title: String, language: String?, body: String) -> [String: Any] {
        var props: [String: Any] = ["title": title, "body": body]
        if let language { props["language"] = language }
        return [
            "blockId": id, "lane": "artifacts", "kind": "show", "rev": 1,
            "props": props,
            "digest": ["title": title],
        ]
    }

    private static func askBlock(
        id: String, requestId: String, question: String, status: String,
        options: [String]?, answer: String?, askedAt: Int64
    ) -> [String: Any] {
        var props: [String: Any] = [
            "requestId": requestId, "question": question, "status": status, "askedAt": askedAt,
        ]
        if let options { props["options"] = options }
        if let answer { props["answer"] = answer }
        return [
            "blockId": id, "lane": "asks", "kind": "ask", "rev": 1,
            "props": props,
            "digest": ["title": question, "badge": status],
        ]
    }

    private static func textBlock(id: String, text: String) -> [String: Any] {
        [
            "blockId": id, "lane": "chat", "kind": "text", "rev": 1,
            "props": ["text": text, "producer": "agent"],
            "digest": ["title": text],
        ]
    }

    private static func encode(_ value: Any) throws -> Data {
        try JSONSerialization.data(withJSONObject: value)
    }
}
