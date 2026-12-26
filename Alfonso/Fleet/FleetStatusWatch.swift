import Foundation

/// Pure watch reducer. A split batch is staged separately so a disconnected
/// batch never advances the resume cursor or exposes half a resync.
struct FleetStatusWatch: Sendable {
    private(set) var unreadNoticeCount: Int?
    private var pendingUnreadNoticeCount: Int?
    private(set) var cursor: String?
    var countRowDecodesForTesting = false
    private(set) var rowDecodesForTesting = 0
    private struct Rows: Sendable {
        struct Row: Sendable {
            let raw: Data
            let decoded: AgentFleetCoreRow
        }

        var order: [String] = []
        var byID: [String: Row] = [:]

        mutating func put(_ row: Row) {
            let id = row.decoded.agentId
            if byID.updateValue(row, forKey: id) == nil { order.append(id) }
        }

        mutating func remove(_ id: String) {
            if byID.removeValue(forKey: id) != nil { order.removeAll { $0 == id } }
        }

        var decoded: [AgentFleetCoreRow] { order.compactMap { byID[$0]?.decoded } }
    }

    private var rows = Rows()
    private var pending: Rows?
    private var batchCursor: String?
    private var batchKind: String?

    var request: [String: any Sendable] { cursor.map { ["cursor": $0] } ?? [:] }

    mutating func reconnect() {
        pendingUnreadNoticeCount = nil
        pending = nil
        batchCursor = nil
        batchKind = nil
    }

    mutating func seed(_ body: Data, held: [AgentFleetCoreRow]? = nil) throws {
        if let reply = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
           let count = reply["unreadNoticeCount"] as? Int {
            unreadNoticeCount = count
        }
        // Patches resume against the rows at the committed cursor, not a
        // newer poll's rows. A field may change and then return to its value
        // at that cursor, in which case a resumed diff need not mention it.
        guard cursor == nil else { return }
        var seeded = Rows()
        if let held {
            let encoder = JSONEncoder()
            for row in held { seeded.put(.init(raw: try encoder.encode(row), decoded: row)) }
        } else {
            let reply = try JSONSerialization.jsonObject(with: body) as? [String: Any]
            guard let agents = reply?["agents"] as? [[String: Any]] else { return }
            let decoder = JSONDecoder()
            for agent in agents {
                let raw = try JSONSerialization.data(withJSONObject: agent)
                seeded.put(.init(raw: raw, decoded: try decoder.decode(AgentFleetCoreRow.self, from: raw)))
            }
        }
        rows = seeded
    }

    mutating func apply(_ body: Data) throws -> [AgentFleetCoreRow]? {
        guard let notice = try JSONSerialization.jsonObject(with: body) as? [String: Any],
              let kind = notice["kind"] as? String, ["resync", "changes"].contains(kind),
              let nextCursor = notice["cursor"] as? String,
              let final = notice["final"] as? Bool,
              let agents = notice["agents"] as? [[String: Any]],
              batchCursor == nil || (batchCursor == nextCursor && batchKind == kind)
        else { throw AgentFleetInvalidResponse(message: "invalid fleet status notice") }

        var next = pending ?? (kind == "resync" ? Rows() : rows)
        let decoder = JSONDecoder()
        for patch in agents {
            guard let id = patch["agentId"] as? String else {
                throw AgentFleetInvalidResponse(message: "fleet status notice without agentId")
            }
            if patch["removed"] as? Bool == true {
                next.remove(id)
            } else {
                var row = try Self.object(next.byID[id]?.raw)
                let unavailable = patch["unavailableGroups"] as? [String] ?? []
                var keptFields = Set<String>()
                if unavailable.contains("board") { keptFields.insert("board") }
                if unavailable.contains("asks") { keptFields.insert("pendingAskCount") }
                if unavailable.contains("work") { keptFields.insert("work") }
                if unavailable.contains("board") || unavailable.contains("asks") {
                    keptFields.insert("latestActivityMs")
                }
                // A resync replaces rows, but an unreadable group is not an
                // empty group. Keep its values from the last committed row.
                if kind == "resync", !keptFields.isEmpty {
                    let held = try Self.object(rows.byID[id]?.raw)
                    for key in keptFields { row[key] = held[key] }
                }
                for (key, value) in patch {
                    if keptFields.contains(key) { continue }
                    if value is NSNull { row.removeValue(forKey: key) }
                    else { row[key] = value }
                }
                // Null residence is required by the full-row decoder, but
                // absence and null both mean stopped in the patch protocol.
                if row["residence"] == nil { row["residence"] = NSNull() }
                let raw = try JSONSerialization.data(withJSONObject: row)
                if countRowDecodesForTesting { rowDecodesForTesting += 1 }
                next.put(.init(raw: raw, decoded: try decoder.decode(AgentFleetCoreRow.self, from: raw)))
            }
        }
        let count = notice["unreadNoticeCount"] as? Int ?? pendingUnreadNoticeCount ?? unreadNoticeCount
        if final {
            unreadNoticeCount = count
            rows = next
            cursor = nextCursor
            reconnect()
            return next.decoded
        }
        pending = next
        pendingUnreadNoticeCount = count
        batchCursor = nextCursor
        batchKind = kind
        return nil
    }

    private static func object(_ data: Data?) throws -> [String: Any] {
        guard let data else { return [:] }
        guard let row = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw AgentFleetInvalidResponse(message: "invalid stored fleet status row")
        }
        return row
    }
}
