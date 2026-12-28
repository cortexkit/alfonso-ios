import CryptoKit
import Foundation
import os
import SubcFed
import Testing
@testable import Alfonso

enum EmailScopeRecordings {
    static let directory = TestFolders.fixtures
        .appendingPathComponent("permissions-email-scope-v1")

    static func record(_ name: String) throws -> [String: Any] {
        let data = try Data(contentsOf: directory.appendingPathComponent(name + ".json"))
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    static func decode(_ reply: Any, method: String = "permissions.list_all") throws -> Data {
        let envelope = try JSONSerialization.data(withJSONObject: ["result": reply])
        return try FedManagementClient.decodeReply(body: envelope, method: method)
    }

    static func inventory(_ reply: [String: Any]) throws -> (version: String, modules: [PermissionModuleReading]) {
        guard case let .inventory(version, modules, _) = try PermissionsReplyParser.listReply(from: decode(reply)) else {
            Issue.record("Expected an inventory, not an unchanged reply")
            throw MissingInventory()
        }
        return (version, modules)
    }

    static func inventory(named name: String) throws -> (version: String, modules: [PermissionModuleReading]) {
        try inventory(#require(try record(name)["reply"] as? [String: Any]))
    }

    static func providerModules(_ name: String) throws -> [[String: Any]] {
        let providers = try #require(try record(name)["provider_replies"] as? [String: [String: Any]])
        return try providers.keys.sorted().map { module in
            var entry = try #require(providers[module])
            entry["module"] = module
            entry["status"] = "ok"
            return entry
        }
    }

    static func rows(_ module: String) throws -> [[String: Any]] {
        let modules = try providerModules("served-list-new-reader")
        return try #require(modules.first { $0["module"] as? String == module }?["grants"] as? [[String: Any]])
    }

    static func module(_ name: String, rows: [[String: Any]]) -> [String: Any] {
        ["module": name, "status": "ok", "grants": rows]
    }

    struct MissingInventory: Error {}
}
