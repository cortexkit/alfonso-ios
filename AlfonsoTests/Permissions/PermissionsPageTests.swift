import CryptoKit
import Foundation
import Observation
import SubcFed
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Cingulate's `permissions-v1` corpus, read from its source path.
private enum PermissionsCorpus {
    static let directory = TestFolders.fixtures
        .appendingPathComponent("permissions-v1")

    static func vector(_ name: String) throws -> [String: Any] {
        let data = try Data(contentsOf: directory.appendingPathComponent(name + ".json"))
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CorpusError(name: name)
        }
        return object
    }

    struct CorpusError: Error {
        let name: String
    }

    /// The case's reply or error, wrapped in the `{result}` / `{error}`
    /// envelope that the transport hands to the production reply decoder
    /// (`FedManagementClient.decodeReply`).
    static func envelope(_ name: String) throws -> Data {
        let vector = try vector(name)
        if let reply = vector["reply"] { return try envelope(result: reply) }
        guard let error = vector["error"] else { throw CorpusError(name: name) }
        return try JSONSerialization.data(withJSONObject: ["error": error])
    }

    static func envelope(result: Any) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["result": result])
    }

    /// Put the provider's reply inside the module entry that the phone reads.
    static func projectModule(_ name: String) throws -> [String: Any] {
        var module = try #require(try vector(name)["reply"] as? [String: Any])
        module["module"] = "aft"
        module["status"] = "ok"
        return module
    }

    static func digest(_ bytes: Data) -> String {
        SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }
}

/// A management client whose replies are queued per operation and decoded
/// through the production reply path, so the snake_case-to-camelCase key
/// conversion and the error frames are exactly what the app sees.
private actor PermissionsFixtureClient: ManagementClient {
    enum Reply: Sendable {
        case envelope(Data)
        /// The connection dropped while waiting: the request may have landed.
        case dropped
        /// Failed before anything was sent.
        case undispatched
    }

    struct Call: Sendable {
        let method: String
        let params: [String: any Sendable]
    }

    private var replies: [String: [Reply]] = [:]
    private var denied = Set<String>()
    private(set) var calls: [Call] = []
    private var holdNextRevoke = false
    private var heldRevoke: CheckedContinuation<Void, Never>?

    func enqueue(_ operation: FedOperation, _ reply: Reply) {
        replies[operation.rawValue, default: []].append(reply)
    }

    func enqueue(_ operation: FedOperation, vector name: String) throws {
        enqueue(operation, .envelope(try PermissionsCorpus.envelope(name)))
    }

    func deny(_ operation: FedOperation) { denied.insert(operation.rawValue) }

    /// Makes the next revoke wait until `releaseHeldRevoke()`, so a test can
    /// look at the page while the call is in flight.
    func holdTheNextRevoke() { holdNextRevoke = true }
    var isHoldingRevoke: Bool { heldRevoke != nil }
    func releaseHeldRevoke() {
        heldRevoke?.resume()
        heldRevoke = nil
    }

    func count(_ operation: FedOperation) -> Int {
        calls.filter { $0.method == operation.rawValue }.count
    }

    func isOperationAvailable(_ method: String) async -> Bool { !denied.contains(method) }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        calls.append(Call(method: method, params: params))
        if method == FedOperation.permissionsRevoke.rawValue, holdNextRevoke {
            holdNextRevoke = false
            await withCheckedContinuation { heldRevoke = $0 }
        }
        guard replies[method]?.isEmpty == false else {
            throw FedFailure.moduleError(code: "unscripted", message: "no reply queued for \(method)")
        }
        switch replies[method]!.removeFirst() {
        case let .envelope(body):
            return try FedManagementClient.decodeReply(body: body, method: method)
        case .dropped:
            throw FedFailure.disconnected
        case .undispatched:
            throw UndispatchedCallError(FedFailure.disconnected)
        }
    }
}

// MARK: - Vendored corpus integrity and decoding

struct PermissionsVectorTests {
    /// The vendored corpus is cingulate's bytes, unchanged: the manifest itself
    /// is pinned, every file it lists matches its digest, and nothing unlisted
    /// sits beside it.
    @Test func vendoredCorpusMatchesThePinnedManifest() throws {
        let manifest = try Data(contentsOf: PermissionsCorpus.directory.appendingPathComponent("SHA256SUMS"))
        #expect(PermissionsCorpus.digest(manifest)
            == "3c674ba85f509b1ee67019f083238688fbd4ba1c4a55d0a24f23a01fe4bd7378")
        let rows = try #require(String(data: manifest, encoding: .utf8)).split(whereSeparator: \.isNewline)
        var files = Set<String>()
        for row in rows {
            let parts = row.split(separator: " ", omittingEmptySubsequences: true)
            #expect(parts.count == 2)
            let name = String(try #require(parts.last))
            files.insert(name)
            let data = try Data(contentsOf: PermissionsCorpus.directory.appendingPathComponent(name))
            #expect(PermissionsCorpus.digest(data) == String(parts[0]), "\(name) changed")
        }
        #expect(files.count == 148)
        let actual = Set(try FileManager.default.contentsOfDirectory(atPath: PermissionsCorpus.directory.path))
        #expect(actual == files.union(["SHA256SUMS"]))
    }

