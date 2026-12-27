import CryptoKit
import Foundation
import SubcFed
import Testing
@testable import Alfonso

/// Cingulate's `permissions-deny-revoke-v1` samples, read from their source path.
/// Removing a "Don't allow" rule, a rule with an effect readers don't know, or a
/// row Approvals couldn't read now waits for the device check before Approvals
/// answers.
enum DenyRevokeCorpus {
    static let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/permissions-deny-revoke-v1")

    struct CorpusError: Error {
        let what: String
    }

    static func cases() throws -> [String: [String: Any]] {
        let data = try Data(contentsOf: directory.appendingPathComponent("cases.json"))
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let cases = root["cases"] as? [String: [String: Any]] else { throw CorpusError(what: "cases.json") }
        return cases
    }

    static func sample(_ name: String) throws -> [String: Any] {
        guard let sample = try cases()[name] else { throw CorpusError(what: name) }
        return sample
    }

    /// Wraps a served value in the `{result}` envelope the transport hands to
    /// the production reply decoder (`FedManagementClient.decodeReply`).
    static func envelope(result: Any) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["result": result])
    }

    /// The Service Connections listing every sample starts from, as one
    /// `permissions.list_all` inventory.
    static func inventoryBefore() throws -> [String: Any] {
        guard let inventory = try sample("guard-confirms-check-required")["inventory_before_request"] as? [String: Any]
        else { throw CorpusError(what: "inventory_before_request") }
        return inventory
    }

    /// The same inventory without `rowID`, as a read after the holder applied its removal.
    static func inventory(removing rowID: String, version: String) throws -> [String: Any] {
        var inventory = try inventoryBefore()
        guard var modules = inventory["modules"] as? [[String: Any]],
              let grants = modules.first?["grants"] as? [[String: Any]] else { throw CorpusError(what: "modules") }
        modules[0]["grants"] = grants.filter { $0["id"] as? String != rowID }
        inventory["modules"] = modules
        inventory["version"] = version
        return inventory
    }

    /// Recorded removals that wait until the module has finished an email it had already started.
    static func unconfirmedCases() throws -> [String: [String: Any]] {
        let data = try Data(contentsOf: directory.deletingLastPathComponent()
            .appendingPathComponent("permissions-save-unconfirmed-v1/cases.json"))
        guard digest(data) == "d590c7c0c2375e784549fe4afe322179ba0d6f88a9cbd5de2c9c2e26ac9c0cb1",
              let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let cases = root["cases"] as? [String: [String: Any]] else { throw CorpusError(what: "unconfirmed cases.json") }
        return cases
    }

    static func digest(_ bytes: Data) -> String {
        SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }

    /// Single-row revokes the phone sends itself, as `{module, id}`.
    static let singleRevokeCases: Set<String> = [
        "revoke-allow-ck", "revoke-allow-local-desktop", "revoke-allow-paired-desktop", "revoke-allow-phone",
        "revoke-deny-ck", "revoke-deny-local-desktop", "revoke-deny-paired-desktop", "revoke-deny-phone",
        "revoke-unknown-effect-ck", "revoke-unknown-effect-local-desktop", "revoke-unknown-effect-paired-desktop",
        "revoke-unknown-effect-phone", "revoke-deny-check-declined", "revoke-deny-check-failed",
        "revoke-inventory-read-failed", "revoke-id-not-listed", "revoke-id-not-listed-check-declined",
    ]

    /// Batch revokes (`targets`, with a `scope`). The phone never sends one: its
    /// only revoke is `{module, id}` for one row on one computer.
    static let targetsCasesNotSentByThePhone: Set<String> = [
        "targets-allow-and-deny", "targets-long-labels-shortened", "targets-too-long-counted",
        "targets-id-not-listed", "targets-inventory-read-failed",
        "all-computers-unchecked-revoke-pending", "all-computers-after-check-required",
    ]

    /// Inventories only: no request from any app.
    static let inventoryCases: Set<String> = ["guard-confirms-check-required"]

    /// The phone can decode a revoke for an already-absent row, but has no row on which to start that request.
    static let pageRevokeCases = singleRevokeCases.subtracting([
        "revoke-id-not-listed", "revoke-id-not-listed-check-declined",
    ])
}

