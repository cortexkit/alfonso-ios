import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor
struct ConnectionsRemovalTests {
    private let fixture = ConnectionsFixture.self

    private func inventory(_ rows: [[String: Any]]) throws -> Data {
        try FedManagementClient.decodeReply(body: RemovalInventoryFixture.list(rows), method: FedOperation.permissionsListAll.rawValue)
    }

    private func pair(_ holder: String) -> (rule: [String: Any], grant: [String: Any]) {
        var grant = RemovalInventoryFixture.row()
        grant["scope_label"] = "Different label from the rules list"
        grant["effect"] = "deny"
        let identities: [String: String] = switch holder {
        case "agent": ["kind": "agent", "agent_id": "same-agent"]
        case "module": ["kind": "module", "module_id": "same-module"]
        case "paired": ["kind": "paired", "label": "Source label"]
        default: ["kind": "any_local"]
        }
        grant["holder"] = holder == "any_local" ? ["kind": "any"] : identities
        return (fixture.rule(holder: identities), grant)
    }

    @Test(arguments: ["agent", "any_local", "module", "paired"])
    func coherentJoinUsesSharedRemovalDespiteDifferentLabels(holder: String) async throws {
        let client = ConnectionsFixtureClient()
        let (rule, grant) = pair(holder)
        await client.respond(.policiesList, .body(fixture.policies(rules: [rule], omitted: true)))
        await client.respond(.permissionsListAll, .body(try inventory([grant])))
        await client.respond(.auditList, .offline)
        await client.respond(.permissionsRevoke, .body(fixture.data(["outcome": "pending"])))
        let model = try await fixture.open(client)
        try await readTestProgress { model.inventory.value != nil && model.operations.contains(.permissionsRevoke) && model.recent.problem == .failed }
        let page = try #require(model.presentation)
        let listed = try #require(model.policies.value?.rules.first)
        #expect(model.canSet("send", in: page))
        let draft = try #require(model.openRuleDraft(page))
        model.chooseWho(.anyLocal, in: draft)
        #expect(model.canAdd(in: draft))
        guard case .available(let review) = model.removal(of: listed, in: page) else {
            Issue.record("Expected a coherent join for \(holder)")
            return
        }
        #expect(review.title == "Remove this refusal?")
        #expect(review.message == "Removing this refusal on Home may allow this action. The other settings and rules still apply.")
        #expect(review.button == "Remove")
        #expect(review.grant.grantedAtMs == 1_000_000)
        let readback = ConnectionLatch()
        defer { Task { await readback.release() } }
        await client.enqueue(.permissionsListAll, .body(try inventory([grant])))
        var marked = grant
        marked["revoke_pending"] = ["requested_at_ms": 1_000_100]
        await client.enqueue(.permissionsListAll, .body(try inventory([marked])), gate: readback)
        #expect(model.confirmRemoval(review))
        #expect(!model.confirmRemoval(review))
        try await readTestProgress { model.feedback == .removalPending(review.grant) }
        let write = try #require(await client.writes.first)
        #expect(await client.writes.count == 1)
        #expect(write.method == FedOperation.permissionsRevoke.rawValue)
        #expect(write.params["id"] as? String == "rule")
        #expect(write.params["module"] as? String == "plexus")
        #expect(model.removals.isPending(computerID: "home", ruleID: "rule"))
        // The rule and its grant refresh independently. Let the rule arrive
        // first and check that it cannot authorize another removal by itself.
        try await readTestProgress { model.policies.value?.rules.first == listed }
        #expect(model.inventory.value == nil)
        #expect(!model.confirmRemoval(review))
        await readback.release()
        try await readTestProgress { model.inventory.value?.first?.revokePending == true }
        #expect(!model.removals.isPending(computerID: "home", ruleID: "rule"))
        #expect(model.removal(of: listed, in: page).reason == "Removal pending. The refusal may still apply.")
        await client.respond(.permissionsListAll, .body(try inventory([])))
        await client.respond(.policiesList, .body(fixture.policies()))
        model.refresh()
        try await readTestProgress { model.inventory.value?.isEmpty == true && model.policies.value?.rules.isEmpty == true }
        #expect(model.feedback == nil)
        #expect(await client.writes.count == 1)
        model.close()
    }