    @Test func servedListsDecodeEveryProviderAndGrantField() async throws {
        for name in ["served-list-two-providers", "served-list-sim"] {
            let client = PermissionsFixtureClient()
            try await client.enqueue(.permissionsListAll, vector: name)
            let reply = try await client.permissionsListAll()
            guard case let .inventory(version, modules, _) = reply else {
                Issue.record("\(name) did not decode as an inventory")
                continue
            }
            #expect(version == "2ebdb19c3b090f013a239095d87a1b1608ce1f2e7019715200bb0071c1de916a")
            #expect(modules.map(\.module) == ["cerebellum", "z-hiring"])
            let hire = try #require(modules.last?.grants.first)
            #expect(hire.id == "hire-1")
            #expect(hire.module == "z-hiring")
            #expect(hire.agentID == "agent-alf")
            #expect(hire.holderKind == "agent")
            #expect(hire.holderAgentID == "agent-alf")
            #expect(hire.subjectLabel == "Hire helpers")
            #expect(hire.scope == "agent_hires")
            #expect(hire.scopeLabel == "hire helpers without asking again")
            #expect(hire.grantedAtMs == 1_000_000)
            #expect(hire.expiresAtMs == nil)
            #expect(hire.group == nil)
            #expect(modules.allSatisfy {
                if case .listed(_, 0) = $0.state { return true }
                return false
            })
        }
    }

    @Test func projectHolderVectorsDecodeThroughTheOperatorClient() async throws {
        let client = PermissionsFixtureClient()
        try await client.enqueue(.permissionsListAll, vector: "served-list-all-project-holder")
        for name in ["provider-list-project-holder", "provider-list-project-holder-agent-filtered"] {
            await client.enqueue(.permissionsListAll, try listEnvelope(version: name, modules: [PermissionsCorpus.projectModule(name)]))
        }
        for hasProject in [true, true, false] {
            guard case let .inventory(_, modules, _) = try await client.permissionsListAll(),
                  case let .listed(grants, 0) = modules.first?.state else {
                Issue.record("expected a fully readable project provider")
                return
            }
            #expect(grants.map(\.id) == (hasProject ? ["grt_10"] : []))
            if hasProject {
                let grant = try #require(grants.first)
                #expect(grant.module == "aft")
                #expect(grant.holderKind == "project")
                #expect(grant.holderProjectRoot == "/Users/example/Work/app")
                #expect(grant.holderLabel == "Example App")
                #expect(grant.agentID == nil && grant.holderAgentID == nil && grant.owningAgentID == nil)
            }
        }
    }

    @Test func projectRootAlsoDecodesWhenTheHolderKeyIsStillSnakeCase() throws {
        let body = Data("""
            {"version":"v","modules":[{"module":"aft","status":"ok","grants":[{
              "id":"grt_10","module":"aft","holder":{"kind":"project","project_root":"/Work/app"},
              "subjectLabel":"git","scope":"programs","scopeLabel":"Always allow git","grantedAtMs":1000000
            }]}]}
            """.utf8)
        guard case let .inventory(_, modules, _) = try PermissionsReplyParser.listReply(from: body) else {
            Issue.record("expected a project inventory")
            return
        }
        let grant = try #require(modules.first?.grants.first)
        #expect(grant.holderProjectRoot == "/Work/app")
        #expect(grant.holderLabel == nil)
    }

    @Test func listAllUnreachableNamesTheModuleWithoutGrants() async throws {
        let client = PermissionsFixtureClient()
        try await client.enqueue(.permissionsListAll, vector: "list-all-unreachable")
        guard case let .inventory(_, modules, _) = try await client.permissionsListAll() else {
            Issue.record("expected an inventory")
            return
        }
        #expect(modules.map(\.module) == ["cerebellum", "plexus"])
        #expect(modules[1].state == .unreadable(.unreachable))
        let grants = modules[0].grants
        #expect(grants.map(\.id) == ["grt_01", "grt_02", "grt_03", "grt_04", "grt_05"])
        #expect(grants[0].expiresAtMs == 2_800_000)
        #expect(grants[0].cardRef == "el_1")
        #expect(grants[1].isBroad && grants[1].expiresAtMs == nil)
        #expect(grants[3].isBroad && grants[3].scope == "all_sites")
        #expect(grants[4].isThroughWorker)
        #expect(grants[4].holderScopeRef == "scope:wkr-7f3a")
        #expect(grants[4].owningAgentID == "agent-alf")
    }

    @Test func listAllUnsupportedNamesTheModuleWithoutGrants() async throws {
        let client = PermissionsFixtureClient()
        try await client.enqueue(.permissionsListAll, vector: "list-all-unsupported")
        guard case let .inventory(_, modules, _) = try await client.permissionsListAll() else {
            Issue.record("expected an inventory")
            return
        }
        #expect(modules.map(\.module) == ["aft", "cerebellum"])
        #expect(modules[0].state == .unreadable(.unsupported))
        #expect(modules[1].grants.count == 5)
    }

    @Test func listAllUnchangedCarriesOnlyTheVersion() async throws {
        let client = PermissionsFixtureClient()
        try await client.enqueue(.permissionsListAll, vector: "list-all-unchanged")
        let since = "865a2c989d4a4fbf53828bb6388e40fb6ea16069664d944af46dcb1186d8bc4a"
        let reply = try await client.permissionsListAll(sinceVersion: since)
        #expect(reply == .unchanged(version: since))
        // The request carries `since_version`, the field name the vector uses.
        let sent = try #require(await client.calls.last)
        #expect(sent.params["since_version"] as? String == since)
    }

    /// Every revoke case in the corpus: an outcome reply decodes to its
    /// outcome, and an error frame throws with its code intact.
    @Test func everyRevokeCaseDecodesThroughTheClient() async throws {
        let expected: [String: PermissionRevokeOutcome] = [
            "revoke-revoked": .revoked,
            "revoke-direct": .revoked,
            "served-revoke-routed": .revoked,
            "revoke-stopping": .stopping,
            "revoke-already-gone": .alreadyGone,
            "revoke-module-unreachable": .moduleUnreachable,
            "served-revoke-reply-lost": .moduleUnreachable,
            "served-revoke-pending": .pending(message: nil),
            "revoke-refused-not-provider": .refused(code: "not_a_provider"),
            "served-revoke-provider-refused": .refused(code: "grant_locked"),
            "served-revoke-confirmation-declined": .refused(code: "operator_confirmation_declined"),
        ]
        let errorFrames: [String: String] = [
            "revoke-refused-not-operator": "permissions_operator_required",
            "revoke-refused-no-operator-surface": "permissions_operator_required",
            "served-revoke-sim-refused": "permissions_operator_required",
            "served-revoke-catalog-unavailable": "permissions_unavailable",
        ]
        // The tables above cover the corpus's revoke cases exactly.
        let corpusCases = try FileManager.default.contentsOfDirectory(atPath: PermissionsCorpus.directory.path)
            .filter { $0.hasSuffix(".json") && ($0.hasPrefix("revoke-") || $0.hasPrefix("served-revoke-")) }
            .map { String($0.dropLast(".json".count)) }
        #expect(Set(corpusCases) == Set(expected.keys).union(errorFrames.keys))

        for (name, outcome) in expected {
            let client = PermissionsFixtureClient()
            try await client.enqueue(.permissionsRevoke, vector: name)
            let request = try #require(PermissionsCorpus.vector(name)["request"] as? [String: String])
            let decoded = try await client.sendPermissionRevoke(
                module: try #require(request["module"]), id: try #require(request["id"])).result.get()
            #expect(decoded == outcome, "\(name)")
            let sent = try #require(await client.calls.last)
            #expect(sent.params["module"] as? String == request["module"])
            #expect(sent.params["id"] as? String == request["id"])
        }
        for (name, code) in errorFrames {
            let client = PermissionsFixtureClient()
            try await client.enqueue(.permissionsRevoke, vector: name)
            do {
                _ = try await client.sendPermissionRevoke(module: "z-hiring", id: "hire-1").result.get()
                Issue.record("\(name) should throw")
            } catch {
                #expect(error.managementCode == code, "\(name)")
            }
        }
    }

    @Test func listErrorFramesThrowWithTheirCode() async throws {
        let frames = [
            "served-list-catalog-unavailable": "permissions_unavailable",
            "list-all-refused": "permissions_operator_required",
            "list-all-refused-no-operator-surface": "permissions_operator_required",
        ]
        for (name, code) in frames {
            let client = PermissionsFixtureClient()
            try await client.enqueue(.permissionsListAll, vector: name)
            do {
                _ = try await client.permissionsListAll()
                Issue.record("\(name) should throw")
            } catch {
                #expect(error.managementCode == code, "\(name)")
            }
        }
    }

    @Test func servedRevokeCatalogUnavailableThrowsTheRetryableCode() async throws {
        let client = PermissionsFixtureClient()
        try await client.enqueue(.permissionsRevoke, vector: "served-revoke-catalog-unavailable")
        await #expect(throws: (any Error).self) {
            _ = try await client.sendPermissionRevoke(module: "z-hiring", id: "hire-1").result.get()
        }
        #expect(PermissionsViewModel.notice(forRevokeError: ManagementCallError(
            message: "x", code: "permissions_unavailable")) == PermissionsViewModel.serviceUnavailableNotice)
    }

    /// Values this build does not know are read tolerantly: an unknown status
    /// or an `ok` without grants makes the module unreadable (never empty), an
    /// unknown key is ignored, a bad grant row is counted, and an unknown
    /// outcome is kept as unknown.
    @Test func unknownWireValuesAreReadTolerantly() async throws {
        let client = PermissionsFixtureClient()
        await client.enqueue(.permissionsListAll, .envelope(try PermissionsCorpus.envelope(result: [
            "version": "v1",
            "future_field": ["anything": true],
            "modules": [
                ["module": "a-new", "status": "warming_up"],
                ["module": "b-ok-no-grants", "status": "ok"],
                ["module": "c-mixed", "status": "ok", "grants": [
                    ["id": "g1", "module": "c-mixed", "holder": ["kind": "robot", "extra": 1],
                     "subject_label": "S", "scope": "brand_new_scope", "scope_label": "a sentence",
                     "group": "unheard_of", "granted_at_ms": 5, "new_key": "ignored"],
                    ["id": "g2", "module": "c-mixed"],
                ]],
            ],
        ])))
        guard case let .inventory(_, modules, _) = try await client.permissionsListAll() else {
            Issue.record("expected an inventory")
            return
        }
        #expect(modules[0].state == .unreadable(.unreadableReply))
        #expect(modules[1].state == .unreadable(.unreadableReply))
        guard case let .listed(grants, unreadableRows) = modules[2].state else {
            Issue.record("expected a listed module")
            return
        }
        #expect(grants.map(\.id) == ["g1"])
        #expect(grants[0].holderKind == "robot")
        #expect(grants[0].scope == "brand_new_scope")
        #expect(!grants[0].isBroad)
        #expect(unreadableRows == 1)

        await client.enqueue(.permissionsRevoke, .envelope(try PermissionsCorpus.envelope(
            result: ["outcome": "deferred"])))
        #expect(try await client.sendPermissionRevoke(module: "m", id: "i").result.get() == .unknown("deferred"))
    }

    @Test func permissionAndConsentKeysStayVerbatimUntilTheGrantIsRead() throws {
        // Renaming both keys at the envelope would hide a conflicting email scope.
        let fields = ["email_scope": 1, "emailScope": 2, "snake_key": 3]
        let body = try PermissionsCorpus.envelope(result: fields)
        for operation in [FedOperation.permissionsListAll, .consentGet] {
            let reply = try FedManagementClient.decodeReply(body: body, method: operation.rawValue)
            #expect(try JSONDecoder().decode([String: Int].self, from: reply) == fields)
        }

        let row = grantRow(id: "g", agent: "a", subject: "Calendar")
        let list = try PermissionsCorpus.envelope(result: ["version": "one", "modules": [
            ["module": "cerebellum", "status": "ok", "grants": [row]]
        ]])
        let data = try FedManagementClient.decodeReply(body: list, method: FedOperation.permissionsListAll.rawValue)
        guard case let .inventory(_, modules, _) = try PermissionsReplyParser.listReply(from: data) else {
            Issue.record("Expected the permission inventory")
            return
        }
        #expect(modules.flatMap(\.grants).map(\.subjectLabel) == ["Calendar"])
    }
}

// MARK: - The page

/// A list in the corpus's wire shape, built for scenarios the vectors do not
/// cover (an operator-held grant, an agent the fleet cannot name).
private func grantRow(
    id: String, agent: String?, kind: String = "agent", subject: String,
    group: String? = nil, module: String = "cerebellum"
) -> [String: Any] {
    var holder: [String: Any] = ["kind": kind]
    if let agent { holder["agent_id"] = agent }
    var row: [String: Any] = [
        "id": id, "module": module, "holder": holder, "subject_label": subject,
        "scope": "app", "scope_label": "the app \(subject)", "granted_at_ms": 1_000_000,
    ]
    if let agent { row["agent_id"] = agent }
    if let group { row["group"] = group }
    return row
}

