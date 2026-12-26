import Foundation
@testable import Alfonso

/// Generates separate identity and prefrontal replies from scripted display fields.
/// Each response carries its own token, as the live servers do.
enum FleetTestReplies {
    static func half(_ rows: [[String: Any]], method: String) -> Data {
        if method == FedOperation.agentFleetIdentity.rawValue {
            let identities = rows.map { row -> [String: Any] in
                var identity: [String: Any] = [
                    "agentId": row["agentId"]!, "displayName": row["displayName"] ?? "Alfonso",
                    "tag": row["tag"] ?? "fixture", "role": row["role"] ?? "assistant",
                    "labels": row["labels"] ?? [],
                ]
                for key in ["avatar", "project", "workspace"] { identity[key] = row[key] }
                return identity
            }
            return data(["incarnation": "fixture", "generation": 1, "token": "identity-1",
                         "unchanged": false, "agents": identities])
        }
        let core = rows.filter { $0["residence"] != nil }.map { row -> [String: Any] in
            var core: [String: Any] = ["agentId": row["agentId"]!, "residence": row["residence"]!]
            for key in ["board", "pendingAskCount", "latestActivityMs", "activity", "activityAtMs"] {
                core[key] = row[key]
            }
            return core
        }
        return data(["token": "core-1", "unchanged": false, "agents": core])
    }

    static func data(_ object: Any) -> Data { try! JSONSerialization.data(withJSONObject: object) }
}
