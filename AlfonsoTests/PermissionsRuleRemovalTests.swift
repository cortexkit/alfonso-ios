import Foundation
import SubcFed
import Testing
@testable import Alfonso

enum RemovalInventoryFixture {
    static func row(id: String = "rule", scope: String = "target_rule") -> [String: Any] {
        ["id": id, "module": "plexus", "holder": ["kind": "any"], "subject_label": "Send mail",
         "scope": scope, "scope_label": "To private-target@example.test", "granted_at_ms": 1_000_000]
    }

    static func list(_ rows: [[String: Any]], version: String = "v", status: String = "ok") throws -> Data {
        let module: [String: Any] = ["module": "plexus", "status": status, "grants": rows]
        return try JSONSerialization.data(withJSONObject: ["result": ["version": version, "modules": [module]]])
    }
}

actor RemovalFixtureClient: ManagementClient {
    enum RevokeReply: Sendable { case pending, lost, refused, notSent, moduleUnreachable }

    nonisolated let computerID: String?

    private(set) var versions: [String?] = []
    private(set) var writes: [String] = []
    private(set) var checkedEffects: [String] = []
    private var inventories: [Data] = []
    private var settlements: [Result<Data, any Error>] = []
    private var reply: RevokeReply = .lost
    private var nextReadGate: RemovalTestGate?
    private var nextDispatchGate: RemovalTestGate?
    private var nextReplyGate: RemovalTestGate?

    init(computerID: String? = nil) { self.computerID = computerID }

    func enqueue(_ list: Data, gate: RemovalTestGate? = nil) {
        inventories.append(list)
        if let gate { nextReadGate = gate }
    }

    func respond(_ reply: RevokeReply, dispatchGate: RemovalTestGate? = nil, replyGate: RemovalTestGate? = nil) {
        self.reply = reply
        nextDispatchGate = dispatchGate
        nextReplyGate = replyGate
    }

    func settle(with result: Result<Data, any Error>) { settlements.append(result) }

    func settledOutcome(ofEffect effect: String, method: String, timeout: Duration) async throws -> Data {
        #expect(method == FedOperation.permissionsRevoke.rawValue)
        checkedEffects.append(effect)
        guard !settlements.isEmpty else { throw FedSettledOutcomeError.timedOut }
        return try settlements.removeFirst().get()
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        #expect(method == FedOperation.permissionsListAll.rawValue)
        versions.append(params["since_version"] as? String)
        guard !inventories.isEmpty else { throw FedFailure.disconnected }
        let data = inventories.removeFirst()
        let gate = nextReadGate
        nextReadGate = nil
        await gate?.pause()
        return try FedManagementClient.decodeReply(body: data, method: method)
    }

    func callTracked(method: String, params: [String: any Sendable],
                     dispatchAllowed: (@Sendable () -> Bool)?) async throws -> ManagementTrackedReply {
        #expect(method == FedOperation.permissionsRevoke.rawValue)
        #expect(Set(params.keys) == ["id", "module"] && params["module"] as? String == "plexus")
        let id = try #require(params["id"] as? String)
        let dispatchGate = nextDispatchGate
        nextDispatchGate = nil
        await dispatchGate?.pause()
        guard dispatchAllowed?() != false else { throw UndispatchedCallError(ManagementDispatchVeto()) }
        let replyGate = nextReplyGate
        let outcome = reply
        nextReplyGate = nil
        if outcome != .notSent { writes.append(id) }
        let lostEffect = "lost-effect-\(writes.count)"
        await replyGate?.pause()
        switch outcome {
        case .pending: return .init(body: Data(#"{"outcome":"pending"}"#.utf8), effect: "effect")
        case .lost: throw ManagementTrackedCallError(effect: lostEffect, underlying: FedFailure.disconnected)
        case .refused: return .init(body: Data(#"{"outcome":"refused"}"#.utf8), effect: "effect")
        case .notSent: throw UndispatchedCallError(FedFailure.disconnected)
        case .moduleUnreachable: return .init(body: Data(#"{"outcome":"module_unreachable"}"#.utf8), effect: "effect")
        }
    }
}

actor RemovalTestGate {
    private var arrival: CheckedContinuation<Void, Never>?
    private var suspension: CheckedContinuation<Void, Never>?
    private var arrived = false

    func pause() async {
        await withCheckedContinuation { suspension = $0; arrived = true; arrival?.resume(); arrival = nil }
    }

    func waitForArrival() async {
        if !arrived { await withCheckedContinuation { arrival = $0 } }
    }

    func resume() { suspension?.resume(); suspension = nil }
}

@MainActor
struct PermissionsRuleRemovalTests {
    private let fixture = RemovalInventoryFixture.self

    private func reviewedRule(on client: RemovalFixtureClient, row: [String: Any]) async throws -> PermissionGrant {
        await client.enqueue(try fixture.list([row]))
        let reply = try await client.permissionsListAll()
        guard case let .inventory(_, modules, _) = reply else { throw ManagementCallError(message: "fixture needs a full list") }
        return try #require(modules.first?.grants.first)
    }

    @Test(arguments: ["changed", "duplicate", "wrong-module", "bad-effect", "bad-pending", "empty-pending",
                      "bad-card", "revocation-pending", "unknown-effect", "missing"])
    func unsafeFreshRulesMakeNoWrites(scenario: String) async throws {
        let client = RemovalFixtureClient()
        let computer = PermissionsComputer(id: "home", name: "Home", client: client)
        let coordinator = PermissionRuleRemovalCoordinator()
        let original = fixture.row()
        let reviewed = try await reviewedRule(on: client, row: original)
        var row = original
        switch scenario {
        case "changed": row["scope_label"] = "To another address"
        case "wrong-module": row["module"] = "cerebellum"
        case "bad-effect": row["effect"] = ["deny"]
        case "bad-pending": row["revoke_pending"] = true
        case "empty-pending": row["revoke_pending"] = [:] as [String: Any]
        case "bad-card": row["card_ref"] = 42
        case "revocation-pending": row["revoke_pending"] = ["requested_at_ms": 2]
        case "unknown-effect": row["effect"] = "future"
        default: break
        }
        let rows = scenario == "duplicate" ? [original, original] : scenario == "missing" ? [] : [row]
        await client.enqueue(try fixture.list(rows, version: "fresh"))
        let removal = await coordinator.remove(reviewed, on: computer)
        if case .attempt = removal { Issue.record("An unsafe rule reached the mutation path") }
        #expect(await client.writes.isEmpty)
        #expect(await client.versions == [nil, nil])
        #expect(!coordinator.isPending(computerID: computer.id, ruleID: reviewed.id))
    }

    @Test func unknownEffectIsVisibleWithoutAllowingRemoval() async throws {
        let client = RemovalFixtureClient()
        let coordinator = PermissionRuleRemovalCoordinator()
        let computer = PermissionsComputer(id: "home", name: "Home", client: client)
        let model = PermissionsFleetViewModel(computers: [computer], resolveAgentNames: { _ in [:] }, ruleRemoval: coordinator)
        var row = fixture.row()
        row["effect"] = "future"
        row["group"] = "danger"
        await client.enqueue(try fixture.list([row]))
        await model.reload()
        let shown = try #require(model.sections.first?.grants.first)
        let presentation = model.rowPresentation(shown, now: Date())
        #expect(shown.grant.effect == "future" && !shown.grant.grantsAccess)
        #expect(!presentation.broad && !presentation.canRevoke)
        #expect(presentation.details.contains("This app can't tell what this allows"))
        await model.revoke(shown)
        #expect(await client.writes.isEmpty)
    }

    @Test func changedDuringConfirmationCannotDispatchEvenIfAnotherComputerStillShowsTheOldRule() async throws {
        let client = RemovalFixtureClient(), other = RemovalFixtureClient()
        let model = PermissionsFleetViewModel(computers: [.init(id: "home", name: "Home", client: client),
            .init(id: "studio", name: "Studio", client: other)], resolveAgentNames: { _ in [:] },
            ruleRemoval: PermissionRuleRemovalCoordinator())
        let original = fixture.row()
        await client.enqueue(try fixture.list([original]))
        await other.enqueue(try fixture.list([original]))
        await model.reload()
        let reviewed = try #require(model.sections.flatMap(\.grants).first { $0.computerID == "home" })
        #expect(model.canRevoke(reviewed))

        var updated = original
        updated["card_ref"] = "a different card"
        await client.enqueue(try fixture.list([updated], version: "changed"))
        await other.enqueue(try fixture.list([original]))
        await model.reload()
        await model.revoke(reviewed)
        #expect(model.revokeNotices == ["This rule changed. Review it again."])
        #expect(await client.writes.isEmpty)
        #expect(await other.writes.isEmpty)
    }

    @Test func refreshCanVetoTheWriteAfterPreflightRead() async throws {
        let client = RemovalFixtureClient()
        let model = PermissionsFleetViewModel(computers: [.init(id: "home", name: "Home", client: client)],
            resolveAgentNames: { _ in [:] }, ruleRemoval: PermissionRuleRemovalCoordinator())
        let original = fixture.row()
        await client.enqueue(try fixture.list([original]))
        await model.reload()
        let reviewed = try #require(model.sections.first?.grants.first)

        let dispatch = RemovalTestGate()
        await client.enqueue(try fixture.list([original]))
        await client.respond(.pending, dispatchGate: dispatch)
        let removal = Task { await model.revoke(reviewed) }
        await dispatch.waitForArrival()
        var updated = original
        updated["scope_label"] = "A wider target"
        await client.enqueue(try fixture.list([updated], version: "changed"))
        await model.reload()
        await dispatch.resume()
        await removal.value

        #expect(await client.writes.isEmpty)
        #expect(await client.versions == [nil, nil, "v"])
        #expect(model.revokeNotices == ["This rule changed. Review it again."])
    }

    @Test(arguments: [false, true])
    func pendingSurvivesReopenAndOnlyPostAttemptReadbackFromThatComputerCanReleaseIt(markPending: Bool) async throws {
        let client = RemovalFixtureClient(), other = RemovalFixtureClient()
        let coordinator = PermissionRuleRemovalCoordinator()
        let home = PermissionsComputer(id: "home", name: "Home", client: client)
        let studio = PermissionsComputer(id: "studio", name: "Studio", client: other)
        let original = fixture.row()
        let unrelated = fixture.row(id: "other-rule", scope: "action_rule")
        let oldList = try fixture.list([original, unrelated])
        let empty = try fixture.list([])
        let reviewed = try await reviewedRule(on: client, row: original)
        let replyGate = RemovalTestGate()
        await client.respond(.lost, replyGate: replyGate)
        await client.enqueue(oldList)
        let removing = Task { await coordinator.remove(reviewed, on: home) }
        await replyGate.waitForArrival()
        if case .alreadyPending = await coordinator.remove(reviewed, on: home) {} else { Issue.record("A write was already in flight") }
        #expect(await client.writes == [reviewed.id])

        // A read begun before the write returned is not evidence that it applied.
        let readGate = RemovalTestGate()
        await client.enqueue(empty, gate: readGate)
        let earlyRead = Task { try await coordinator.readInventory(on: home) }
        await readGate.waitForArrival()
        await replyGate.resume()
        guard case let .attempt(_, receipt) = await removing.value else {
            await readGate.resume()
            _ = try await earlyRead.value
            Issue.record("Expected one attempt")
            return
        }
        await readGate.resume()
        _ = try await earlyRead.value
        coordinator.recordSettlement(.unknown(FedSettledOutcomeError.timedOut), for: receipt)

        await other.enqueue(empty)
        _ = try await coordinator.readInventory(on: studio)
        await client.enqueue(try fixture.list([], status: "unreachable"))
        _ = try await coordinator.readInventory(on: home)
        await client.enqueue(try fixture.list([original, original]))
        _ = try await coordinator.readInventory(on: home)
        await client.enqueue(oldList)
        _ = try await coordinator.readInventory(on: home, sinceVersion: "v")
        #expect(await client.versions.allSatisfy { $0 == nil })

        let reopened = PermissionsFleetViewModel(computers: [home, studio], resolveAgentNames: { _ in [:] }, ruleRemoval: coordinator)
        await client.enqueue(oldList)
        await other.enqueue(oldList)
        await reopened.reload()
        let rows = reopened.sections.flatMap(\.grants)
        let pending = try #require(rows.first { $0.computerID == home.id && $0.grant.id == reviewed.id })
        let sameID = try #require(rows.first { $0.computerID == studio.id && $0.grant.id == reviewed.id })
        let anotherRule = try #require(rows.first { $0.computerID == home.id && $0.grant.id == "other-rule" })
        #expect(!reopened.canRevoke(pending))
        #expect(reopened.canRevoke(sameID) && reopened.canRevoke(anotherRule))
        #expect(reopened.rowPresentation(pending, now: Date()).rulePendingLine == "Checking whether the rule was removed…")
        await reopened.revoke(pending)
        if case .alreadyPending = await coordinator.remove(reviewed, on: home) {} else { Issue.record("Shared lock did not survive") }
        #expect(await client.writes == [reviewed.id])
        #expect(await other.writes.isEmpty)

        var flagged = original
        flagged["revoke_pending"] = ["requested_at_ms": 2]
        await client.enqueue(markPending ? try fixture.list([flagged]) : empty)
        await other.enqueue(oldList)
        await reopened.reload()
        #expect(!coordinator.isPending(computerID: home.id, ruleID: reviewed.id))
        if markPending {
            let current = try #require(reopened.sections.flatMap(\.grants).first { $0.id == pending.id })
            #expect(reopened.rowPresentation(current, now: Date()).rulePendingLine == "Removal pending. Access may still be allowed.")
            #expect(!reopened.canRevoke(current))
            await reopened.revoke(current)
        } else {
            #expect(!reopened.sections.flatMap(\.grants).contains { $0.id == pending.id })
        }
        #expect(await client.writes == [reviewed.id])
        #expect(await client.checkedEffects.isEmpty)
    }

    @Test(arguments: [RemovalFixtureClient.RevokeReply.refused, .notSent])
    func definiteNonApplicationReleasesTheRuleWithoutResending(reply: RemovalFixtureClient.RevokeReply) async throws {
        let client = RemovalFixtureClient()
        let coordinator = PermissionRuleRemovalCoordinator()
        let home = PermissionsComputer(id: "home", name: "Home", client: client)
        let original = fixture.row()
        let reviewed = try await reviewedRule(on: client, row: original)
        await client.enqueue(try fixture.list([original]))
        await client.respond(reply)
        guard case .attempt = await coordinator.remove(reviewed, on: home) else {
            Issue.record("Expected one attempt")
            return
        }
        #expect(!coordinator.isPending(computerID: home.id, ruleID: reviewed.id))
        #expect(await client.writes.count == (reply == .refused ? 1 : 0))
    }

    @Test func standaloneReloadRechecksTheExactLostEffectAcrossReopenWithoutResending() async throws {
        let client = RemovalFixtureClient()
        let coordinator = PermissionRuleRemovalCoordinator()
        let original = fixture.row()
        let list = try fixture.list([original])
        let model = PermissionsViewModel(client: client, computerID: "home", ruleRemoval: coordinator,
                                         resolveAgentNames: { _ in [:] })
        await client.enqueue(list)
        await model.reload()
        let reviewed = try #require(model.sections.first?.grants.first)
        await client.enqueue(list)
        await client.enqueue(list)
        await client.respond(.lost)
        await client.settle(with: .failure(FedSettledOutcomeError.timedOut))
        await model.revoke(reviewed)
        #expect(await client.checkedEffects == ["lost-effect-1"])
        #expect(!model.canRemoveRule(reviewed))

        await client.enqueue(list)
        await client.settle(with: .failure(FedSettledOutcomeError.timedOut))
        await model.reload()
        await model.revoke(reviewed)
        #expect(!model.canRemoveRule(reviewed))
        #expect(await client.checkedEffects == ["lost-effect-1", "lost-effect-1"])
        #expect(await client.writes == [reviewed.id])

        let reopened = PermissionsViewModel(client: client, computerID: "home", ruleRemoval: coordinator,
                                            resolveAgentNames: { _ in [:] })
        await client.settle(with: .failure(FedSettledOutcomeError.unknownEffect))
        await client.enqueue(list)
        await reopened.reload()
        let current = try #require(reopened.sections.first?.grants.first)
        #expect(reopened.canRemoveRule(current))
        #expect(await client.checkedEffects == ["lost-effect-1", "lost-effect-1", "lost-effect-1"])
        #expect(await client.writes == [reviewed.id])

        await client.respond(.refused)
        await client.enqueue(list)
        await client.enqueue(list)
        await reopened.revoke(current)
        #expect(await client.writes == [reviewed.id, reviewed.id])
    }

    @Test func externalTerminalSettlementRequiresANewCompleteReadFromTheExactSource() async throws {
        let client = RemovalFixtureClient(computerID: "home")
        let otherClient = RemovalFixtureClient(computerID: "studio")
        let coordinator = PermissionRuleRemovalCoordinator()
        let home = PermissionsComputer(id: "home", name: "Home", client: client)
        let wrongSource = PermissionsComputer(id: home.id, name: home.name, client: otherClient)
        let original = fixture.row()
        let list = try fixture.list([original])
        let reviewed = try await reviewedRule(on: client, row: original)
        await client.enqueue(list)
        guard case let .attempt(_, receipt) = await coordinator.remove(reviewed, on: home) else {
            Issue.record("Expected one removal attempt")
            return
        }
        #expect(coordinator.statusLine(for: reviewed, computerID: home.id) == "Checking whether the rule was removed…")

        let readGate = RemovalTestGate()
        await client.enqueue(list, gate: readGate)
        let earlyRead = Task { try await coordinator.readInventory(on: home) }
        await readGate.waitForArrival()
        coordinator.recordSettlement(.indeterminate(FedSettledOutcomeError.unknownEffect), for: receipt)
        #expect(coordinator.statusLine(for: reviewed, computerID: home.id) == "Couldn’t confirm the removal.")
        await readGate.resume()
        _ = try await earlyRead.value
        #expect(coordinator.isPending(computerID: home.id, ruleID: reviewed.id))

        await otherClient.enqueue(list)
        _ = try await coordinator.readInventory(on: wrongSource)

        let duplicateList = try fixture.list([original, original])
        let olderReadGate = RemovalTestGate()
        await client.enqueue(list, gate: olderReadGate)
        let olderRead = Task { try await coordinator.readInventory(on: home) }
        await olderReadGate.waitForArrival()
        await client.enqueue(duplicateList)
        let newerReply = try? await coordinator.readInventory(on: home)
        await olderReadGate.resume()
        _ = try await olderRead.value
        #expect(newerReply != nil)
        #expect(coordinator.isPending(computerID: home.id, ruleID: reviewed.id))
        #expect(await client.checkedEffects.isEmpty)
        #expect(await client.writes == [reviewed.id])
        #expect(await otherClient.writes.isEmpty)

        await client.enqueue(list)
        _ = try await coordinator.readInventory(on: home)
        #expect(!coordinator.isPending(computerID: home.id, ruleID: reviewed.id))
        #expect(coordinator.statusLine(for: reviewed, computerID: home.id) == nil)
    }

    @Test(arguments: [RemovalFixtureClient.RevokeReply.pending, .moduleUnreachable])
    func terminalReplyReleasesUnchangedRuleAfterCompleteRead(reply: RemovalFixtureClient.RevokeReply) async throws {
        let client = RemovalFixtureClient()
        let coordinator = PermissionRuleRemovalCoordinator()
        let home = PermissionsComputer(id: "home", name: "Home", client: client)
        let original = fixture.row()
        let reviewed = try await reviewedRule(on: client, row: original)
        let list = try fixture.list([original])
        await client.enqueue(list)
        await client.respond(reply)
        guard case .attempt = await coordinator.remove(reviewed, on: home) else {
            Issue.record("Expected one removal attempt")
            return
        }
        #expect(coordinator.isPending(computerID: home.id, ruleID: reviewed.id))
        await client.enqueue(list)
        _ = try await coordinator.readInventory(on: home)
        #expect(!coordinator.isPending(computerID: home.id, ruleID: reviewed.id))
        #expect(await client.checkedEffects.isEmpty)
        #expect(await client.writes == [reviewed.id])
    }

    @Test(arguments: ["email_send", "target_rule"], ["same", "marked", "unreachable", "gone"])
    func aFreshInventorySettlesPendingEvenWhenTheRuleIsUnchanged(scope: String, first: String) async throws {
        let client = RemovalFixtureClient(computerID: "home")
        let model = PermissionsViewModel(client: client, resolveAgentNames: { _ in [:] })
        var row = fixture.row(scope: scope)
        row["effect"] = "deny"
        let original = try fixture.list([row])
        await client.enqueue(original)
        await model.reload()
        let grant = try #require(model.sections.first?.grants.first)
        // Removing a Plexus rule or an email rule reads the inventory again first.
        await client.enqueue(original)
        await client.respond(.pending)
        switch first {
        case "marked":
            row["revoke_pending"] = ["requested_at_ms": 1_000_100]
            await client.enqueue(try fixture.list([row], version: "marked"))
        case "unreachable": await client.enqueue(try fixture.list([], version: "partial", status: "unreachable"))
        case "gone": await client.enqueue(try fixture.list([], version: "gone"))
        default: await client.enqueue(original)
        }
        await model.revoke(grant)
        let versions = await client.versions
        #expect(versions == Array(repeating: nil, count: 3))
        if first == "marked" || first == "unreachable" {
            #expect(!model.revokeNotices.isEmpty || model.sections.first?.grants.first?.revokePending == true)
            await client.enqueue(original)
            await model.reload()
        }
        #expect(model.revokeNotices.isEmpty)
        #expect(model.sections.flatMap(\.grants) == (first == "gone" ? [] : [grant]))
        if first != "gone" {
            #expect(model.canRevoke)
            if grant.isPlexusRule { #expect(model.canRemoveRule(grant)) }
        }
        #expect(await client.writes == [grant.id])
    }

    @Test func anEarlierReadCannotClearANewerPendingRevoke() async throws {
        let client = RemovalFixtureClient(computerID: "home")
        let model = PermissionsViewModel(client: client, resolveAgentNames: { _ in [:] })
        let original = try fixture.list([fixture.row(scope: "email_send")])
        await client.enqueue(original)
        await model.reload()
        let grant = try #require(model.sections.first?.grants.first)
        let gate = RemovalTestGate()
        await client.enqueue(original, gate: gate)
        let earlier = Task { await model.reload() }
        await gate.waitForArrival()
        await client.respond(.pending)
        await client.enqueue(original)
        await client.enqueue(try fixture.list([], version: "partial", status: "unreachable"))
        let removal = Task { await model.revoke(grant) }
        do {
            try await readTestProgress { model.revokeNotice != nil }
        } catch {
            await gate.resume()
            throw error
        }
        await gate.resume()
        await earlier.value
        await removal.value
        #expect(model.revokeNotice != nil)
        #expect(await client.versions == [nil, "v", nil, nil])
        await client.enqueue(original)
        await model.reload()
        #expect(model.revokeNotice == nil)
        #expect(model.sections.first?.grants.first == grant)
        #expect(await client.writes == [grant.id])
    }

    @Test func pendingReplyHasFeedbackWhenPlexusIsUnreachableAndClearsAfterCompleteRead() async throws {
        let client = RemovalFixtureClient()
        let coordinator = PermissionRuleRemovalCoordinator()
        let home = PermissionsComputer(id: "home", name: "Home", client: client)
        let model = PermissionsFleetViewModel(computers: [home], resolveAgentNames: { _ in [:] }, ruleRemoval: coordinator)
        let original = fixture.row()
        let list = try fixture.list([original])
        await client.enqueue(list)
        await model.reload()
        let reviewed = try #require(model.sections.first?.grants.first)
        await client.enqueue(list)
        await client.enqueue(try fixture.list([], status: "unreachable"))
        await client.respond(.pending)
        await model.revoke(reviewed)
        #expect(model.revokeNotices == ["Removal pending. Access may still be allowed."])
        #expect(await client.writes == [reviewed.grant.id])

        await client.enqueue(list)
        await model.reload()
        #expect(model.revokeNotices.isEmpty)
        let current = try #require(model.sections.first?.grants.first)
        #expect(model.canRevoke(current))
        #expect(await client.writes == [reviewed.grant.id])
    }

    @Test func preflightLockDoesNotClaimRemovalIsPending() async throws {
        let client = RemovalFixtureClient()
        let home = PermissionsComputer(id: "home", name: "Home", client: client)
        let model = PermissionsFleetViewModel(computers: [home], resolveAgentNames: { _ in [:] },
                                              ruleRemoval: PermissionRuleRemovalCoordinator())
        let list = try fixture.list([fixture.row()])
        await client.enqueue(list)
        await model.reload()
        let reviewed = try #require(model.sections.first?.grants.first)

        let preflight = RemovalTestGate()
        await client.enqueue(list, gate: preflight)
        await client.enqueue(list)
        await client.respond(.refused)
        let removal = Task { await model.revoke(reviewed) }
        await preflight.waitForArrival()
        let presentation = model.rowPresentation(reviewed, now: Date())
        #expect(!presentation.canRevoke)
        #expect(presentation.rulePendingLine != "Removal pending. Access may still be allowed.")
        #expect(await client.writes.isEmpty)
        await preflight.resume()
        await removal.value
        #expect(await client.writes == [reviewed.grant.id])
    }

    @Test(arguments: [false, true])
    func retirementFencesPreflightAndTheFinalTransportCheck(insideTransport: Bool) async throws {
        let client = RemovalFixtureClient()
        let coordinator = PermissionRuleRemovalCoordinator()
        let home = PermissionsComputer(id: "home", name: "Home", client: client)
        let model = PermissionsFleetViewModel(computers: [home], resolveAgentNames: { _ in [:] }, ruleRemoval: coordinator)
        let list = try fixture.list([fixture.row()])
        await client.enqueue(list)
        await model.reload()
        let reviewed = try #require(model.sections.first?.grants.first)
        #expect(!coordinator.isRetired && model.canRevoke(reviewed))

        let gate = RemovalTestGate()
        await client.enqueue(list, gate: insideTransport ? nil : gate)
        await client.respond(.pending, dispatchGate: insideTransport ? gate : nil)
        let removal = Task { await model.revoke(reviewed) }
        await gate.waitForArrival()
        #expect(coordinator.isPending(computerID: home.id, ruleID: reviewed.grant.id))
        #expect(await client.writes.isEmpty)
        coordinator.retire()
        await gate.resume()
        await removal.value

        #expect(coordinator.isRetired)
        #expect(!coordinator.isPending(computerID: home.id, ruleID: reviewed.grant.id))
        #expect(coordinator.statusLine(for: reviewed.grant, computerID: home.id) == nil)
        #expect(!model.canRevoke(reviewed))
        await client.enqueue(list)
        await model.reload()
        await model.revoke(reviewed)
        await #expect(throws: ManagementCallError.self) { _ = try await coordinator.readInventory(on: home) }
        #expect(model.revokeNotices.isEmpty)
        #expect(await client.versions == [nil, nil])
        #expect(await client.writes.isEmpty)
    }

    @Test func retiredRemovalIgnoresTheReplyToAnAlreadyWrittenRequest() async throws {
        let client = RemovalFixtureClient()
        let coordinator = PermissionRuleRemovalCoordinator()
        let home = PermissionsComputer(id: "home", name: "Home", client: client)
        let model = PermissionsFleetViewModel(computers: [home], resolveAgentNames: { _ in [:] }, ruleRemoval: coordinator)
        let list = try fixture.list([fixture.row()])
        await client.enqueue(list)
        await model.reload()
        let reviewed = try #require(model.sections.first?.grants.first)
        let replyGate = RemovalTestGate()
        await client.enqueue(list)
        await client.respond(.lost, replyGate: replyGate)
        let removal = Task { await model.revoke(reviewed) }
        await replyGate.waitForArrival()
        #expect(await client.writes == [reviewed.grant.id])
        #expect(coordinator.statusLine(for: reviewed.grant, computerID: home.id) == "Checking whether the rule was removed…")
        coordinator.retire()
        await replyGate.resume()
        await removal.value

        #expect(!coordinator.isPending(computerID: home.id, ruleID: reviewed.grant.id))
        #expect(coordinator.statusLine(for: reviewed.grant, computerID: home.id) == nil)
        #expect(model.revokeNotices.isEmpty)
        #expect(await client.versions == [nil, nil])
        #expect(await client.checkedEffects.isEmpty)
        #expect(await client.writes == [reviewed.grant.id])
    }
}