private func listEnvelope(version: String, modules: [[String: Any]]) throws -> PermissionsFixtureClient.Reply {
    .envelope(try PermissionsCorpus.envelope(result: ["version": version, "modules": modules]))
}

/// An unchanged list reply echoing the version of the recorded list the page already holds. Cingulate answers
/// unchanged only with the exact version it was sent, so the recorded unchanged sample fits only its own list.
private func unchangedEnvelope(echoing heldList: String) throws -> PermissionsFixtureClient.Reply {
    let reply = try #require(try PermissionsCorpus.vector(heldList)["reply"] as? [String: Any])
    let version = try #require(reply["version"] as? String)
    return .envelope(try PermissionsCorpus.envelope(result: ["version": version, "unchanged": true]))
}

@MainActor
private func makeModel(
    _ client: PermissionsFixtureClient, names: [String: String] = ["agent-alf": "Ale"]
) -> PermissionsViewModel {
    PermissionsViewModel(client: client, resolveAgentNames: { ids in
        names.filter { ids.contains($0.key) }
    })
}

@MainActor
private func grantIDs(_ model: PermissionsViewModel) -> [String] {
    model.sections.flatMap(\.grants).map(\.id)
}

@MainActor
struct PermissionsPageTests {
    @Test func plexusFixtureGroupsOnlyAnyRulesAfterAgentsAndRoutesByComputer() async throws {
        let url = PermissionsCorpus.directory.deletingLastPathComponent()
            .appendingPathComponent("person-action-rules-v1/permissions-list.json")
        let fixture = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let result = try #require(fixture["result"] as? [String: Any])
        let rules = try #require(result["grants"] as? [[String: Any]])
        let alpha = PermissionsFixtureClient(), beta = PermissionsFixtureClient()
        // The same opaque id can occur on two computers.
        let plexus: [String: Any] = ["module": "plexus", "status": "ok", "grants": rules]
        await alpha.enqueue(.permissionsListAll, try listEnvelope(version: "alpha", modules: [plexus]))
        var anyAction = grantRow(id: "any-action", agent: nil, kind: "any", subject: "Draft", module: "plexus")
        anyAction["scope"] = "action_rule"
        let nonRule = grantRow(id: "ordinary", agent: nil, kind: "any", subject: "Other", module: "plexus")
        var otherModule = grantRow(id: "foreign", agent: nil, kind: "any", subject: "Other")
        otherModule["scope"] = "target_rule"
        let betaPlexus: [String: Any] = ["module": "plexus", "status": "ok", "grants": rules + [anyAction, nonRule]]
        await beta.enqueue(.permissionsListAll, try listEnvelope(version: "beta", modules: [betaPlexus,
            ["module": "cerebellum", "status": "ok", "grants": [otherModule]]]))
        let page = PermissionsFleetViewModel(computers: [.init(id: "alpha", name: "Home", client: alpha),
            .init(id: "beta", name: "Studio", client: beta)], resolveAgentNames: { _ in ["agent-a": "ALE"] },
            ruleRemoval: PermissionRuleRemovalCoordinator())
        await page.reload()

        #expect(page.sections.map(\.holder) == [.agent("agent-a"), .anyAlfonso, .other])
        #expect(page.sections.map(\.title) == ["ALE", "Any Fonso", "Other holders"])
        let any = try #require(page.sections.first { $0.holder == .anyAlfonso })
        #expect(any.grants.count == 5)
        #expect(any.grants.allSatisfy { page.holderPhrase(for: $0) == "Any Fonso" })
        let deny = try #require(any.grants.first { $0.computerID == "beta" && $0.grant.id == "plxr_fixture_deny" })
        // The permission's scope label comes from the fixture, not the phone's holder text.
        #expect(deny.grant.scopeLabel == "No Fonso may send mail to x@example.com")
        let shown = page.rowPresentation(deny, now: Date())
        #expect(shown.details.contains("Not allowed"))
        #expect(!shown.broad && shown.canRevoke && shown.revokeTitle == "Remove")
        let allow = try #require(any.grants.first { $0.computerID == "beta" && $0.grant.id == "plxr_fixture_any_alfonso" })
        #expect(page.revokeConfirmationTitle(for: allow) == "Revoke Test Mail (work): Send mail?")
        #expect(page.revokeConfirmationMessage(for: allow) == "This revokes the rule on Studio. The other settings and rules still apply.")
        #expect(page.revokeConfirmButtonTitle(for: allow) == "Revoke")
        #expect(page.revokeConfirmationTitle(for: deny) == "Remove this refusal?")
        #expect(page.revokeConfirmationMessage(for: deny) ==
                "Removing this refusal on Studio may allow this action. The other settings and rules still apply.")

