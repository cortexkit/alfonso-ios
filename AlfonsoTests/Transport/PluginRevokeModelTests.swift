import Foundation
import SubcFed
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Plugin list rows and the Approvals revoke request, read and built by the production code.
struct PluginRevokeWireTests {
    typealias S = ConfigurationSamples
    typealias Wire = ConfigurationWire

    static func plugins(_ envelope: Any) throws -> Wire.Plugins {
        try ConfigurationClient.decode(S.reply(envelope, .pluginAccessList))
    }

    static func envelope(_ rows: [Any]) -> [String: Any] { ["result": ["plugins": rows]] }

    @Test func theListKeepsTheRawPermissionIDThroughProductionDecoding() throws {
        #expect(Wire.verbatim.contains(FedOperation.pluginAccessList.rawValue))
        let list = try Self.plugins(S.plugin("list", "granted"))
        let notion = try #require(list.plugins.first { $0.package == "@cortexkit/plugin-notion" })
        #expect(notion.permissionID == "plx_387a6c0d4f98124cfd13d66e")
        #expect(notion.revokeTarget == "plx_387a6c0d4f98124cfd13d66e")
        let drive = try #require(list.plugins.first { $0.package == "@cortexkit/plugin-drive" })
        #expect(drive.permissionID == nil && drive.fullyRemoved)
        #expect(list.unreadableRows == 0)
        // Only the raw spelling counts: a camelized copy alone is no ID at all.
        let camelized = try Self.plugins(Self.envelope([["package": "p", "state": "granted", "permissionId": "plx_1"]]))
        #expect(camelized.plugins.first?.problem == .unreadableID)
        #expect(camelized.plugins.first?.revokeTarget == nil)
    }

