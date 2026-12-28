import CryptoKit
import Foundation
import Testing
import UIKit
@testable import Alfonso

@MainActor
enum PermissionsDesignFixture {
    static let names = ["Ada", "Bram", "Cedar", "Dune", "Echo", "Fern", "Glen", "Hale", "Indigo", "Jade",
                        "Kai", "Lark", "Maple", "Nell", "Oak", "Pax", "Quinn", "Rain", "Reed", "Sage", "Tansy", "Teal",
                        "Uma", "Vale", "Vera", "Wade", "Wren", "Yale", "Yara", "Yew",
                        "Zara", "Zed", "Zeke", "Zella", "Zia", "Zinn", "Zora", "Zuri"]

    struct Input {
        let model: PermissionsFleetViewModel
        let studio: Client
        let folder: URL
    }

    static func make(now: Date = Date()) async throws -> Input {
        let checked = now.addingTimeInterval(-193)
        let expiry = Calendar.current.date(byAdding: .day, value: 1, to: now) ?? now.addingTimeInterval(86_400)
        let folder = URL.cachesDirectory.appending(path: "permissions-test-\(UUID().uuidString)")
        let cache = PermissionsCache(directory: folder)
        let avatarSamples = try await MentionRenderTestsHelpers.fleet().creatures
        let creatures = ["ALFONSO", "SUKI", "ALFONSO", "SUKI"]
        let fleet = PermissionsFleetContext()
        let agents = Dictionary(uniqueKeysWithValues: names.enumerated().map { index, name in
            (name.lowercased(), PermissionsFleetContext.Agent(name: name, computerID: nil,
                                                            creature: avatarSamples[creatures[index % creatures.count]]))
        })
        fleet.publish(agents)
        let namesByID = agents.mapValues(\.name)
        var home: [PermissionGrant] = []
        var studio: [PermissionGrant] = []
        var laptop: [PermissionGrant] = []

        func grant(_ title: String, id: String, agent: String? = nil, kind: String = "agent", broad: Bool = false,
                   expires: Date? = nil) -> PermissionGrant {
            PermissionGrant(id: id, module: "calendar", agentID: agent, holderKind: kind, holderAgentID: agent,
                holderScopeRef: nil, holderFlowID: nil, subjectLabel: title, scope: "one_action", scopeLabel: title,
                group: broad ? "danger" : nil, grantedAtMs: Int64(checked.timeIntervalSince1970 * 1000),
                expiresAtMs: expires.map { Int64($0.timeIntervalSince1970 * 1000) }, cardRef: nil, methods: nil,
                holderModuleID: kind == "module" ? "calendar" : nil, holderName: kind == "enrolled" ? "Reporting" : nil)
        }

        let first = [4, 2, 5, 1, 3, 8, 6, 4, 7, 2]
        let last = [7, 1, 4, 9, 3, 6, 4, 2]
        let subjects = ["Read the inbox", "Read reminders", "Write a note", "Show the weather", "List downloads",
                        "Open a document", "Read a message", "Send a reminder", "Read tasks"]
        for (index, name) in names.enumerated() where name != "Cedar" {
            let count = index < first.count ? first[index] : index >= 30 ? last[index - 30] : index % 8 + 1
            let agent = name.lowercased()
            for number in 0..<count {
                var subject = subjects[number]
                if number == 0, name == "Ada" { subject = "Read the shared calendar" }
                if number == 0, name == "Dune" { subject = "Update calendar events" }
                home.append(grant(subject, id: "\(agent)-\(number)", agent: agent))
            }
        }
        home += [grant("Read calendar events", id: "cedar-read", agent: "cedar"),
                 grant("Read reminders", id: "cedar-reminders", agent: "cedar"),
                 grant("Read files", id: "cedar-worker-files", agent: "cedar", kind: "worker"),
                 grant("Read notes", id: "cedar-worker-notes", agent: "cedar", kind: "worker")]
        studio.append(grant("Run the backup flow", id: "cedar-backup", agent: "cedar"))
        laptop += [grant("Create calendar events", id: "cedar-create", agent: "cedar", expires: expiry),
                   grant("Full file access", id: "cedar-files", agent: "cedar", broad: true)]
        for (kind, count) in [("module", 6), ("enrolled", 2), ("flow", 4), ("operator", 3)] {
            home += (0..<count).map { grant(subjects[$0], id: "\(kind)-\($0)", kind: kind) }
        }
        let studioClient = Client()
        let computers: [(String, String, [PermissionGrant], Client)] = [
            ("home", "home-mac", home, Client()), ("studio", "mac-studio", studio, studioClient),
            ("laptop", "work-laptop", laptop, Client()),
        ]
        for (id, _, grants, _) in computers {
            let lastRead = id == "studio" ? now.addingTimeInterval(-7 * 60) : checked
            await cache.write(SavedPermissionsInventory(version: "fixture-v1", modules: [.init(module: "calendar",
                state: .listed(grants: grants, unreadableRows: 0))], checkedAt: lastRead, agentNames: namesByID), computerID: id)
        }
        let model = PermissionsFleetViewModel(computers: computers.map { .init(id: $0.0, name: $0.1, client: $0.3) },
            resolveAgentNames: { _ in namesByID }, fleet: fleet, cache: cache, now: { checked })
        return Input(model: model, studio: studioClient, folder: folder)
    }

    actor Client: ManagementClient {
        var offline = false
        func stopAnswering() { offline = true }
        func isOperationAvailable(_ method: String) async -> Bool { true }
        func call(method: String, params: [String: any Sendable]) async throws -> Data {
            guard !offline else { throw ManagementCallError(message: "Fixture is offline") }
            #expect(method == FedOperation.permissionsListAll.rawValue)
            #expect(params["since_version"] as? String == "fixture-v1")
            return Data(#"{"unchanged":true,"version":"fixture-v1"}"#.utf8)
        }
    }
}
