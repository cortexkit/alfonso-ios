import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// A service that couldn't read some of its own permissions, and a removal that took more with it. The `replays…`
/// tests read Approvals' own recorded replies; the other bodies are written by hand in the same shapes.
@MainActor
struct PermissionsIncompleteTests {
    private static let now = Date(timeIntervalSince1970: 1_120)
    private static let line = "Some permissions of Browser and Computer Use couldn't be read. They don't apply until they can be."
    private static let sentence = "The saved approvals couldn't be read, so no Fonso on this computer can change Calendar now."

    private static func grant(_ id: String) -> [String: Any] {
        ["id": id, "module": "cerebellum", "agent_id": "agent-river", "holder": ["kind": "agent", "agent_id": "agent-river"],
         "scope": "ability_change", "subject_label": "Edit events", "scope_label": "The calendar “Team” (Work)", "granted_at_ms": 10]
    }

    private static func module(_ ids: [String], incomplete: Any? = nil) -> [String: Any] {
        var module: [String: Any] = ["module": "cerebellum", "status": "ok", "grants": ids.map(grant)]
        module["incomplete"] = incomplete
        return module
    }

    private static func list(_ module: [String: Any], version: String = "v1") throws -> Data {
        try json(["version": version, "modules": [module]])
    }

    private static func json(_ body: [String: Any]) throws -> Data { try JSONSerialization.data(withJSONObject: body) }

    private static func reply(_ body: Data) -> SecretFakeVault.Reply { .body(String(decoding: body, as: UTF8.self)) }

    private func page(_ client: SecretFakeVault) -> PermissionsFleetViewModel {
        PermissionsFleetViewModel(computers: [.init(id: "home", name: "Studio", client: client)],
                                  resolveAgentNames: { _ in ["agent-river": "Ada"] }, cache: nil, now: { Self.now })
    }

    private func modules(_ data: Data) throws -> [PermissionModuleReading] {
        guard case let .inventory(_, modules, _) = try PermissionsReplyParser.listReply(from: data) else { return [] }
        return modules
    }

    @Test(arguments: [["rule-1"], []])
    func thePageSaysThatSomeWereNotRead(_ ids: [String]) async throws {
        let client = SecretFakeVault(computerID: "home")
        await client.script(.permissionsListAll, Self.reply(try Self.list(Self.module(ids, incomplete: true))))
        let page = page(client)
        await page.reload()
        #expect(await client.calls(.permissionsListAll).first?.clientFeatures?.contains("incomplete-permissions") == true)
        #expect(page.unreadableModules == [TroubleNote(Self.line)])
        let rows = page.sections.flatMap(\.grants)
        #expect(rows.map(\.grant.id) == ids && rows.allSatisfy { page.canRevoke($0) })
        #expect(page.emptyLines.isEmpty)
    }

    private static let recorded = "The saved approvals couldn't be read, so no Fonso on this computer can change Calendar, "
        + "Contacts or Reminders now. You can turn it on again for each."