    @Test func oneBadRowNeverDisablesItsSiblings() throws {
        let decomposed = "id-e\u{301}/\u{3A9}"
        let list = try Self.plugins(Self.envelope([
            ["package": "good", "state": "granted", "permission_id": decomposed],
            // Same text as `good` to Swift, different bytes: not a shared ID.
            ["package": "good-precomposed", "state": "granted", "permission_id": "id-\u{E9}/\u{3A9}"],
            ["package": "empty", "state": "granted", "permission_id": ""],
            ["package": "number", "state": "granted", "permission_id": 7],
            ["package": "null", "state": "granted", "permission_id": NSNull()],
            ["package": "conflict", "state": "granted", "permission_id": "plx_a", "permissionId": "plx_b"],
            ["package": "same", "state": "granted", "permission_id": "plx_c", "permissionId": "plx_c"],
            ["package": "twice", "state": "granted", "permission_id": "plx_d"],
            ["package": "twice", "state": "none"],
            // A malformed second copy can't vanish and leave the first looking usable.
            ["package": "copied", "state": "granted", "permission_id": "plx_f"],
            ["package": "copied", "state": 3],
            // One ID on two packages, a legacy `none` row among them, names neither.
            ["package": "shared-a", "state": "granted", "permission_id": "plx_s"],
            ["package": "shared-b", "state": "none", "permission_id": "plx_s"],
            ["package": "", "state": "granted", "permission_id": "plx_g"],
            ["package": "stateless", "permission_id": "plx_h"],
            ["state": "granted", "permission_id": "plx_e"],
            "not a row",
            ["package": "missing", "state": "granted"],
        ]))
        func row(_ package: String) throws -> Wire.Plugin { try #require(list.plugins.first { $0.package == package }) }
        #expect(try row("good").revokeTarget.map { Array($0.utf8) } == Array(decomposed.utf8))
        #expect(try row("good-precomposed").revokeTarget == "id-\u{E9}/\u{3A9}")
        #expect(try row("good-precomposed").problem == nil)
        for package in ["empty", "number", "null", "conflict"] {
            #expect(try row(package).problem == .unreadableID, "\(package)")
            #expect(try row(package).revokeTarget == nil, "\(package)")
        }
        #expect(try row("same").revokeTarget == "plx_c")
        for package in ["twice", "copied"] {
            let copies = list.plugins.filter { $0.package == package }
            #expect(copies.count == 2, "\(package)")
            #expect(copies.allSatisfy { $0.problem == .duplicate && $0.revokeTarget == nil && !$0.fullyRemoved }, "\(package)")
        }
        for package in ["shared-a", "shared-b"] {
            #expect(try row(package).problem == .sharedID, "\(package)")
            #expect(try row(package).revokeTarget == nil && !row(package).fullyRemoved, "\(package)")
        }
        for package in ["", "stateless"] {
            #expect(try row(package).problem == .unreadableRow, "\(package)")
            #expect(try row(package).revokeTarget == nil, "\(package)")
        }
        #expect(try row("missing").revokeTarget == nil && row("missing").problem == nil)
        #expect(list.unreadableRows == 2)
    }
    @Test func theSamplesNameOneHandleForAllOfAPairsGrants() throws {
        let before = try Self.plugins(S.plugin("list-two-grants", "list_before"))
        let permission = try #require(S.plugin("list-two-grants", "permission_before") as? [String: Any])
        #expect(before.plugins.count == 1)
        #expect(before.plugins.first?.revokeTarget == permission["id"] as? String)
        #expect(permission["module"] as? String == Wire.pluginModule)
        let after = try Self.plugins(S.plugin("list-two-grants", "list_after"))
        #expect(after.plugins.first?.fullyRemoved == true)
        let legacy = try Self.plugins(S.dictionary("plugin-access-v1/list-partial-grant.json"))
        let leftover = try #require(legacy.plugins.first)
        #expect(leftover.permissionID == "plx_387a6c0d4f98124cfd13d66e")
        #expect(leftover.revokeTarget == nil && !leftover.fullyRemoved)
        let refusals = try S.dictionary("plugin-access-v1/revoke-confirmation-refusals.json")
        for (name, value) in refusals {
            let code = try #require(((value as? [String: Any])?["error"] as? [String: Any])?["code"] as? String)
            do { _ = try FedManagementClient.decodeReply(body: JSONSerialization.data(withJSONObject: value),
                                                          method: FedOperation.permissionsRevoke.rawValue)
                Issue.record("Decoded \(name) as success")
            } catch { #expect(error.managementCode == code) }
        }
    }

    @Test func theRevokeGoesToApprovalsExactlyAsBuilt() throws {
        #expect(FedOperation(rawValue: "plugin_access.revoke") == nil)
        #expect(FedManagementClient.moduleOverrides["plugin_access.revoke"] == nil)
        #expect(FedManagementClient.moduleOverrides[FedOperation.permissionsRevoke.rawValue] == "cingulate")
        #expect(FedOperation.permissionsRevoke.isMutation)
        let body = try FedManagementClient.wireParams(["module": "plexus", "id": "plx_1"], harness: "h", sessionID: "s",
                                                      callerDirectory: "d", method: FedOperation.permissionsRevoke.rawValue)
        #expect(body == (try FedJSONObject.snapshot(["module": "plexus", "id": "plx_1"])))
    }
}

/// Turning a plugin off from Made of: one tracked Approvals revoke per Save, settled only by reads.
@MainActor
@Suite(.serialized)
struct PluginRevokeModelTests {
    typealias S = ConfigurationSamples
    typealias Wire = ConfigurationWire
    typealias Step = PluginRevokeHost.RevokeStep
    static let notion = "@cortexkit/plugin-notion"
    static let drive = "@cortexkit/plugin-drive"
    static let handle = "plx_387a6c0d4f98124cfd13d66e"
    static let revoke = FedOperation.permissionsRevoke.rawValue

    static func makeModel(_ host: PluginRevokeHost, pause: @escaping @Sendable (Int) async throws -> Void = { _ in
        try await Task.sleep(for: .seconds(3600))
    }) -> ConfigurationModel {
        ConfigurationModel(client: .init(management: host),
                           agent: .init(id: "agent_00000002", name: "CORAL", persona: "SWE head", computer: "home-mac", elsewhere: false),
                           pluginRecheckPause: pause)
    }

    static func data(_ object: Any) throws -> Data { try JSONSerialization.data(withJSONObject: object) }
    static func list(_ rows: [[String: Any]]) throws -> Data { try data(PluginRevokeWireTests.envelope(rows)) }

    static func granted(_ id: String) throws -> Data {
        try list([["package": notion, "state": "granted", "permission_id": id, "tag": "plugin:notion/v1"]])
    }

    static func removed() throws -> Data { try data(S.plugin("list-two-grants", "list_after")) }

    /// Reads the page, switches the named plugin off and returns the model, ready to save.
    func turnOff(_ host: PluginRevokeHost, _ package: String = notion,
                 pause: (@Sendable (Int) async throws -> Void)? = nil) async throws -> ConfigurationModel {
        let model = pause.map { Self.makeModel(host, pause: $0) } ?? Self.makeModel(host)
        await model.refresh()
        let row = try #require(model.plugins?.first { $0.package == package })
        model.switchPlugin(row)
        try #require(model.draft.plugins[package] == false)
        return model
    }

    func switchButton(_ page: ConfigurationPage, _ title: String = "Notion workspace") throws -> UIButton {
        try #require(drawnSwitch(page, title))
    }

    private func drawnSwitch(_ page: ConfigurationPage, _ title: String = "Notion workspace") -> UIButton? {
        page.view.layoutIfNeeded()
        return ConfigurationModelTestsHelpers.descendants(page.view).compactMap { $0 as? UIButton }.first { $0.accessibilityLabel == title }
    }

    func revokes(_ host: PluginRevokeHost) async -> [String] {
        await host.writes.filter { $0.method == Self.revoke }.map(\.rawID)
    }

    @Test func turnOffSendsOneRevokeAndOnlyAFreshEmptyRowConfirmsIt() async throws {
        let host = PluginRevokeHost(list: try Self.data(S.plugin("list-two-grants", "list_before")))
        await host.script(revoke: [.answer("revoke-revoked", listAfter: try Self.removed())])
        let model = try await turnOff(host)
        let page = ConfigurationPage(model: model, startRead: false)
        page.loadViewIfNeeded()
        try ConfigurationModelTestsHelpers.tapTab("Plugins", in: page)
        #expect(try switchButton(page).accessibilityValue == "Off")
        await model.save()
        let writes = await host.writes
        #expect(writes.map(\.method) == [Self.revoke])
        #expect(writes.first?.body == (try FedJSONObject.snapshot(["module": "plexus", "id": Self.handle])))
        #expect(model.plugins?.first?.fullyRemoved == true)
        #expect(model.pluginRemovals.isEmpty)
        #expect(model.draft.count == 0)
        #expect(model.status == "Saved")
        #expect(try switchButton(page).accessibilityValue == "Off")
        #expect(await host.settledLookups == 0)
    }

    /// One recorded row of Approvals' list that counts on two computers, as the plugin's.
    private static func sharedRow(_ change: (inout [String: Any]) -> Void = { _ in }) throws -> [String: Any] {
        let url = SignedSample.fixtures.appendingPathComponent("permissions-fleet-v1/served-list-applied.json")
        let frame = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let modules = try #require((frame["reply"] as? [String: Any])?["modules"] as? [[String: Any]])
        let recorded = try #require((modules[0]["grants"] as? [[String: Any]])?.first)
        var row = try #require(S.plugin("list-two-grants", "permission_before") as? [String: Any])
        var fleet = try #require(recorded["fleet"] as? [String: Any])
        change(&fleet)
        row["fleet"] = fleet
        return row
    }

    private static func sharedList() throws -> Data {
        try list([["package": notion, "state": "granted", "permission_id": handle, "shared": true, "tag": "plugin:notion/v1"]])
    }

    /// The page says "Turns off on all your computers". Without its reach the request would end the plugin on this one alone.
    @Test func turnOffEndsASharedPluginOnAllComputers() async throws {
        let host = PluginRevokeHost(list: try Self.sharedList())
        let row = try Self.sharedRow(), fleet = try #require(row["fleet"] as? [String: Any])
        try await host.serveInventory(rows: Self.data([row]))
        let answer = ["results": [["module": "plexus", "id": Self.handle, "outcome": "revoked"]]]
        await host.script(revoke: [.body(try Self.data(answer), effect: "revoke", listAfter: try Self.removed())])
        let model = try await turnOff(host)
        await model.save()
        let writes = await host.writes
        #expect(writes.map(\.method) == [Self.revoke])
        #expect(writes.first?.body == (try FedJSONObject.snapshot([
            "scope": "all_computers",
            "targets": [["module": "plexus", "id": Self.handle, "grant_id": try #require(fleet["grant_id"] as? String),
                         "row_key": try #require(fleet["row_key"] as? String)] as [String: any Sendable]],
        ] as [String: any Sendable])))
        #expect(model.status == "Saved" && model.pluginRemovals.isEmpty && model.pluginErrors.isEmpty)
    }

