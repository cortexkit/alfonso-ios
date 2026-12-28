import Foundation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Serves the recorded lists in turn, keeping the last one, and records revokes.
private actor InstalledModuleComputer: ManagementClient {
    private var lists: [Data]
    private let revoked: Data
    private(set) var revokes: [[String: String]] = []

    init(lists: [Data], revoked: Data) {
        self.lists = lists
        self.revoked = revoked
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        let body: Data
        switch method {
        case FedOperation.permissionsListAll.rawValue:
            body = lists.count > 1 ? lists.removeFirst() : lists[0]
        case FedOperation.permissionsRevoke.rawValue:
            revokes.append(params.compactMapValues { $0 as? String })
            body = revoked
        default: throw ManagementCallError(message: "not served by this fixture: \(method)")
        }
        return try FedManagementClient.decodeReply(body: body, method: method)
    }
}

/// What Approvals recorded for permissions held by a module the person installed.
@MainActor
struct PermissionsInstalledModuleSamplesTests {
    private static let samples = ServedSampleFolder(name: "permissions-installed-module-v1",
                                                    manifest: "ff750b8c6bd41c0f6b8355029941aad93cacb42c0f8ce0f82d8d8877fa8036d1")
    private static let allowed = "key-guard, a module you installed"
    private static let refused = "Key Guard (key-guard), a module you installed"

    @Test func theSamplesAreTheRecordedOnes() throws { try Self.samples.checkManifest() }

    /// The recording keeps the page's reply without the transport's envelope.
    private static func bytes(_ file: String, _ member: String) throws -> Data {
        try ServedSampleFolder.bytes(["result": samples.object(file, [member])])
    }

    private func open(_ client: InstalledModuleComputer) async -> PermissionsFleetViewModel {
        let model = PermissionsFleetViewModel(computers: [.init(id: "studio", name: "Studio", client: client)],
                                              resolveAgentNames: { _ in [:] })
        await model.reload()
        return model
    }

    @Test func eachRowNamesTheModuleByItsIDAndItsOwnClaim() async throws {
        let model = await open(InstalledModuleComputer(lists: [try Self.bytes("list-all", "reply")],
                                                       revoked: try Self.bytes("revoke-allow", "reply")))
        #expect(model.unreadableModules.isEmpty)
        #expect(model.sections.map(\.title) == ["Modules"])
        let groups = try #require(model.sections.first).programGroups
        #expect(Dictionary(uniqueKeysWithValues: groups.map { ($0.title, $0.grants.map(\.grant.id)) })
            == [Self.allowed: ["chat-key-guard-allow"], Self.refused: ["chat-key-guard-deny"]])
        let details = Dictionary(uniqueKeysWithValues: model.sections.flatMap(\.grants).map {
            ($0.grant.id, model.rowPresentation($0, now: .distantPast, namesHolder: true).details)
        })
        #expect(details == ["chat-key-guard-allow": [Self.allowed, "Can change your messages and stop tool calls"],
                            "chat-key-guard-deny": ["Not allowed", Self.refused, "Key Guard may not work in your chats"]])
    }

    /// These rows name no agent as their holder, so a list filtered to one agent is empty, not damaged.
    @Test func aListForOneFonsoHasNoneOfThem() async throws {
        let model = await open(InstalledModuleComputer(lists: [try Self.bytes("list-all-agent-filtered", "reply")],
                                                       revoked: try Self.bytes("revoke-allow", "reply")))
        #expect(model.sections.isEmpty && model.unreadableModules.isEmpty)
    }

    @Test(arguments: [("revoke-allow", "chat-key-guard-deny"), ("revoke-deny", "chat-key-guard-allow")])
    func removingOneLeavesTheOther(file: String, left: String) async throws {
        let client = InstalledModuleComputer(lists: [try Self.bytes("list-all", "reply"), try Self.bytes(file, "list_after")],
                                             revoked: try Self.bytes(file, "reply"))
        let model = await open(client)
        let request = try #require(try Self.samples.object(file)["request"] as? [String: String])
        let row = try #require(model.sections.flatMap(\.grants).first { $0.grant.id == request["id"] })
        #expect(model.canRevoke(row))
        await model.revoke(row)
        #expect(await client.revokes == [request])
        #expect(model.sections.flatMap(\.grants).map(\.grant.id) == [left])
        #expect(model.revokeNotices.isEmpty)
    }

    /// Agent Coordination's own rows, as Approvals passes them on: what's wrong with a module that is allowed stands below its row, and
    /// what its removal changes stands in the question before it.
    @Test func aModuleThatDoesntWorkSaysWhyAndWhatItsRemovalChanges() async throws {
        let hooks = ServedSampleFolder(name: "module-hooks-permission-v1", manifest: "37ac5afa9e8c32c0f68ffd8dda8134cd1982d37cf249e5a5b14db2a914724a2a")
        try hooks.checkManifest()
        func list(_ file: String) throws -> Data {
            let grants = try #require(try hooks.object(file, ["reply", "result"])["grants"])
            return try ServedSampleFolder.bytes(["result": ["modules": [["module": "prefrontal", "status": "ok", "grants": grants]],
                                                             "version": String(repeating: "a", count: 64)]])
        }
        for (file, problem) in [("permissions-list", nil), ("permissions-list-problem", "The module key-guard runs, but its description")] {
            let model = await open(InstalledModuleComputer(lists: [try list(file)], revoked: Data()))
            let rows = model.sections.flatMap(\.grants)
            let allowed = try #require(rows.first { $0.grant.effect == nil }), refused = try #require(rows.first { $0.grant.effect == "deny" })
            let shown = model.rowPresentation(allowed, now: .distantPast)
            #expect(shown.warnings.isEmpty && (shown.problem?.text.hasPrefix(problem ?? "") == true) == (problem != nil))
            #expect(model.canRevoke(allowed) && model.rowPresentation(refused, now: .distantPast).problem == nil)
            // The sentence stands word for word below the row, also at the largest text.
            for category in [UIContentSizeCategory.large, .accessibilityExtraExtraExtraLarge] {
                let row = PermissionsLayout(width: 345, category: category).grant(shown, revoke: {})
                let without = PermissionsLayout(width: 345, category: category).grant({ var row = shown; row.problem = nil; return row }(), revoke: {})
                let labels = Self.labels(in: row.make()).filter { $0.text?.hasPrefix(problem ?? "-") == true }
                #expect(labels.count == (problem == nil ? 0 : 1) && (row.size.height > without.size.height) == (problem != nil))
                for label in labels {
                    #expect(label.sizeThatFits(CGSize(width: label.bounds.width, height: .greatestFiniteMagnitude)).height <= label.bounds.height + 1)
                }
            }
            #expect(model.revokeConfirmationMessage(for: allowed)
                == "This revokes it on Studio. key-guard, a module you installed, will have to ask again. From now on, your Fonsos see your messages and tool results without its changes.")
            #expect(!model.revokeConfirmationMessage(for: refused).contains("From now on"))
        }
    }

    private static func labels(in view: UIView) -> [UILabel] {
        [view as? UILabel].compactMap(\.self) + view.subviews.flatMap(labels)
    }
}