    @Test func aPendingRemovalKeepsItsServiceNoticeAfterTheRowReloads() async throws {
        let client = ConnectionsFixtureClient()
        let (rule, grant) = pair("agent")
        await client.respond(.policiesList, .body(fixture.policies(rules: [rule])))
        await client.respond(.permissionsListAll, .body(try inventory([grant])))
        let message = "The rule is removed. Work that was already started may still finish."
        await client.respond(.permissionsRevoke, .body(fixture.data(["outcome": "pending", "message": message])))
        let model = try await fixture.open(client)
        try await readTestProgress { model.inventory.value != nil && model.operations.contains(.permissionsRevoke) }
        let page = try #require(model.presentation)
        let listed = try #require(model.policies.value?.rules.first)
        guard case .available(let review) = model.removal(of: listed, in: page) else {
            Issue.record("Expected the rule to be removable")
            return
        }
        var marked = grant
        marked["revoke_pending"] = ["requested_at_ms": 1_000_100]
        await client.enqueue(.permissionsListAll, .body(try inventory([grant])))
        await client.respond(.permissionsListAll, .body(try inventory([marked])))
        #expect(model.confirmRemoval(review))
        // The rule and its grant refresh independently, so wait for both.
        try await readTestProgress {
            model.inventory.value?.first?.revokePending == true && model.policies.value?.rules.first == listed
                && model.feedback != nil
        }
        let feedback = try #require(model.feedback)
        #expect(ConnectionPageCopy.feedback(feedback, operation: .permissionsRevoke, computer: "Home")?.line == message)
        #expect(model.removal(of: listed, in: page).reason?.text == message)
        #expect(!model.removals.isPending(computerID: "home", ruleID: "rule"))
        #expect(await client.writes.count == 1)
        model.close()
    }

    @Test(arguments: ["holder", "scope", "effect", "card", "duplicate", "missing", "failed"])
    func unverifiableJoinDisablesOnlyRemovalAndSendsNothing(scenario: String) async throws {
        let client = ConnectionsFixtureClient()
        let (rule, original) = pair("agent")
        var grant = original
        switch scenario {
        case "holder": grant["holder"] = ["kind": "agent", "agent_id": "different"]
        case "scope": grant["scope"] = "action_rule"
        case "effect": grant.removeValue(forKey: "effect")
        case "card": grant["card_ref"] = "different"
        default: break
        }
        let grants = scenario == "duplicate" ? [grant, grant] : scenario == "missing" ? [] : [grant]
        await client.respond(.policiesList, .body(fixture.policies(rules: [rule])))
        await client.respond(.permissionsListAll, scenario == "failed" ? .offline : .body(try inventory(grants)))
        let model = try await fixture.open(client)
        try await readTestProgress {
            if case .loading = model.inventory { return false }
            return model.operations.contains(.permissionsRevoke)
        }
        let page = try #require(model.presentation)
        let listed = try #require(model.policies.value?.rules.first)
        #expect(model.removal(of: listed, in: page).reason == "Can't verify this rule for removal.")
        #expect(model.canSet("send", in: page))
        let draft = try #require(model.openRuleDraft(page))
        model.chooseWho(.anyLocal, in: draft)
        #expect(model.canAdd(in: draft))
        #expect(await client.writes.isEmpty)
        model.close()
    }

    @Test func preflightPendingRemovesTheSwipeActionWithoutWriting() async throws {
        let client = ConnectionsFixtureClient()
        let (rule, grant) = pair("any_local")
        await client.respond(.policiesList, .body(fixture.policies(rules: [rule])))
        await client.respond(.permissionsListAll, .body(try inventory([grant])))
        let model = try await fixture.open(client)
        defer { model.close() }
        try await readTestProgress { model.inventory.value != nil }
        let page = try #require(model.presentation)
        let listed = try #require(model.policies.value?.rules.first)
        guard case .available(let review) = model.removal(of: listed, in: page) else { Issue.record("Not joined"); return }
        var marked = grant
        marked["revoke_pending"] = ["requested_at_ms": 1_000_100]
        await client.respond(.permissionsListAll, .body(try inventory([marked])))
        // Cover the opposite order: the grant says pending before the list
        // has confirmed that it still names the rule on the screen.
        let policyRead = ConnectionLatch()
        defer { Task { await policyRead.release() } }
        let reply = fixture.policies(rules: [rule])
        await client.enqueue(.policiesList, .body(reply)) // Preflight.
        await client.enqueue(.policiesList, .body(reply), gate: policyRead)
        try #require(model.confirmRemoval(review))
        try await readTestProgress {
            model.feedback == .removalPending(review.grant) && model.inventory.value?.first?.revokePending == true
        }
        #expect(model.policies.value == nil)
        #expect(!model.confirmRemoval(review))
        #expect(await client.writes.isEmpty)
        await policyRead.release()
        try await readTestProgress { model.policies.value?.rules.first == listed }
        #expect(model.removal(of: listed, in: page).reason == "Removal pending. The refusal may still apply.")
        #expect(!model.confirmRemoval(review))
        #expect(await client.writes.isEmpty)
    }