/// Serves `permissions.list_all` from queued inventories, answering
/// `unchanged` when the phone already holds the served version, and answers
/// each tracked `permissions.revoke` with the next queued body. Every reply goes
/// through the production decoder.
private actor DenyRevokeClient: ManagementClient {
    enum Revoke: Sendable {
        case reply(Data)
        /// The connection dropped after the request was written: only a lookup
        /// by its effect id can tell what happened.
        case lost
    }

    private var inventories: [(version: String, body: Data)] = []
    private var revokes: [Revoke] = []
    private var revokeGate: RemovalTestGate?
    private(set) var sinceVersions: [String?] = []
    private(set) var revokeParams: [[String: String]] = []
    private(set) var lookupTimeouts: [Duration] = []

    func serve(_ inventory: Data, version: String) { inventories.append((version, inventory)) }
    func answerRevoke(_ revoke: Revoke) { revokes.append(revoke) }
    func holdTheNextRevoke(at gate: RemovalTestGate) { revokeGate = gate }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        #expect(method == FedOperation.permissionsListAll.rawValue)
        let since = params["since_version"] as? String
        sinceVersions.append(since)
        guard !inventories.isEmpty else { throw FedFailure.disconnected }
        let served = inventories.removeFirst()
        let body = since == served.version
            ? try DenyRevokeCorpus.envelope(result: ["version": served.version, "unchanged": true] as [String: Any])
            : served.body
        return try FedManagementClient.decodeReply(body: body, method: method)
    }

    func callTracked(method: String, params: [String: any Sendable],
                     dispatchAllowed: (@Sendable () -> Bool)?) async throws -> ManagementTrackedReply {
        #expect(method == FedOperation.permissionsRevoke.rawValue)
        guard dispatchAllowed?() != false else {
            throw ManagementTrackedCallError(effect: nil, underlying: UndispatchedCallError(ManagementDispatchVeto()))
        }
        revokeParams.append(params.compactMapValues { $0 as? String })
        let gate = revokeGate
        revokeGate = nil
        await gate?.pause()
        guard !revokes.isEmpty else { throw ManagementTrackedCallError(effect: nil, underlying: FedFailure.disconnected) }
        switch revokes.removeFirst() {
        case let .reply(body):
            return ManagementTrackedReply(body: try FedManagementClient.decodeReply(body: body, method: method),
                                          effect: "effect-\(revokeParams.count)")
        case .lost:
            throw ManagementTrackedCallError(effect: "effect-\(revokeParams.count)", underlying: FedFailure.disconnected)
        }
    }

    func settledOutcome(ofEffect effect: String, method: String, timeout: Duration) async throws -> Data {
        #expect(method == FedOperation.permissionsRevoke.rawValue)
        lookupTimeouts.append(timeout)
        throw FedSettledOutcomeError.timedOut
    }
}

@MainActor
struct PermissionsDenyRevokeTests {
    private static let notRemoved = "Not removed. Verifying it’s you didn’t complete."

    private func serve(_ inventory: [String: Any], on client: DenyRevokeClient) async throws {
        let version = try #require(inventory["version"] as? String)
        await client.serve(try DenyRevokeCorpus.envelope(result: inventory), version: version)
    }

    private func loadedPage(_ client: DenyRevokeClient) async throws -> PermissionsFleetViewModel {
        let model = PermissionsFleetViewModel(
            computers: [PermissionsComputer(id: "home", name: "Home", client: client)],
            resolveAgentNames: { _ in [:] }, ruleRemoval: PermissionRuleRemovalCoordinator())
        try await serve(try DenyRevokeCorpus.inventoryBefore(), on: client)
        await model.reload()
        return model
    }

    private func row(_ id: String, in model: PermissionsFleetViewModel) -> LocatedPermissionGrant? {
        model.sections.flatMap(\.grants).first { $0.grant.id == id }
    }

    // MARK: Vendored samples