        await beta.enqueue(.permissionsListAll, try listEnvelope(version: "beta-fresh", modules: [betaPlexus]))
        try await beta.enqueue(.permissionsRevoke, vector: "served-revoke-pending")
        let pendingRows = (rules + [anyAction, nonRule]).map { row in
            guard row["id"] as? String == deny.grant.id else { return row }
            var pending = row
            pending["revoke_pending"] = ["requested_at_ms": 1_060_000]
            return pending
        }
        await beta.enqueue(.permissionsListAll, try listEnvelope(version: "beta-pending",
            modules: [["module": "plexus", "status": "ok", "grants": pendingRows]]))
        await page.revoke(deny)
        let writes = await beta.calls.filter { $0.method == FedOperation.permissionsRevoke.rawValue }
        let sent = try #require(writes.first)
        #expect(writes.count == 1)
        #expect(Set(sent.params.keys) == ["module", "id"])
        #expect(sent.params["module"] as? String == "plexus" && sent.params["id"] as? String == deny.grant.id)
        #expect(await alpha.count(.permissionsRevoke) == 0)
        let updated = try #require(page.sections.flatMap(\.grants).first { $0.id == deny.id })
        #expect(page.rowPresentation(updated, now: Date()).rulePendingLine == "Removal pending. The refusal may still apply.")
        #expect(!page.canRevoke(updated))
    }

    @Test func malformedEffectNeverBecomesAGrant() async throws {
        let client = PermissionsFixtureClient()
        var row = grantRow(id: "malformed-effect", agent: nil, kind: "any", subject: "Send mail", module: "plexus")
        row["scope"] = "target_rule"
        row["effect"] = false
        await client.enqueue(.permissionsListAll, try listEnvelope(version: "v1",
            modules: [["module": "plexus", "status": "ok", "grants": [row]]]))
        let model = makeModel(client)
        await model.reload()
        #expect(model.modules == [.init(module: "plexus", state: .listed(grants: [], unreadableRows: 1))])
        #expect(model.sections.isEmpty)
    }

    /// Revoking never removes a row by itself: it stays, marked as revoking,
    /// while the call is out, and stays after an unconfirmed answer until a
    /// reload no longer lists it.
    @Test func rowStaysWhileRevokingAndUntilAReloadDropsIt() async throws {
        let client = PermissionsFixtureClient()
        try await client.enqueue(.permissionsListAll, vector: "served-list-two-providers")
        let model = makeModel(client)
        await model.reload()
        let hire = try #require(model.sections.flatMap(\.grants).first { $0.id == "hire-1" })

        await client.holdTheNextRevoke()
        try await client.enqueue(.permissionsRevoke, vector: "served-revoke-reply-lost")
        try await client.enqueue(.permissionsListAll, vector: "served-list-two-providers")
        let revoke = Task { await model.revoke(hire) }
        var spins = 0
        while await !client.isHoldingRevoke, spins < 100_000 {
            await Task.yield()
            spins += 1
        }
        #expect(await client.isHoldingRevoke)
        #expect(grantIDs(model).contains("hire-1"), "the row left while the revoke was in flight")
        #expect(model.revoking.contains(hire.key))

        await client.releaseHeldRevoke()
        await revoke.value
        #expect(grantIDs(model).contains("hire-1"), "the row left without a reload dropping it")
        #expect(model.revoking.isEmpty)
        #expect(model.revokeNotice?.text == PermissionsViewModel.unconfirmedRevokeNotice)

        // The next read no longer lists it: only now does the row go.
        let cerebellumOnly = try PermissionsCorpus.vector("served-list-two-providers")
        let reply = try #require(cerebellumOnly["reply"] as? [String: Any])
        let modules = try #require(reply["modules"] as? [[String: Any]])
        var trimmed = modules
        trimmed[1]["grants"] = []
        await client.enqueue(.permissionsListAll, try listEnvelope(version: "after", modules: trimmed))
        await model.reload()
        #expect(!grantIDs(model).contains("hire-1"))
        #expect(grantIDs(model) == ["computer-1"])
    }

    /// An unconfirmed revoke is settled by exactly one reload and never by
    /// sending the revoke again.
    @Test func moduleUnreachableReloadsOnceAndNeverResends() async throws {
        let client = PermissionsFixtureClient()
        try await client.enqueue(.permissionsListAll, vector: "served-list-two-providers")
        let model = makeModel(client)
        await model.reload()
        let hire = try #require(model.sections.flatMap(\.grants).first { $0.id == "hire-1" })

        try await client.enqueue(.permissionsRevoke, vector: "revoke-module-unreachable")
        try await client.enqueue(.permissionsListAll, vector: "served-list-two-providers")
        try await client.enqueue(.permissionsRevoke, vector: "revoke-revoked")
        await model.revoke(hire)

        #expect(await client.count(.permissionsRevoke) == 1)
        #expect(await client.count(.permissionsListAll) == 2)
        #expect(model.revokeNotice?.text == PermissionsViewModel.unconfirmedRevokeNotice)
    }

    /// A revoke Cingulate saved for a module that hasn't applied it yet says
    /// so, reloads once and is never sent again; the reloaded row carries the
    /// pending mark, and a row of the same list without it carries none.
    @Test func aPendingRevokeSaysItWasSavedAndReloadsOnce() async throws {
        let client = PermissionsFixtureClient()
        try await client.enqueue(.permissionsListAll, vector: "served-list-two-providers")
        let model = makeModel(client)
        await model.reload()
        let grant = try #require(model.sections.flatMap(\.grants).first { $0.id == "computer-1" })
        #expect(!grant.revokePending)

        try await client.enqueue(.permissionsRevoke, vector: "served-revoke-pending")
        try await client.enqueue(.permissionsListAll, vector: "served-list-all-revoke-pending")
        await model.revoke(grant)

        #expect(model.revokeNotice == "Revoke pending. Browser and Computer Use applies it as soon as it can.")
        #expect(await client.count(.permissionsRevoke) == 1)
        #expect(await client.count(.permissionsListAll) == 2)
        let reloaded = try #require(model.sections.flatMap(\.grants).first { $0.id == "computer-1" })
        #expect(reloaded.revokePending)
    }

    @Test(arguments: ["valid", "missing", "too-long", "empty", "newline", "control", "separator", "not-text"])
    func aPendingRevokeUsesOnlyAReadableServiceNotice(_ sample: String) async throws {
        let client = PermissionsFixtureClient()
        try await client.enqueue(.permissionsListAll, vector: "served-list-two-providers")
        let model = makeModel(client)
        await model.reload()
        let grant = try #require(model.sections.flatMap(\.grants).first { $0.id == "computer-1" })
        let line = "The rule is removed. Apple Mail may still finish an email or draft that was already handed to it."
        let message: Any? = switch sample {
        case "valid": line
        case "too-long": String(repeating: "a", count: 201)
        case "empty": ""
        case "newline": "one\ntwo"
        case "control": "one\u{7F}two"
        case "separator": "one\u{2028}two"
        case "not-text": 10
        default: nil
        }
        var reply: [String: Any] = ["outcome": "pending"]
        reply["message"] = message
        await client.enqueue(.permissionsRevoke, .envelope(try PermissionsCorpus.envelope(result: reply)))
        try await client.enqueue(.permissionsListAll, vector: "served-list-all-revoke-pending")
        await model.revoke(grant)

        let fallback = "Revoke pending. Browser and Computer Use applies it as soon as it can."
        #expect(model.revokeNotice?.text == (sample == "valid" ? line : fallback))
        #expect(model.sections.flatMap(\.grants).first { $0.id == grant.id }?.revokePending == true)
        #expect(await client.count(.permissionsRevoke) == 1)
    }

    /// A module whose permissions couldn't be read is shown as its own line
    /// naming the module, never as an empty list under an agent and never as
    /// "no permissions".
    @Test func unreachableModuleIsNeverPresentedAsAnEmptyList() async throws {
        let client = PermissionsFixtureClient()
        try await client.enqueue(.permissionsListAll, vector: "list-all-unreachable")
        let model = makeModel(client)
        await model.reload()
        #expect(model.modules?.last?.state == .unreadable(.unreachable))
        #expect(model.unreadableModules.map(\.text) == ["Couldn't reach Service Connections."])

        await client.enqueue(.permissionsListAll, try listEnvelope(version: "only-plexus", modules: [
            ["module": "plexus", "status": "unreachable"],
        ]))
        await model.reload()
        #expect(model.sections.isEmpty)
        #expect(model.unreadableModules.map(\.text) == ["Couldn't reach Service Connections."])
        #expect(model.emptyLine == nil, "a page that read no module in full said what it holds")
    }

    /// An empty page names the modules it read. The reply lists only the
    /// modules that serve the list, so an unqualified "no standing
    /// permissions" would claim the whole computer holds none.
    @Test func anEmptyPageNamesTheModulesItChecked() async throws {
        let client = PermissionsFixtureClient()
        await client.enqueue(.permissionsListAll, try listEnvelope(version: "one", modules: [
            ["module": "entorhinal", "status": "ok", "grants": [] as [Any]],
        ]))
        let model = makeModel(client)
        await model.reload()
        #expect(model.emptyLine == "No standing permissions from Fonsos and Projects.")
        #expect(model.coverageLine == nil)

        await client.enqueue(.permissionsListAll, try listEnvelope(version: "three", modules: [
            ["module": "cerebellum", "status": "ok", "grants": [] as [Any]],
            ["module": "entorhinal", "status": "ok", "grants": [] as [Any]],
            ["module": "plexus", "status": "unreachable"],
        ]))
        await model.reload()
        #expect(model.emptyLine == "No standing permissions from Browser and Computer Use or Fonsos and Projects.")

        await client.enqueue(.permissionsListAll, try listEnvelope(version: "none", modules: []))
        await model.reload()
        #expect(model.emptyLine == "No module on the computer lists its permissions yet.")
    }

    /// Listed grants end with the modules they were read from, so the list
    /// doesn't read as everything the computer holds.
    @Test func listedGrantsNameTheModulesTheyCameFrom() async throws {
        let client = PermissionsFixtureClient()
        try await client.enqueue(.permissionsListAll, vector: "served-list-two-providers")
        let model = makeModel(client)
        await model.reload()
        #expect(model.emptyLine == nil)
        #expect(model.coverageLine == "Checked: Browser and Computer Use, Z hiring.")
    }

    @Test func unsupportedModuleSaysItDoesNotListYet() async throws {
        let client = PermissionsFixtureClient()
        try await client.enqueue(.permissionsListAll, vector: "list-all-unsupported")
        let model = makeModel(client)
        await model.reload()
        #expect(model.unreadableModules.map(\.text) == ["Agent Foundational Toolkit doesn't list its permissions yet."])
    }

    /// `unchanged` keeps the list on screen, the held version is sent back,
    /// and a failed refresh keeps the last list with a quiet notice.
    @Test func unchangedAndFailedRefreshesKeepTheList() async throws {
        let client = PermissionsFixtureClient()
        try await client.enqueue(.permissionsListAll, vector: "list-all-ok")
        try await client.enqueue(.permissionsListAll, vector: "list-all-unchanged")
        await client.enqueue(.permissionsListAll, .dropped)
        let model = makeModel(client)

        await model.reload()
        let first = grantIDs(model)
        #expect(first.count == 5)
        let initial = try #require(await client.calls.first)
        #expect(initial.params["since_version"] == nil)

        await model.reload()
        #expect(grantIDs(model) == first)
        let second = try #require(await client.calls.last)
        #expect(second.params["since_version"] as? String
            == "865a2c989d4a4fbf53828bb6388e40fb6ea16069664d944af46dcb1186d8bc4a")
        #expect(!model.isShowingStaleList)

        await model.reload()
        #expect(grantIDs(model) == first)
        #expect(model.isShowingStaleList)
    }

    @Test func broadGrantsSortFirstAndHoldersLandInTheirSections() async throws {
        let client = PermissionsFixtureClient()
        let unreachable = try PermissionsCorpus.vector("list-all-unreachable")
        let reply = try #require(unreachable["reply"] as? [String: Any])
        var modules = try #require(reply["modules"] as? [[String: Any]])
        modules.append(["module": "z-other", "status": "ok", "grants": [
            grantRow(id: "op-1", agent: nil, kind: "operator", subject: "Calendar", module: "z-other"),
            grantRow(id: "nameless-1", agent: "agent-nameless", subject: "Notes", module: "z-other"),
        ]])
        await client.enqueue(.permissionsListAll, try listEnvelope(version: "mixed", modules: modules))
        let model = makeModel(client)
        await model.reload()

        let sections = model.sections
        #expect(sections.map(\.title) == ["Ale", "Unknown Fonso", "Yours"])
        // Broad grants first, then by subject.
        #expect(sections[0].grants.map(\.id) == ["grt_04", "grt_02", "grt_03", "grt_05", "grt_01"])
        // A worker's grant is listed under the head agent that owns the worker,
        // with `isThroughWorker` set.
        let worker = try #require(sections[0].grants.first { $0.id == "grt_05" })
        #expect(worker.isThroughWorker)
        #expect(sections[1].grants.map(\.id) == ["nameless-1"])
        #expect(sections[2].holder == .operatorHeld)
        #expect(sections[2].grants.map(\.id) == ["op-1"])
        // No raw agent id ever becomes a heading.
        #expect(!sections.map(\.title).contains("agent-nameless"))
        #expect(model.holderPhrase(for: sections[2].grants[0]) == "You")
        #expect(model.holderPhrase(for: sections[1].grants[0]) == "The Fonso")
        #expect(model.holderPhrase(for: worker) == "Ale")
    }

    @Test func revokeIsHiddenWhenTheOperationIsUnavailable() async throws {
        let client = PermissionsFixtureClient()
        await client.deny(.permissionsRevoke)
        try await client.enqueue(.permissionsListAll, vector: "served-list-sim")
        let model = makeModel(client)
        await model.reload()
        #expect(model.availability == .available(canRevoke: false))
        #expect(!model.canRevoke)
        let grant = try #require(model.sections.first?.grants.first)
        await model.revoke(grant)
        #expect(await client.count(.permissionsRevoke) == 0)
    }

    @Test func listUnavailableSaysSoWithoutReading() async throws {
        let client = PermissionsFixtureClient()
        await client.deny(.permissionsListAll)
        let model = makeModel(client)
        await model.reload()
        #expect(model.availability == .listUnavailable)
        #expect(await client.count(.permissionsListAll) == 0)
    }

    /// Each answer gets its message, and every one is followed by exactly one
    /// reload and no second revoke.
    @Test func everyRevokeResultHasItsMessageAndOneReload() async throws {
        let cases: [(PermissionsFixtureClient.Reply, String?)] = [
            (.envelope(try PermissionsCorpus.envelope("revoke-revoked")), nil),
            (.envelope(try PermissionsCorpus.envelope("revoke-already-gone")), nil),
            (.envelope(try PermissionsCorpus.envelope("revoke-stopping")),
             "Revoked. Stopping work that was using it."),
            (.envelope(try PermissionsCorpus.envelope("revoke-refused-not-provider")),
             "Couldn't revoke (that module no longer manages permissions)."),
            (.envelope(try PermissionsCorpus.envelope("served-revoke-provider-refused")),
             "Couldn't revoke (the module refused the request)."),
            (.envelope(try PermissionsCorpus.envelope("revoke-refused-not-operator")),
             "Couldn't revoke (this connection isn't allowed to change permissions)."),
            (.envelope(try PermissionsCorpus.envelope("served-revoke-catalog-unavailable")),
             "Couldn't reach the permissions service. Try again."),
            (.envelope(try PermissionsCorpus.envelope(result: ["outcome": "deferred"])),
             "Couldn't confirm the revoke. Checking again."),
            (.dropped, "Couldn't confirm the revoke. Checking again."),
            (.undispatched, "Couldn't reach the computer, so nothing was revoked. Try again."),
        ]
        for (reply, notice) in cases {
            let client = PermissionsFixtureClient()
            try await client.enqueue(.permissionsListAll, vector: "served-list-two-providers")
            let model = makeModel(client)
            await model.reload()
            let grant = try #require(model.sections.first?.grants.first)
            await client.enqueue(.permissionsRevoke, reply)
            try await client.enqueue(.permissionsListAll, vector: "served-list-two-providers")
            await model.revoke(grant)
            #expect(model.revokeNotice?.text == notice, "\(reply)")
            #expect(await client.count(.permissionsRevoke) == 1)
            #expect(await client.count(.permissionsListAll) == 2)
            // No raw refusal code reaches the reader.
            #expect(model.revokeNotice?.text.contains("grant_locked") != true)
        }
    }

    @Test func rowTimingReadsAsElapsedAndRemaining() {
        let grant = PermissionGrant(
            id: "g", module: "cerebellum", agentID: "a", holderKind: "agent", holderAgentID: "a",
            holderScopeRef: nil, holderFlowID: nil, subjectLabel: "TextEdit", scope: "app",
            scopeLabel: "the app TextEdit", group: nil, grantedAtMs: 0,
            expiresAtMs: 3 * 86_400_000 + 20 * 60_000, cardRef: nil, methods: nil)
        let now = Date(timeIntervalSince1970: 3 * 86_400)
        let timing = PermissionsViewModel.timing(for: grant, now: now)
        #expect(timing.granted == "granted 3d ago")
        #expect(timing.expiry == "expires in 20m")
        let forever = PermissionGrant(
            id: "g", module: "cerebellum", agentID: nil, holderKind: "operator", holderAgentID: nil,
            holderScopeRef: nil, holderFlowID: nil, subjectLabel: "X", scope: "app", scopeLabel: "x",
            group: nil, grantedAtMs: 0, expiresAtMs: nil, cardRef: nil, methods: nil)
        #expect(PermissionsViewModel.timing(for: forever, now: now).expiry == "no expiry")
    }

    /// A grant an installed flow holds, and one whose holder kind this build
    /// doesn't know, each get their own section. Neither is ever shown as
    /// held by the reader: only an `operator` holder is. The rows are
    /// Cingulate's own (`provider-list`'s grt_06 to grt_08), relayed in a
    /// list the way Cingulate relays a module's rows, beside one operator row.
    @Test func onlyAnOperatorHolderReadsAsHeldByYou() async throws {
        let provider = try PermissionsCorpus.vector("provider-list")
        let reply = try #require(provider["reply"] as? [String: Any])
        let rows = try #require(reply["grants"] as? [[String: Any]])
            .filter { ["grt_06", "grt_07", "grt_08"].contains($0["id"] as? String) }
        try #require(rows.count == 3)
        let operatorRow: [String: Any] = [
            "id": "op-g", "module": "claustrum", "holder": ["kind": "operator"],
            "subject_label": "Archive", "scope": "api_key", "scope_label": "the archive API key",
            "granted_at_ms": 0,
        ]
        let list: [String: Any] = ["version": "v1", "modules": [[
            "module": "claustrum", "status": "ok", "grants": rows + [operatorRow],
        ]]]
        let client = PermissionsFixtureClient()
        await client.enqueue(.permissionsListAll, .envelope(try PermissionsCorpus.envelope(result: list)))
        let model = makeModel(client)
        await model.reload()

        let titles = model.sections.map(\.title)
        #expect(titles == ["Automations", "Other holders", "Yours"])
        let flows = try #require(model.sections.first { $0.holder == .flows }?.grants)
        #expect(Set(flows.map(\.id)) == ["grt_06", "grt_07"])
        let flow = try #require(flows.first { $0.id == "grt_06" })
        #expect(flow.holderFlowID == "flow_web_index")
        #expect(flow.methods == ["GET"])
        #expect(flows.first { $0.id == "grt_07" }?.methods == nil)
        #expect(model.holderPhrase(for: flow) == "The automation")
        #expect(PermissionsViewModel.timing(for: flow, now: Date()).expiry == "while this automation version is installed")
        let other = try #require(model.sections.first { $0.holder == .other }?.grants.first)
        #expect(other.id == "grt_08")
        #expect(model.holderPhrase(for: other) == "Its holder")
        let held = try #require(model.sections.first { $0.holder == .operatorHeld }?.grants)
        #expect(held.map(\.id) == ["op-g"])
    }
}

