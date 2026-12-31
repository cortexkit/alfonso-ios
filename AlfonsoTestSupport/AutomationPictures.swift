import Foundation
@testable import Alfonso

/// A computer with more than two hundred made-up automations, for the pictures of their pages.
actor AutomationPictures: ManagementClient {
    enum State: Sendable { case full, needing, empty, unread }

    /// 09:41 in Madrid on 31 December.
    static let now = Date(timeIntervalSince1970: 1_798_706_460)
    static let zone = "Europe/Madrid"
    static let fonsos = ["cedar", "juniper", "maple"]
    private let state: State

    init(_ state: State) { self.state = state }

    func isOperationAvailable(_ method: String) async -> Bool { true }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        let body: [String: Any]
        switch method {
        case FedOperation.flowOverview.rawValue:
            if state == .unread { throw ManagementCallError(message: "no route") }
            let removed = params["only_removed"] as? Bool == true
            body = ["as_of_ms": Self.ms(0), "flows": removed ? Self.removed : rows, "removed_count": state == .empty ? 0 : Self.removed.count]
        case FedOperation.flowTemplates.rawValue: body = ["templates": Self.templates]
        case FedOperation.flowDetails.rawValue:
            guard var row = (rows + Self.removed).first(where: { $0["flow_id"] as? String == params["flow_id"] as? String }) else {
                throw ManagementCallError(message: "no such automation", code: "not_found")
            }
            row["manifest"] = ["explanation": "Reads the load of one program every five minutes.", "changes": "It waits for five minutes now.", "version": 3]
            row["installs"] = [["version": 3, "state": "approved", "requested_by": "cedar", "decided_at_ms": Self.ms(-400), "approval": ["kind": "card"]]]
            row["runs"] = (0..<50).map { index -> [String: Any] in
                var run: [String: Any] = ["run_id": "r\(index)", "trigger": "schedule", "ended_at_ms": Self.ms(-0.05 - Double(index)), "outcome": "succeeded"]
                if index == 43 { run["outcome"] = "failed"; run["error"] = "The program isn't running." }
                return run
            }
            body = row
        default: throw ManagementCallError(message: "not served: \(method)")
        }
        return try JSONSerialization.data(withJSONObject: body)
    }

    private var rows: [[String: Any]] {
        switch state {
        case .full: Self.all
        case .needing: Self.waiting + Self.all
        case .empty, .unread: []
        }
    }

    private static func ms(_ hours: Double) -> Int64 { Int64((now.timeIntervalSince1970 + hours * 3_600) * 1_000) }

    private static func row(_ id: String, _ name: String, _ fonso: Int, kind: String? = nil, summary: String, purpose: String? = nil,
                            ranHoursAgo: Double? = nil, outcome: String = "succeeded") -> [String: Any] {
        var row: [String: Any] = [
            "flow_id": id, "title": name, "version": 3, "state": "enabled", "owner": fonsos[fonso % 3], "summary": summary, "purpose": purpose ?? summary,
            "audience": ["kind": "agent", "id": fonsos[fonso % 3]], "made_by": ["kind": "agent", "agent_id": "cedar"],
            "allowed_actions": ["pause", "uninstall"], "trigger": "every 5 minutes", "when": ["schedule": ["interval": "5m"], "repeats": true],
        ]
        if let kind, let (title, line, _, _) = kinds[kind] {
            row["template"] = kind
            // A copy whose name differs from its kind's says it in this member, too.
            row["name"] = ["text": name]
            row["kind"] = ["id": kind, "title": title, "summary": line]
        }
        if let ranHoursAgo { row["last_run"] = ["at_ms": ms(-ranHoursAgo), "outcome": outcome] }
        return row
    }

    private static let watching = "Wakes the owner when a program works too hard for five minutes or longer. It looks at the load every minute and "
        + "says nothing while another build is running on the same computer."

    /// Title, short line, purpose and picture.
    private static let kinds: [String: (String, String, String, String)] = [
        "remind": ("Reminders", "Wakes a Fonso once, at a time it chose", "Wakes a Fonso once, at a time it chose.", "bell"),
        "board": ("Board reminders", "Finds forgotten work on a Fonso's board", "Finds forgotten work on a Fonso's board.", "square-kanban"),
        "cpu": ("Processor watch", "Wakes the owner when a program works too hard", watching, "cpu"),
        "self": ("Self-check", "Wakes the owner when a program reports a fault", "Wakes the owner when a program reports a fault.", "stethoscope"),
        "github": ("GitHub activity", "Tells a Fonso about new issues and pull requests", "Tells a Fonso about new issues and pull requests.", "git-pull-request"),
        "files": ("File watch", "Wakes a Fonso when a file changes", "Wakes a Fonso when a file changes.", "file-search"),
    ]

    private static var templates: [[String: Any]] {
        ["remind", "board", "cpu", "self", "github", "files"].compactMap { id in
            kinds[id].map { ["name": id, "title": $0.0, "summary": $0.1, "purpose": $0.2, "icon": $0.3, "version": 4,
                             "copies": all.count { $0["template"] as? String == id }, "params": [["name": "at", "title": "A time"]], "made_by": ["agents": true]] }
        }
    }

    private static let programs = ["Web server", "Mail", "Search", "Database", "Calendar", "Pictures", "Voice", "Updates", "Translations", "Printer", "Downloads"]

    private static var all: [[String: Any]] {
        var rows = [row("backup", "Nightly backup check", 0, summary: "Looks whether last night's backup is there", ranHoursAgo: 7.683, outcome: "failed"),
                    row("morning", "Morning note", 2, summary: "Writes what's on today and which letters wait", ranHoursAgo: 2),
                    row("cake", "Prices for Saturday's cake", 1, summary: "Compares three bakeries every evening", ranHoursAgo: 14)]
        let reminders: [(String, Int, Double)] = [
            ("Tell the neighbour that Rosa comes on Saturday", 2, 8.317), ("Is the new front page online?", 0, 10.817),
            ("Order the lemon cake before the bakery's noon deadline", 1, 23.317), ("Has the insurance answered the letter about the balcony?", 2, 24.317),
            ("Check the opening hours for the holidays", 0, 30.317), ("Compare the train prices for the trip to Porto again", 1, 100),
            ("Renew the library cards", 2, 290), ("Ask whether the summer photos may go on the website", 0, 1_440),
        ]
        rows += (0..<71).map { index in
            let (name, fonso, hours) = index < reminders.count ? reminders[index] : ("Water the plants on the terrace, week \(index)", index, 1_500 + Double(index) * 168)
            var reminder = row("remind-\(index)", name, fonso, kind: "remind", summary: name)
            reminder["when"] = ["schedule": ["at": Date(timeIntervalSince1970: Double(ms(hours)) / 1_000).ISO8601Format()], "repeats": false]
            reminder["next_run_at_ms"] = ms(hours)
            return reminder
        }
        rows += (0..<38).map { row("board-\($0)", "Board \($0 + 1)", $0, kind: "board", summary: "Finds forgotten work on a Fonso's board", ranHoursAgo: 1) }
        rows += (0..<24).map { index in
            row("cpu-\(index)", index < programs.count ? programs[index] : "Program \(index + 1)", index, kind: "cpu", summary: "Wakes the owner when a program works too hard",
                purpose: watching, ranHoursAgo: 0.04 + Double(index) * 0.01, outcome: index == 0 ? "failed" : "succeeded")
        }
        rows += (0..<60).map { row("self-\($0)", "Program \($0 + 1)", $0, kind: "self", summary: "Wakes the owner when a program reports a fault", ranHoursAgo: 3) }
        rows += (0..<4).map { row("github-\($0)", "example/lanterns-\($0 + 1)", $0, kind: "github", summary: "Tells a Fonso about new issues") }
        rows += (0..<9).map { index in
            var paused = row("files-\(index)", "Shopping list \(index + 1)", index, kind: "files", summary: "Wakes a Fonso when a file changes")
            paused["state"] = "disabled"
            paused["disabled"] = ["by": index == 0 ? "owner" : "operator"]
            paused["allowed_actions"] = ["resume", "uninstall"]
            return paused
        }
        return rows
    }

    /// One that waits for an approval, one that waits for a key, and one whose update waits.
    private static var waiting: [[String: Any]] {
        var approval = row("approval", "Letters from the landlord", 2, summary: "Puts letters about the flat on the board")
        approval["state"] = "pending_approval"
        var key = row("key", "Weather for the terrace", 1, summary: "Says when the plants need water")
        key["state"] = "pending_approval"
        key["waiting_on"] = "keys"
        key["connect_needed"] = [["install": ["flow_install_id": "i", "flow_version": 1, "flow_code_hash": "h"], "connect_ref": "r", "provider": "openai", "name": "openai"]]
        var update = row("update", "Weekly report", 0, summary: "Writes what happened this week", ranHoursAgo: 40)
        update["update_pending"] = ["version": 4, "card_id": "card"]
        return [approval, key, update]
    }

    private static var removed: [[String: Any]] { (0..<6).map { index -> [String: Any] in
        var gone = row("gone-\(index)", index == 0 ? "Tickets for the harbour concert" : "Water the herbs, week \(index)", index, kind: "remind",
                       summary: "A reminder", ranHoursAgo: 48 + Double(index) * 24)
        gone["state"] = "removed"
        return gone
    } }
}
