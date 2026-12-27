import CryptoKit
import Foundation
import os
import SubcFed
import Testing
@testable import Alfonso

enum EmailScopeRecordings {
    static let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/permissions-email-scope-v1")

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

private actor EmailScopeRecordingClient: ManagementClient {
    struct Call: Sendable {
        let method: String
        let params: [String: any Sendable]
    }

    private var body: Data
    private var overview: Data?
    private(set) var calls: [Call] = []
    private(set) var overviewReads = 0

    init(body: Data) { self.body = body }
    func replaceBody(_ body: Data) { self.body = body }
    func setOverview(_ overview: Data?) { self.overview = overview }

    func isOperationAvailable(_ method: String) async -> Bool { true }

    // Connection names are a separate read. Permission calls keep their own record.
    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        if method == FedOperation.connectionsOverview.rawValue {
            overviewReads += 1
            guard let overview else { throw ManagementCallError(message: "No list", code: "unavailable") }
            return overview
        }
        calls.append(.init(method: method, params: params))
        return body
    }
}

struct PermissionEmailScopeTests {
    @Test func removingOneGmailConnectionKeepsTheSameSignInOnTheOther() async throws {
        typealias Object = [String: Any]
        let file = EmailScopeRecordings.directory.deletingLastPathComponent().appendingPathComponent("email-send-v1/calls.json")
        let cases = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? Object)
        let shared = try #require(cases["shared_sign_in"] as? [String: Object])
        func result(_ name: String) throws -> Object {
            let reply = try #require(shared[name]?["reply"] as? Object)
            return try #require(reply["result"] as? Object)
        }
        func grants(_ name: String) throws -> [PermissionGrant] {
            // Wrap the provider's rows in the per-computer list that the phone receives.
            let rows = try #require(try result(name)["grants"] as? [Object])
            let module = EmailScopeRecordings.module("plexus", rows: rows)
            let inventory = try EmailScopeRecordings.inventory(["version": name, "modules": [module]])
            let grants = inventory.modules.flatMap(\.grants)
            try #require(grants.count == rows.count)
            return grants
        }
        let before = try grants("permissions_list_before")
        try #require(before.count == 2)
        let personal = try #require(before.first { $0.emailScope?.connectionID == "gmail-personal" })
        let work = try #require(before.first { $0.emailScope?.connectionID == "gmail-work" })
        #expect(work.emailScope?.account == personal.emailScope?.account)
        #expect(work.emailScope?.recipients == personal.emailScope?.recipients)
        #expect(work.key != personal.key && work.emailScope != personal.emailScope)
        let request = try #require(shared["permissions_revoke"]?["request"] as? Object)
        let target = try #require(request["params"] as? [String: String])
        #expect(target == ["id": work.id])
        let client = EmailScopeRecordingClient(body: try EmailScopeRecordings.decode(
            result("permissions_revoke"), method: "permissions.revoke"))
        let outcome = try await client.revokePermission(module: work.module, id: work.id)
        #expect(outcome == .revoked)
        let calls = await client.calls
        try #require(calls.count == 1)
        #expect(calls[0].method == "permissions.revoke" && calls[0].params.count == 2)
        #expect(calls[0].params.compactMapValues { $0 as? String } == ["module": "plexus", "id": work.id])
        let after = try grants("permissions_list_after")
        #expect(after == [personal])
    }

    @Test func newReaderKeepsExactAccountConnectionAndRecipientDetails() throws {
        let (version, modules) = try EmailScopeRecordings.inventory(named: "served-list-new-reader")
        #expect(version == "0524547dd3b94199c774b2292af0b2e1dad66a1f6dab905748397e0cd4103dd0")
        let rows = modules.flatMap(\.grants)
        #expect(rows.map(\.id) == ["apple-mail-personal", "apple-mail-work", "gmail-exact", "gmail-exact-other-connection", "gmail-domain"])
        let scopes = try rows.map { try #require($0.emailScope) }
        #expect(scopes.map(\.computerID) == Array(repeating: "0123456789abcdef0123456789abcdef", count: 5))
        #expect(scopes.map(\.method) == [.appleMail, .appleMail, .gmail, .gmail, .gmail])
        #expect(scopes.map(\.connectionID) == [nil, nil, "connection-1", "connection-2", "connection-1"])
        try #require(scopes.count == 5)
        #expect(scopes[2] != scopes[3])
        #expect(scopes.map(\.account) == [
            .appleMail(address: "Personal@example.test", mailAccountID: "mail-1"),
            .appleMail(address: "Work@example.test", mailAccountID: "mail-2"),
            .gmail(address: "Example.Sender@example.test", credentialID: "cred-1", accountID: "gmail-1"),
            .gmail(address: "Example.Sender@example.test", credentialID: "cred-1", accountID: "gmail-1"),
            .gmail(address: "Example.Sender@example.test", credentialID: "cred-1", accountID: "gmail-1")
        ])
        #expect(scopes.map(\.from) == [
            ["Personal@example.test"], ["Work@example.test"],
            ["Alias@example.test", "Example.Sender@example.test"], ["Alias@example.test", "Example.Sender@example.test"],
            ["Alias@example.test", "Example.Sender@example.test"]
        ])
        #expect(scopes.map(\.recipients) == [.anyone, .anyone, .exact("Example.Reader@example.test"), .exact("Example.Reader@example.test"), .domain("example.test")])
        #expect(rows.allSatisfy { $0.grantedAtMs == 1_000_000 && $0.holderAgentID == "agent-alf" })
    }

    @Test func optInAddsTheReplyFeatureAndKeepsSinceVersion() async throws {
        let oldRecord = try EmailScopeRecordings.record("served-list-old-reader")
        let newRecord = try EmailScopeRecordings.record("served-list-new-reader")
        let oldClient = EmailScopeRecordingClient(body: try EmailScopeRecordings.decode(#require(oldRecord["reply"])))
        let newClient = EmailScopeRecordingClient(body: try EmailScopeRecordings.decode(#require(newRecord["reply"])))
        let oldList = try await oldClient.permissionsListAll()
        let newList = try await newClient.permissionsListAll(includeEmailScope: true)
        #expect(oldList.version == "0b94850d97726d8ac9956df87c76983ad4ca13bed20e1d37fdc4aa720e1b161f")
        #expect(newList.version != oldList.version)
        guard case let .inventory(_, oldModules, _) = oldList, case let .inventory(_, newModules, _) = newList else {
            Issue.record("Expected both reader projections")
            return
        }
        #expect(oldModules.flatMap(\.grants).map(\.key) == newModules.flatMap(\.grants).map(\.key))
        #expect(oldModules.flatMap(\.grants).allSatisfy { $0.emailScope == nil })
        let oldCall = try #require(await oldClient.calls.first)
        let newCall = try #require(await newClient.calls.first)
        let recordedRequest = try #require(newRecord["request"] as? [String: [String]])
        let recordedFeatures = try #require(recordedRequest["clientFeatures"])
        #expect(oldCall.method == "permissions.list_all" && oldCall.params.isEmpty)
        #expect(newCall.method == "permissions.list_all" && newCall.params.count == 1)
        #expect(recordedFeatures == ["email-scope"])
        #expect(newCall.params["clientFeatures"] as? [String] == recordedFeatures + ["email-scope-replies"])

        let unchanged = EmailScopeRecordingClient(body: try EmailScopeRecordings.decode([
            "version": newList.version, "unchanged": true
        ]))
        let confirmed = try await unchanged.permissionsListAll(sinceVersion: newList.version, includeEmailScope: true)
        #expect(confirmed == .unchanged(version: newList.version))
        // Versions are specific to the requested features: the opted-out reader's version is echoed back to it.
        await unchanged.replaceBody(try EmailScopeRecordings.decode(["version": oldList.version, "unchanged": true]))
        _ = try await unchanged.permissionsListAll(sinceVersion: oldList.version)
        let calls = await unchanged.calls
        #expect(calls.count == 2)
        let optedIn = try #require(calls.first)
        let optedOut = try #require(calls.last)
        #expect(optedIn.params.count == 2 && optedIn.params["since_version"] as? String == newList.version)
        #expect(optedIn.params["clientFeatures"] as? [String] == ["email-scope", "email-scope-replies"])
        #expect(optedOut.params.count == 1 && optedOut.params["since_version"] as? String == oldList.version)
    }

    @MainActor
    @Test func anUnchangedReplyMustEchoTheSentVersionWithoutModulesOrTheHeldListStays() async throws {
        let held = try EmailScopeRecordings.record("served-list-new-reader")
        let client = EmailScopeRecordingClient(body: try EmailScopeRecordings.decode(#require(held["reply"])))
        let model = PermissionsViewModel(client: client, computerID: "sample-computer", resolveAgentNames: { _ in [:] })
        await model.reload()
        let version = try #require(model.version)
        let rows = model.sections.flatMap(\.grants)
        try #require(!rows.isEmpty)
        for reply: [String: Any] in [
            ["version": "another-version", "unchanged": true],
            ["version": version, "unchanged": true, "modules": [Any]()],
            ["version": version, "unchanged": true, "modules": NSNull()]
        ] {
            await client.replaceBody(try EmailScopeRecordings.decode(reply))
            await model.reload()
            #expect(model.isShowingStaleList && model.version == version)
            #expect(model.sections.flatMap(\.grants) == rows)
        }
        await client.replaceBody(try EmailScopeRecordings.decode(["version": version, "unchanged": true]))
        await model.reload()
        #expect(!model.isShowingStaleList && model.version == version)
        #expect(await client.calls.map { $0.params["since_version"] as? String } == [nil, version, version, version, version])

        // Without a requested version there is nothing an unchanged reply could confirm.
        let bare = try EmailScopeRecordings.decode(["version": version, "unchanged": true])
        #expect(throws: (any Error).self) { try PermissionsReplyParser.listReply(from: bare) }
    }

    @Test func revokingOneMailRowUsesOnlyItsModuleAndID() async throws {
        let before = try EmailScopeRecordings.inventory(named: "served-list-new-reader").modules.flatMap(\.grants)
        let personal = try #require(before.first { $0.id == "apple-mail-personal" })
        let recording = try EmailScopeRecordings.record("served-revoke-one-mail-account")
        let client = EmailScopeRecordingClient(body: try EmailScopeRecordings.decode(
            #require(recording["reply"]), method: "permissions.revoke"))
        let outcome = try await client.revokePermission(module: personal.key.module, id: personal.key.id)
        #expect(outcome == .revoked)
        let calls = await client.calls
        let call = try #require(calls.first)
        #expect(calls.count == 1 && call.method == "permissions.revoke")
        #expect(call.params.count == 2)
        #expect(call.params.compactMapValues { $0 as? String } == recording["request"] as? [String: String])

        let after = try EmailScopeRecordings.inventory(named: "served-list-after-revoke").modules.flatMap(\.grants)
        #expect(after.map(\.id) == ["apple-mail-work", "gmail-exact", "gmail-exact-other-connection", "gmail-domain"])
        #expect(after == before.filter { $0.key != personal.key })
    }

    @Test func everyMalformedProviderRowStillMatchesItsServedRevocableRow() throws {
        let served = try EmailScopeRecordings.inventory(named: "served-list-malformed")
        let providers = try EmailScopeRecordings.providerModules("served-list-malformed")
        let decoded = try EmailScopeRecordings.inventory(["version": served.version, "modules": providers])
        #expect(decoded.modules.map(\.module) == ["cerebellum", "plexus"])
        #expect(decoded.modules == served.modules)
        for (module, provider) in zip(decoded.modules, providers) {
            guard case let .listed(rows, 0) = module.state else {
                Issue.record("Email metadata must not change row readability")
                continue
            }
            let rawRows = try #require(provider["grants"] as? [[String: Any]])
            #expect(!rawRows.isEmpty && rows.count == rawRows.count)
            #expect(rows.map(\.key) == rawRows.compactMap { row in
                (row["id"] as? String).map { PermissionGrantKey(module: module.module, id: $0) }
            })
            #expect(rows.allSatisfy { $0.emailScope == nil })
        }
    }

    @Test func onlyTheRightProviderAndScopeMayCarryEmailMetadata() throws {
        var gmail = try #require(try EmailScopeRecordings.rows("plexus").first)
        var mail = try #require(try EmailScopeRecordings.rows("cerebellum").first)
        gmail["module"] = "cerebellum"
        mail["module"] = "plexus"
        var wrongScope = mail
        wrongScope["id"] = "non-email-row"
        wrongScope["scope"] = "other_scope"
        wrongScope["email_scope"] = gmail["email_scope"]
        var otherModule = mail
        otherModule["id"] = "non-mail-provider"
        otherModule["module"] = "other-module"
        let modules = try EmailScopeRecordings.inventory(["version": "cross-provider", "modules": [
            EmailScopeRecordings.module("cerebellum", rows: [gmail]),
            EmailScopeRecordings.module("plexus", rows: [mail, wrongScope]),
            EmailScopeRecordings.module("other-module", rows: [otherModule])
        ]]).modules
        #expect(modules.flatMap(\.grants).map(\.key) == [
            .init(module: "cerebellum", id: "gmail-exact"), .init(module: "plexus", id: "apple-mail-personal"),
            .init(module: "plexus", id: "non-email-row"), .init(module: "other-module", id: "non-mail-provider")
        ])
        #expect(modules.flatMap(\.grants).allSatisfy { $0.emailScope == nil })
    }

    @Test func rawKeyAliasesAndCollisionsDropOnlyEmailMetadata() throws {
        let valid = try #require(try EmailScopeRecordings.rows("plexus").first)
        let scope = try #require(valid["email_scope"] as? [String: Any])
        var topAlias = valid
        topAlias["id"] = "top-alias"
        topAlias["emailScope"] = topAlias.removeValue(forKey: "email_scope")
        var topCollision = valid
        topCollision["id"] = "top-collision"
        topCollision["emailScope"] = NSNull()
        var nestedCollision = valid
        nestedCollision["id"] = "account-collision"
        var changedScope = scope
        var account = try #require(scope["account"] as? [String: Any])
        account["credentialId"] = "another-credential"
        changedScope["account"] = account
        nestedCollision["email_scope"] = changedScope
        var nestedAlias = nestedCollision
        nestedAlias["id"] = "account-alias"
        account.removeValue(forKey: "credential_id")
        changedScope["account"] = account
        nestedAlias["email_scope"] = changedScope

        let modules = try EmailScopeRecordings.inventory(["version": "aliases", "modules": [
            EmailScopeRecordings.module("plexus", rows: [valid, topAlias, topCollision, nestedCollision, nestedAlias])
        ]]).modules
        let rows = modules.flatMap(\.grants)
        #expect(rows.map(\.id) == ["gmail-exact", "top-alias", "top-collision", "account-collision", "account-alias"])
        #expect(rows.first?.emailScope?.method == .gmail)
        #expect(rows.dropFirst().allSatisfy { $0.emailScope == nil })
    }

    @Test func addressMatchingAndIdentityUseExactUTF8() throws {
        let composed = "\u{e9}@example.test"
        let decomposed = "e\u{301}@example.test"
        let firstID = String(repeating: "\u{e9}", count: 128)
        var row = try #require(try EmailScopeRecordings.rows("plexus").first)
        var scope = try #require(row["email_scope"] as? [String: Any])
        let account: [String: Any] = ["address": composed, "credential_id": "CRED-1", "account_id": firstID]
        scope["account"] = account
        scope["from"] = [decomposed, composed]
        scope["recipients"] = ["kind": "exact", "value": decomposed]
        row["email_scope"] = scope

        var missingExact = row
        missingExact["id"] = "no-exact-address"
        scope["from"] = [decomposed]
        missingExact["email_scope"] = scope
        var oversizedID = row
        oversizedID["id"] = "id-too-long-in-bytes"
        scope["from"] = [composed]
        scope["account"] = account.merging(["account_id": firstID + "x"]) { _, new in new }
        oversizedID["email_scope"] = scope

        let modules = try EmailScopeRecordings.inventory(["version": "exact-bytes", "modules": [
            EmailScopeRecordings.module("plexus", rows: [row, missingExact, oversizedID])
        ]]).modules
        let rows = modules.flatMap(\.grants)
        #expect(rows.map(\.id) == ["gmail-exact", "no-exact-address", "id-too-long-in-bytes"])
        let parsed = try #require(rows.first?.emailScope)
        #expect(parsed.from.map { Data($0.utf8) } == [Data(decomposed.utf8), Data(composed.utf8)])
        #expect(parsed.account == .gmail(address: composed, credentialID: "CRED-1", accountID: firstID))
        #expect(parsed.account != .gmail(address: decomposed, credentialID: "CRED-1", accountID: firstID))
        #expect(parsed.recipients == .exact(decomposed) && parsed.recipients != .exact(composed))
        #expect(rows.dropFirst().allSatisfy { $0.emailScope == nil })
    }

    @MainActor
    @Test func replyReaderUsesBothFeaturesAndPresentsTheRecordedRules() async throws {
        let recording = try EmailScopeRecordings.record("served-list-replies-reader")
        let reply = try #require(recording["reply"] as? [String: Any])
        let client = EmailScopeRecordingClient(body: try EmailScopeRecordings.decode(reply))
        let decoded = try await client.permissionsListAll(includeEmailScope: true)
        guard case let .inventory(_, modules, _) = decoded else {
            Issue.record("Expected the reply-only inventory")
            return
        }
        let fromProviders = try EmailScopeRecordings.inventory([
            "version": try #require(reply["version"] as? String),
            "modules": try EmailScopeRecordings.providerModules("served-list-replies-reader"),
        ])
        #expect(fromProviders.modules == modules)
        let rows = modules.flatMap(\.grants)
        #expect(rows.map(\.id) == ["mail-replies", "gmail-replies"])
        let scopes = try rows.map { try #require($0.emailScope) }
        #expect(scopes.allSatisfy { $0.isReply && $0.from == ["billing@example.test"] && $0.recipients == nil })
        let call = try #require(await client.calls.first)
        let request = try #require(recording["request"] as? [String: [String]])
        #expect(call.params["clientFeatures"] as? [String] == request["clientFeatures"])

        let pageClient = EmailScopeRecordingClient(body: try EmailScopeRecordings.decode(reply))
        let model = PermissionsFleetViewModel(computers: [.init(id: "a", name: "Studio", client: pageClient)],
                                              resolveAgentNames: { _ in [:] })
        await model.reload()
        let located = model.sections.flatMap(\.grants)
        for (id, method, account) in [
            ("mail-replies", "Apple Mail", "mailbox@example.test"),
            ("gmail-replies", "Gmail", "Example.Sender@example.test"),
        ] {
            let grant = try #require(located.first { $0.grant.id == id })
            let row = model.rowPresentation(grant, now: .now)
            #expect(row.subject == "Reply to email with \(method)" && row.canRevoke)
            #expect(row.details.contains("Account: \(account)"))
            #expect(row.details.contains("Only replies to mail sent to billing@example.test"))
            #expect(row.details.contains("Studio"))
            #expect(!row.details.contains("Sender and recipients unavailable."))
        }
    }

    @MainActor
    @Test(arguments: ["served-list-replies-email-scope-reader", "served-list-replies-old-reader"])
    func replyReadersWithoutReplyMetadataKeepTheProviderLabels(name: String) async throws {
        let recording = try EmailScopeRecordings.record(name)
        let client = EmailScopeRecordingClient(body: try EmailScopeRecordings.decode(#require(recording["reply"])))
        let model = PermissionsFleetViewModel(computers: [.init(id: "a", name: "Studio", client: client)],
                                              resolveAgentNames: { _ in [:] })
        await model.reload()
        let grants = model.sections.flatMap(\.grants)
        #expect(grants.count == 2)
        #expect(grants.allSatisfy { $0.grant.scope == "email_reply" && $0.grant.emailScope == nil })
        for grant in grants {
            let row = model.rowPresentation(grant, now: .now)
            #expect(row.subject == grant.grant.subjectLabel)
            #expect(row.details.contains(grant.grant.scopeLabel))
            #expect(!row.details.contains("Sender and recipients unavailable."))
            #expect(!row.details.contains { $0.hasPrefix("Only replies to mail sent to ") })
        }
    }

    @MainActor
    @Test func malformedReplyScopesKeepTheirRowsAndProviderLabels() async throws {
        let served = try EmailScopeRecordings.inventory(named: "served-list-replies-malformed")
        let providers = try EmailScopeRecordings.providerModules("served-list-replies-malformed")
        let decoded = try EmailScopeRecordings.inventory(["version": served.version, "modules": providers])
        #expect(decoded.modules == served.modules)
        let rows = decoded.modules.flatMap(\.grants)
        #expect(rows.map(\.id) == ["mail-replies-no-from", "mail-deny-replies", "gmail-replies-two-from",
                                   "gmail-replies-with-value"])
        #expect(rows.allSatisfy { $0.scope == "email_reply" && $0.emailScope == nil })
        #expect(rows.first { $0.id == "mail-deny-replies" }?.effect == "deny")

        let client = EmailScopeRecordingClient(body: try EmailScopeRecordings.decode([
            "version": served.version, "modules": providers,
        ]))
        let model = PermissionsFleetViewModel(computers: [.init(id: "a", name: "Studio", client: client)],
                                              resolveAgentNames: { _ in [:] })
        await model.reload()
        let grants = model.sections.flatMap(\.grants)
        #expect(grants.count == 4)
        for grant in grants {
            let row = model.rowPresentation(grant, now: .now)
            #expect(row.subject == grant.grant.subjectLabel && row.canRevoke)
            #expect(row.details.contains(grant.grant.scopeLabel))
            #expect(!row.details.contains("Sender and recipients unavailable."))
            #expect(!row.details.contains { $0.hasPrefix("Rule ID: ") })
        }
    }

    @Test func cacheWriteOmitsEmailRowsEvenWithoutMetadataAndKeepsOtherGrants() async throws {
        let folder = URL.cachesDirectory.appending(path: "permissions-email-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let cache = PermissionsCache(directory: folder)
        let (version, scoped) = try EmailScopeRecordings.inventory(named: "served-list-new-reader")
        let unscoped = try EmailScopeRecordings.inventory(named: "served-list-old-reader").modules
        let safe = Self.safeGrant
        let withoutMetadata = try #require(unscoped.last?.grants.first)
        let withMetadata = try #require(scoped.first { $0.module == "cerebellum" }?.grants)
        #expect(withoutMetadata.emailScope == nil)
        let replyScoped = try EmailScopeRecordings.inventory(named: "served-list-replies-reader").modules.flatMap(\.grants)
        let replyUnscoped = try EmailScopeRecordings.inventory(named: "served-list-replies-email-scope-reader")
            .modules.flatMap(\.grants)
        let withReply = try #require(replyScoped.first { $0.id == "mail-replies" })
        let withoutReplyMetadata = try #require(replyUnscoped.first { $0.id == "gmail-replies" })
        #expect(withReply.emailScope?.isReply == true && withoutReplyMetadata.emailScope == nil)
        let modules = [
            PermissionModuleReading(module: "cerebellum", state: .listed(grants: withMetadata + [withReply, safe], unreadableRows: 2)),
            PermissionModuleReading(module: "plexus", state: .listed(grants: [withoutMetadata, withoutReplyMetadata], unreadableRows: 0))
        ]
        let inventory = SavedPermissionsInventory(version: version, modules: modules, checkedAt: .now, agentNames: [:])
        await cache.write(inventory, computerID: "sample-computer")

        let saved = try #require(await cache.read(computerID: "sample-computer"))
        #expect(saved.version == version && saved.checkedAt == inventory.checkedAt && saved.requiresFullRead == true)
        #expect(saved.modules == [
            .init(module: "cerebellum", state: .listed(grants: [safe], unreadableRows: 5)),
            .init(module: "plexus", state: .listed(grants: [], unreadableRows: 2))
        ])
        let disk = try String(contentsOf: Self.cacheFile(in: folder), encoding: .utf8)
        for secret in ["email_send", "email_reply", "apple-mail-personal", "apple-mail-work", "gmail-exact",
                       "mail-replies", "gmail-replies", "@example.test", "mail-1"] {
            #expect(!disk.contains(secret))
        }
    }

    @MainActor
    @Test func legacyEmailRowIsScrubbedAndTheNextReadIsUnconditional() async throws {
        let folder = URL.cachesDirectory.appending(path: "permissions-email-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let cache = PermissionsCache(directory: folder)
        let retired = PermissionGrant(id: "old-email-id", module: "cerebellum", agentID: nil, holderKind: "operator",
            holderAgentID: nil, holderScopeRef: nil, holderFlowID: nil, subjectLabel: "Sender@example.test",
            scope: "email_send", scopeLabel: "Alias@example.test", group: nil, grantedAtMs: 1,
            expiresAtMs: nil, cardRef: nil, methods: nil)
        let legacy = SavedPermissionsInventory(version: "legacy", modules: [.init(module: "cerebellum",
            state: .listed(grants: [retired, Self.safeGrant], unreadableRows: 0))], checkedAt: .now, agentNames: [:])
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = Self.cacheFile(in: folder)
        try JSONEncoder().encode(legacy).write(to: file)

        let fresh: [String: Any] = ["version": "fresh", "modules": []]
        let client = EmailScopeRecordingClient(body: try EmailScopeRecordings.decode(fresh))
        let model = PermissionsViewModel(client: client, computerID: "sample-computer", cache: cache, resolveAgentNames: { _ in [:] })
        await model.restore()
        #expect(model.version == nil)
        let disk = try String(contentsOf: file, encoding: .utf8)
        #expect(!disk.contains("@example.test") && !disk.contains("old-email-id"))
        let saved = try #require(await cache.read(computerID: "sample-computer"))
        #expect(saved.requiresFullRead == true && saved.modules.flatMap(\.grants) == [Self.safeGrant])

        await model.reload()
        let request = try #require(await client.calls.first)
        #expect(request.method == "permissions.list_all" && Set(request.params.keys) == ["clientFeatures"])
        #expect(request.params["clientFeatures"] as? [String] == ["email-scope", "email-scope-replies", "last-read-permissions", "incomplete-permissions", PermissionsWentBack.feature])
        #expect(model.version == "fresh")
    }

    @MainActor
    @Test func theAccountAndRecipientLimitSurviveThroughConfirmation() async throws {
        let recording = try EmailScopeRecordings.record("served-list-new-reader")
        let client = EmailScopeRecordingClient(body: try EmailScopeRecordings.decode(#require(recording["reply"])))
        let model = PermissionsFleetViewModel(computers: [.init(id: "a", name: "Studio", client: client)],
                                               resolveAgentNames: { _ in ["agent-alf": "Ada"] })
        await model.reload()
        let grants = model.sections.flatMap(\.grants)
        try #require(grants.count == 5)
        for (id, method, sender, target) in [
            ("apple-mail-personal", "Apple Mail", "Personal@example.test", "Anyone"),
            ("apple-mail-work", "Apple Mail", "Work@example.test", "Anyone"),
            ("gmail-exact", "Gmail", "Example.Sender@example.test", "Example.Reader@example.test"),
            ("gmail-exact-other-connection", "Gmail", "Example.Sender@example.test", "Example.Reader@example.test"),
            ("gmail-domain", "Gmail", "Example.Sender@example.test", "Anyone at example.test")
        ] {
            let grant = try #require(grants.first { $0.grant.id == id })
            let row = model.rowPresentation(grant, now: .now)
            #expect(row.subject == "Send email with \(method)" && row.canRevoke)
            #expect(model.revokeConfirmationTitle(for: grant) == "Revoke this \(method) rule?")
            let message = model.revokeConfirmationMessage(for: grant)
            for detail in ["Account: \(sender)", "To: \(target)", "Studio"] {
                #expect(row.details.contains(detail))
                #expect(message.split(separator: "\n").contains(Substring(detail)))
            }
            #expect(row.details.contains("From: Alias@example.test") == (method == "Gmail"))
            #expect(message.contains("Alias@example.test") == (method == "Gmail"))
            #expect(!message.contains("cred-1") && !message.contains("mail-1"))
        }

        let stale = try #require(grants.first { $0.grant.id == "apple-mail-personal" })
        let after = try EmailScopeRecordings.record("served-list-after-revoke")
        await client.replaceBody(try EmailScopeRecordings.decode(#require(after["reply"])))
        await model.reload()
        try #require(model.sections.flatMap(\.grants).count == 4)
        await model.revoke(stale)
        let calls = await client.calls
        try #require(calls.map(\.method) == ["permissions.list_all", "permissions.list_all"])
        #expect(calls.allSatisfy { $0.params["clientFeatures"] as? [String] == ["email-scope", "email-scope-replies", "last-read-permissions", "incomplete-permissions", PermissionsWentBack.feature] })
        #expect(calls[0].params["since_version"] == nil)
        #expect(calls[1].params["since_version"] as? String == "0524547dd3b94199c774b2292af0b2e1dad66a1f6dab905748397e0cd4103dd0")
        #expect(model.revokeNotices.map(\.text).contains(PermissionRuleRemovalCopy.changed))
    }

    @MainActor
    @Test func gmailRulesNameTheirConnectionAndAddItsIDOnlyForAMatchingOrMissingName() async throws {
        let sample = try EmailScopeRecordings.record("served-list-new-reader")
        let client = EmailScopeRecordingClient(body: try EmailScopeRecordings.decode(#require(sample["reply"])))
        let model = PermissionsFleetViewModel(computers: [.init(id: "a", name: "Studio", client: client)],
                                               resolveAgentNames: { _ in [:] })
        func overview(_ rows: [(String, String)], unreadable: Bool = false, owners: [String: String] = [:]) throws -> Data {
            var connections: [Any] = rows.map { id, name in
                ["connection_id": id, "app_key": "gmail", "name": name, "owner": owners[id] ?? "direct", "state": "active"]
            }
            if unreadable { connections.append(["connection_id": "connection-3"]) }
            // Connections operations reply with the list itself, not inside a `result` envelope, so the transport
            // passes the body through unchanged. A wrapped body would fail to decode and look like no list at all.
            let body = try JSONSerialization.data(withJSONObject: ["connections": connections])
            return try FedManagementClient.decodeReply(body: body, method: FedOperation.connectionsOverview.rawValue)
        }
        // Each case lists the lines under the account for both recorded connections.
        func expect(_ wanted: [String: [String]], _ context: String) throws {
            for (id, connection) in [("gmail-exact", "connection-1"), ("gmail-exact-other-connection", "connection-2"),
                                     ("gmail-domain", "connection-1")] {
                let row = try #require(model.sections.flatMap(\.grants).first { $0.grant.id == id })
                let details = model.rowPresentation(row, now: .now).details
                let account = try #require(details.firstIndex(of: "Account: Example.Sender@example.test"))
                let added = details[(account + 1)...].prefix { $0.hasPrefix("Connection") }
                #expect(Array(added) == wanted[connection], "\(context): \(id)")
                let message = model.revokeConfirmationMessage(for: row).split(separator: "\n").map(String.init)
                #expect(Array(added).allSatisfy(message.contains), "\(context): \(id)")
            }
            for id in ["apple-mail-personal", "apple-mail-work"] {
                let row = try #require(model.sections.flatMap(\.grants).first { $0.grant.id == id })
                #expect(!model.rowPresentation(row, now: .now).details.contains { $0.hasPrefix("Connection") }, "\(context)")
            }
        }

        await model.reload()
        try expect(["connection-1": ["Connection: Unknown connection", "Connection ID: connection-1"],
                    "connection-2": ["Connection: Unknown connection", "Connection ID: connection-2"]], "unreadable list")
        await client.setOverview(try overview([("connection-1", "Work Gmail"), ("connection-2", "Personal Gmail")]))
        await model.reload()
        try expect(["connection-1": ["Connection: Work Gmail"], "connection-2": ["Connection: Personal Gmail"]],
                   "distinct names on one address")
        await client.setOverview(try overview([("connection-1", "Google Mail"), ("connection-2", "Google Mail")]))
        await model.reload()
        try expect(["connection-1": ["Connection: Google Mail", "Connection ID: connection-1"],
                    "connection-2": ["Connection: Google Mail", "Connection ID: connection-2"]], "matching names")
        await client.setOverview(try overview([("connection-1", " Studio "), ("connection-2", "studio")]))
        await model.reload()
        try expect(["connection-1": ["Connection: Studio", "Connection ID: connection-1"],
                    "connection-2": ["Connection: studio", "Connection ID: connection-2"]], "names differing by case and spaces")
        await client.setOverview(try overview([("connection-1", "Work Gmail")]))
        await model.reload()
        try expect(["connection-1": ["Connection: Work Gmail"],
                    "connection-2": ["Connection: Unknown connection", "Connection ID: connection-2"]], "missing connection")
        await client.setOverview(try overview([("connection-1", "Work Gmail"), ("connection-2", "Personal Gmail")],
                                              unreadable: true))
        await model.reload()
        try expect(["connection-1": ["Connection: Unknown connection", "Connection ID: connection-1"],
                    "connection-2": ["Connection: Unknown connection", "Connection ID: connection-2"]], "incomplete list")
        await client.setOverview(try overview([("connection-1", "Work\u{202E}Gmail"), ("connection-2", "Personal Gmail")]))
        await model.reload()
        try expect(["connection-1": ["Connection: Unknown connection", "Connection ID: connection-1"],
                    "connection-2": ["Connection: Personal Gmail"]], "control character in a name")
        // A row whose owner isn't a direct connection is left out of the list, so its rules get no name.
        await client.setOverview(try overview([("connection-1", "Work Gmail"), ("connection-2", "Personal Gmail")],
                                              owners: ["connection-1": "someone-new"]))
        await model.reload()
        try expect(["connection-1": ["Connection: Unknown connection", "Connection ID: connection-1"],
                    "connection-2": ["Connection: Personal Gmail"]], "unknown owner")
        await client.setOverview(try overview([("connection-1", "Work Gmail"), ("connection-1", "Work Gmail"),
                                               ("connection-2", "Personal Gmail")]))
        await model.reload()
        // As on Desktop, only the repeated ID loses its name; the other connection keeps its own.
        try expect(["connection-1": ["Connection: Unknown connection", "Connection ID: connection-1"],
                    "connection-2": ["Connection: Personal Gmail"]], "duplicate ID")
        #expect(await client.overviewReads == 9)
        #expect(await client.calls.map(\.method) == Array(repeating: "permissions.list_all", count: 9))
    }

    @MainActor
    @Test func aReplacedSenderCannotBeRevokedFromTheOldConfirmation() async throws {
        let sample = try EmailScopeRecordings.record("served-list-new-reader")
        let client = EmailScopeRecordingClient(body: try EmailScopeRecordings.decode(#require(sample["reply"])))
        let model = PermissionsFleetViewModel(computers: [.init(id: "a", name: "Studio", client: client)],
                                               resolveAgentNames: { _ in [:] })
        await model.reload()
        let old = try #require(model.sections.flatMap(\.grants).first { $0.grant.id == "apple-mail-personal" })
        var mail = try EmailScopeRecordings.rows("cerebellum")
        try #require(mail.count == 2)
        mail[0]["email_scope"] = mail[1]["email_scope"]
        let changed = EmailScopeRecordings.module("cerebellum", rows: mail)
        await client.replaceBody(try EmailScopeRecordings.decode(["version": "changed", "modules": [changed]]))
        await model.reload()
        let current = try #require(model.sections.flatMap(\.grants).first { $0.id == old.id })
        try #require(current.grant.emailScope?.account.address == "Work@example.test")
        try #require(old.grant.emailScope?.account.address == "Personal@example.test")
        await model.revoke(old)
        #expect(model.revokeNotices.map(\.text).contains(PermissionRuleRemovalCopy.changed))
        #expect(await client.calls.map(\.method) == ["permissions.list_all", "permissions.list_all"])
    }

    @MainActor
    @Test func missingEmailDetailsNeverMeanAnyone() async throws {
        let sample = try EmailScopeRecordings.record("served-list-malformed")
        let client = EmailScopeRecordingClient(body: try EmailScopeRecordings.decode(#require(sample["reply"])))
        let model = PermissionsFleetViewModel(computers: [.init(id: "a", name: "Studio", client: client)],
                                               resolveAgentNames: { _ in [:] })
        await model.reload()
        let grants = model.sections.flatMap(\.grants)
        try #require(grants.count == 37)
        for grant in grants {
            let row = model.rowPresentation(grant, now: .now)
            #expect(row.canRevoke && row.details.contains("Sender and recipients unavailable."))
            let message = model.revokeConfirmationMessage(for: grant)
            #expect(message.contains("Rule ID: \(grant.grant.id)") && !message.contains("To: Anyone"))
        }
    }

    private static let safeGrant = PermissionGrant(id: "safe-id", module: "cerebellum", agentID: nil,
        holderKind: "operator", holderAgentID: nil, holderScopeRef: nil, holderFlowID: nil, subjectLabel: "Tabs",
        scope: "tabs", scopeLabel: "Read tabs", group: nil, grantedAtMs: 1, expiresAtMs: nil, cardRef: nil, methods: nil)

    private static func cacheFile(in folder: URL) -> URL {
        let digest = SHA256.hash(data: Data("sample-computer".utf8)).map { String(format: "%02x", $0) }.joined()
        return folder.appending(path: "\(digest).json")
    }
}

/// Served email rows from both providers, edited per scenario. The reviewed Gmail row's connection id and the
/// reviewed Apple Mail row's account id end in a composed "é", so a later list can serve the same id spelled
/// with a decomposed "é": equal as Swift strings, different as bytes.
private enum EmailRemovalFixture {
    static let composed = "\u{e9}"
    static let decomposed = "e\u{301}"

    static func target(_ module: String) -> String { module == "plexus" ? "gmail-exact" : "apple-mail-personal" }
    static func otherModule(_ module: String) -> String { module == "plexus" ? "cerebellum" : "plexus" }

    static func setAccountKey(_ row: inout [String: Any], module: String, ending: String) {
        guard var scope = row["email_scope"] as? [String: Any] else { return }
        if module == "plexus" {
            scope["connection_id"] = "connection-" + ending
        } else {
            var account = scope["account"] as? [String: Any] ?? [:]
            account["mail_account_id"] = "mail-" + ending
            scope["account"] = account
        }
        row["email_scope"] = scope
    }

    static func edit(_ modules: inout [[String: Any]], module: String, _ change: (inout [[String: Any]]) -> Void) {
        guard let index = modules.firstIndex(where: { $0["module"] as? String == module }) else { return }
        var rows = modules[index]["grants"] as? [[String: Any]] ?? []
        change(&rows)
        modules[index]["grants"] = rows
    }

    static func editRow(_ modules: inout [[String: Any]], module: String, id: String,
                        _ change: (inout [String: Any]) -> Void) {
        edit(&modules, module: module) { rows in
            for index in rows.indices where rows[index]["id"] as? String == id { change(&rows[index]) }
        }
    }

    /// `scoped: false` serves the reviewed rows without their email scope, as an older computer can.
    static func modules(scoped: Bool = true, sharedID: String? = nil) throws -> [[String: Any]] {
        var modules = try EmailScopeRecordings.providerModules("served-list-new-reader")
        for module in ["plexus", "cerebellum"] {
            editRow(&modules, module: module, id: target(module)) { row in
                setAccountKey(&row, module: module, ending: composed)
                if !scoped { _ = row.removeValue(forKey: "email_scope") }
                if let sharedID { row["id"] = sharedID }
            }
        }
        return modules
    }

    static func list(_ modules: [[String: Any]], version: String) throws -> Data {
        try EmailScopeRecordings.decode(["version": version, "modules": modules])
    }

    static func list(_ modules: [[String: Any]], removing module: String, id: String, version: String) throws -> Data {
        var remaining = modules
        edit(&remaining, module: module) { rows in rows.removeAll { $0["id"] as? String == id } }
        return try list(remaining, version: version)
    }

    /// The served list with one difference in or around the reviewed row.
    static func changed(_ module: String, _ change: String, version: String = "changed") throws -> Data {
        var served = try modules()
        let id = target(module)
        switch change {
        case "connection":
            editRow(&served, module: module, id: id) { setAccountKey(&$0, module: module, ending: decomposed) }
        case "effect": editRow(&served, module: module, id: id) { $0["effect"] = "deny" }
        case "pending": editRow(&served, module: module, id: id) { $0["revoke_pending"] = ["requested_at_ms": 2_000_000] }
        case "scopeless": editRow(&served, module: module, id: id) { _ = $0.removeValue(forKey: "email_scope") }
        case "partial": edit(&served, module: module) { rows in rows.append(["id": 7]) }
        case "duplicate": edit(&served, module: module) { rows in rows += rows.filter { $0["id"] as? String == id } }
        case "missing": edit(&served, module: module) { rows in rows.removeAll { $0["id"] as? String == id } }
        case "otherModule":
            edit(&served, module: module) { rows in rows.removeAll { $0["id"] as? String == id } }
            edit(&served, module: otherModule(module)) { rows in
                guard var moved = rows.first else { return }
                moved["id"] = id
                rows.append(moved)
            }
        default: Issue.record("Unknown change \(change)")
        }
        return try list(served, version: version)
    }
}

/// Serves queued lists, records every request's parameters, and holds a revoke or its availability check at a gate.
/// Opening or refreshing the page also reads the connection list to name Gmail connections. That read is answered
/// apart: it is not a permission read, never takes a queued list, and only appears in the ordered record of every
/// request.
private actor EmailRemovalClient: ManagementClient {
    enum Reply: Sendable { case revoked, lost }

    struct Read: Sendable {
        let keys: Set<String>
        let since: String?
        let features: [String]?
    }

    struct Write: Sendable, Equatable {
        let keys: Set<String>
        let module: String?
        let id: String?
    }

    private nonisolated let source: OSAllocatedUnfairLock<String?>
    nonisolated var computerID: String? { source.withLock { $0 } }

    private(set) var reads: [Read] = []
    private(set) var writes: [Write] = []
    private(set) var checkedEffects: [String] = []
    /// Every request's method in the order it was sent: permission reads, connection list reads and revokes.
    private(set) var requests: [String] = []
    private var inventories: [Data] = []
    private var settlements: [Data] = []
    private var reply: Reply = .revoked
    private var dispatchGate: RemovalTestGate?
    private var availabilityGate: RemovalTestGate?

    init(computerID: String) { source = OSAllocatedUnfairLock(initialState: computerID) }

    /// Makes the client answer for another computer, as after unpairing and pairing a different one.
    nonisolated func moveSource(to id: String) { source.withLock { $0 = id } }
    func enqueue(_ list: Data) { inventories.append(list) }
    func settle(with body: Data) { settlements.append(body) }
    func gateNextRevokeAvailability(_ gate: RemovalTestGate) { availabilityGate = gate }

    func respond(_ reply: Reply, dispatchGate: RemovalTestGate? = nil) {
        self.reply = reply
        self.dispatchGate = dispatchGate
    }

    func isOperationAvailable(_ method: String) async -> Bool {
        if method == FedOperation.permissionsRevoke.rawValue, let gate = availabilityGate {
            availabilityGate = nil
            await gate.pause()
        }
        return true
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        requests.append(method)
        // No connection list is served, so the page shows Unknown connection for each Gmail rule.
        if method == FedOperation.connectionsOverview.rawValue { throw FedFailure.disconnected }
        #expect(method == FedOperation.permissionsListAll.rawValue)
        reads.append(Read(keys: Set(params.keys), since: params["since_version"] as? String,
                          features: params["clientFeatures"] as? [String]))
        guard !inventories.isEmpty else { throw FedFailure.disconnected }
        return inventories.removeFirst()
    }

    func callTracked(method: String, params: [String: any Sendable],
                     dispatchAllowed: (@Sendable () -> Bool)?) async throws -> ManagementTrackedReply {
        #expect(method == FedOperation.permissionsRevoke.rawValue)
        let gate = dispatchGate
        dispatchGate = nil
        await gate?.pause()
        // The transport asks immediately before writing the frame.
        guard dispatchAllowed?() != false else { throw UndispatchedCallError(ManagementDispatchVeto()) }
        requests.append(method)
        writes.append(Write(keys: Set(params.keys), module: params["module"] as? String, id: params["id"] as? String))
        switch reply {
        case .revoked: return .init(body: Data(#"{"outcome":"revoked"}"#.utf8), effect: "effect-\(writes.count)")
        case .lost: throw ManagementTrackedCallError(effect: "lost-effect-\(writes.count)", underlying: FedFailure.disconnected)
        }
    }

    func settledOutcome(ofEffect effect: String, method: String, timeout: Duration) async throws -> Data {
        #expect(method == FedOperation.permissionsRevoke.rawValue)
        checkedEffects.append(effect)
        guard !settlements.isEmpty else { throw FedSettledOutcomeError.timedOut }
        return settlements.removeFirst()
    }
}

/// Email rows are removed through the shared rule-removal coordinator: one fresh scoped preflight on the reviewed
/// computer, a fence the transport checks right before writing, and an effect that stays under settlement.
@MainActor
struct PermissionEmailRemovalTests {
    private typealias Fixture = EmailRemovalFixture

    private func loaded(_ module: String, client: EmailRemovalClient, list: Data, id: String? = nil,
                        coordinator: PermissionRuleRemovalCoordinator = PermissionRuleRemovalCoordinator())
        async throws -> (PermissionsFleetViewModel, LocatedPermissionGrant) {
        let model = PermissionsFleetViewModel(computers: [.init(id: "home", name: "Home", client: client)],
                                              resolveAgentNames: { _ in [:] }, ruleRemoval: coordinator)
        await client.enqueue(list)
        await model.reload()
        return (model, try row(module, id: id ?? Fixture.target(module), in: model))
    }

    private func row(_ module: String, id: String, in model: PermissionsFleetViewModel) throws -> LocatedPermissionGrant {
        try #require(model.sections.flatMap(\.grants).first { $0.grant.module == module && $0.grant.id == id })
    }

    private func isListed(_ row: LocatedPermissionGrant, in model: PermissionsFleetViewModel) -> Bool {
        model.sections.flatMap(\.grants).contains { $0.id == row.id }
    }

    /// What the page's read, the check before a removal and the read after it ask for. The check looks for one row only, so it doesn't ask
    /// whether the list is from an older day.
    private static let asked: [[String]] = {
        let row = ["email-scope", "email-scope-replies", "last-read-permissions", "incomplete-permissions"]
        return [row + [PermissionsWentBack.feature], row, row + [PermissionsWentBack.feature]]
    }()

    @Test(arguments: ["plexus", "cerebellum"], [true, false])
    func aFreshScopedPreflightSendsExactlyTheModuleAndID(module: String, scoped: Bool) async throws {
        let client = EmailRemovalClient(computerID: "home")
        let modules = try Fixture.modules(scoped: scoped)
        let base = try Fixture.list(modules, version: "base")
        let (model, row) = try await loaded(module, client: client, list: base)
        // An older computer's row without its scope stays removable by its exact id, as before.
        #expect((row.grant.emailScope != nil) == scoped)
        #expect(model.canRevoke(row))
        await client.enqueue(base)
        await client.enqueue(try Fixture.list(modules, removing: module, id: row.grant.id, version: "after"))
        await model.revoke(row)

        #expect(await client.writes == [.init(keys: ["module", "id"], module: module, id: row.grant.id)])
        let reads = await client.reads
        #expect(reads.count == 3)
        #expect(zip(reads, Self.asked).allSatisfy { $0.features == $1 && $0.keys.isSubset(of: ["clientFeatures", "since_version"]) })
        #expect(reads.count > 1 && reads[1].since == nil)
        #expect(!isListed(row, in: model))
        #expect(model.revokeNotices.isEmpty)
        // Only opening the page reads the connection list for names. The removal reads nothing but its preflight, and
        // no connection list read sits between that preflight and the revoke.
        let list = FedOperation.permissionsListAll.rawValue
        #expect(await client.requests == [list, FedOperation.connectionsOverview.rawValue,
                                           list, FedOperation.permissionsRevoke.rawValue, list])
    }

    @Test(arguments: ["plexus", "cerebellum"], ["connection", "effect", "scopeless", "pending", "partial", "duplicate", "missing", "otherModule"])
    func aFreshPreflightThatDiffersInAnyTermSendsNothing(module: String, change: String) async throws {
        let client = EmailRemovalClient(computerID: "home")
        let base = try Fixture.list(Fixture.modules(), version: "base")
        let (model, row) = try await loaded(module, client: client, list: base)
        await client.enqueue(try Fixture.changed(module, change, version: "fresh"))
        await client.enqueue(base)
        await model.revoke(row)

        #expect(await client.writes.isEmpty)
        let reads = await client.reads
        #expect(reads.count > 1 && reads[1].features == Self.asked[1] && reads[1].since == nil)
    }

    @Test(arguments: ["plexus", "cerebellum"])
    func aChangeSeenBeforeThePreflightVetoesTheWriteEvenAfterTheRowReturns(module: String) async throws {
        let client = EmailRemovalClient(computerID: "home")
        let base = try Fixture.list(Fixture.modules(), version: "base")
        let (model, row) = try await loaded(module, client: client, list: base)
        let availability = RemovalTestGate()
        await client.gateNextRevokeAvailability(availability)
        let removal = Task { await model.revoke(row) }
        await availability.waitForArrival()
        guard await client.writes.isEmpty else {
            await availability.resume()
            await removal.value
            Issue.record("The revoke was sent before any preflight")
            return
        }
        await client.enqueue(try Fixture.changed(module, "connection"))
        await model.reload()
        await client.enqueue(base)
        await model.reload()
        await availability.resume()
        await removal.value

        #expect(await client.writes.isEmpty)
        // The initial load and the two refreshes: the vetoed removal never read for its preflight.
        #expect(await client.reads.count == 3)
    }

    @Test(arguments: ["plexus", "cerebellum"], ["connection", "effect", "pending", "partial", "stale", "unpaired", "retired"])
    func anObservedChangeWhileQueuedVetoesTheWriteEvenAfterRestoration(module: String, change: String) async throws {
        let client = EmailRemovalClient(computerID: "home")
        let coordinator = PermissionRuleRemovalCoordinator()
        let base = try Fixture.list(Fixture.modules(), version: "base")
        let (model, row) = try await loaded(module, client: client, list: base, coordinator: coordinator)
        let dispatch = RemovalTestGate()
        await client.enqueue(base)
        await client.respond(.revoked, dispatchGate: dispatch)
        let removal = Task { await model.revoke(row) }
        await dispatch.waitForArrival()
        switch change {
        case "stale":
            // Nothing is queued, so this refresh fails and the page keeps an older list.
            await model.reload()
        case "unpaired":
            client.moveSource(to: "another-computer")
            await client.enqueue(base)
            await model.reload()
            client.moveSource(to: "home")
        case "retired":
            coordinator.retire()
        default:
            await client.enqueue(try Fixture.changed(module, change))
            await model.reload()
        }
        if change != "retired" {
            await client.enqueue(base)
            await model.reload()
            #expect(model.sections.flatMap(\.grants).contains { $0 == row })
        }
        await dispatch.resume()
        await removal.value

        #expect(await client.writes.isEmpty)
        #expect(model.revokeNotices.map(\.text) == (change == "retired" ? [] : [PermissionRuleRemovalCopy.changed]))
    }

    @Test(arguments: ["plexus", "cerebellum"])
    func aLostReplyIsRecheckedByItsEffectAndNeverResentAcrossReopen(module: String) async throws {
        let client = EmailRemovalClient(computerID: "home")
        let coordinator = PermissionRuleRemovalCoordinator()
        let modules = try Fixture.modules()
        let base = try Fixture.list(modules, version: "base")
        let (model, row) = try await loaded(module, client: client, list: base, coordinator: coordinator)
        await client.enqueue(base)
        await client.enqueue(base)
        await client.respond(.lost)
        await model.revoke(row)
        #expect(await client.writes.count == 1)
        #expect(await client.checkedEffects == ["lost-effect-1"])
        #expect(model.revokeNotices.map(\.text) == [PermissionsViewModel.unconfirmedRevokeNotice])
        let unsettled = try self.row(module, id: row.grant.id, in: model)
        #expect(!model.canRevoke(unsettled))

        // One unchanged read is no evidence: trying again looks the effect up instead of sending.
        await client.enqueue(base)
        await model.revoke(unsettled)
        #expect(await client.writes.count == 1)
        #expect(await client.checkedEffects == ["lost-effect-1", "lost-effect-1"])

        let reopened = PermissionsFleetViewModel(computers: [.init(id: "home", name: "Home", client: client)],
                                                 resolveAgentNames: { _ in [:] }, ruleRemoval: coordinator)
        await client.enqueue(base)
        await reopened.reload()
        let again = try self.row(module, id: row.grant.id, in: reopened)
        #expect(!reopened.canRevoke(again))
        #expect(await client.checkedEffects.count == 3)
        await client.enqueue(base)
        await reopened.revoke(again)
        #expect(await client.writes.count == 1)
        #expect(await client.checkedEffects.count == 4)

        await client.settle(with: Data(#"{"outcome":"revoked"}"#.utf8))
        await client.enqueue(try Fixture.list(modules, removing: module, id: row.grant.id, version: "after"))
        await reopened.reload()
        #expect(!isListed(row, in: reopened))
        #expect(await client.checkedEffects == Array(repeating: "lost-effect-1", count: 5))
        #expect(await client.writes == [.init(keys: ["module", "id"], module: module, id: row.grant.id)])
    }

    /// A service that couldn't read all of its permissions may still hold a row that its list lacks. After a lost
    /// reply only its own answer shows that the removal worked. Its other rows can be removed as before.
    @Test func aRowMissingFromAnIncompleteListIsNoProofOfItsRemoval() async throws {
        let client = EmailRemovalClient(computerID: "home")
        let coordinator = PermissionRuleRemovalCoordinator()
        var modules = try Fixture.modules()
        let index = try #require(modules.firstIndex { $0["module"] as? String == "cerebellum" })
        modules[index]["incomplete"] = true
        let base = try Fixture.list(modules, version: "base")
        let (model, row) = try await loaded("cerebellum", client: client, list: base, coordinator: coordinator)
        let without = try Fixture.list(modules, removing: "cerebellum", id: row.grant.id, version: "without")
        func waits() -> Bool { coordinator.isPending(computerID: "home", module: "cerebellum", ruleID: row.grant.id) }

        await client.enqueue(base)
        await client.enqueue(without)
        await client.respond(.lost)
        await model.revoke(row)
        #expect(await client.writes == [.init(keys: ["module", "id"], module: "cerebellum", id: row.grant.id)])
        #expect(!isListed(row, in: model) && waits())

        await client.settle(with: Data(#"{"outcome":"revoked"}"#.utf8))
        await client.enqueue(without)
        await model.reload()
        #expect(!waits())
        #expect(await client.writes.count == 1)
    }

    @Test func theSameIDInTheOtherProviderIsAnotherRemoval() async throws {
        let client = EmailRemovalClient(computerID: "home")
        let modules = try Fixture.modules(sharedID: "shared-id")
        let base = try Fixture.list(modules, version: "base")
        let (model, gmail) = try await loaded("plexus", client: client, list: base, id: "shared-id")
        let mail = try row("cerebellum", id: "shared-id", in: model)
        await client.enqueue(base)
        await client.enqueue(base)
        await client.respond(.lost)
        await model.revoke(gmail)
        #expect(!model.canRevoke(try row("plexus", id: "shared-id", in: model)))
        #expect(model.canRevoke(try row("cerebellum", id: "shared-id", in: model)))

        let withoutMail = try Fixture.list(modules, removing: "cerebellum", id: "shared-id", version: "after")
        await client.respond(.revoked)
        await client.enqueue(base)
        await client.enqueue(withoutMail)
        await model.revoke(mail)
        #expect(!isListed(mail, in: model))
        let unsettled = try row("plexus", id: "shared-id", in: model)
        #expect(!model.canRevoke(unsettled))

        await client.enqueue(withoutMail)
        await model.revoke(unsettled)
        #expect(await client.writes == [.init(keys: ["module", "id"], module: "plexus", id: "shared-id"),
                                        .init(keys: ["module", "id"], module: "cerebellum", id: "shared-id")])
    }

    @Test func replyOnlyRuleRemovalUsesAFreshScopedPreflightAndShowsRevokePending() async throws {
        let modules = try EmailScopeRecordings.providerModules("served-list-replies-reader")
        let base = try Fixture.list(modules, version: "reply-base")
        let client = EmailRemovalClient(computerID: "home")
        let (model, row) = try await loaded("plexus", client: client, list: base, id: "gmail-replies")
        #expect(row.grant.isEmailReplyRule && !row.grant.isSendingEmailRule)
        #expect(row.grant.emailScope?.isReply == true && model.canRevoke(row))

        await client.enqueue(base)
        var pendingModules = modules
        Fixture.editRow(&pendingModules, module: "plexus", id: "gmail-replies") {
            $0["revoke_pending"] = ["requested_at_ms": 2_000_000]
        }
        await client.enqueue(try Fixture.list(pendingModules, version: "reply-pending"))
        await model.revoke(row)

        #expect(await client.writes == [.init(keys: ["module", "id"], module: "plexus", id: "gmail-replies")])
        let reads = await client.reads
        #expect(reads.map(\.features) == Self.asked)
        let pending = try self.row("plexus", id: "gmail-replies", in: model)
        let presentation = model.rowPresentation(pending, now: .now)
        #expect(presentation.revokePending && presentation.rulePendingLine == nil && !presentation.canRevoke)
        await model.revoke(pending)
        #expect(await client.writes.count == 1)
    }

    @Test(arguments: ["plexus", "cerebellum"])
    func aServiceConnectionsReadWithoutEmailScopeNeitherSettlesNorAsksForIt(module: String) async throws {
        let client = EmailRemovalClient(computerID: "home")
        let coordinator = PermissionRuleRemovalCoordinator()
        let modules = try Fixture.modules()
        let base = try Fixture.list(modules, version: "base")
        let (model, row) = try await loaded(module, client: client, list: base, coordinator: coordinator)
        await client.enqueue(base)
        await client.enqueue(base)
        await client.respond(.lost)
        await model.revoke(row)

        // Service Connections reads through the shared coordinator without the email feature.
        await client.enqueue(try Fixture.list(modules, removing: module, id: row.grant.id, version: "plain"))
        _ = try await coordinator.readInventory(on: PermissionsComputer(id: "home", name: "Home", client: client))
        #expect(await client.reads.last?.keys.isEmpty == true)
        #expect(!model.canRevoke(try self.row(module, id: row.grant.id, in: model)))
        #expect(await client.writes.count == 1)
    }
}