    /// Ending it on this computer alone isn't what the person has read, so nothing goes out.
    @Test(arguments: ["cannot", "unreadable", "unreachable"])
    func aSharedPluginThatCannotEndEverywhereStaysOn(_ why: String) async throws {
        let host = PluginRevokeHost(list: try Self.sharedList())
        switch why {
        case "cannot": try await host.serveInventory(rows: Self.data([Self.sharedRow { $0["revoke_all"] = false }]))
        case "unreadable": try await host.serveInventory(rows: Self.data([Self.sharedRow { $0["row_key"] = nil }]))
        default: break
        }
        let model = try await turnOff(host)
        await model.save()
        #expect(await host.writes.isEmpty)
        #expect(model.pluginErrors[Self.notion] == [
            "cannot": "home-mac can't revoke this on all computers. Revoke it on each computer instead.",
            "unreadable": "home-mac couldn't tell which permission was meant, so nothing was revoked.",
            "unreachable": "Couldn't reach home-mac, so nothing was sent.",
        ][why])
        #expect(model.pluginRemovals.isEmpty && model.draft.count == 0 && model.status != "Saved")
        #expect(model.plugins?.first?.state == "granted")
    }

    @Test func addedServerShowsTheChosenNameButSendsThePackage() async throws {
        let recording = try S.dictionary("connections-app-v1/mcp-access.json")
        let list = try #require(recording["list"] as? [String: Any])
        let frame = try #require(list["reply"] as? [String: Any])
        try #require(frame["type"] as? String == "Response")
        let host = PluginRevokeHost(list: try Self.data(#require(frame["body"])))
        let model = Self.makeModel(host)
        await model.refresh()
        let page = ConfigurationPage(model: model, startRead: false)
        page.loadViewIfNeeded()
        try ConfigurationModelTestsHelpers.tapTab("Plugins", in: page)
        let row = try #require(model.plugins?.first)
        #expect(row.package == "@local/plugin-teamdocs")
        page.view.layoutIfNeeded()
        let switches = ConfigurationModelTestsHelpers.descendants(page.view).compactMap { ($0 as? UIButton)?.accessibilityLabel }
        #expect(switches.contains("Team docs"))
        let button = try switchButton(page, "Team docs")
        #expect(button.accessibilityValue == "Off")
        model.switchPlugin(row)
        let lines = ConfigurationModelTestsHelpers.descendants(page.view).compactMap { ($0 as? UILabel)?.text }
        #expect(lines.contains { $0.contains("Verify it’s you to turn on Team docs on home-mac.") })
        await host.failListsAfterGrant()
        await model.save()
        let writes = await host.writes
        try #require(writes.count == 1)
        #expect(writes[0].method == FedOperation.pluginAccessGrant.rawValue)
        #expect(writes[0].body == (try FedJSONObject.snapshot([
            "agent_id": "agent_00000002", "package": "@local/plugin-teamdocs",
        ])))
        #expect(try switchButton(page, "Team docs").accessibilityValue == "On")
    }

    @Test func pluginRowsNameTheComputerAndDoNotShowUnknownCodes() async throws {
        let host = PluginRevokeHost(list: try Self.list([
            ["package": "@example/future", "state": "future_access"],
            ["package": "@example/automations", "state": "basal"],
        ]))
        let model = Self.makeModel(host)
        await model.refresh()
        let page = ConfigurationPage(model: model, startRead: false)
        page.loadViewIfNeeded()
        try ConfigurationModelTestsHelpers.tapTab("Plugins", in: page)

        func lines() -> [String] {
            ConfigurationModelTestsHelpers.descendants(page.view).compactMap { ($0 as? UILabel)?.text }
        }
        #expect(lines().contains { $0.contains("Status unknown") })
        #expect(lines().contains { $0.contains("Automations") })
        #expect(!lines().contains { $0.contains("future_access") || $0.contains("Future access") })

        await host.serve(try Self.list([]))
        await model.refresh()
        #expect(lines().contains("No plugin is installed on home-mac yet. Plugins come from the Catalog."))
    }

    @Test func onlyCatalogPackagesOfferACatalogLink() async throws {
        let host = PluginRevokeHost(list: try Self.list([
            ["package": "@local/plugin-teamdocs", "state": "none", "title": "Team docs"],
            ["package": "@localnews/plugin-calendar", "state": "none", "title": "Calendar"],
        ]))
        let model = Self.makeModel(host)
        await model.refresh()
        let page = ConfigurationPage(model: model, startRead: false)
        var opened: [String?] = []
        page.openCatalog = { opened.append($0) }
        page.loadViewIfNeeded()
        try ConfigurationModelTestsHelpers.tapTab("Plugins", in: page)
        let links = ConfigurationModelTestsHelpers.descendants(page.view).compactMap { $0 as? UIControl }
            .filter { $0.accessibilityLabel?.contains("Reads –") == true }
        for link in links { link.sendActions(for: .touchUpInside) }
        #expect(opened == ["@localnews/plugin-calendar"])
    }

    @Test func renamedServerNeedsANewTapBeforeSaving() async throws {
        let package = "@local/plugin-teamdocs"
        let host = PluginRevokeHost(list: try Self.list([["package": package, "state": "none", "title": "Team docs"]]))
        let model = Self.makeModel(host)
        await model.refresh()
        let previous = try #require(model.plugins?.first)
        model.switchPlugin(previous)
        try #require(model.draft.plugins[package] == true)
        await host.serve(try Self.list([["package": package, "state": "none", "title": "New server"]]))
        await model.refresh()
        #expect(model.draft.plugins[package] == nil)
        model.switchPlugin(previous)
        await model.save()
        #expect(await host.writes.isEmpty)
    }

    @Test func aNonPlxIdentifierGoesOutByteForByte() async throws {
        let id = "acme:e\u{301}-\u{1F50C}"
        let host = PluginRevokeHost(list: try Self.granted(id))
        await host.script(revoke: [.answer("revoke-already-gone", listAfter: try Self.removed())])
        let model = try await turnOff(host)
        await model.save()
        let writes = await host.writes
        #expect(writes.count == 1)
        #expect(writes.first.map { Array($0.rawID.utf8) } == Array(id.utf8))
        guard case let .string(sent)? = writes.first?.body["id"] else {
            Issue.record("The revoke had no id")
            return
        }
        #expect(Array(sent.utf8) == Array(id.utf8))
        #expect(writes.first?.body == (try FedJSONObject.snapshot(["module": "plexus", "id": id])))
        #expect(model.status == "Saved")
    }

    @Test func aChangedIDDropsTheEditButARepeatedOneKeepsIt() async throws {
        // Canonically equivalent to the drafted ID but different bytes, so a different handle.
        let host = PluginRevokeHost(list: try Self.granted("plx_\u{E9}"))
        let model = try await turnOff(host)
        await host.serve(try Self.granted("plx_e\u{301}"))
        await model.refresh()
        #expect(model.draft.count == 0)
        #expect(model.pluginErrors[Self.notion] == ConfigurationWords.pluginChanged)
        await model.save()
        #expect(await host.writes.isEmpty)

        let repeated = PluginRevokeHost(list: try Self.granted(Self.handle))
        await repeated.script(revoke: [.answer("revoke-revoked", listAfter: try Self.removed())])
        let kept = try await turnOff(repeated)
        await kept.refresh()
        #expect(kept.draft.plugins[Self.notion] == false)
        await kept.save()
        #expect(await revokes(repeated) == [Self.handle])
    }

    @Test func aStaleTapAfterARefreshChangesNothing() async throws {
        let host = PluginRevokeHost(list: try Self.granted(Self.handle))
        let model = Self.makeModel(host)
        await model.refresh()
        let seen = try #require(model.plugins?.first)
        for changed in [try Self.granted("plx_other"),
                        try Self.list([["package": Self.notion, "state": "none"]]),
                        try Self.list([["package": Self.notion, "state": "granted", "permission_id": Self.handle],
                                       ["package": Self.notion, "state": "granted", "permission_id": Self.handle]])] {
            await host.serve(changed)
            await model.refresh()
            model.switchPlugin(seen)
            #expect(model.draft.count == 0)
        }
        await model.save()
        #expect(await host.writes.isEmpty)
    }

    @Test func aTurnOnIsDroppedWhenItsRowChangesBeforeSending() async throws {
        // A refresh that changes a legacy row's leftover ID drops the Turn on without a word.
        let host = PluginRevokeHost(list: try Self.list([["package": Self.notion, "state": "none", "permission_id": "plx_old"]]))
        let model = Self.makeModel(host)
        await model.refresh()
        model.switchPlugin(try #require(model.plugins?.first))
        #expect(model.draft.plugins[Self.notion] == true)
        await host.serve(try Self.list([["package": Self.notion, "state": "none", "permission_id": "plx_new"]]))
        await model.refresh()
        #expect(model.draft.count == 0)
        #expect(model.pluginErrors[Self.notion] == nil)

        // An earlier grant in the same Save reads a list in which the later plugin was granted elsewhere.
        let both = PluginRevokeHost(list: try Self.list([
            ["package": Self.drive, "state": "none"], ["package": Self.notion, "state": "none"],
        ]))
        let second = Self.makeModel(both)
        await second.refresh()
        for package in [Self.drive, Self.notion] { second.switchPlugin(try #require(second.plugins?.first { $0.package == package })) }
        await both.serveAfterGrant(try Self.list([
            ["package": Self.drive, "state": "granted", "permission_id": "plx_d"],
            ["package": Self.notion, "state": "granted", "permission_id": "plx_n"],
        ]))
        await second.save()
        #expect(await both.writes.map(\.method) == [FedOperation.pluginAccessGrant.rawValue])
        #expect(second.draft.count == 0)
    }

    @Test func legacyMissingAndDuplicateIDsNeverRevoke() async throws {
        let host = PluginRevokeHost(list: try Self.list([
            ["package": Self.notion, "state": "none", "permission_id": Self.handle],
            ["package": "@acme/no-id", "state": "granted"],
            ["package": "@acme/twice", "state": "granted", "permission_id": "plx_t"],
            ["package": "@acme/twice", "state": "granted", "permission_id": "plx_t"],
        ]))
        let model = Self.makeModel(host)
        await model.refresh()
        for package in ["@acme/no-id", "@acme/twice"] {
            let row = try #require(model.plugins?.first { $0.package == package })
            #expect(!model.canSwitchPlugin(row))
            model.switchPlugin(row)
        }
        #expect(model.draft.count == 0)
        let leftover = try #require(model.plugins?.first { $0.package == Self.notion })
        model.switchPlugin(leftover)
        #expect(model.draft.plugins[Self.notion] == true)
        #expect(model.draft.pluginRows[Self.notion] == leftover)
        await model.save()
        #expect(await host.writes.map(\.method) == [FedOperation.pluginAccessGrant.rawValue])
    }

    @Test func onlyAnUnambiguousRowCanBeSwitchedInEitherDirection() async throws {
        let host = PluginRevokeHost(list: try Self.list([
            ["package": Self.notion, "state": "granted", "permission_id": Self.handle],
            ["state": "none", "permission_id": Self.handle],
            ["package": "", "state": "none"],
            ["package": "misnamed", "state": "none", "permission_id": 9],
            ["package": "first", "state": "none", "permission_id": "shared"],
            ["package": "second", "state": "granted", "permission_id": "shared"],
            ["package": Self.drive, "state": "none"],
        ]))
        let model = Self.makeModel(host)
        await model.refresh()
        let rows = try #require(model.plugins)
        let notion = try #require(rows.first { $0.package == Self.notion })
        #expect(notion.revokeTarget == nil)
        for row in rows where row.package != Self.drive {
            #expect(!model.canSwitchPlugin(row), "\(row.package)")
            model.switchPlugin(row)
        }
        #expect(model.draft.count == 0)
        await model.save()
        #expect(await host.writes.isEmpty)
        let drive = try #require(rows.first { $0.package == Self.drive })
        #expect(model.canSwitchPlugin(drive))
    }

    @Test func grantThenReloadThenOffUsesTheNewHandle() async throws {
        let host = PluginRevokeHost(list: try Self.data(S.plugin("list", "granted")))
        let model = Self.makeModel(host)
        await model.refresh()
        model.switchPlugin(try #require(model.plugins?.first { $0.package == Self.drive }))
        // The read after the grant fails, so the granted row has no handle yet and can't be switched off.
        await host.failListsAfterGrant()
        await model.save()
        #expect(model.status == "Saved")
        let fresh = try #require(model.plugins?.first { $0.package == Self.drive })
        #expect(fresh.state == "granted" && fresh.revokeTarget == nil)
        #expect(!model.canSwitchPlugin(fresh))
        await host.serve(try Self.list([
            ["package": Self.drive, "state": "granted", "permission_id": "plx_new"],
            ["package": Self.notion, "state": "none"],
        ]))
        await model.recheckPlugins()
        model.switchPlugin(try #require(model.plugins?.first { $0.package == Self.drive }))
        await host.script(revoke: [.answer("revoke-revoked", listAfter: try Self.list([
            ["package": Self.drive, "state": "none"], ["package": Self.notion, "state": "none"],
        ]))])
        await model.save()
        #expect(await host.writes.map(\.method) == [FedOperation.pluginAccessGrant.rawValue, Self.revoke])
        #expect(await revokes(host) == ["plx_new"])
        #expect(model.status == "Saved")
    }

    @Test func aRefreshFromBeforeSaveThatReturnsLastIsIgnored() async throws {
        let host = PluginRevokeHost(list: try Self.granted(Self.handle))
        await host.script(revoke: [.answer("revoke-revoked", listAfter: try Self.removed())])
        let model = try await turnOff(host)
        await host.holdNextList()
        let refresh = Task { await model.refresh() }
        try await host.waitUntilHolding()
        await model.save()
        #expect(model.plugins?.first?.fullyRemoved == true)
        await host.releaseHeld()
        await refresh.value
        #expect(model.plugins?.first?.fullyRemoved == true)
        #expect(model.status == "Saved")
        #expect(await host.writes.count == 1)
    }

    private func editSearchDelivery(_ model: ConfigurationModel) throws {
        // Search is already on in the recording. Change its delivery as the
        // recorded configure request does, so Save has a real edit to send.
        let key = Wire.ItemKey(kind: .capability, id: "web.search/v1")
        model.change(key) { $0.delivery = "pinned" }
        try #require(model.draft.items[key]?.delivery == "pinned")
        try #require(model.draft.count == 1)
    }

    @Test func pendingKeepsTheGrantAndAnUnrelatedSaveNeitherRepeatsNorClearsIt() async throws {
        let host = PluginRevokeHost(list: try Self.granted(Self.handle))
        await host.script(revoke: [.answer("served-revoke-pending", listAfter: nil)])
        let model = try await turnOff(host)
        let page = ConfigurationPage(model: model, startRead: false)
        page.loadViewIfNeeded()
        try ConfigurationModelTestsHelpers.tapTab("Plugins", in: page)
        await model.save()
        let pending = "Revoke pending. Service Connections applies it as soon as it can."
        #expect(model.pluginRemovals[Self.notion]?.phase == .pending)
        #expect(model.pluginRemovals[Self.notion]?.line == pending)
        #expect(model.draft.count == 0)
        #expect(model.status == nil)
        #expect(model.canLeave && model.discardTitle == nil)
        // The page draws itself anew a moment after the model has changed.
        // This list doesn't say what the plugin is called, so its own name stands there.
        try #require(await WatchTestSupport.eventually { drawnSwitch(page, "plugin-notion")?.isEnabled == false })
        let button = try switchButton(page, "plugin-notion")
        #expect(button.accessibilityValue == "On" && !button.isEnabled)
        let labels: [String] = ConfigurationModelTestsHelpers.descendants(page.view).compactMap { ($0 as? UILabel)?.text }
        #expect(labels.contains(pending))

        // An unrelated edit and Save: one configure write, no second revoke, and no "Saved" while it waits.
        try editSearchDelivery(model)
        await model.save()
        #expect(await host.writes.map(\.method) == [Self.revoke, FedOperation.agentConfigure.rawValue])
        #expect(model.pluginRemovals[Self.notion]?.phase == .pending)
        #expect(model.status == nil)
        #expect(model.draft.count == 0)
        model.discard()
        #expect(model.pluginRemovals[Self.notion]?.phase == .pending)

        // Approvals' exact row is still pending, then the list shows the grants gone. Reads only.
        try await host.serveInventory(revokePending: true)
        await model.recheckPlugins()
        #expect(model.pluginRemovals[Self.notion]?.phase == .pending)
        #expect(await host.inventoryReads == 1)
        await host.serve(try Self.removed())
        await model.recheckPlugins()
        #expect(model.pluginRemovals.isEmpty)
        #expect(await host.inventoryReads == 1)
        #expect(model.status == nil)
        #expect(try switchButton(page).accessibilityValue == "Off")
        #expect(await revokes(host).count == 1)
    }

    @Test func aClearedPendingMarkWithTheGrantStillListedLeavesItOn() async throws {
        let host = PluginRevokeHost(list: try Self.granted(Self.handle))
        await host.script(revoke: [.answer("served-revoke-pending", listAfter: nil)])
        let model = try await turnOff(host)
        await model.save()
        try await host.serveInventory(revokePending: nil)
        await model.recheckPlugins()
        // Approvals' row is missing, so nothing is known: the pending line stays.
        #expect(model.pluginRemovals[Self.notion]?.line == "Revoke pending. Service Connections applies it as soon as it can.")
        #expect(model.pluginErrors[Self.notion] == nil)
        try await host.serveInventory(revokePending: false)
        await model.recheckPlugins()
        #expect(model.pluginRemovals.isEmpty)
        #expect(model.plugins?.first?.state == "granted")
        #expect(model.pluginErrors[Self.notion] == "plugin-notion is still on.")
        #expect(model.status == nil)
        await host.serve(try Self.removed())
        await model.refresh()
        #expect(model.plugins?.first?.fullyRemoved == true)
        #expect(model.pluginErrors[Self.notion] == nil)
        #expect(await host.writes.count == 1)
    }

    @Test func aLostAnswerIsReadBackByItsEffectWithoutResending() async throws {
        let host = PluginRevokeHost(list: try Self.granted(Self.handle))
        await host.script(revoke: [.lost(effect: "revoke-effect", listAfter: try Self.removed())],
                          settled: [.answer("revoke-revoked")])
        let model = try await turnOff(host)
        await model.save()
        #expect(await host.writes.count == 1)
        #expect(await host.settledMethods == [Self.revoke])
        // Save waits only briefly for the record, so the page doesn't stay locked.
        #expect(await host.settledTimeouts == [ConfigurationModel.immediateRevokeLookup])
        #expect(model.pluginRemovals.isEmpty)
        #expect(model.status == "Saved")
    }

    @Test func noEffectUnreadableAndUnsureAnswersAreNeverResent() async throws {
        // No effect id: the list decides, through reads.
        let lost = PluginRevokeHost(list: try Self.granted(Self.handle))
        await lost.script(revoke: [.lost(effect: nil, listAfter: nil)])
        let model = try await turnOff(lost)
        await model.save()
        #expect(model.pluginRemovals[Self.notion]?.phase == .unconfirmed)
        #expect(model.pluginRemovals[Self.notion]?.line == String(localized: .Permissions.permRevokeUnconfirmedNoComputer))
        #expect(model.status == nil)
        #expect(await lost.settledLookups == 0)
        try await lost.serveInventory(revokePending: false)
        await model.recheckPlugins()
        // Without an effect id the request may still be on its way, so a standing grant settles nothing.
        #expect(model.pluginRemovals[Self.notion]?.phase == .unconfirmed)
        await lost.serve(try Self.removed())
        await model.recheckPlugins()
        #expect(model.pluginRemovals.isEmpty)
        #expect(await lost.writes.count == 1)

        // An unreadable answer and an unreadable record of it; Approvals then shows the grant standing.
        let unreadable = PluginRevokeHost(list: try Self.granted(Self.handle))
        await unreadable.script(revoke: [.body(Data("[1]".utf8), effect: "e1", listAfter: nil)], settled: [.body(Data("[1]".utf8))])
        let second = try await turnOff(unreadable)
        await second.save()
        #expect(second.pluginRemovals[Self.notion]?.phase == .unconfirmed)
        #expect(second.pluginRemovals[Self.notion]?.answered == true)
        try await unreadable.serveInventory(revokePending: false)
        await second.recheckPlugins()
        #expect(second.pluginRemovals.isEmpty)
        #expect(second.plugins?.first?.state == "granted")
        #expect(second.pluginErrors[Self.notion] == "plugin-notion is still on.")
        #expect(await unreadable.writes.count == 1)
        #expect(await unreadable.settledLookups == 1)

        // Approvals couldn't reach Service Connections: unsure, and the list still shows access.
        let unreachable = PluginRevokeHost(list: try Self.granted(Self.handle))
        await unreachable.script(revoke: [.answer("revoke-module-unreachable", listAfter: nil)])
        let third = try await turnOff(unreachable)
        await third.save()
        #expect(third.pluginRemovals[Self.notion]?.phase == .unconfirmed)
        #expect(third.plugins?.first?.state == "granted")
        #expect(await unreachable.settledLookups == 0)
        #expect(await unreachable.writes.count == 1)
    }

    @Test func stoppingIsConfirmedOnlyByAFreshList() async throws {
        let host = PluginRevokeHost(list: try Self.granted(Self.handle))
        await host.script(revoke: [.answer("revoke-stopping", listAfter: nil)])
        let model = try await turnOff(host)
        await model.save()
        #expect(model.pluginRemovals[Self.notion]?.phase == .unconfirmed)
        #expect(model.status == nil)

        let confirmed = PluginRevokeHost(list: try Self.granted(Self.handle))
        await confirmed.script(revoke: [.answer("revoke-stopping", listAfter: try Self.removed())])
        let second = try await turnOff(confirmed)
        await second.save()
        #expect(second.pluginRemovals.isEmpty)
        #expect(second.pluginErrors[Self.notion] == String(localized: .Permissions.permRevokeStopping(computer: nil)))
        #expect(second.status == "Saved")
    }

    @Test func refusedAndUnsentRevokesNeedANewSwitchAndSave() async throws {
        let cases: [(Step, String)] = [
            (.answer("served-revoke-provider-refused", listAfter: nil), "Couldn't revoke (the module refused the request)."),
            (.refusal("operator_declined"), "plugin-notion stays on. Verifying it’s you didn’t complete."),
            (.refusal("route_closed"), "plugin-notion stays on. Verifying it’s you didn’t complete."),
            (.notSent, String(localized: .Permissions.permRevokeNotSent(computer: nil))),
        ]
        for (step, words) in cases {
            let host = PluginRevokeHost(list: try Self.granted(Self.handle))
            await host.script(revoke: [step])
            let model = try await turnOff(host)
            await model.save()
            #expect(model.pluginErrors[Self.notion] == words)
            #expect(model.pluginRemovals.isEmpty)
            #expect(model.draft.count == 0)
            #expect(model.status == nil)
            #expect(model.plugins?.first?.state == "granted")
            #expect(model.canSwitchPlugin(try #require(model.plugins?.first)))
            try editSearchDelivery(model)
            await model.save()
            #expect(await host.writes.map(\.method) == [Self.revoke, FedOperation.agentConfigure.rawValue])
        }
    }

    @Test func anEarlierEntryThatRereadsTheListDecidesALaterTurnOff() async throws {
        for (changed, sent) in [(true, [String]()), (false, [Self.handle])] {
            let host = PluginRevokeHost(list: try Self.list([
                ["package": Self.drive, "state": "none"],
                ["package": Self.notion, "state": "granted", "permission_id": Self.handle],
            ]))
            let model = try await turnOff(host)
            model.switchPlugin(try #require(model.plugins?.first { $0.package == Self.drive }))
            await host.serveAfterGrant(try Self.list([
                ["package": Self.drive, "state": "granted", "permission_id": "plx_drive"],
                ["package": Self.notion, "state": "granted", "permission_id": changed ? "plx_other" : Self.handle],
            ]))
            await host.script(revoke: [.answer("revoke-revoked", listAfter: nil)])
            await model.save()
            #expect(await host.writes.first?.method == FedOperation.pluginAccessGrant.rawValue)
            #expect(await revokes(host) == sent)
            #expect(model.draft.count == 0)
            #expect(model.status == nil)
        }
    }

    @Test func anUnknownOutcomeIsReadBackByItsEffect() async throws {
        let host = PluginRevokeHost(list: try Self.granted(Self.handle))
        await host.script(revoke: [.body(Data(#"{"outcome":"deferred"}"#.utf8), effect: "e2", listAfter: try Self.removed())],
                          settled: [.answer("revoke-revoked")])
        let model = try await turnOff(host)
        await model.save()
        #expect(await host.settledMethods == [Self.revoke])
        #expect(await host.settledTimeouts == [ConfigurationModel.immediateRevokeLookup])
        #expect(model.pluginRemovals.isEmpty)
        #expect(model.status == "Saved")
        #expect(await host.writes.count == 1)

        // The record isn't settled yet: the paced rechecks ask again, and still send nothing.
        let slow = PluginRevokeHost(list: try Self.granted(Self.handle))
        await slow.script(revoke: [.body(Data(#"{}"#.utf8), effect: "e3", listAfter: nil)])
        let second = try await turnOff(slow)
        await second.save()
        #expect(second.pluginRemovals[Self.notion]?.phase == .unconfirmed)
        #expect(second.pluginRemovals[Self.notion]?.answered == false)
        await slow.script(revoke: [], settled: [.answer("revoke-revoked")])
        await slow.serve(try Self.removed())
        await second.recheckPlugins()
        #expect(second.pluginRemovals.isEmpty)
        #expect(await slow.settledLookups == 2)
        #expect(await slow.writes.count == 1)
    }

    @Test func aTurnOffWhoseCheckWasCutOffDoesNotSaySaveAgain() {
        let cut = ManagementCallError(message: "closed", code: "operator_confirmation_unavailable",
                                      detail: ManagementCallError.decodeDetail(["reason": "route_closed"]))
        #expect(ConfigurationWords.pluginRefusal(cut, title: "plugin-notion", on: false, computer: "Studio")
            == "plugin-notion stays on. Verifying it’s you didn’t complete.")
        #expect(ConfigurationWords.pluginRefusal(cut, title: "plugin-drive", on: true, computer: "Studio")
            == "plugin-drive stays off. Verifying it’s you didn’t complete. Save again to try once more.")
        #expect(ConfigurationWords.plugins("CORAL") == "Choose which services CORAL can use.")
    }

    @Test func aHeldInventoryFromAnEarlierRemovalCannotSettleANewerOne() async throws {
        let host = PluginRevokeHost(list: try Self.granted(Self.handle))
        await host.script(revoke: [.answer("served-revoke-pending", listAfter: nil), .answer("served-revoke-pending", listAfter: nil)])
        let model = try await turnOff(host)
        await model.save()
        // This inventory would clear the first removal as still on, but it is held.
        try await host.serveInventory(revokePending: false)
        await host.holdNextInventory()
        let earlier = Task { await model.recheckPlugins() }
        try await host.waitUntilHolding()
        // Meanwhile the first removal completes, the plugin is granted again under the same ID, and turned off again.
        await host.serve(try Self.removed())
        await model.recheckPlugins()
        #expect(model.pluginRemovals.isEmpty)
        await host.serve(try Self.granted(Self.handle))
        await model.refresh()
        model.switchPlugin(try #require(model.plugins?.first))
        await model.save()
        let newer = try #require(model.pluginRemovals[Self.notion])
        #expect(newer.phase == .pending)
        await host.releaseHeld()
        await earlier.value
        #expect(model.pluginRemovals[Self.notion] == newer)
        #expect(model.pluginErrors[Self.notion] == nil)
        #expect(await revokes(host) == [Self.handle, Self.handle])
    }

    @Test func aHeldListFromAnEarlierRecheckCannotTouchANewerTurnOff() async throws {
        let host = PluginRevokeHost(list: try Self.list([
            ["package": Self.drive, "state": "granted", "permission_id": "plx_old"],
            ["package": Self.notion, "state": "granted", "permission_id": Self.handle],
        ]))
        await host.script(revoke: [.lost(effect: nil, listAfter: nil), .answer("served-revoke-pending", listAfter: nil)])
        let model = try await turnOff(host)
        await model.save()
        #expect(model.pluginRemovals[Self.notion]?.phase == .unconfirmed)
        // A recheck's list read is held, showing Drive under its old ID.
        await host.holdNextList()
        let earlier = Task { await model.recheckPlugins() }
        try await host.waitUntilHolding()
        await host.serve(try Self.list([
            ["package": Self.drive, "state": "granted", "permission_id": "plx_new"],
            ["package": Self.notion, "state": "granted", "permission_id": Self.handle],
        ]))
        await model.refresh()
        model.switchPlugin(try #require(model.plugins?.first { $0.package == Self.drive }))
        #expect(model.draft.plugins[Self.drive] == false)
        await host.releaseHeld()
        await earlier.value
        // The old list neither drops the new edit nor replaces the newer list.
        #expect(model.draft.plugins[Self.drive] == false)
        #expect(model.pluginErrors[Self.drive] == nil)
        await model.save()
        #expect(await revokes(host) == [Self.handle, "plx_new"])
        #expect(model.pluginRemovals[Self.drive]?.phase == .pending)
        #expect(model.pluginRemovals[Self.notion]?.phase == .unconfirmed)
    }

    @Test func rechecksArePacedReadOnlyAndEndOnceSettled() async throws {
        let gate = RecheckGate()
        let changes = Beacon()
        let host = PluginRevokeHost(list: try Self.granted(Self.handle))
        await host.script(revoke: [.answer("served-revoke-pending", listAfter: nil)])
        let model = try await turnOff(host, pause: { try await gate.pass($0) })
        await model.save()
        #expect(model.isRecheckingPlugins)
        model.onChange = { Task { await changes.signal() } }
        let reads = await host.listReads
        await gate.open()
        try await changes.wait(for: 1)
        #expect(await host.listReads == reads + 1)
        #expect(model.pluginRemovals[Self.notion]?.phase == .pending)
        #expect(model.isRecheckingPlugins)
        await host.serve(try Self.removed())
        await gate.open()
        try await changes.wait(for: 2)
        #expect(model.pluginRemovals.isEmpty)
        #expect(!model.isRecheckingPlugins)
        #expect(await host.writes.count == 1)
        #expect(await gate.entries.value == 2)
    }

    @Test func leavingWhileARevokeIsPendingStopsTheRechecksAndKeepsTheMark() async throws {
        let gate = RecheckGate()
        let host = PluginRevokeHost(list: try Self.granted(Self.handle))
        await host.script(revoke: [.answer("served-revoke-pending", listAfter: nil)])
        let model = try await turnOff(host, pause: { try await gate.pass($0) })
        await model.save()
        try await gate.entries.wait(for: 1)
        let navigation = UINavigationController(rootViewController: UIViewController())
        let page = ConfigurationPage(model: model, startRead: false)
        navigation.pushViewController(page, animated: false)
        page.back()
        #expect(navigation.viewControllers.count == 1)
        // What the page does once it has gone.
        model.stop()
        try await gate.cancellations.wait(for: 1)
        #expect(!model.isRecheckingPlugins)
        #expect(model.pluginRemovals[Self.notion]?.phase == .pending)
        #expect(await host.writes.count == 1)
        model.start()
        #expect(model.isRecheckingPlugins)
        model.stop()
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["MOCK_RENDER_DIR"] != nil))
    func drawThePendingUnconfirmedAndUnavailableRows() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        window.overrideUserInterfaceStyle = .light
        window.traitOverrides.preferredContentSizeCategory = .large
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }

        // Drive is granted without a handle, so its switch is unavailable; Notion is switched off.
        let host = PluginRevokeHost(list: try Self.list([
            ["package": Self.drive, "state": "granted"],
            ["package": Self.notion, "state": "granted", "permission_id": Self.handle],
        ]))
        await host.script(revoke: [.answer("served-revoke-pending", listAfter: nil)])
        let model = try await turnOff(host)
        let page = ConfigurationPage(model: model, startRead: false)
        window.rootViewController = page
        window.makeKeyAndVisible()
        try ConfigurationModelTestsHelpers.tapTab("Plugins", in: page)
        try await draw("01-unavailable-and-unsaved-off", window: window, check: "1 change")
        await model.save()
        try await draw("02-revoke-pending", window: window, check: "Revoke pending")

        let unsure = PluginRevokeHost(list: try Self.granted(Self.handle))
        await unsure.script(revoke: [.lost(effect: nil, listAfter: nil)])
        let other = try await turnOff(unsure)
        await other.save()
        let second = ConfigurationPage(model: other, startRead: false)
        window.rootViewController = second
        try ConfigurationModelTestsHelpers.tapTab("Plugins", in: second)
        try await draw("03-revoke-unconfirmed", window: window, check: "Couldn't confirm the revoke")
    }

    private func draw(_ name: String, window: UIWindow, check: String) async throws {
        try await Task.sleep(for: .milliseconds(600))
        window.layoutIfNeeded()
        let snapshot = try UIKitComparison.capture(window)
        #expect(snapshot.accessibility.compactMap(\.label).contains { $0.contains(check) }, "\(name) is missing \(check)")
        let output = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["MOCK_RENDER_DIR"]))
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        try snapshot.png.write(to: output.appendingPathComponent("\(name).png"))
    }
}

/// Counts events and lets a test wait for the n-th one. The wait fails after `limit` instead of hanging, so a
/// regression that never sends the event ends the test; the limit plays no part in ordering.
actor Beacon {
    struct Timeout: Error {}

    private(set) var value = 0
    private var waiters: [UUID: (count: Int, continuation: CheckedContinuation<Void, Error>)] = [:]

    func signal() {
        value += 1
        for (id, waiter) in waiters where value >= waiter.count {
            waiters[id] = nil
            waiter.continuation.resume()
        }
    }

    func wait(for count: Int, limit: Duration = .seconds(20)) async throws {
        guard value < count else { return }
        let id = UUID()
        try await withCheckedThrowingContinuation { continuation in
            waiters[id] = (count, continuation)
            Task {
                try? await Task.sleep(for: limit)
                self.expire(id)
            }
        }
    }

    private func expire(_ id: UUID) {
        waiters.removeValue(forKey: id)?.continuation.resume(throwing: Timeout())
    }
}

/// Lets each paced recheck through one at a time, and counts the loop's pauses and their cancellations.
actor RecheckGate {
    let entries = Beacon()
    let cancellations = Beacon()
    private var opened = 0
    private var passes: [CheckedContinuation<Void, Error>] = []

    func pass(_ attempt: Int) async throws {
        await entries.signal()
        if opened > 0 {
            opened -= 1
            return
        }
        do {
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { passes.append($0) }
            } onCancel: {
                Task { await self.cancelWaiting() }
            }
        } catch {
            await cancellations.signal()
            throw error
        }
    }

    func open() {
        if passes.isEmpty { opened += 1 } else { passes.removeFirst().resume() }
    }

    private func cancelWaiting() {
        for pass in passes { pass.resume(throwing: CancellationError()) }
        passes.removeAll()
    }
}

/// A computer for the plugin switch: serves the plugin list, grants, Approvals revokes with effect ids, their
/// recorded outcomes and the permissions inventory, and records each write as the production request
/// preparation builds it.
actor PluginRevokeHost: ManagementClient {
    typealias S = ConfigurationSamples

    enum RevokeStep: Sendable {
        /// Answers with a Cingulate `permissions-v1` sample, then serves `listAfter` if given.
        case answer(String, listAfter: Data?)
        /// Answers with these bytes as the decoded reply, then serves `listAfter` if given.
        case body(Data, effect: String, listAfter: Data?)
        /// The answer is lost after sending.
        case lost(effect: String?, listAfter: Data?)
        /// The computer refuses with a tagged confirmation refusal.
        case refusal(String)
        /// The call never left the phone.
        case notSent
    }

    enum SettledStep: Sendable {
        case answer(String)
        case body(Data)
    }

    struct Write: Sendable {
        let method: String
        let body: FedJSONObject
        let rawID: String
    }

    private var list: Data
    private var failLists = false
    private var listAfterGrant: Data?
    private var failListsAfterGrantCall = false
    private var inventory: Data?
    private var revokeSteps: [RevokeStep] = []
    private var settledSteps: [SettledStep] = []
    private enum Held { case list, inventory }
    private var holdNext: Held?
    private var holdsAsked = 0
    private let holding = Beacon()
    private var held: CheckedContinuation<Void, Never>?
    private(set) var writes: [Write] = []
    private(set) var listReads = 0
    private(set) var inventoryReads = 0
    private(set) var settledMethods: [String] = []
    private(set) var settledTimeouts: [Duration] = []
    var settledLookups: Int { settledMethods.count }

    init(list: Data) { self.list = list }

    func serve(_ list: Data) {
        self.list = list
        failLists = false
    }

    func script(revoke: [RevokeStep], settled: [SettledStep] = []) {
        revokeSteps = revoke
        settledSteps = settled
    }

    func serveAfterGrant(_ list: Data) { listAfterGrant = list }
    func failListsAfterGrant() { failListsAfterGrantCall = true }

    /// Serves Approvals' inventory with Service Connections read in full. `nil` leaves the grant's row out.
    func serveInventory(revokePending: Bool?) throws {
        var rows: [[String: Any]] = []
        if let revokePending {
            var row = try #require(S.plugin("list-two-grants", "permission_before") as? [String: Any])
            if revokePending { row["revoke_pending"] = ["requested_at_ms": 2] }
            rows.append(row)
        }
        try serveInventory(rows: JSONSerialization.data(withJSONObject: rows))
    }

    /// `rows` is the JSON of Service Connections' rows.
    func serveInventory(rows: Data) throws {
        let rows = try JSONSerialization.jsonObject(with: rows)
        inventory = try JSONSerialization.data(withJSONObject: ["result": [
            "version": "v1", "modules": [["module": "plexus", "status": "ok", "grants": rows]],
        ]])
    }

    /// The next plugin list read waits, serving the list as it was when it began, until released.
    func holdNextList() {
        holdNext = .list
        holdsAsked += 1
    }

    /// The next inventory read waits, serving the inventory as it was when it began, until released.
    func holdNextInventory() {
        holdNext = .inventory
        holdsAsked += 1
    }

    /// Waits until the read asked to be held has begun, failing rather than hanging if it never does.
    func waitUntilHolding() async throws {
        try await holding.wait(for: holdsAsked)
    }

    func releaseHeld() {
        held?.resume()
        held = nil
    }

    private func hold(_ kind: Held) async {
        guard holdNext == kind else { return }
        holdNext = nil
        await withCheckedContinuation { continuation in
            held = continuation
            Task { await self.holding.signal() }
        }
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        switch FedOperation(rawValue: method) {
        case .agentConfiguration: return try S.configurationBody("fresh")
        case .pluginAccessList:
            listReads += 1
            let served = list
            let failing = failLists
            if holdNext == .list {
                await hold(.list)
            } else if failing {
                throw ManagementCallError(message: "Service Connections isn't answering")
            }
            return try FedManagementClient.decodeReply(body: served, method: method)
        case .permissionsListAll:
            inventoryReads += 1
            let served = inventory
            await hold(.inventory)
            guard let served else { throw ManagementCallError(message: "No inventory") }
            return try FedManagementClient.decodeReply(body: served, method: method)
        default: throw ManagementCallError(message: "Unexpected read \(method)")
        }
    }

    func callTracked(method: String, params: [String: any Sendable]) async throws -> ManagementTrackedReply {
        let body = try FedManagementClient.wireParams(params, harness: "unused", sessionID: "unused",
                                                      callerDirectory: "unused", method: method)
        writes.append(Write(method: method, body: body, rawID: params["id"] as? String ?? ""))
        switch FedOperation(rawValue: method) {
        case .pluginAccessGrant:
            if let listAfterGrant { list = listAfterGrant }
            if failListsAfterGrantCall { failLists = true }
            let reply = try JSONSerialization.data(withJSONObject: S.plugin("switch", "grant"))
            return ManagementTrackedReply(body: try FedManagementClient.decodeReply(body: reply, method: method), effect: "grant")
        case .agentConfigure:
            return ManagementTrackedReply(body: try S.configurationBody("configure", .agentConfigure), effect: "configure")
        case .permissionsRevoke:
            guard !revokeSteps.isEmpty else { throw ManagementCallError(message: "Unscripted revoke") }
            switch revokeSteps.removeFirst() {
            case let .answer(name, listAfter):
                if let listAfter { list = listAfter }
                return ManagementTrackedReply(body: try Self.cingulate(name), effect: "revoke")
            case let .body(data, effect, listAfter):
                if let listAfter { list = listAfter }
                return ManagementTrackedReply(body: data, effect: effect)
            case let .lost(effect, listAfter):
                if let listAfter { list = listAfter }
                throw ManagementTrackedCallError(effect: effect, underlying: FedFailure.disconnected)
            case let .refusal(name):
                let frame = try JSONSerialization.data(withJSONObject: S.plugin("revoke-confirmation-refusals", name))
                do {
                    _ = try FedManagementClient.decodeReply(body: frame, method: method)
                } catch {
                    throw ManagementTrackedCallError(effect: "revoke", underlying: error)
                }
                throw ManagementCallError(message: "\(name) decoded as success")
            case .notSent:
                throw ManagementTrackedCallError(effect: nil, underlying: UndispatchedCallError(ManagementCallError(message: "offline")))
            }
        default: throw ManagementCallError(message: "Unexpected write \(method)")
        }
    }

    func settledOutcome(ofEffect effect: String, method: String, timeout: Duration) async throws -> Data {
        settledMethods.append(method)
        settledTimeouts.append(timeout)
        guard !settledSteps.isEmpty else { throw FedSettledOutcomeError.timedOut }
        switch settledSteps.removeFirst() {
        case .answer(let name): return try Self.cingulate(name)
        case .body(let data): return data
        }
    }

    /// A Cingulate `permissions-v1` revoke reply, through the production reply decoder.
    static func cingulate(_ name: String) throws -> Data {
        let url = S.folder.appendingPathComponent("permissions-v1/\(name).json")
        let vector = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let envelope = try JSONSerialization.data(withJSONObject: ["result": try #require(vector["reply"])])
        return try FedManagementClient.decodeReply(body: envelope, method: FedOperation.permissionsRevoke.rawValue)
    }
}
