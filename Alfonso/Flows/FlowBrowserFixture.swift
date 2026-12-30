#if DEBUG
import Foundation

actor FlowBrowserFixture: ManagementClient {
    enum Catalog: Equatable, Sendable { case available, old, refused, noBasal, offline, slowTemplates, lostTemplates }

    struct Read: Equatable {
        let method: String
        let limit: Int?
        let cursor: String?
        let includesRemoved: Bool
    }

    static let now = Date(timeIntervalSince1970: 1_796_313_600)
    static let agentIDs = ["MO", "CLOVER", "ALE", "ACE", "FLAX", "CEDAR"]
    static let zone = "Europe/Berlin"
    private(set) var availability: Catalog
    let activeCount: Int
    private(set) var reads: [Read] = []
    private var removedCount: Int
    private let active: [[String: Any]]
    private var uninstalled: Set<String> = []
    private var holdNextRemoved: Bool

    init(_ availability: Catalog = .available, removedCount: Int = 369, productionSize: Bool = false,
         holdNextRemoved: Bool = false) {
        self.availability = availability
        self.removedCount = removedCount
        self.holdNextRemoved = holdNextRemoved
        active = Self.activeRows(productionSize: productionSize)
        activeCount = active.count
    }

    func disconnect() { availability = .offline }
    func recover() { availability = .available }

    func isOperationAvailable(_ method: String) async -> Bool {
        if availability == .noBasal { return false }
        return availability != .old || method != "flow.templates"
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        let limit = params["removed_limit"] as? Int
        let cursor = params["removed_cursor"] as? String
        let onlyRemoved = params["only_removed"] as? Bool == true
        let includesRemoved = onlyRemoved || params["include_removed"] as? Bool == true
        reads.append(Read(method: method, limit: limit, cursor: cursor, includesRemoved: includesRemoved))
        if availability == .offline { throw ManagementCallError(message: "Fixture offline") }
        switch method {
        case "flow.templates":
            if availability == .refused { throw ManagementCallError(message: "Internal test refusal", code: "not_permitted") }
            if availability == .lostTemplates { throw ManagementCallError(message: "Fixture offline") }
            if availability == .slowTemplates { try await Task.sleep(for: .seconds(600)) }
            return try JSONSerialization.data(withJSONObject: ["templates": Self.templates])
        case "flow.overview":
            let agent = params["agent_id"] as? String
            var rows = onlyRemoved ? [] : active.filter { !uninstalled.contains($0["flow_id"] as? String ?? "") && (agent == nil || $0["owner"] as? String == agent) }
            var result: [String: Any] = ["as_of_ms": Self.ms(Self.now) - 180_000, "removed_count": removedCount]
            if includesRemoved, let limit {
                if cursor != nil, holdNextRemoved { try await Task.sleep(for: .seconds(60)) }
                let offset = cursor.flatMap(Int.init) ?? 0
                let end = min(offset + limit, removedCount)
                rows += (offset..<end).map(Self.removed)
                if end < removedCount { result["removed_next_cursor"] = "\(end)" }
            }
            result["flows"] = rows
            return try JSONSerialization.data(withJSONObject: result)
        case "flow.details":
            let id = params["flow_id"] as? String
            guard var row = active.first(where: { $0["flow_id"] as? String == id })
                ?? (0..<removedCount).lazy.map(Self.removed).first(where: { $0["flow_id"] as? String == id }) else {
                throw ManagementCallError(message: "Unknown fixture flow", code: "not_found")
            }
            row["manifest"] = ["title": row["title"] as? String ?? "Flow", "purpose": row["purpose"] as? String ?? ""]
            if let last = row["last_run"] as? [String: Any],
               let outcome = last["outcome"] as? String, let ended = last["at_ms"] as? Int64 {
                var run: [String: Any] = ["run_id": "latest", "outcome": outcome, "ended_at_ms": ended]
                if outcome == "failed" { run["error"] = "GitHub refused the request (rate limit)" }
                row["runs"] = [run]
            }
            return try JSONSerialization.data(withJSONObject: row)
        case "flow.uninstall":
            let id = params["flow_id"] as? String ?? ""
            let changed = uninstalled.insert(id).inserted
            return try JSONSerialization.data(withJSONObject: ["flow_id": id, "removed": true, "changed": changed])
        default:
            throw ManagementCallError(message: "Unexpected fixture method: \(method)")
        }
    }

    private static var templates: [[String: Any]] { [
        template("remind-at", title: "Reminders", icon: "alarm-clock", count: 41,
                 purpose: "Each wakes one Fonso once, at a time it chose.", params: [
                    ["name": "at", "type": "timestamp", "title": "A time"],
                    ["name": "note", "type": "string", "title": "The words to wake with"],
                 ]),
        template("github-watch", title: "GitHub watches", icon: "waypoints", count: 23,
                 purpose: "Each wakes one Fonso when a pull request, issue or run changes."),
        template("git-watch", title: "Git watches", icon: "git-branch", count: 4,
                 purpose: "Wakes one Fonso when a branch or tag moves in a repository on this computer."),
        template("file-watch", title: "File watches", icon: "file-search", count: 6,
                 purpose: "Each wakes one Fonso when a file changes."),
        template("review-findings", title: "Review findings", icon: "list-checks", count: 0,
                 purpose: "Wakes one Fonso when a review it asked for files findings."),
        template("board-tidy", title: "Tidy this Fonso's board", icon: "layers", count: 0, purpose: nil),
        template("docs-proposals", title: "Docs proposals for one project", icon: "layers", count: 0, purpose: nil),
    ] }

    private static func template(_ name: String, title: String, icon: String, count: Int, purpose: String?,
                                 params: [[String: String]] = []) -> [String: Any] {
        var value: [String: Any] = ["name": name, "title": title, "icon": icon, "copies": count,
                                           "version": 2, "params": params,
                                           "made_by": ["personas": ["alfonso"], "persona_titles": ["alfonso": "Alfonso"]]]
        if let purpose { value["purpose"] = purpose }
        return value
    }

    static func ms(_ date: Date) -> Int64 { Int64(date.timeIntervalSince1970 * 1_000) }

    private static func activeRows(productionSize: Bool) -> [[String: Any]] {
        var flows = (0..<41).map(reminder)
        flows += (0..<32).map { persona($0, docs: false) }
        flows += (0..<14).map { persona($0, docs: true) }
        flows += (0..<23).map { watch($0, github: true) }
        flows += (0..<6).map { watch($0, github: false) }
        let standaloneCount = productionSize ? 180 - flows.count : 1
        flows += (0..<standaloneCount).map { index -> [String: Any] in
            ["flow_id": "ci-\(index)", "title": index == 0 ? "release-ci-watch" : "CI check \(index)",
             "purpose": "Wakes ACE when a run on the release branch fails.", "owner": "ACE", "state": "enabled",
             "last_run": ["at_ms": ms(now) - 3_600_000, "outcome": "succeeded"]]
        }
        return flows
    }

    private static func reminder(_ index: Int) -> [String: Any] {
        let agent = ["MO", "CLOVER", "ALE"][index % 3]
        let offsetHours = index < 3 ? [1, 4, 12][index] : 15 + index
        let time = ms(now) + Int64(offsetHours) * 3_600_000
        let note = index == 0 ? "Check the gate on release-12." : index == 1 ? "Read Maple's draft of the menu." :
            index == 2 ? "Score report goes live on the prefrontal card." : "Read Maple's draft of the menu."
        let parts: [[String: Any]] = [["text": "Remind \(agent) at "], ["time_ms": time]]
        let at = Date(timeIntervalSince1970: Double(time) / 1_000).ISO8601Format()
        return ["flow_id": "remind-at_\(index)", "title": "remind-at_\(index)", "state": index == 2 ? "disabled" : "enabled",
                "template": "remind-at", "version": 2, "icon": "alarm-clock", "owner": agent,
                "trigger": "at \(at)", "when": ["schedule": ["at": at], "repeats": false],
                "made_by": ["kind": "agent", "agent_id": agent],
                "name": ["text": "Remind \(agent)", "parts": parts],
                "params": ["note": note, "lookup": index == 0 ? "Wednesday priority" : ""], "purpose": note]
    }

    private static func persona(_ index: Int, docs: Bool) -> [String: Any] {
        let agent = index < agentIDs.count ? ["MO", "ACE", "CLOVER", "ALE", "FLAX", "CEDAR"][index] : "Agent \(index + 1)"
        let package = docs ? "docs-proposals" : "board-tidy"
        let name = docs ? "Docs proposals for \(agent)'s project" : "Tidy \(agent)'s board"
        let purpose = if index == 0 {
            docs ? "One per Fonso with a project: wakes it when Magic Context proposes a docs change."
                 : "One per Fonso: keeps each board's forgotten work and dates in order."
        } else {
            "Every 6 hours, finds forgotten work and passed dates on \(agent)'s board."
        }
        return ["flow_id": "\(package)_\(index)", "title": name, "name": ["text": name], "version": 1,
                "state": index == 1 ? "disabled" : "enabled", "icon": "layers", "purpose": purpose, "owner": agent,
                "trigger": "every 6 hours", "last_run": ["at_ms": ms(now) - 7_200_000, "outcome": "succeeded"],
                "persona": ["id": "alfonso", "title": "Alfonso", "package": package,
                            "off": index == 1, "module": "prefrontal"]]
    }

    private static func watch(_ index: Int, github: Bool) -> [String: Any] {
        let id = github ? "github-watch" : "file-watch"
        let note = github ? "Wakes MO on a new comment." : "Check the rc-13 gate."
        let name = github ? "cortexkit/magic-context issue #\(212 + index)" : "release-13"
        var entry: [String: Any] = ["flow_id": "\(id)_\(index)", "title": name, "state": "enabled", "template": id,
            "purpose": !github && index != 0 ? "Watches a file." : note, "name": ["text": name], "owner": github ? "MO" : "CLOVER"]
        if github && index == 0 { entry["last_run"] = ["at_ms": ms(now) - 7_200_000, "outcome": "failed"] }
        return entry
    }

    private static func removed(_ index: Int) -> [String: Any] {
        var row = index == 1 ? persona(0, docs: true) : reminder(index + 1)
        row["flow_id"] = "removed_\(index)"
        row["state"] = "removed"
        row["last_run"] = ["at_ms": ms(now) - Int64(index + 1) * 900_000, "outcome": "succeeded"]
        if index == 1 {
            row["purpose"] = "Replaced by version 2."
        } else {
            let agent = index == 0 ? "CLOVER" : agentIDs[(index - 2) % 4]
            let time = ms(now) - (index == 0 ? 10_800_000 : 82_800_000 + Int64(index - 2) * 900_000)
            let parts: [[String: Any]] = [["text": "Remind \(agent) at "], ["time_ms": time]]
            row["owner"] = agent
            row["name"] = ["text": "Remind \(agent)", "parts": parts]
            row["purpose"] = index == 0 ? "Check the rc-13 gate." : "Read Maple's draft of the menu."
        }
        return row
    }
}
#endif
