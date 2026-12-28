import Foundation
import Testing
@testable import Alfonso

@MainActor
enum WorkTreeTestsHelpers {
    static func entry(_ id: String, kind: String = "mason", parent: AgentWorkEntry? = nil,
                      status: String = "done") -> AgentWorkEntry {
        var row = AgentWorkEntry(kind: kind, id: id, title: id, status: status, model: nil,
                                 startedAtMs: nil, endedAtMs: nil, score: nil, session: nil)
        row.parent = parent.map { .init(id: $0.id, kind: $0.kind, title: $0.title) }
        return row
    }

    static func agentReply(_ name: String) throws -> Data {
        let data = try Data(contentsOf: AgentDetailsSampleTestsHelpers.directory.appendingPathComponent("\(name).json"))
        let sample = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let reply = try #require(sample["reply"] as? [String: Any])
        return try FedManagementClient.decodeReply(body: JSONSerialization.data(withJSONObject: reply),
                                                   method: FedOperation.agentDetails.rawValue)
    }

    static func reply(work: [AgentWorkEntry], parents: [AgentWorkEntry], cursor: String?) throws -> Data {
        func object(_ entry: AgentWorkEntry) -> [String: Any] {
            var row: [String: Any] = ["id": entry.id, "kind": entry.kind, "title": entry.title, "status": entry.status]
            if let p = entry.parent { row["parent"] = ["id": p.id, "kind": p.kind, "title": p.title] }
            return row
        }
        var reply: [String: Any] = ["work": work.map(object), "parents": parents.map(object), "timeline": ["events": []]]
        if let cursor { reply["workCursor"] = cursor }
        return try JSONSerialization.data(withJSONObject: reply)
    }
}
