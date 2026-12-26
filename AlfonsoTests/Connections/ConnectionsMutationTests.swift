import Foundation
import Testing
@testable import Alfonso

@MainActor
struct ConnectionsMutationTests {
    private let fixture = ConnectionsFixture.self

    @Test func emailRequiresAnAccountButOrdinaryActionsKeepTheirChoices() async throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/email-send-v1/calls.json")
        let cases = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        let list = try #require(cases["policies_list"] as? [String: Any])
        let recorded = try #require(list["reply"] as? [String: Any])
        let rows = try #require(recorded["policies"] as? [[String: Any]])
        let client = ConnectionsFixtureClient()
        await client.respond(.policiesList, .body(fixture.policies(rows + [fixture.policy(action: "*", targets: [])])))
        let model = try await fixture.open(client)
        defer { model.close() }
        let page = try #require(model.presentation)
        #expect(model.policyRow(for: "inspect")?.settingChoices == [.askFirst, .allow, .block])
        #expect(model.policyRow(for: "send_message")?.settingChoices == [.askFirst, .block])
        #expect(model.policyDecision("send_message", effect: .allow, in: page) == nil)
        #expect(model.policyDecision("send_message", effect: .block, in: page) != nil)
        let draft = try #require(model.openRuleDraft(page))
        model.chooseWho(.anyLocal, in: draft)
        for effect in [ConnectionWire.RuleEffect.allow, .deny] {
            model.chooseRuleEffect(effect, in: draft)
            #expect(model.addActions.map(\.action) == ["inspect", "*"])
            #expect(model.chooseAction("send_message", in: draft) == .invalid)
            #expect(model.chooseAction("*", in: draft) == .selected)
            let expected = effect == .allow ? "Any Fonso may use every action on Mail except sending email."
                : "No Fonso may use every action on Mail."
            #expect(model.rulePreview(for: draft) == expected)
        }
        #expect(await client.dispatchAttempts == 0)
        #expect(await client.writes.isEmpty)
    }

    @Test func aPartialPolicyListNeverPromisesThatAllowCoversSendingEmail() async throws {
        let client = ConnectionsFixtureClient()
        var malformed = fixture.policy(action: "send_message", targets: [])
        malformed["email_send"] = "true"
        await client.respond(.policiesList, .body(fixture.policies([malformed, fixture.policy(action: "*", targets: [])])))
        let model = try await fixture.open(client)
        defer { model.close() }
        let page = try #require(model.presentation)
        try #require(model.policies.value?.hasUnreadableRows == true)
        try #require(model.policyRow(for: "send_message") == nil)
        let draft = try #require(model.openRuleDraft(page))
        model.chooseWho(.anyLocal, in: draft)
        try #require(model.chooseAction("*", in: draft) == .selected)
        model.chooseRuleEffect(.allow, in: draft)
        #expect(model.rulePreview(for: draft) == "Any Fonso may use every action on Mail except sending email.")
        model.chooseRuleEffect(.deny, in: draft)
        #expect(model.rulePreview(for: draft) == "No Fonso may use every action on Mail.")
        #expect(await client.writes.isEmpty)
    }

    @Test func aQueuedGenericRuleCannotFollowAnActionIntoEmail() async throws {
        let client = ConnectionsFixtureClient()
        let model = try await fixture.open(client)
        defer { model.close() }
        let page = try #require(model.presentation)
        let draft = try #require(model.openRuleDraft(page))
        model.chooseWho(.anyLocal, in: draft)
        let decision = try #require(model.ruleDecision(in: draft))
        let gate = ConnectionLatch()
        await client.holdDispatch(gate)
        defer { Task { await gate.release() } }
        try #require(model.submit(decision))
        try await readTestProgress { await client.dispatchAttempts == 1 }
        var send = fixture.policy()
        send["email_send"] = true
        await client.respond(.policiesList, .body(fixture.policies([send])))
        model.refresh()
        try await readTestProgress { model.draft?.needsActionSelection == true && !model.isCheckingEditOperations }
        await gate.release()
        try await readTestProgress { await client.completedDispatchAttempts == 1 }
        #expect(model.ruleDecision(in: draft) == nil)
        #expect(!model.submit(decision))
        #expect(await client.writes.isEmpty)
    }

    @Test func aSavedExceptionNeverBecomesANewRuleChoice() async throws {
        let client = ConnectionsFixtureClient()
        await client.respond(.policiesList, .body(try fixture.unavailableAction("policies_list")))
        let model = try await fixture.open(client)
        defer { model.close() }
        let page = try #require(model.presentation)
        let draft = try #require(model.openRuleDraft(page))
        model.chooseWho(.anyLocal, in: draft)
        for effect in [ConnectionWire.RuleEffect.allow, .deny] {
            model.chooseRuleEffect(effect, in: draft)
            #expect(model.addActions.map(\.action) == ["inspect", "*"])
            #expect(model.chooseAction("send", in: draft) == .invalid)
            #expect(model.chooseAction("navigate", in: draft) == .invalid)
            #expect(model.chooseAction("*", in: draft) == .selected)
            #expect(model.addRequest(for: draft)?.action == "*")
        }
        #expect(await client.writes.isEmpty)
    }

    @Test(arguments: ["receipt", "lost", "clipped"])
    func unavailableSettingCanDisappearButCannotProveALostWrite(_ result: String) async throws {
        let client = ConnectionsFixtureClient()
        await client.respond(.policiesList, .body(try fixture.unavailableAction("policies_list")))
        let model = try await fixture.open(client)
        defer { model.close() }
        let page = try #require(model.presentation)
        let selection = try #require(model.policyDecision("send", effect: .askFirst, in: page))
        #expect(selection.ownerCheck == nil)
        #expect(model.policyDecision("send", effect: .block, in: page) != nil)
        #expect(model.policyDecision("send", effect: .allow, in: page) == nil)
        let saved = try fixture.unavailableAction("policies_set_ask_first", operation: .policiesSet)
        let after = try fixture.unavailableAction("policies_list_after_narrowing")
        await client.respond(.policiesSet, result == "lost" ? .lost(nil) : .body(saved))
        await client.respond(.policiesList, .body(result == "clipped" ? fixture.policies([], omitted: true) : after))
        try #require(model.submit(selection))
        let feedback: ConnectionMutationFeedback = switch result {
        case "lost": .unconfirmed
        case "clipped": .savedRefreshUnavailable
        default: .saved
        }
        try await readTestProgress { model.feedback == feedback }
        #expect(model.policyRow(for: "send") == nil)
        #expect(!model.submit(selection))
        if result == "lost" {
            #expect(!model.canSet("inspect", in: page))
            model.refresh()
            try await readTestProgress { model.canSet("inspect", in: page) }
            #expect(model.feedback == nil)
            #expect(model.policyRow(for: "send") == nil)
        }
        let writes = await client.writes
        try #require(writes.count == 1)
        #expect(writes[0].method == FedOperation.policiesSet.rawValue)
        #expect(writes[0].params as? [String: String] == ["action": "send", "effect": "ask_first", "connection_id": "connection"])
    }

    @Test func aRuleInTheSendQueueStopsWhenItsActionIsSwitchedOff() async throws {
        let client = ConnectionsFixtureClient()
        let model = try await fixture.open(client)
        defer { model.close() }
        let page = try #require(model.presentation)
        let draft = try #require(model.openRuleDraft(page))
        model.chooseWho(.anyLocal, in: draft)
        model.updateRuleInput("bob@example.test", in: draft)
        let decision = try #require(model.ruleDecision(in: draft))
        let gate = ConnectionLatch()
        await client.holdDispatch(gate)
        defer { Task { await gate.release() } }
        try #require(model.submit(decision))
        try await readTestProgress { await client.dispatchAttempts == 1 }
        await client.respond(.policiesList, .body(try fixture.unavailableAction("policies_list")))
        model.refresh()
        try await readTestProgress { model.draft?.needsActionSelection == true && !model.isCheckingEditOperations }
        await gate.release()
        try await readTestProgress { await client.completedDispatchAttempts == 1 }
        try await readTestProgress { model.pending[fixture.key] == nil }
        #expect(model.draft?.input == "bob@example.test")
        #expect(model.ruleDecision(in: draft) == nil)
        #expect(!model.submit(decision))
        #expect(await client.writes.isEmpty)
    }

    @Test func aRuleAloneDoesNotOfferANewSettingForASwitchedOffAction() async throws {
        let client = ConnectionsFixtureClient()
        var unavailable = fixture.policy()
        unavailable["available"] = false
        var rule = fixture.rule(effect: "allow")
        rule["available"] = false
        await client.respond(.policiesList, .body(fixture.policies([unavailable, fixture.policy(action: "*")], rules: [rule])))
        let model = try await fixture.open(client)
        defer { model.close() }
        let page = try #require(model.presentation)
        #expect(model.orderedPolicies.map(\.action) == ["*"])
        #expect(model.policies.value?.rules.first?.available == false)
        #expect(!model.canSet("send", in: page))
        #expect(model.policyDecision("send", effect: .allow, in: page) == nil)
        #expect(model.policyDecision("*", effect: .allow, in: page) != nil)
        #expect(await client.writes.isEmpty)
    }

    @Test func aRefusalRefreshesTheActionListWithoutResending() async throws {
        let client = ConnectionsFixtureClient()
        let model = try await fixture.open(client)
        defer { model.close() }
        let page = try #require(model.presentation)
        let before = try #require(model.policyDecision("send", effect: .allow, in: page))
        await client.respond(.policiesSet, .refused("action_unavailable"))
        await client.respond(.policiesList, .body(try fixture.unavailableAction("policies_list_after_narrowing")))
        try #require(model.submit(before))
        try await readTestProgress { model.policyRow(for: "inspect") != nil }
        #expect(model.feedback == .failed(code: "action_unavailable", field: nil))
        #expect(!model.submit(before))
        #expect(model.policyDecision("send", effect: .allow, in: page) == nil)
        #expect(await client.writes.count == 1)
    }

    @Test func draftSwitchesDoNotBroadenTypedTargetsOrSubmitUnsupportedSelections() async throws {
        let client = ConnectionsFixtureClient()
        await client.respond(.policiesList, .body(fixture.policies([
            fixture.policy(targets: ["email", "future", "web.host"]), fixture.policy(action: "unsupported", targets: ["other"]),
            fixture.policy(action: "*", targets: []),
        ])))
        let model = try await fixture.open(client)
        let page = try #require(model.presentation)
        let draft = try #require(model.openRuleDraft(page))
        #expect(model.draft?.kind == .email)
        #expect(model.addActions.map(\.action) == ["send", "*"])
        #expect(model.ruleDecision(in: draft) == nil)
        model.chooseWho(.anyLocal, in: draft)
        model.chooseRuleEffect(.deny, in: draft)
        model.updateRuleInput("Example.test", in: draft)
        model.chooseDomain(true, in: draft)
        #expect(model.rulePreview(for: draft) == "No Fonso may send mail to anyone at Example.test.")
        #expect(model.chooseAction("*", in: draft) == .clearAddress)
        #expect(model.chooseAction("unsupported", in: draft) == .invalid)
        #expect(model.chooseTargetKind(.webHost, in: draft) == .clearAddress)
        #expect(model.draft?.input == "Example.test")
        await client.respond(.policiesList, .body(fixture.policies([fixture.policy(targets: ["web.host"]), fixture.policy(action: "*", targets: [])])))
        model.refresh()
        try await readTestProgress { model.draft?.needsKindSelection == true }
        #expect(model.ruleDecision(in: draft) == nil)
        model.updateRuleInput("", in: draft)
        #expect(model.chooseTargetKind(.webHost, in: draft) == .selected)
        #expect(model.draft?.domain == false)
        #expect(model.chooseAction("*", in: draft) == .selected)
        model.updateRuleInput("invalid target on wildcard", in: draft)
        #expect(model.ruleDecision(in: draft) == nil)
        #expect(await client.writes.isEmpty)
        model.updateRuleInput("", in: draft)
        #expect(model.rulePreview(for: draft) == "No Fonso may use every action on Mail.")
        #expect(await client.writes.isEmpty)
        await client.respond(.rulesAdd, .body(fixture.data(["outcome": "added", "rule_id": "rule"])))
        #expect(model.submit(try #require(model.ruleDecision(in: draft))))
        try await readTestProgress { await client.writes.count == 1 }
        let write = try #require(await client.writes.first)
        #expect(write.params["action"] as? String == "*")
        #expect(write.params["target"] == nil)
        model.close()
    }

    @Test func anActionThatLosesAllTargetsRequiresClearingAndExplicitReselection() async throws {
        let client = ConnectionsFixtureClient()
        let model = try await fixture.open(client)
        let page = try #require(model.presentation)
        let draft = try #require(model.openRuleDraft(page))
        model.chooseWho(.anyLocal, in: draft)
        model.chooseRuleEffect(.deny, in: draft)
        model.updateRuleInput("Example.test", in: draft)
        model.chooseDomain(true, in: draft)
        let targetedDecision = try #require(model.ruleDecision(in: draft))

        await client.respond(.policiesList, .body(fixture.policies([fixture.policy(targets: [])])))
        model.refresh()
        try await readTestProgress {
            model.policyRow(for: "send")?.declaresTargets == false && model.operations.contains(.rulesAdd)
        }
        #expect(model.draft?.input == "Example.test")
        #expect(model.draft?.domain == false)
        #expect(model.chooseAction("send", in: draft) == .clearAddress)
        #expect(!model.submit(targetedDecision))
        #expect(!model.canAdd(in: draft))

        model.updateRuleInput("", in: draft)
        #expect(!model.canAdd(in: draft))
        #expect(await client.writes.isEmpty)
        #expect(model.chooseAction("send", in: draft) == .selected)
        #expect(model.draft?.kind == nil)
        #expect(model.rulePreview(for: draft) == "No Fonso may use “Send mail” every time.")
        guard let decision = model.ruleDecision(in: draft) else {
            Issue.record("Reselecting the action should enable a whole-action rule after deliberate clearing")
            model.close()
            return
        }
        await client.respond(.rulesAdd, .body(fixture.data(["outcome": "added", "rule_id": "rule"])))
        #expect(model.submit(decision))
        try await readTestProgress { await client.writes.count == 1 }
        let write = try #require(await client.writes.first)
        #expect(write.params["action"] as? String == "send")
        #expect(write.params["target"] == nil)
        model.close()
    }

    @Test func aFullLocalQueueCannotBecomeASuccessThroughReadback() async throws {
        let client = ConnectionsFixtureClient()
        let model = try await fixture.open(client)
        defer { model.close() }
        let page = try #require(model.presentation)
        let choice = try #require(model.policyDecision("send", effect: .block, in: page))
        await client.respond(.policiesSet, .queueFull)
        await client.respond(.policiesList, .body(fixture.policies([fixture.policy(setting: "block")])))
        try #require(model.submit(choice))
        try await readTestProgress { model.pending[fixture.key] == nil }
        #expect(model.feedback == .failed(code: nil, field: nil))
        #expect(await client.writes.isEmpty)
        #expect(await client.calls.filter { $0.method == FedOperation.policiesList.rawValue }.count == 1)
    }

    @Test func anUnreadableStoredReplyIsFinalButDoesNotProveTheSettingChanged() async throws {
        let client = ConnectionsFixtureClient()
        await client.respond(.policiesSet, .lost("effect"))
        await client.enqueueLookup(.malformedOverview)
        let model = try await fixture.open(client)
        defer { model.close() }
        let page = try #require(model.presentation)
        let choice = try #require(model.policyDecision("send", effect: .block, in: page))
        try #require(model.submit(choice))
        try await readTestProgress {
            if case .lookup(_, running: false) = model.pending[fixture.key]?.phase { return true }
            return model.feedback == .unconfirmed
        }
        #expect(model.feedback == .unconfirmed)
        #expect(await client.writes.count == 1)
        #expect(await client.lookups == 1)
        #expect(!model.canSet("send", in: page))
    }

    @Test func aClippedRuleListNeedsTheCompletePermissionsReadBeforeANewDecision() async throws {
        let client = ConnectionsFixtureClient()
        await client.respond(.policiesList, .body(fixture.policies(omitted: true)))
        await client.respond(.rulesAdd, .lost(nil))
        let model = try await fixture.open(client)
        defer { model.close() }
        let page = try #require(model.presentation)
        let draft = try #require(model.openRuleDraft(page))
        model.chooseWho(.anyLocal, in: draft)
        model.chooseRuleEffect(.deny, in: draft)
        let decision = try #require(model.ruleDecision(in: draft))
        try #require(model.submit(decision))
        try await readTestProgress { model.feedback == .unconfirmed && model.inventory.value != nil }
        await client.respond(.permissionsListAll, .offline)
        model.refresh()
        try await readTestProgress {
            if case .failed = model.inventory { return model.policies.value != nil && !model.isCheckingEditOperations }
            return false
        }
        #expect(!model.canAdd(in: draft))
        #expect(model.feedback == .unconfirmed)
        let held = ConnectionLatch()
        defer { Task { await held.release() } }
        let list = try FedManagementClient.decodeReply(body: RemovalInventoryFixture.list([]),
                                                       method: FedOperation.permissionsListAll.rawValue)
        await client.enqueue(.permissionsListAll, .body(list), gate: held)
        model.refresh()
        try await readTestProgress { await client.calls.filter { $0.method == FedOperation.policiesList.rawValue }.count == 4 }
        try await readTestProgress { model.policyReadInProgress == nil && !model.isCheckingEditOperations }
        #expect(!model.canAdd(in: draft))
        await held.release()
        try await readTestProgress { model.inventory.value != nil }
        #expect(model.canAdd(in: draft))
        #expect(model.feedback == nil)
        #expect(!model.submit(decision))
        #expect(await client.writes.count == 1)
    }

    @Test func aManualReviewCanReleaseATerminalSettingEvenWhenTheRulesNeverFit() async throws {
        let client = ConnectionsFixtureClient()
        await client.respond(.policiesList, .body(fixture.policies(omitted: true)))
        await client.respond(.policiesSet, .lost(nil))
        let model = try await fixture.open(client)
        defer { model.close() }
        let page = try #require(model.presentation)
        let choice = try #require(model.policyDecision("send", effect: .block, in: page))
        try #require(model.submit(choice))
        try await readTestProgress { model.feedback == .unconfirmed }
        #expect(!model.canSet("send", in: page))
        model.refresh()
        try await readTestProgress { await client.calls.filter { $0.method == FedOperation.policiesList.rawValue }.count == 3 }
        try await readTestProgress { model.policyReadInProgress == nil && !model.isCheckingEditOperations }
        #expect(model.canSet("send", in: page))
        #expect(!model.submit(choice))
        #expect(await client.writes.count == 1)
    }

    @Test func aNewExplicitSettingStopsAnOlderChoiceInTheSendQueue() async throws {
        let client = ConnectionsFixtureClient()
        let model = try await fixture.open(client)
        defer { model.close() }
        let page = try #require(model.presentation)
        let decision = try #require(model.policyDecision("send", effect: .askFirst, in: page))
        let hold = ConnectionLatch()
        await client.holdDispatch(hold)
        defer { Task { await hold.release() } }
        try #require(model.submit(decision))
        try await readTestProgress { await client.dispatchAttempts == 1 }
        await client.respond(.policiesList, .body(fixture.policies([fixture.policy(setting: "block")])))
        model.refresh()
        try await readTestProgress { model.policyRow(for: "send")?.setting == .explicit(.block) }
        await hold.release()
        try await readTestProgress { await client.completedDispatchAttempts == 1 }
        #expect(await client.writes.isEmpty)
    }

    @Test(arguments: ["same credential", "different bytes", "ambiguous search", "unreadable search"])
    func aRetryCannotUseConnectionRulesReviewedForADifferentCredential(change: String) async throws {
        let home = ConnectionsFixtureClient()
        let away = ConnectionsFixtureClient("away")
        let first = "credential-caf\u{e9}"
        let second = "credential-cafe\u{301}"
        #expect(first == second && !first.utf8.elementsEqual(second.utf8))
        var row = fixture.row()
        row["credential"] = first
        let usesSearch = change == "ambiguous search" || change == "unreadable search"
        let original = usesSearch ? fixture.searchOverview([fixture.searchLink(first)]) : fixture.overview([row])
        await home.respond(.connectionsOverview, .body(original))

        let model = ConnectionsModel()
        defer { model.close() }
        model.updateComputers([home.source, away.source], accountID: "signed-in")
        model.open()
        model.show(fixture.key)
        let awayKey = ConnectionKey(computerID: away.id, connectionID: fixture.key.connectionID)
        try await readTestProgress { model.policies.value != nil && !model.isCheckingEditOperations && model.context(for: awayKey) != nil }
        let awayContext = try #require(model.context(for: awayKey)?.id)
        let page = try #require(model.presentation)
        let decision = try #require(model.policyDecision("send", effect: .block, in: page))
        let retry = ConnectionLatch()
        defer { Task { await retry.release() } }
        await home.holdRetryDispatch(retry)
        try #require(model.submit(decision))
        try await readTestProgress { await home.retryDispatchAttempts == 1 }

        let replacement: Data
        switch change {
        case "different bytes":
            row["credential"] = second
            replacement = fixture.overview([row])
        case "ambiguous search": replacement = fixture.searchOverview([fixture.searchLink(first), fixture.searchLink(second)])
        case "unreadable search": replacement = fixture.searchOverview([fixture.searchLink(first), ["connected": "yes"]])
        default: replacement = original
        }
        await home.respond(.connectionsOverview, .body(replacement))
        model.refresh()
        try await readTestProgress {
            let calls = await home.calls.filter { $0.method == FedOperation.policiesList.rawValue }
            return calls.count == 2 && model.policies.value != nil && !model.isCheckingEditOperations
        }
        let unchanged = change == "same credential"
        #expect(model.accepts(page) == unchanged)
        #expect(model.context(for: awayKey)?.id == awayContext)
        if usesSearch {
            let current = try #require(model.presentation)
            #expect(model.policyDecision("send", effect: .block, in: current) == nil)
            #expect(!model.canEdit(.rulesAdd, in: current))
        }

        await retry.release()
        try await readTestProgress { await home.completedDispatchAttempts == 1 }
        #expect(await home.writes.count == (unchanged ? 1 : 0))
        #expect(await away.writes.isEmpty)
        if !unchanged {
            try await readTestProgress { model.invalidatedSends[fixture.key] == nil }
            #expect(model.pending[fixture.key] == nil && model.feedback == nil)
            if usesSearch {
                let current = try #require(model.presentation)
                #expect(!model.canEdit(.policiesSet, in: current))
            }
        }
    }

    @Test func aLateRefusalCannotRetireTheReplacementCredentialContext() async throws {
        let client = ConnectionsFixtureClient()
        var row = fixture.row()
        row["credential"] = "original"
        await client.respond(.connectionsOverview, .body(fixture.overview([row])))
        await client.respond(.policiesSet, .refused("unknown_connection"))
        let model = try await fixture.open(client)
        defer { model.close() }
        let page = try #require(model.presentation)
        let decision = try #require(model.policyDecision("send", effect: .block, in: page))
        let reply = ConnectionLatch()
        defer { Task { await reply.release() } }
        await client.holdReply(reply)
        try #require(model.submit(decision))
        try await readTestProgress { await client.writes.count == 1 }

        row["credential"] = "replacement"
        await client.respond(.connectionsOverview, .body(fixture.overview([row])))
        model.refresh()
        try await readTestProgress {
            model.selectedConnection?.credential == .id("replacement") && model.policies.value != nil
        }
        let replacement = try #require(model.presentation)
        #expect(replacement != page)
        #expect(model.pending[fixture.key] == nil)
        #expect(model.invalidatedSends[fixture.key] != nil)

        await reply.release()
        try await readTestProgress { await client.completedDispatchAttempts == 1 && model.invalidatedSends[fixture.key] == nil }
        #expect(model.accepts(replacement))
        #expect(model.feedback == nil)
        #expect(await client.writes.count == 1)
    }

    @Test func refreshingAReplacementCredentialDoesNotResumeTheOldEffectLookup() async throws {
        let client = ConnectionsFixtureClient()
        await client.respond(.connectionsOverview, .body(fixture.searchOverview([fixture.searchLink("original")])))
        await client.respond(.policiesSet, .lost("effect"))
        let model = try await fixture.open(client)
        defer { model.close() }
        let page = try #require(model.presentation)
        let decision = try #require(model.policyDecision("send", effect: .block, in: page))
        try #require(model.submit(decision))
        try await readTestProgress {
            if case .lookup(_, running: false) = model.pending[fixture.key]?.phase { return true }
            return false
        }
        #expect(await client.lookups == 1)

        await client.respond(.connectionsOverview, .body(fixture.searchOverview([fixture.searchLink("replacement")])))
        model.refresh()
        try await readTestProgress {
            let calls = await client.calls.filter { $0.method == FedOperation.policiesList.rawValue }
            return calls.count == 2 && model.policies.value != nil && !model.isCheckingEditOperations
        }
        let replacement = try #require(model.presentation)
        #expect(replacement != page)
        #expect(model.pending[fixture.key] == nil)
        #expect(model.policyDecision("send", effect: .block, in: replacement) != nil)
        #expect(await client.lookups == 1)
        #expect(await client.writes.count == 1)
    }

    @Test func duplicateOverviewRowsCannotForgetALostEffectOrExposeTheOldAccount() async throws {
        let client = ConnectionsFixtureClient()
        await client.respond(.policiesSet, .lost("effect"))
        let model = try await fixture.open(client)
        defer { model.close() }
        let page = try #require(model.presentation)
        let choice = try #require(model.policyDecision("send", effect: .allow, in: page))
        try #require(model.submit(choice))
        try await readTestProgress {
            if case .lookup(_, running: false) = model.pending[fixture.key]?.phase { return true }
            return false
        }
        await client.respond(.connectionsOverview, .body(fixture.overview([fixture.row(), fixture.row()])))
        model.refresh()
        try await readTestProgress { model.detailState == .unreadable }
        #expect(model.selectedConnection == nil && !model.accepts(page))
        await client.respond(.connectionsOverview, .body(fixture.overview()))
        model.refresh()
        try await readTestProgress { model.policies.value != nil && !model.isCheckingEditOperations }
        let recovered = try #require(model.presentation)
        #expect(model.feedback == .checking)
        #expect(model.policyDecision("send", effect: .block, in: recovered) == nil)
        #expect(await client.lookups >= 2)
        #expect(await client.writes.count == 1)
    }

    @Test func aMissingConnectionRefusalRequiresFreshOverviewBeforeAnotherEdit() async throws {
        let client = ConnectionsFixtureClient()
        let model = try await fixture.open(client)
        defer { model.close() }
        let page = try #require(model.presentation)
        let decision = try #require(model.policyDecision("send", effect: .askFirst, in: page))
        _ = try #require(model.openRuleDraft(page))
        await client.respond(.policiesSet, .refused("unknown_connection"))
        try #require(model.submit(decision))
        try await readTestProgress { model.pending[fixture.key] == nil }
        #expect(model.draft == nil)
        #expect(!model.canSet("send", in: page))
        #expect(!model.canEdit(.rulesAdd, in: page))
        #expect(await client.writes.count == 1)
        model.refresh()
        try await readTestProgress { model.policies.value != nil && !model.isCheckingEditOperations }
        #expect(model.presentation != page)
    }

    @Test func aCompleteRefreshRetiresTheSavedButUnreadableNotice() async throws {
        let client = ConnectionsFixtureClient()
        let model = try await fixture.open(client)
        defer { model.close() }
        let page = try #require(model.presentation)
        let decision = try #require(model.policyDecision("send", effect: .block, in: page))
        await client.respond(.policiesList, .offline)
        try #require(model.submit(decision))
        try await readTestProgress { model.feedback == .savedRefreshUnavailable }
        await client.respond(.policiesList, .body(fixture.policies([fixture.policy(setting: "block")])))
        model.refresh()
        try await readTestProgress { model.policyRow(for: "send")?.setting == .explicit(.block) }
        #expect(model.feedback != .savedRefreshUnavailable)
        #expect(await client.writes.count == 1)
    }

    @Test func unknownStaysLockedAcrossRefreshReopenAndDelayedReply() async throws {
        let client = ConnectionsFixtureClient()
        await client.respond(.policiesSet, .lost("effect"))
        await client.enqueueLookup(.lookupUnknown)
        let delayed = ConnectionLatch()
        await client.enqueueLookup(.body(fixture.data(["outcome": "set"])), gate: delayed)
        let model = try await fixture.open(client)
        let page = try #require(model.presentation)
        let decision = try #require(model.policyDecision("send", effect: .block, in: page))
        #expect(model.submit(decision))
        try await readTestProgress {
            if case .lookup(_, running: false) = model.pending[fixture.key]?.phase { return true }
            return false
        }
        #expect(await client.lookups == 1)
        model.close()
        model.setForeground(false)
        model.open()
        model.show(fixture.key)
        model.setForeground(true)
        try await readTestProgress { await client.lookups == 2 }
        try await readTestProgress { model.policies.value != nil }
        model.refresh()
        try await readTestProgress { await client.calls.filter { $0.method == FedOperation.policiesList.rawValue }.count == 3 }
        let reopened = try #require(model.presentation)
        #expect(model.feedback == .checking)
        #expect(!model.canSet("send", in: reopened))
        #expect(!model.submit(decision))
        #expect(await client.writes.count == 1)
        await client.respond(.policiesList, .body(fixture.policies([fixture.policy(setting: "block")])))
        await delayed.release()
        try await readTestProgress { model.feedback == .saved }
        #expect(await client.writes.count == 1)
        #expect(model.canSet("send", in: reopened))
        #expect(model.policyDecision("send", effect: .block, in: reopened) == nil)
        model.close()
    }

    @Test(arguments: ["in-force", "null-to-block", "omitted", "failed"])
    func lostSettingOnlyUsesACompleteOwnSettingChange(scenario: String) async throws {
        let client = ConnectionsFixtureClient()
        await client.respond(.policiesSet, .lost(scenario == "in-force" ? "effect" : nil))
        if scenario == "in-force" { await client.enqueueLookup(.lookupIndeterminate) }
        let model = try await fixture.open(client)
        let page = try #require(model.presentation)
        let decision = try #require(model.policyDecision("send", effect: .block, in: page))
        let after: ConnectionsFixtureClient.Reply = switch scenario {
        case "null-to-block": .body(fixture.policies([fixture.policy(setting: "block")]))
        case "omitted": .body(fixture.policies([fixture.policy(setting: "block")], omitted: true))
        case "failed": .offline
        default: .body(fixture.policies([fixture.policy()]))
        }
        await client.respond(.policiesList, after)
        #expect(model.submit(decision))
        let expected: ConnectionMutationFeedback = scenario == "null-to-block" ? .saved : .unconfirmed
        try await readTestProgress { model.feedback == expected }
        #expect(await client.writes.count == 1)
        #expect(!model.submit(decision))
        if expected == .unconfirmed {
            #expect(!model.canSet("send", in: page))
            await client.respond(.policiesList, .body(fixture.policies()))
            model.refresh()
            try await readTestProgress { model.canSet("send", in: page) }
        }
        #expect(await client.writes.count == 1)
        model.close()
    }

    @Test(arguments: ["new-byte-identical", "whole-action", "canonicalized", "present-before", "omitted-before", "failed-after"])
    func ruleReadbackProvesOnlyNewByteIdenticalTerms(scenario: String) async throws {
        let client = ConnectionsFixtureClient()
        let old = scenario == "present-before" ? [fixture.rule()] : []
        await client.respond(.policiesList, .body(fixture.policies(rules: old, omitted: scenario == "omitted-before")))
        await client.respond(.rulesAdd, .lost(nil))
        let model = try await fixture.open(client)
        let page = try #require(model.presentation)
        let draft = try #require(model.openRuleDraft(page))
        #expect(!model.canAdd(in: draft))
        model.chooseWho(.anyLocal, in: draft)
        model.chooseRuleEffect(.deny, in: draft)
        model.updateRuleInput(scenario == "whole-action" ? "  \n " : " Case@Example.test ", in: draft)
        let decision = try #require(model.ruleDecision(in: draft))
        let rule = fixture.rule(target: scenario == "whole-action" ? nil : scenario == "canonicalized" ? "case@example.test" : "Case@Example.test")
        await client.respond(.policiesList, scenario == "failed-after" ? .offline : .body(fixture.policies(rules: [rule])))
        #expect(model.submit(decision))
        let proves = scenario == "new-byte-identical" || scenario == "whole-action"
        try await readTestProgress { model.feedback == (proves ? .saved : .unconfirmed) }
        let write = try #require(await client.writes.first)
        #expect(await client.writes.count == 1)
        #expect(write.method == FedOperation.rulesAdd.rawValue)
        #expect((write.params["holder"] as? [String: String]) == ["kind": "any_local"])
        #expect((write.params["target"] as? [String: String])?["value"] == (scenario == "whole-action" ? nil : "Case@Example.test"))
        #expect(!model.submit(decision))
        model.close()
    }

    @Test(arguments: ["added-omitted", "added-failed", "wildcard-failed", "unchanged-omitted"])
    func confirmedWriteWithUnavailableRefreshDoesNotInventRows(scenario: String) async throws {
        let client = ConnectionsFixtureClient()
        let model = try await fixture.open(client)
        let page = try #require(model.presentation)
        if scenario == "wildcard-failed" {
            let decision = try #require(model.policyDecision("*", effect: .block, in: page))
            await client.respond(.policiesList, .offline)
            #expect(model.submit(decision))
        } else {
            let draft = try #require(model.openRuleDraft(page))
            model.chooseWho(.anyLocal, in: draft)
            model.chooseRuleEffect(.deny, in: draft)
            let decision = try #require(model.ruleDecision(in: draft))
            let outcome = scenario == "unchanged-omitted" ? "unchanged" : "added"
            await client.respond(.rulesAdd, .body(fixture.data(["outcome": outcome, "rule_id": "new-rule"])))
            await client.respond(.policiesList, scenario == "added-failed" ? .offline : .body(fixture.policies(omitted: true)))
            #expect(model.submit(decision))
        }
        try await readTestProgress { model.pending[fixture.key] == nil }
        #expect(model.feedback == (scenario == "unchanged-omitted" ? .unchanged : .savedRefreshUnavailable))
        #expect(model.policies.value?.rules.isEmpty != false)
        #expect(await client.writes.count == 1)
        model.close()
    }

    @Test func aReadStartedBeforeSaveCannotOverwriteItsReadback() async throws {
        let client = ConnectionsFixtureClient()
        let holdWrite = ConnectionLatch()
        await client.holdReply(holdWrite)
        let model = try await fixture.open(client)
        let page = try #require(model.presentation)
        #expect(model.submit(try #require(model.policyDecision("send", effect: .block, in: page))))
        try await readTestProgress { await client.writes.count == 1 }
        let late = ConnectionLatch()
        await client.enqueue(.policiesList, .body(fixture.policies()), gate: late)
        model.refresh()
        try await readTestProgress { await client.calls.filter { $0.method == FedOperation.policiesList.rawValue }.count == 2 }
        let staleRead = try #require(model.policyReadInProgress)
        await client.respond(.policiesList, .body(fixture.policies([fixture.policy(setting: "block")])))
        await holdWrite.release()
        try await readTestProgress { model.feedback == .saved }
        await late.release()
        await staleRead.value
        #expect(model.policyRow(for: "send")?.setting == .explicit(.block))
        #expect(await client.writes.count == 1)
        model.close()
    }

    @Test(arguments: ["declined", "unavailable", "not-sent"])
    func allowWaitsForTrackedOutcomeWithoutAnExtraLocalRequest(outcome: String) async throws {
        let client = ConnectionsFixtureClient()
        let held = ConnectionLatch()
        await client.holdReply(held)
        let reply: ConnectionsFixtureClient.Reply = switch outcome {
        case "declined": .body(fixture.data(["outcome": "declined"]))
        case "unavailable": .refused("operator_confirmation_unavailable")
        default: .notSent
        }
        await client.respond(.policiesSet, reply)
        let model = try await fixture.open(client)
        let page = try #require(model.presentation)
        let allow = try #require(model.policyDecision("send", effect: .allow, in: page))
        #expect(allow.ownerCheck != nil)
        #expect(model.submit(allow))
        try await readTestProgress { await client.dispatchAttempts == 1 }
        #expect(model.feedback == .saving)
        #expect(!model.canSet("send", in: page))
        await held.release()
        try await readTestProgress { model.pending[fixture.key] == nil }
        #expect(model.feedback == (outcome == "declined" ? .declined : outcome == "unavailable" ? .checkUnavailable : .failed(code: nil, field: nil)))
        #expect(await client.writes.count == (outcome == "not-sent" ? 0 : 1))
        #expect(await client.calls.allSatisfy { $0.method != "operator.confirm" })
        model.close()
    }
}