// MARK: - Cross-computer inventory

@MainActor
struct PermissionsFleetTests {
    private let home = "peer-static-key-home"
    private let vm = "peer-static-key-vm"

    private func model(_ first: PermissionsFixtureClient, _ second: PermissionsFixtureClient,
                       fleet: PermissionsFleetContext = PermissionsFleetContext()) -> PermissionsFleetViewModel {
        PermissionsFleetViewModel(computers: [
            PermissionsComputer(id: home, name: "home-computer", client: first),
            PermissionsComputer(id: vm, name: "Test VM", client: second),
        ], resolveAgentNames: { _ in ["agent-alf": "Ada"] }, fleet: fleet)
    }

    /// Adapt provider samples to Cingulate's list_all envelope, then let both
    /// production decoders interpret the wire fields, including holder kinds.
    private func inventory(ids: [String], operatorGrant: Bool = false) throws -> PermissionsFixtureClient.Reply {
        let provider = try PermissionsCorpus.vector("provider-list")["reply"] as! [String: Any]
        var grants = (provider["grants"] as! [[String: Any]]).filter { ids.contains($0["id"] as! String) }
        if operatorGrant {
            var row = (provider["grants"] as! [[String: Any]])[0]
            row["id"] = "operator-grant"
            row.removeValue(forKey: "agent_id")
            row["holder"] = ["kind": "operator"]
            grants.append(row)
        }
        let modules = Dictionary(grouping: grants, by: { $0["module"] as! String })
            .sorted { $0.key < $1.key }.map { ["module": $0.key, "status": "ok", "grants": $0.value] as [String: Any] }
        return .envelope(try PermissionsCorpus.envelope(result: ["version": "fleet-fixture", "modules": modules]))
    }

    @Test func mergesAnAgentsGrantsWithoutLosingTheirComputersOrOrder() async throws {
        let first = PermissionsFixtureClient(), second = PermissionsFixtureClient()
        try await first.enqueue(.permissionsListAll, vector: "served-list-two-providers")
        try await second.enqueue(.permissionsListAll, vector: "served-list-two-providers")
        let page = model(first, second)
        await page.reload()
        let section = try #require(page.sections.first)
        #expect(page.sections.count == 1)
        #expect(section.title == "Ada")
        #expect(section.grants.map(\.grant.subjectLabel) == ["Hire helpers", "Hire helpers", "TextEdit", "TextEdit"])
        #expect(Set(section.grants.map(\.computerID)) == [home, vm])
        #expect(Set(section.grants.map(\.computerName)) == ["home-computer", "Test VM"])
        #expect(Set(section.grants.map(\.id)).count == 4)
        #expect(page.showsComputerNames)
    }