    @Test func vendoredSamplesMatchThePinnedManifest() throws {
        let manifest = try Data(contentsOf: DenyRevokeCorpus.directory.appendingPathComponent("SHA256SUMS"))
        #expect(DenyRevokeCorpus.digest(manifest)
            == "b8f761710788308d3eed23d57ee3f5bfb532a53e055ed17cd3887ed15077589f")
        var files = Set<String>()
        for row in try #require(String(data: manifest, encoding: .utf8)).split(whereSeparator: \.isNewline) {
            let parts = row.split(separator: " ", omittingEmptySubsequences: true)
            #expect(parts.count == 2)
            let name = String(try #require(parts.last))
            files.insert(name)
            let data = try Data(contentsOf: DenyRevokeCorpus.directory.appendingPathComponent(name))
            #expect(DenyRevokeCorpus.digest(data) == String(parts[0]), "\(name) changed")
        }
        #expect(files == ["README.md", "cases.json"])
        let actual = Set(try FileManager.default.contentsOfDirectory(atPath: DenyRevokeCorpus.directory.path))
        #expect(actual == files.union(["SHA256SUMS"]))
    }

    /// Every sample is either replayed below or named as one the phone never sends.
    @Test func everyCaseIsAccountedFor() throws {
        let cases = try DenyRevokeCorpus.cases()
        let singles = DenyRevokeCorpus.singleRevokeCases
        let batches = DenyRevokeCorpus.targetsCasesNotSentByThePhone
        #expect(Set(cases.keys) == singles.union(batches).union(DenyRevokeCorpus.inventoryCases))
        for name in singles {
            let request = try #require(cases[name]?["request"] as? [String: Any], "\(name) has no request")
            #expect(Set(request.keys) == ["module", "id"], "\(name) is not a single-row revoke")
        }
        for name in batches {
            let request = try #require(cases[name]?["request"] as? [String: Any], "\(name) has no request")
            #expect(request["targets"] is [Any] && request["id"] == nil, "\(name) is not a targets batch")
        }
    }

    // MARK: Replies through the production decoder

    @Test(arguments: DenyRevokeCorpus.singleRevokeCases.sorted())
    func singleRevokeRepliesDecodeThroughTheClient(name: String) async throws {
        let sample = try DenyRevokeCorpus.sample(name)
        let request = try #require(sample["request"] as? [String: String])
        let client = DenyRevokeClient()
        await client.answerRevoke(.reply(try DenyRevokeCorpus.envelope(result: try #require(sample["reply"]))))
        let attempt = await client.sendPermissionRevoke(module: try #require(request["module"]),
                                                        id: try #require(request["id"]))
        let expected: PermissionRevokeOutcome = switch name {
        case "revoke-deny-check-declined", "revoke-deny-check-failed", "revoke-id-not-listed-check-declined":
            .refused(code: "operator_confirmation_declined")
        case "revoke-inventory-read-failed": .pending(message: nil)
        case "revoke-id-not-listed": .alreadyGone
        default: .revoked
        }
        #expect(try attempt.result.get() == expected)
        #expect(await client.revokeParams == [request])
    }

    // MARK: The revoke model

    /// Replays each single-row revoke on the Permissions page: the request the
    /// phone sends is exactly the sample's, nothing is sent twice, and the page
    /// says what the reply means.
    @Test(arguments: DenyRevokeCorpus.pageRevokeCases.sorted())
    func singleRevokeCasesReplayThroughThePage(name: String) async throws {
        let sample = try DenyRevokeCorpus.sample(name)
        let request = try #require(sample["request"] as? [String: String])
        let id = try #require(request["id"])
        let client = DenyRevokeClient()
        let model = try await loadedPage(client)
        let shown = try #require(row(id, in: model))

        guard shown.grant.effect == nil || shown.grant.effect == "deny" else {
            // A rule whose effect this build can't read stays listed without Remove,
            // so the phone never sends the unknown-effect samples.
            #expect(!model.canRevoke(shown))
            await model.revoke(shown)
            #expect(await client.revokeParams.isEmpty)
            return
        }

        #expect(model.canRevoke(shown))
        let before = try DenyRevokeCorpus.inventoryBefore()
        try await serve(before, on: client)
        await client.answerRevoke(.reply(try DenyRevokeCorpus.envelope(result: try #require(sample["reply"]))))
        let after: [String: Any]
        if name == "revoke-deny-check-declined" || name == "revoke-deny-check-failed" {
            after = before
        } else if name == "revoke-inventory-read-failed" {
            let guardSample = try DenyRevokeCorpus.sample("guard-confirms-check-required")
            after = try #require(guardSample["inventory_revoke_pending"] as? [String: Any])
        } else {
            after = try DenyRevokeCorpus.inventory(removing: id, version: "removed-\(id)")
        }
        try await serve(after, on: client)
        await model.revoke(shown)

        #expect(await client.revokeParams == [request])
        // The read after a revoke reply never relies on the version held before it.
        let reads = await client.sinceVersions
        switch name {
        case "revoke-deny-check-declined", "revoke-deny-check-failed":
            #expect(model.revokeNotices == [TroubleNote(Self.notRemoved)])
            let kept = try #require(row(id, in: model))
            #expect(model.ruleRemovalStatusLine(for: kept) == nil)
            #expect(model.canRevoke(kept))
        case "revoke-inventory-read-failed":
            #expect(reads.last == .some(nil))
            let kept = try #require(row(id, in: model))
            #expect(model.ruleRemovalStatusLine(for: kept) == "Removal pending. The refusal may still apply.")
            #expect(!model.canRevoke(kept))
        default:
            #expect(reads.last == .some(nil))
            #expect(row(id, in: model) == nil)
            #expect(model.revokeNotices.isEmpty)
        }
    }

    /// A declined or failed device check keeps the rule, says so in the same
    /// words wherever the computer is named, and sends nothing again.
    @Test func declinedDeviceCheckSaysNotRemovedAndSendsNothingAgain() async throws {
        let declined = PermissionRevokeOutcome.refused(code: "operator_confirmation_declined")
        #expect(PermissionsViewModel.notice(for: declined) == Self.notRemoved)
        #expect(PermissionsViewModel.notice(for: declined, module: "plexus", computerName: "Studio") == Self.notRemoved)

        let client = DenyRevokeClient()
        let model = try await loadedPage(client)
        let shown = try #require(row("plxr_deny", in: model))
        let sample = try DenyRevokeCorpus.sample("revoke-deny-check-declined")
        try await serve(try DenyRevokeCorpus.inventoryBefore(), on: client)
        await client.answerRevoke(.reply(try DenyRevokeCorpus.envelope(result: try #require(sample["reply"]))))
        try await serve(try DenyRevokeCorpus.inventoryBefore(), on: client)
        await model.revoke(shown)
        #expect(model.revokeNotices == [TroubleNote(Self.notRemoved)])

        try await serve(try DenyRevokeCorpus.inventoryBefore(), on: client)
        await model.reload()
        #expect(await client.revokeParams == [["module": "plexus", "id": "plxr_deny"]])
        #expect(model.canRevoke(try #require(row("plxr_deny", in: model))))
    }

    /// A removed mail rule stays listed as pending, with the module's own sentence, until an email it
    /// had already started is finished. Only then does the row go away.
    @Test func removedMailRuleStaysPendingUntilItsStartedEmailIsDone() async throws {
        let sample = try #require(try DenyRevokeCorpus.unconfirmedCases()["sequence-local-desktop"])
        func inventory(_ key: String) throws -> [String: Any] { try #require(sample[key] as? [String: Any]) }
        let revoke = try #require(sample["revoke"] as? [String: Any])
        let reply = try #require(revoke["reply"] as? [String: String])
        let id = "email_rule_00000000000000000000000000000001"

        let client = DenyRevokeClient()
        let model = PermissionsFleetViewModel(
            computers: [PermissionsComputer(id: "home", name: "Home", client: client)],
            resolveAgentNames: { _ in [:] }, ruleRemoval: PermissionRuleRemovalCoordinator())
        try await serve(try inventory("inventory_before_revoke"), on: client)
        await model.reload()
        let listed = try #require(row(id, in: model))
        #expect(!listed.grant.revokePending && model.canRevoke(listed))

        await client.answerRevoke(.reply(try DenyRevokeCorpus.envelope(result: reply)))
        try await serve(try inventory("inventory_revoke_pending"), on: client)
        await model.revoke(listed)
        #expect(await client.revokeParams == [try #require(revoke["request"] as? [String: String])])
        #expect(model.revokeNotices == [
            "The rule is removed. Apple Mail may still finish an email or draft that was already handed to it.",
        ])
        let pending = try #require(row(id, in: model))
        #expect(pending.grant.revokePending && !model.canRevoke(pending))

        try await serve(try inventory("inventory_after_confirmation"), on: client)
        await model.reload()
        #expect(row(id, in: model) == nil)
    }

    @Test func aRemovalAnsweredToThePhoneIsPendingWithOnlyAOneLineSentence() throws {
        let cases = try DenyRevokeCorpus.unconfirmedCases()
        for (name, hasSentence) in [("revoke-phone", true), ("invalid-message", false)] {
            let reply = try #require(cases[name]?["reply"] as? [String: String])
            let outcome = try PermissionsReplyParser.revokeOutcome(from: JSONSerialization.data(withJSONObject: reply))
            guard case let .pending(message) = outcome else { Issue.record("\(name): \(outcome)"); continue }
            #expect((message != nil) == hasSentence, "\(name)")
        }
    }

    @Test func missingMailRuleRevokeReplaysAsAlreadyGone() async throws {
        let sequence = try #require(try DenyRevokeCorpus.unconfirmedCases()["sequence-local-desktop"])
        let sample = try #require(sequence["last_revoke"] as? [String: Any])
        let request = try #require(sample["request"] as? [String: String])
        let client = DenyRevokeClient()
        await client.answerRevoke(.reply(try DenyRevokeCorpus.envelope(result: try #require(sample["reply"]))))
        let attempt = await client.sendPermissionRevoke(module: try #require(request["module"]),
                                                        id: try #require(request["id"]))
        #expect(try attempt.result.get() == .alreadyGone)
        #expect(await client.revokeParams == [request])
    }

    /// The guard kept a denial whose earlier removal didn't pass the device check
    /// and confirmed it `check_required`. The row stays listed under the same id,
    /// its pending line clears from a fresh read, and it can be removed again.
    @Test func ruleKeptAsCheckRequiredStaysListedAndCanBeRemovedAgain() async throws {
        let sample = try DenyRevokeCorpus.sample("guard-confirms-check-required")
        let pendingInventory = try #require(sample["inventory_revoke_pending"] as? [String: Any])
        let keptInventory = try #require(sample["inventory_after_confirmation"] as? [String: Any])
        // The kept inventory's version equals the one from before the request.
        let versionBefore = try DenyRevokeCorpus.inventoryBefore()["version"] as? String
        #expect(keptInventory["version"] as? String == versionBefore)

        let client = DenyRevokeClient()
        let model = try await loadedPage(client)
        let reviewed = try #require(row("plxr_deny", in: model))

        // This phone's earlier removal, queued without the check and answered `pending`.
        try await serve(try DenyRevokeCorpus.inventoryBefore(), on: client)
        await client.answerRevoke(.reply(try DenyRevokeCorpus.envelope(result: ["outcome": "pending"])))
        try await serve(pendingInventory, on: client)
        await model.revoke(reviewed)
        let pending = try #require(row("plxr_deny", in: model))
        #expect(pending.grant.revokePending)
        #expect(model.ruleRemovalStatusLine(for: pending) == "Removal pending. The refusal may still apply.")
        #expect(!model.canRevoke(pending))

        // The guard confirms `check_required`.
        try await serve(keptInventory, on: client)
        await model.reload()
        let kept = try #require(row("plxr_deny", in: model))
        #expect(kept.grant.id == "plxr_deny" && kept.grant.effect == "deny" && !kept.grant.revokePending)
        #expect(model.ruleRemovalStatusLine(for: kept) == nil)
        #expect(model.revokeNotices.isEmpty)
        #expect(model.canRevoke(kept))

        // Removing it again sends a new revoke, which now passes the device check.
        let checked = try DenyRevokeCorpus.sample("revoke-deny-phone")
        try await serve(keptInventory, on: client)
        await client.answerRevoke(.reply(try DenyRevokeCorpus.envelope(result: try #require(checked["reply"]))))
        try await serve(try DenyRevokeCorpus.inventory(removing: "plxr_deny", version: "removed"), on: client)
        await model.revoke(kept)
        #expect(await client.revokeParams == [["module": "plexus", "id": "plxr_deny"],
                                              ["module": "plexus", "id": "plxr_deny"]])
        #expect(row("plxr_deny", in: model) == nil)
        #expect(model.revokeNotices.isEmpty)
    }

    /// While the person answers the device check the row keeps its in-progress
    /// line, and a reply lost meanwhile is looked up for as long as Approvals
    /// can wait. A later page reload keeps the shorter lookup.
    @Test func revokeWaitingForTheDeviceCheckKeepsTheRowInProgress() async throws {
        let client = DenyRevokeClient()
        let model = try await loadedPage(client)
        let shown = try #require(row("plxr_deny", in: model))
        let gate = RemovalTestGate()
        try await serve(try DenyRevokeCorpus.inventoryBefore(), on: client)
        await client.holdTheNextRevoke(at: gate)
        await client.answerRevoke(.lost)
        try await serve(try DenyRevokeCorpus.inventoryBefore(), on: client)
        let removal = Task { await model.revoke(shown) }
        await gate.waitForArrival()
        #expect(model.ruleRemovalStatusLine(for: shown) == "Checking whether the rule was removed…")
        #expect(!model.canRevoke(shown))
        await gate.resume()
        await removal.value

        #expect(await client.lookupTimeouts == [.seconds(300)])
        #expect(model.ruleRemovalStatusLine(for: shown) == "Checking whether the rule was removed…")

        try await serve(try DenyRevokeCorpus.inventoryBefore(), on: client)
        await model.reload()
        #expect(await client.lookupTimeouts == [.seconds(300), SettledMutation.lookupTimeout])
        #expect(await client.revokeParams.count == 1)
    }
}