    @Test func aGrantChangeAfterThePreflightCancelsTheQueuedRemoval() async throws {
        let client = ConnectionsFixtureClient()
        let (rule, grant) = pair("any_local")
        await client.respond(.policiesList, .body(fixture.policies(rules: [rule])))
        await client.respond(.permissionsListAll, .body(try inventory([grant])))
        let model = try await fixture.open(client)
        defer { model.close() }
        try await readTestProgress { model.inventory.value != nil }
        let page = try #require(model.presentation)
        let listed = try #require(model.policies.value?.rules.first)
        guard case .available(let review) = model.removal(of: listed, in: page) else { Issue.record("Not joined"); return }
        let hold = ConnectionLatch()
        await client.holdDispatch(hold)
        defer { Task { await hold.release() } }
        try #require(model.confirmRemoval(review))
        try await readTestProgress { await client.dispatchAttempts == 1 }
        var changed = grant
        changed["scope_label"] = "Changed scope"
        await client.respond(.permissionsListAll, .body(try inventory([changed])))
        model.refresh()
        try await readTestProgress { model.inventory.value?.first?.scopeLabel == "Changed scope" }
        await hold.release()
        try await readTestProgress { await client.completedDispatchAttempts == 1 }
        #expect(await client.writes.isEmpty)
    }

    @Test func addingARuleRefreshesItsPermissionOnTheSameVisit() async throws {
        let client = ConnectionsFixtureClient()
        let model = try await fixture.open(client)
        defer { model.close() }
        try await readTestProgress { model.inventory.value?.isEmpty == true }
        let page = try #require(model.presentation)
        let draft = try #require(model.openRuleDraft(page))
        model.chooseWho(.anyLocal, in: draft)
        model.chooseRuleEffect(.deny, in: draft)
        model.updateRuleInput("Case@Example.test", in: draft)
        let add = try #require(model.ruleDecision(in: draft))
        let (rule, grant) = pair("any_local")
        await client.respond(.policiesList, .body(fixture.policies(rules: [rule])))
        await client.respond(.permissionsListAll, .body(try inventory([grant])))
        await client.respond(.rulesAdd, .body(fixture.data(["outcome": "added", "rule_id": "rule"])))
        try #require(model.submit(add))
        try await readTestProgress { model.feedback == .saved && model.inventory.value != nil }
        let listed = try #require(model.policies.value?.rules.first)
        guard case .available = model.removal(of: listed, in: page) else { Issue.record("The new rule could not be verified"); return }
        #expect(await client.writes.map(\.method) == [FedOperation.rulesAdd.rawValue])
    }

    @Test func changedRuleCancelsConfirmationBeforeAnyWrite() async throws {
        let client = ConnectionsFixtureClient()
        let (rule, grant) = pair("any_local")
        await client.respond(.policiesList, .body(fixture.policies(rules: [rule])))
        await client.respond(.permissionsListAll, .body(try inventory([grant])))
        let model = try await fixture.open(client)
        try await readTestProgress { model.inventory.value != nil && model.operations.contains(.permissionsRevoke) }
        let page = try #require(model.presentation)
        let listed = try #require(model.policies.value?.rules.first)
        guard case .available(let review) = model.removal(of: listed, in: page) else { Issue.record("Not joined"); return }
        await client.respond(.policiesList, .body(fixture.policies(rules: [fixture.rule(target: "changed@example.test")])))
        #expect(model.confirmRemoval(review))
        try await readTestProgress { model.feedback == .removalChanged }
        #expect(PermissionRuleRemovalCopy.changed == "This rule changed. Review it again.")
        #expect(await client.writes.isEmpty)
        model.close()
    }

    @Test func standaloneRemovalIsNotBlockedByAnOpenAllowCheck() async throws {
        let client = ConnectionsFixtureClient()
        let (rule, grant) = pair("any_local")
        await client.respond(.policiesList, .body(fixture.policies(rules: [rule])))
        await client.respond(.permissionsListAll, .body(try inventory([grant])))
        await client.respond(.policiesSet, .body(fixture.data(["outcome": "declined"])))
        await client.respond(.permissionsRevoke, .body(fixture.data(["outcome": "pending"])))
        let model = try await fixture.open(client)
        try await readTestProgress { model.inventory.value != nil }
        let page = try #require(model.presentation)
        let held = ConnectionLatch()
        await client.holdReply(held)
        let allow = try #require(model.policyDecision("send", effect: .allow, in: page))
        #expect(model.submit(allow))
        try await readTestProgress { await client.writes.count == 1 }
        let reviewedGrant = try #require(model.inventory.value?.first)
        let removal = await model.removals.remove(reviewedGrant, on: client.source)
        if case .attempt(let attempt, _) = removal {
            #expect(try attempt.result.get() == .pending(message: nil))
        } else { Issue.record("Standalone removal did not run") }
        #expect(model.feedback == .saving)
        #expect(await client.writes.map(\.method) == ["policies.set", "permissions.revoke"])
        await held.release()
        try await readTestProgress { model.feedback == .declined }
        model.close()
    }
}