    @Test func revokeTargetsOnlyTheHoldingComputerAndRetainsAnUncertainRow() async throws {
        let first = PermissionsFixtureClient(), second = PermissionsFixtureClient()
        try await first.enqueue(.permissionsListAll, vector: "served-list-two-providers")
        try await second.enqueue(.permissionsListAll, vector: "served-list-two-providers")
        let page = model(first, second)
        await page.reload()
        let row = try #require(page.sections.first?.grants.first { $0.computerID == vm })
        await second.enqueue(.permissionsRevoke, .dropped)
        try await second.enqueue(.permissionsListAll, unchangedEnvelope(echoing: "served-list-two-providers"))
        await page.revoke(row)
        #expect(page.sections.flatMap(\.grants).contains(row))
        #expect(await first.count(.permissionsRevoke) == 0)
        #expect(await first.count(.permissionsListAll) == 1)
        #expect(await second.count(.permissionsRevoke) == 1)
        #expect(await second.count(.permissionsListAll) == 2)
        let calls = await second.calls.filter { $0.method == FedOperation.permissionsRevoke.rawValue }
        let call = try #require(calls.first)
        #expect(call.params["module"] as? String == "z-hiring")
        #expect(call.params["id"] as? String == "hire-1")
        try await first.enqueue(.permissionsListAll, unchangedEnvelope(echoing: "served-list-two-providers"))
        try await second.enqueue(.permissionsListAll, unchangedEnvelope(echoing: "served-list-two-providers"))
        await page.reload()
        #expect(await second.count(.permissionsRevoke) == 1)
        #expect(page.revokeNotices == ["Couldn't confirm the revoke on Test VM. Checking again."])
    }

    @Test func leftoverRequiresADifferentKnownPairedComputerAndAnAgentHolder() async throws {
        let first = PermissionsFixtureClient(), second = PermissionsFixtureClient()
        await first.enqueue(.permissionsListAll, try inventory(ids: ["grt_01", "grt_02", "grt_05", "grt_06", "grt_08"], operatorGrant: true))
        await second.enqueue(.permissionsListAll, try inventory(ids: ["grt_01"]))
        let fleet = PermissionsFleetContext()
        let page = model(first, second, fleet: fleet)
        await page.reload()
        let rows = page.sections.flatMap(\.grants)
        #expect(rows.allSatisfy { page.leftoverLine(for: $0) == nil })
        fleet.publish(["agent-alf": .init(name: "Ada", computerID: vm, creature: nil)])
        let old = try #require(rows.first { $0.computerID == home && $0.grant.id == "grt_01" })
        #expect(page.leftoverLine(for: old) == "Left on home-computer. Ada now runs on Test VM.")
        #expect(page.canRevoke(old))
        let same = try #require(rows.first { $0.computerID == vm })
        #expect(page.leftoverLine(for: same) == nil)
        let worker = try #require(rows.first { $0.grant.id == "grt_05" })
        #expect(page.leftoverLine(for: worker) != nil)
        for section in page.sections where section.holder != .agent("agent-alf") {
            #expect(section.grants.allSatisfy { page.leftoverLine(for: $0) == nil })
        }
        #expect(page.sections.map(\.holder) == [.agent("agent-alf"), .flows, .other, .operatorHeld])
        #expect(page.sections[0].grants.prefix(1).first?.grant.isBroad == true)
        fleet.publish(["agent-alf": .init(name: "Ada", computerID: "unpaired-key", creature: nil)])
        #expect(page.leftoverLine(for: old) == nil)
        fleet.publish(["agent-alf": .init(name: "Ada", computerID: nil, creature: nil)])
        #expect(page.leftoverLine(for: old) == nil)
    }

    @Test func failedComputerNamesTheGapAndNeverErasesHeldRows() async throws {
        let first = PermissionsFixtureClient(), second = PermissionsFixtureClient()
        try await first.enqueue(.permissionsListAll, vector: "served-list-two-providers")
        await second.enqueue(.permissionsListAll, .dropped)
        let page = model(first, second)
        await page.reload()
        #expect(page.computerNotices == ["Test VM isn't answering, so its grants aren't listed here."])
        #expect(page.sections.flatMap(\.grants).count == 2)
        try await first.enqueue(.permissionsListAll, unchangedEnvelope(echoing: "served-list-two-providers"))
        try await second.enqueue(.permissionsListAll, vector: "served-list-two-providers")
        await page.reload()
        let held = page.sections.flatMap(\.grants)
        try await first.enqueue(.permissionsListAll, unchangedEnvelope(echoing: "served-list-two-providers"))
        await second.enqueue(.permissionsListAll, .dropped)
        await page.reload()
        #expect(page.sections.flatMap(\.grants) == held)
        #expect(page.computerNotices.isEmpty)
        let stale = held.filter { $0.computerID == vm }
        #expect(stale.count == 2)
        #expect(stale.allSatisfy { page.notCheckedSince($0) != nil && !page.canRevoke($0) })
        #expect(await first.count(.permissionsRevoke) == 0)
        #expect(await second.count(.permissionsRevoke) == 0)
    }

    @Test func singleComputerModuleGapsAndNoticesKeepTheirWording() async throws {
        let client = PermissionsFixtureClient()
        try await client.enqueue(.permissionsListAll, vector: "list-all-unreachable")
        let page = PermissionsFleetViewModel(computers: [PermissionsComputer(id: home, name: "home-computer", client: client)],
                                             resolveAgentNames: { _ in [:] })
        await page.reload()
        #expect(!page.showsComputerNames)
        #expect(page.unreadableModules == ["Couldn't reach Service Connections."])
        #expect(!page.sections.isEmpty)
        #expect(page.coverageLines == ["Checked: Browser and Computer Use."])
        let row = try #require(page.sections.first?.grants.first)
        await client.enqueue(.permissionsRevoke, .dropped)
        try await client.enqueue(.permissionsListAll, unchangedEnvelope(echoing: "list-all-unreachable"))
        await page.revoke(row)
        #expect(page.revokeNotices.map(\.text) == [PermissionsViewModel.unconfirmedRevokeNotice])
    }
}

/// Both list calls must enter before either receives an answer. A timeout
/// releases the first call so a serial implementation fails rather than hangs.
private actor PermissionsParallelGate {
    private var waiting: CheckedContinuation<Void, Never>?
    private(set) var overlapped = false

    func enter() async {
        if let waiting {
            overlapped = true
            self.waiting = nil
            waiting.resume()
            return
        }
        await withCheckedContinuation { continuation in
            waiting = continuation
            Task {
                try? await Task.sleep(for: .seconds(1))
                self.release()
            }
        }
    }

    private func release() {
        waiting?.resume()
        waiting = nil
    }
}

private actor ParallelPermissionsClient: ManagementClient {
    let fixture: PermissionsFixtureClient
    let gate: PermissionsParallelGate
    init(fixture: PermissionsFixtureClient, gate: PermissionsParallelGate) {
        self.fixture = fixture
        self.gate = gate
    }
    func isOperationAvailable(_ method: String) async -> Bool { true }
    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        if method == FedOperation.permissionsListAll.rawValue { await gate.enter() }
        return try await fixture.call(method: method, params: params)
    }
}

extension PermissionsFleetTests {
    @Test func readsComputerInventoriesInParallel() async throws {
        let first = PermissionsFixtureClient(), second = PermissionsFixtureClient()
        try await first.enqueue(.permissionsListAll, vector: "served-list-two-providers")
        try await second.enqueue(.permissionsListAll, vector: "served-list-two-providers")
        let gate = PermissionsParallelGate()
        let page = PermissionsFleetViewModel(computers: [
            PermissionsComputer(id: home, name: "home-computer", client: ParallelPermissionsClient(fixture: first, gate: gate)),
            PermissionsComputer(id: vm, name: "Test VM", client: ParallelPermissionsClient(fixture: second, gate: gate)),
        ], resolveAgentNames: { _ in [:] })
        await page.reload()
        #expect(await gate.overlapped)
        #expect(page.sections.flatMap(\.grants).count == 4)
    }

    @Test func successfulReloadRemovesOnlyTheRevokedComputersCopy() async throws {
        let first = PermissionsFixtureClient(), second = PermissionsFixtureClient()
        try await first.enqueue(.permissionsListAll, vector: "served-list-two-providers")
        try await second.enqueue(.permissionsListAll, vector: "served-list-two-providers")
        let page = model(first, second)
        await page.reload()
        let row = try #require(page.sections.flatMap(\.grants).first { $0.computerID == home })
        await first.enqueue(.permissionsRevoke, .envelope(try PermissionsCorpus.envelope(result: ["outcome": "revoked"])))
        await first.enqueue(.permissionsListAll, try inventory(ids: []))
        await page.revoke(row)
        #expect(page.sections.flatMap(\.grants).count == 2)
        #expect(page.sections.flatMap(\.grants).allSatisfy { $0.computerID == vm })
        #expect(await first.count(.permissionsRevoke) == 1)
        #expect(await second.count(.permissionsRevoke) == 0)
        #expect(await second.count(.permissionsListAll) == 1)
    }