    private static func recording(_ step: String?, in file: String) throws -> Data {
        let folder = ConfigConsentSamples.fixtures.appendingPathComponent("permissions-incomplete-v1")
        var sample = try ConfigConsentSamples.json(folder, file + ".json")
        if let step { sample = try #require(sample[step] as? [String: Any]) }
        return try json(#require(sample["reply"] as? [String: Any]))
    }

    @Test(arguments: [("with_feature", "incomplete-phone", true), ("without_feature", "incomplete-phone", false),
                      ("before_stop", "stopped-phone", true), ("after_recovery", "recovered", false)])
    func replaysAListThatMissesSome(_ step: String, _ file: String, _ incomplete: Bool) async throws {
        let client = SecretFakeVault(computerID: "home")
        await client.script(.permissionsListAll, Self.reply(try Self.recording(step, in: file)))
        let page = page(client)
        await page.reload()
        #expect(page.unreadableModules == (incomplete ? [TroubleNote(Self.line)] : []))
        #expect(page.sections.flatMap(\.grants).count == (file == "recovered" ? 4 : 3))
    }

    @Test func replaysTheStoppedServiceThatMissedSome() async throws {
        let sample = try ConfigConsentSamples.json(ConfigConsentSamples.fixtures
            .appendingPathComponent("permissions-incomplete-v1"), "stopped-phone.json")
        for (step, value) in sample {
            guard let step = value as? [String: Any], let request = step["request"] as? [String: Any],
                  let reply = step["reply"] as? [String: Any] else { continue }
            let features = request["clientFeatures"] as? [String] ?? []
            let reading = try #require(try modules(Self.json(reply)).first { $0.module == "cerebellum" }, "\(step)")
            #expect(reading.mayMissRows == features.contains("incomplete-permissions"))
        }
    }

    /// The first request after the update sends the version of a list that was saved without the feature. It must
    /// bring the list again, or the page would never say that some are missing.
    @Test func replaysTheFirstReadAfterTheUpdate() throws {
        let file = "since-version-upgrade"
        guard case let .inventory(saved, old, _) = try PermissionsReplyParser.listReply(
            from: Self.recording("saved_without_feature", in: file)) else { Issue.record("Expected a list"); return }
        guard case let .inventory(version, new, _) = try PermissionsReplyParser.listReply(
            from: Self.recording("upgrade_request", in: file), sinceVersion: saved) else { Issue.record("Expected a list"); return }
        #expect(version != saved && !old.contains(where: \.mayMissRows) && new.contains(where: \.mayMissRows))
        #expect(try PermissionsReplyParser.listReply(from: Self.recording("then_unchanged", in: file), sinceVersion: version)
            == .unchanged(version: version))
    }

    @Test func replaysARemovalThatTookMoreWithIt() throws {
        #expect(try PermissionsReplyParser.revokeOutcome(from: Self.recording(nil, in: "revoked-message"))
            == .revokedMore(message: Self.recorded))
        #expect(try PermissionsReplyParser.revokeOutcome(from: Self.recording(nil, in: "revoked-long-message")) == .revoked)
    }

    @Test func onlyTheWordTrueCounts() throws {
        for (value, expected) in [(true, true), (false, false), ("true", false), (nil, false)] as [(Any?, Bool)] {
            let reading = try #require(try modules(Self.list(Self.module(["rule-1"], incomplete: value))).first)
            #expect(reading.mayMissRows == expected && reading.isComplete)
        }
        var off: [String: Any] = ["module": "cerebellum", "status": "unreachable"]
        off["last_read"] = ["read_at_ms": 1_060_000, "incomplete": true, "grants": [Self.grant("rule-1")]]
        let reading = try #require(try modules(Self.list(off)).first)
        #expect(reading.mayMissRows && reading.lastReadAt != nil && reading.grants.count == 1)
    }

    @Test func aSavedListKeepsIt() throws {
        let read = try modules(Self.list(Self.module(["rule-1"], incomplete: true)))
        #expect(try JSONDecoder().decode([PermissionModuleReading].self, from: JSONEncoder().encode(read)) == read)
        let older = try modules(Self.list(Self.module(["rule-1"])))
        #expect(try !String(decoding: JSONEncoder().encode(older), as: UTF8.self).contains("incomplete"))
    }

    @Test func aRemovalSaysWhatWentWithIt() async throws {
        let client = SecretFakeVault(computerID: "home")
        await client.script(.permissionsListAll, Self.reply(try Self.list(Self.module(["rule-1"]))),
                            Self.reply(try Self.list(Self.module([]), version: "v2")))
        await client.script(.permissionsRevoke, Self.reply(try Self.json(
            ["outcome": "revoked", "message": Self.sentence])))
        let page = page(client)
        await page.reload()
        await page.revoke(try #require(page.sections.flatMap(\.grants).first))
        #expect(page.revokeNotices == [TroubleNote(Self.sentence)])
        #expect(page.sections.flatMap(\.grants).isEmpty)
        #expect(await client.calls(.permissionsRevoke).count == 1)
    }

    @Test func aMessageThatCannotBeShownLeavesAPlainRemoval() throws {
        for message in ["", "two\nlines", String(repeating: "a", count: 201)] {
            let body = try JSONSerialization.data(withJSONObject: ["outcome": "revoked", "message": message])
            #expect(try PermissionsReplyParser.revokeOutcome(from: body) == .revoked)
        }
    }
}