    @Test func unsupportedModulesAndConnectionsRemainNamedAndReadOnly() async throws {
        let first = PermissionsFixtureClient(), second = PermissionsFixtureClient()
        try await first.enqueue(.permissionsListAll, vector: "list-all-unsupported")
        await second.deny(.permissionsListAll)
        let page = model(first, second)
        await page.reload()
        #expect(page.unreadableModules.contains("Agent Foundational Toolkit on home-computer doesn't list its permissions yet."))
        #expect(page.computerNotices == ["Permissions can't be viewed on Test VM through this connection."])
        #expect(await second.count(.permissionsListAll) == 0)
        #expect(!page.sections.isEmpty)
    }
}

@MainActor
extension PermissionsFleetTests {
    @Test func publishingTheSameFleetDoesNotNotifyObservers() {
        let fleet = PermissionsFleetContext()
        let creature = UIImage()
        fleet.publish([
            "agent-alf": .init(name: "Ada", computerID: vm, creature: creature),
            "agent-other": .init(name: "Other", computerID: nil, creature: nil),
        ])
        let changes = LockedValue(0)
        withObservationTracking {
            _ = fleet.agents
        } onChange: {
            changes.withLock { $0 += 1 }
        }
        fleet.publish([
            "agent-other": .init(name: "Other", computerID: nil, creature: nil),
            "agent-alf": .init(name: "Ada", computerID: vm, creature: creature),
        ])
        #expect(changes.withLock { $0 } == 0)
    }

    @Test func publishingChangedNamesLocationsOrImageIdentitiesNotifiesObservers() {
        let fleet = PermissionsFleetContext()
        let creature = UIImage(), replacement = UIImage()
        #expect(creature !== replacement)
        fleet.publish(["agent-alf": .init(name: "Ada", computerID: home, creature: creature)])
        func changes(_ update: () -> Void) -> Int {
            let count = LockedValue(0)
            withObservationTracking {
                _ = fleet.agents
            } onChange: {
                count.withLock { $0 += 1 }
            }
            update()
            return count.withLock { $0 }
        }
        #expect(changes { fleet.publish(["agent-alf": .init(name: "Ada Lovelace", computerID: home, creature: creature)]) } == 1)
        #expect(changes { fleet.publish(["agent-alf": .init(name: "Ada Lovelace", computerID: vm, creature: creature)]) } == 1)
        #expect(changes { fleet.publish(["agent-alf": .init(name: "Ada Lovelace", computerID: vm, creature: replacement)]) } == 1)
        #expect(changes { fleet.publish(["agent-alf": .init(name: "Ada Lovelace", computerID: vm, creature: nil)]) } == 1)
        #expect(changes { fleet.publish(["agent-alf": .init(name: "Ada Lovelace", computerID: nil, creature: nil)]) } == 1)
        #expect(changes { fleet.publish([:]) } == 1)
        #expect(changes { fleet.publish([:]) } == 0)
    }
}

@MainActor
extension PermissionsFleetTests {
    @Test func computerNamesBelongInsideModuleCoverageAndEmptySentences() async throws {
        let first = PermissionsFixtureClient(), second = PermissionsFixtureClient()
        try await first.enqueue(.permissionsListAll, vector: "list-all-unreachable")
        try await second.enqueue(.permissionsListAll, vector: "list-all-unsupported")
        let page = model(first, second)
        await page.reload()
        #expect(page.unreadableModules == [
            "Couldn't check Service Connections on home-computer.",
            "Agent Foundational Toolkit on Test VM doesn't list its permissions yet.",
        ])
        #expect(page.coverageLines == [
            "Checked on home-computer: Browser and Computer Use.", "Checked on Test VM: Browser and Computer Use.",
        ])
        let empty = try PermissionsCorpus.envelope(result: ["version": "empty", "modules": [
            ["module": "cerebellum", "status": "ok", "grants": [] as [Any]],
        ]])
        await first.enqueue(.permissionsListAll, .envelope(empty))
        await second.enqueue(.permissionsListAll, try inventory(ids: []))
        await page.reload()
        #expect(page.emptyLines == [
            "No standing permissions from Browser and Computer Use on home-computer.",
            "No module on Test VM lists its permissions yet.",
        ])
        #expect(PermissionsViewModel.text(for: .unreadableReply, module: "plexus", computerName: "Test VM")
            == "Couldn't read Service Connections's answer on Test VM.")
    }

    @Test func revokeNoticesSayWhichComputerInsideTheSentence() async throws {
        let cases: [(PermissionsFixtureClient.Reply, String)] = [
            (.envelope(try PermissionsCorpus.envelope("revoke-stopping")),
             "Revoked on Test VM. Stopping work that was using it."),
            (.envelope(try PermissionsCorpus.envelope("revoke-module-unreachable")),
             "Couldn't confirm the revoke on Test VM. Checking again."),
            (.envelope(try PermissionsCorpus.envelope("revoke-refused-not-provider")),
             "Couldn't revoke on Test VM (that module no longer manages permissions)."),
            (.envelope(try PermissionsCorpus.envelope("served-revoke-catalog-unavailable")),
             "Couldn't reach the permissions service on Test VM. Try again."),
            (.dropped, "Couldn't confirm the revoke on Test VM. Checking again."),
            (.undispatched, "Couldn't reach Test VM, so nothing was revoked. Try again."),
        ]
        for (reply, expected) in cases {
            let first = PermissionsFixtureClient(), second = PermissionsFixtureClient()
            try await first.enqueue(.permissionsListAll, vector: "served-list-two-providers")
            try await second.enqueue(.permissionsListAll, vector: "served-list-two-providers")
            let page = model(first, second)
            await page.reload()
            let row = try #require(page.sections.first?.grants.first { $0.computerID == vm })
            await second.enqueue(.permissionsRevoke, reply)
            try await second.enqueue(.permissionsListAll, unchangedEnvelope(echoing: "served-list-two-providers"))
            await page.revoke(row)
            #expect(page.revokeNotices.map(\.text) == [expected])
            #expect(await second.count(.permissionsRevoke) == 1)
            #expect(await first.count(.permissionsRevoke) == 0)
        }
    }

    /// A row whose revoke is pending reads "Revoke pending" and offers no
    /// Revoke; the notice names the computer when several are paired.
    @Test func aPendingRevokeRowOffersNoSecondRevoke() async throws {
        let first = PermissionsFixtureClient(), second = PermissionsFixtureClient()
        try await first.enqueue(.permissionsListAll, vector: "served-list-two-providers")
        try await second.enqueue(.permissionsListAll, vector: "served-list-two-providers")
        let page = model(first, second)
        await page.reload()
        let row = try #require(page.sections.flatMap(\.grants).first { $0.computerID == vm && $0.grant.id == "computer-1" })
        #expect(page.canRevoke(row))

        try await second.enqueue(.permissionsRevoke, vector: "served-revoke-pending")
        try await second.enqueue(.permissionsListAll, vector: "served-list-all-revoke-pending")
        await page.revoke(row)
        #expect(page.revokeNotices == ["Revoke pending on Test VM. Browser and Computer Use applies it as soon as it can."])

        let pending = try #require(page.sections.flatMap(\.grants).first { $0.computerID == vm && $0.grant.id == "computer-1" })
        let shown = page.rowPresentation(pending, now: Date(timeIntervalSince1970: 1060))
        #expect(shown.revokePending)
        #expect(!shown.canRevoke)
        #expect(!page.canRevoke(pending))
        let other = try #require(page.sections.flatMap(\.grants).first { $0.computerID == home && $0.grant.id == "computer-1" })
        #expect(page.rowPresentation(other, now: Date(timeIntervalSince1970: 1060)).canRevoke)
    }

    @Test func computerNameSharesTheGrantDetailLineOnlyWithSeveralComputers() async throws {
        let first = PermissionsFixtureClient(), second = PermissionsFixtureClient()
        await first.enqueue(.permissionsListAll, try inventory(ids: ["grt_05"]))
        await second.enqueue(.permissionsListAll, try inventory(ids: []))
        let page = model(first, second)
        await page.reload()
        let row = try #require(page.sections.first?.grants.first)
        let now = Date(timeIntervalSince1970: 1060)
        #expect(page.rowPresentation(row, now: now).details == ["the app Preview", "home-computer · expires in 29m"])
        let single = PermissionsFleetViewModel(computers: [.init(id: home, name: "home-computer", client: first)],
                                               resolveAgentNames: { _ in [:] })
        #expect(single.rowPresentation(row, now: now).details == ["the app Preview", "expires in 29m"])
    }

    @Test func grantDetailFitsAtBothTextSizes() async throws {
        let client = PermissionsFixtureClient()
        await client.enqueue(.permissionsListAll, try inventory(ids: ["grt_04"]))
        let model = PermissionsFleetViewModel(
            computers: [PermissionsComputer(id: "home", name: "Studio", client: client)],
            resolveAgentNames: { _ in ["agent-alf": "Ale"] }, now: { Date(timeIntervalSince1970: 940) })
        await model.reload()
        func screen(_ route: PermissionsRoute) -> PermissionsScreen {
            PermissionsScreen(model: model, route: route, sceneState: .foregroundInactive,
                clock: MenuPageClock(now: { Date(timeIntervalSince1970: 1_120) },
                    sleep: { _ in try await Task.sleep(for: .seconds(60)) }))
        }
        try await ModuleNameRender.checkScreen("05-permissions", label: { $0 == "every site in the agent browser" }) {
            screen(.holder(.agent("agent-alf")))
        }
        try await ModuleNameRender.checkScreen("06-permissions-checked", label: { $0 == "Checked 3 min ago" }) {
            screen(.holders)
        }
    }

    @Test func emptyAndUnreadablePermissionLinesFitAtBothTextSizes() async throws {
        let client = PermissionsFixtureClient()
        let reply = try PermissionsCorpus.envelope(result: ["version": "mixed", "modules": [
            ["module": "cerebellum", "status": "ok", "grants": [] as [Any]],
            ["module": "magic-context", "status": "ok", "grants": [] as [Any]],
            ["module": "plexus", "status": "unreachable"],
        ]])
        await client.enqueue(.permissionsListAll, .envelope(reply))
        let model = PermissionsFleetViewModel(
            computers: [PermissionsComputer(id: "home", name: "Studio", client: client)], resolveAgentNames: { _ in [:] })
        await model.reload()
        try await ModuleNameRender.checkScreen("07-permissions-empty-and-unreadable", label: {
            $0 == "No standing permissions from Browser and Computer Use or Context and Memory Manager."
        }, also: ["Couldn't reach Service Connections."]) {
            PermissionsScreen(model: model, sceneState: .foregroundInactive)
        }
        try await ModuleNameRender.checkScreen("08-permissions-of-a-holder-without-any", label: { $0 == "No permissions." },
                                               also: ["Couldn't reach Service Connections."]) {
            PermissionsScreen(model: model, route: .holder(.operatorHeld), sceneState: .foregroundInactive)
        }
    }
}

@MainActor @Suite(.serialized)
struct PermissionsProjectHolderTests {
    private let root = "/Users/example/Work/app"
    private let now = Date(timeIntervalSince1970: 1060)

    @Test func groupsUseTheComputersAndFullRootsAndSortByDisplayName() async throws {
        let studio = PermissionsFixtureClient(), lab = PermissionsFixtureClient()
        func project(_ id: String, _ path: String, label: String? = nil) -> [String: Any] {
            var row = grantRow(id: id, agent: nil, kind: "project", subject: id, module: "aft")
            var holder = ["kind": "project", "project_root": path]
            holder["label"] = label
            row["holder"] = holder
            return row
        }
        await studio.enqueue(.permissionsListAll, try listEnvelope(version: "studio", modules: [
            ["module": "aft", "status": "ok", "grants": [
                project("git", root, label: "Zebra"), project("cargo", root),
                project("make", "/Users/example/Other/app"),
                grantRow(id: "flow", agent: nil, kind: "flow", subject: "Flow", module: "aft"),
                grantRow(id: "agent", agent: "agent-alf", subject: "Agent", module: "aft"),
            ]],
        ]))
        try await lab.enqueue(.permissionsListAll, vector: "served-list-all-project-holder")
        let model = PermissionsFleetViewModel(computers: [
            .init(id: "studio", name: "Studio", client: studio), .init(id: "lab", name: "Lab", client: lab),
        ], resolveAgentNames: { _ in ["agent-alf": "Ale"] })
        await model.reload()

        #expect(model.sections.map(\.holder) == [
            .agent("agent-alf"), .project(root: "/Users/example/Other/app", computerID: "studio"),
            .project(root: root, computerID: "lab"), .project(root: root, computerID: "studio"), .flows,
        ])
        #expect(model.sections.map(\.title) == ["Ale", "Everyone in app", "Everyone in Example App", "Everyone in Zebra", "Automations"])
        let zebra = try #require(model.sections.first { $0.title == "Everyone in Zebra" })
        #expect(zebra.grants.map(\.grant.id) == ["cargo", "git"])
    }

    @Test func aWindowsProjectIsNamedByItsFolder() async throws {
        let client = PermissionsFixtureClient()
        func project(_ id: String, _ path: String) -> [String: Any] {
            var row = grantRow(id: id, agent: nil, kind: "project", subject: id, module: "aft")
            row["holder"] = ["kind": "project", "project_root": path]
            return row
        }
        await client.enqueue(.permissionsListAll, try listEnvelope(version: "windows", modules: [
            ["module": "aft", "status": "ok", "grants": [
                project("git", #"C:\Users\zoe\orchard"#), project("cargo", #"\\server\share\pears"#), project("make", #"C:\"#),
                project("gh", #"work\app"#),
            ]],
        ]))
        let model = model(client)
        await model.reload()
        #expect(Set(model.sections.map(\.title)) == ["Everyone in orchard", "Everyone in pears", #"Everyone in C:\"#, "Other holders"])
    }

    @Test func aProjectRevokeKeepsTheRowWithoutASecondActionWhilePending() async throws {
        let client = PermissionsFixtureClient()
        try await client.enqueue(.permissionsListAll, vector: "served-list-all-project-holder")
        let model = model(client)
        await model.reload()
        let section = try #require(model.sections.first)
        let row = try #require(section.grants.first)
        #expect(model.rowPresentation(row, now: now).canRevoke)

        var aft = try PermissionsCorpus.projectModule("provider-list-project-holder")
        var grants = try #require(aft["grants"] as? [[String: Any]])
        grants[0]["revoke_pending"] = ["requested_at_ms": 1_060_000]
        aft["grants"] = grants
        try await client.enqueue(.permissionsRevoke, vector: "served-revoke-pending")
        await client.enqueue(.permissionsListAll, try listEnvelope(version: "pending", modules: [aft]))
        await model.revoke(row)

        let sent = try #require(await client.calls.first { $0.method == FedOperation.permissionsRevoke.rawValue })
        #expect(sent.params["module"] as? String == "aft")
        #expect(sent.params["id"] as? String == "grt_10")
        let updated = try #require(model.sections.first)
        #expect(updated.holder == section.holder)
        let pending = try #require(updated.grants.first)
        #expect(pending.id == row.id)
        let presentation = model.rowPresentation(pending, now: now)
        #expect(presentation.revokePending)
        #expect(!presentation.canRevoke)
    }

    @Test func rosterAndSearchShowTheProjectPathButAgentFilteredListsHaveNoProjectGroup() async throws {
        let client = PermissionsFixtureClient()
        let agent = try #require(try PermissionsCorpus.vector("served-list-two-providers")["reply"] as? [String: Any])
        let agentModules = try #require(agent["modules"] as? [[String: Any]])
        let project = try #require(try PermissionsCorpus.vector("served-list-all-project-holder")["reply"] as? [String: Any])
        let projectModules = try #require(project["modules"] as? [[String: Any]])
        await client.enqueue(.permissionsListAll, try listEnvelope(version: "all", modules: agentModules + projectModules))
        let model = model(client)
        await model.reload()

        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        window.traitOverrides.preferredContentSizeCategory = .large
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
        let clock = MenuPageClock(now: { now })
        let artifacts = try TestRenders.folder("permissions-project-holder")
        let title = "Everyone in Example App"
        func showRoster() async throws {
            window.rootViewController = PermissionsScreen(model: model, sceneState: .foregroundInactive, clock: clock)
            window.makeKeyAndVisible()
            try await Task.sleep(for: .milliseconds(200))
            window.layoutIfNeeded()
        }

        for (style, name) in [(UIUserInterfaceStyle.light, "light"), (.dark, "dark")] {
            window.overrideUserInterfaceStyle = style
            try await showRoster()
            let capture = try UIKitComparison.capture(window)
            let entries = capture.accessibility.filter { ["Ale", title, "Automations"].contains($0.label ?? "") }
            #expect(entries.compactMap(\.label) == ["Ale", title, "Automations"])
            #expect(entries.first { $0.label == title }?.value == root)
            #expect(capture.accessibility.filter { $0.value == root || $0.label == root }.count == 1)
            #expect(UIKitComparison.truncations(in: window).allSatisfy { $0.text != root && $0.text != title })
            if let artifacts {
                try UIKitComparison.ReviewArtifacts(folder: artifacts).writeReferencePNG(capture.png, named: name)
                try capture.writeAccessibility(to: artifacts, named: name)
            }
        }

        let field = try #require(WindowAccessibilityTree.elements(in: window).compactMap { $0 as? UITextField }.first)
        field.text = "Example App"
        field.sendActions(for: .editingChanged)
        window.layoutIfNeeded()
        let search = try UIKitComparison.capture(window)
        #expect(search.accessibility.first { $0.label == title }?.value == root)

        let filtered = try PermissionsCorpus.projectModule("provider-list-project-holder-agent-filtered")
        await client.enqueue(.permissionsListAll, try listEnvelope(version: "agent-only", modules: agentModules + [filtered]))
        await model.reload()
        try await showRoster()
        let agentOnly = try UIKitComparison.capture(window).accessibility.compactMap(\.label)
        #expect(model.sections.map(\.holder) == [.agent("agent-alf")])
        #expect(agentOnly.contains("Ale"))
        #expect(!agentOnly.contains { $0.hasPrefix("Everyone in ") })
    }

    private func model(_ client: PermissionsFixtureClient) -> PermissionsFleetViewModel {
        PermissionsFleetViewModel(computers: [.init(id: "studio", name: "Studio", client: client)],
            resolveAgentNames: { _ in ["agent-alf": "Ale"] }, now: { now })
    }
}
