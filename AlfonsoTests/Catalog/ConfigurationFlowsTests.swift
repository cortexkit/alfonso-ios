import SubcFed
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The Flows tab of an Alfonso's "made of" page: which copies count as active, what an opened copy says,
/// how the settings split between Ready to add and Available, the active counts, and that the tab reads
/// only while it shows, through the same computer as the settings, without changing anything.
@MainActor
@Suite(.serialized)
struct ConfigurationFlowsTests {
    // MARK: Facts

    @Test func activeMeansEnabledWithoutAHoldAPauseOrASwitchOff() {
        let copies = [
            FlowSummary(flowId: "plain", owner: "cedar"),
            FlowSummary(flowId: "update", owner: "cedar", updatePending: FlowPendingUpdate(version: 4, cardID: "card:1", code: nil)),
            FlowSummary(flowId: "failed-run", owner: "cedar", lastRun: FlowLastRun(atMs: 1_777_593_000_000, outcome: "failed")),
            FlowSummary(flowId: "paused", owner: "cedar", state: FlowState.disabled, disabled: FlowDisable(by: "owner"),
                        lastRun: FlowLastRun(atMs: 1_777_593_000_000, outcome: "failed")),
            FlowSummary(flowId: "first-approval", owner: "cedar", state: FlowState.pendingApproval),
            FlowSummary(flowId: "held", owner: "cedar", installHold: FlowInstallHold(reason: "catalog_status_stale")),
            FlowSummary(flowId: "switched-off", owner: "cedar", state: FlowState.disabled, disabled: FlowDisable(by: "persona", reason: "persona_off"),
                        persona: FlowPersona(id: "docs", package: "phone-persona", off: true, reason: "persona_off")),
            FlowSummary(flowId: "stuck", owner: "cedar", state: FlowState.needsReconcile),
            FlowSummary(flowId: "removed", owner: "cedar", state: FlowState.removed),
            FlowSummary(flowId: "pause-record", owner: "cedar", disabled: FlowDisable(by: "operator")),
        ]
        let facts = ConfigurationFlowsTestsHelpers.facts(copies)
        #expect(facts.active.map(\.id) == ["plain", "update", "failed-run"])
        #expect(facts.notActive.map(\.id) == ["paused", "first-approval", "held", "switched-off", "stuck", "pause-record"])
        #expect(facts.active.allSatisfy { $0.state == nil }, "an active copy repeats no state")
        let update = facts.active[1]
        #expect(update.currentVersion == 1 && update.update?.text == "Version 4 is waiting for approval.",
                "a pending update replaced the version that serves now")
        #expect(facts.active[2].lastRunFailed && facts.active[2].lastRun.hasPrefix("Failed"))
        #expect(facts.notActive.map(\.state) == ["Paused by Cedar", "Waiting for approval",
                                                  "Waiting for Studio to confirm this version", "Turned off for Cedar",
                                                  "Needs reconciling", "Paused"])
        #expect(facts.notActive[1].currentVersion == nil, "a first approval has no version serving yet")
        #expect(!facts.notActive.contains { $0.state?.contains("persona_off") == true || $0.state?.contains("_") == true })
    }

@Test func anOpenedCopyShowsOnlyWhatTheComputerSent() {
        let copies = [
            FlowSummary(flowId: "remind-at_1", title: "Send a reminder", purpose: "  ", owner: "cedar", trigger: "at 2026-12-14T10:00:00Z",
                        template: "remind-at"),
            FlowSummary(flowId: "docs_1", owner: "cedar", template: "docs-proposals", madeBy: FlowMaker(kind: "agent", agentID: "agent_stranger")),
            FlowSummary(flowId: "docs_2", owner: "cedar", template: "docs-proposals", madeBy: FlowMaker(kind: "operator")),
            FlowSummary(flowId: "installed", owner: "cedar", trigger: "every 5 minutes"),
            FlowSummary(flowId: "other-persona", owner: "cedar", persona: FlowPersona(id: "docs", package: "phone-persona")),
            FlowSummary(flowId: "own-persona", owner: "cedar", expiresAtMs: 1_796_428_800_000,
                        persona: FlowPersona(id: "swe-head", package: "board-tidy")),
        ]
        let facts = ConfigurationFlowsTestsHelpers.facts(copies, snapshot: ConfigurationFlowsTestsHelpers.snapshot([]))
        #expect(facts.active.map(\.origin) == ["Made from remind-at", "Made from docs-proposals by a Fonso",
                                               "Made from docs-proposals by you", nil, nil, "Comes with the SWE head persona"],
                "an owner was credited as the maker, a raw id showed, or a persona was guessed")
        #expect(facts.active[0].purpose == nil, "a blank purpose was shown")
        #expect(facts.active[0].name == "Send a reminder" && facts.active.allSatisfy { !$0.name.contains("2026") && !$0.name.contains("every") },
                "a trigger was read into a name")
        #expect(facts.active[0].expires == nil)
        #expect(facts.active[5].expires != nil)
        #expect(facts.active.allSatisfy { $0.lastRun == "No runs yet" })
    }

@Test func onlyARecordedReminderWithItsOwnTimeGetsTheReminderLine() throws {
        let body = try FlowSamples.served("overview-own-remind-at.json", method: .flowOverview)
        let recorded = try #require(JSONDecoder().decode(FlowOverview.self, from: body).flows.first)
        let maker = FlowMaker(kind: "agent", agentID: "cedar")
        let own = FlowSummary(flowId: "own", template: "remind-at", madeBy: maker, when: recorded.when)
        let other = FlowSummary(flowId: "other", template: "check-at", madeBy: maker, when: recorded.when)
        let noTime = FlowSummary(flowId: "no-time", template: "remind-at", madeBy: maker)
        let facts = ConfigurationFlowsTestsHelpers.facts([recorded, own, other, noTime])
        #expect(facts.active.map(\.origin) == ["Reminder", "Reminder set by Cedar", "Made from check-at by Cedar", "Made from remind-at by Cedar"])
        #expect(facts.active[0].schedule != nil && facts.active[3].schedule == nil)
    }

@Test func onDemandCountsComeOnlyFromOwnedActiveCopiesOfThatTemplate() {
        let settings = ConfigurationFlowsTestsHelpers.snapshot([Self.setting("board-tidy", runs: "automatic", checked: true),
                                      Self.setting("remind-at", runs: "on_demand", checked: true),
                                      Self.setting("watch-file", runs: "on_demand", checked: true),
                                      Self.setting("mystery", runs: nil)])
        let owned = FlowSummary(flowId: "r1", owner: "cedar", template: "remind-at")
        let copies = [owned, owned, FlowSummary(flowId: "r2", owner: "cedar", template: "remind-at"),
                      FlowSummary(flowId: "r3", owner: "agent_other", template: "remind-at"),
                      FlowSummary(flowId: "r4", audience: FlowAudience(kind: FlowAudience.agent, id: "cedar"), template: "remind-at"),
                      FlowSummary(flowId: "r5", owner: "cedar", state: FlowState.disabled, template: "remind-at"),
                      FlowSummary(flowId: "b1", owner: "cedar", template: "board-tidy"),
                      FlowSummary(flowId: "m1", owner: "cedar", template: "mystery")]
        func counts(_ facts: ConfigurationFlowsTestsHelpers.Facts) -> [String: Int?] {
            Dictionary(uniqueKeysWithValues: facts.available.flatMap(\.settings).map { ($0.item.package, $0.active) })
        }
        let read = ConfigurationFlowsTestsHelpers.facts(copies, snapshot: settings)
        #expect(counts(read) == ["board-tidy": nil, "remind-at": 2, "watch-file": nil, "mystery": nil])
        #expect(read.available.map(\.kind) == [.automatic, .onDemand, .other])
        #expect(read.available.map(\.active) == [nil, 2, nil], "an automatic or unknown kind got a count")
        let stale = ConfigurationFlowsTestsHelpers.facts(copies, failed: true, snapshot: settings)
        #expect(counts(stale)["remind-at"] == 2, "the older list's count went missing")
        let partial = ConfigurationFlowsTestsHelpers.facts(copies, incomplete: true, snapshot: settings)
        #expect(counts(partial).values.allSatisfy { $0 == nil } && partial.available.allSatisfy { $0.active == nil },
                "an incomplete list was counted as a full one")
        for phase in [AgentFlowsModel.Phase.unread, .unavailable] {
            let unread = ConfigurationFlowsTestsHelpers.facts(copies, phase: phase, snapshot: settings)
            #expect(unread.active.isEmpty && unread.notActive.isEmpty)
            #expect(counts(unread).values.allSatisfy { $0 == nil }, "an unread list gave a count")
        }
        #expect(ConfigurationFlowsTestsHelpers.facts(copies, phase: .unread, failed: true).reading == .unread(failed: true))
        #expect(ConfigurationFlowsTestsHelpers.facts(copies, phase: nil).reading == .notRead)
    }

@Test func automaticCountsUseOnlyDistinctConfirmedIDsStillActiveInTheList() {
        let settings = ConfigurationFlowsTestsHelpers.snapshot([
            Self.setting("@example/automatic", runs: "automatic", templateID: "recorded-template",
                         flowIDs: ["workspace", "owned", "workspace", "paused", "removed", "switched-off", "not-listed", ""]),
            Self.setting("second", runs: "automatic", flowIDs: ["workspace"]),
            Self.setting("missing", runs: "automatic"),
            Self.setting("@example/unconfirmed", runs: "automatic", templateID: "recorded-template"),
            Self.setting("empty", runs: "automatic", flowIDs: []),
            Self.setting("inactive", runs: "automatic", flowIDs: ["removed", "not-listed"]),
            Self.setting("unknown", runs: nil, flowIDs: ["owned"]),
            Self.setting("future", runs: "future_mode", flowIDs: ["owned"]),
        ])
        let workspace = FlowSummary(flowId: "workspace", audience: FlowAudience(kind: "workspace", id: "desk"))
        let copies = [workspace, workspace, FlowSummary(flowId: "owned", owner: "cedar"),
                      FlowSummary(flowId: "same-template", owner: "cedar", template: "recorded-template"),
                      FlowSummary(flowId: "same-title", title: "@example/automatic", owner: "cedar"),
                      FlowSummary(flowId: "matches-missing", owner: "cedar", template: "missing"),
                      FlowSummary(flowId: "matches-empty", owner: "cedar", template: "empty"),
                      FlowSummary(flowId: "paused", owner: "cedar", state: FlowState.disabled),
                      FlowSummary(flowId: "removed", owner: "cedar", state: FlowState.removed),
                      FlowSummary(flowId: "switched-off", persona: FlowPersona(id: "docs", package: "second", off: true)),
                      FlowSummary(flowId: "", owner: "cedar")]
        let read = ConfigurationFlowsTestsHelpers.facts(copies, snapshot: settings)
        #expect(read.available.map(\.kind) == [.automatic, .other])
        #expect(read.available.map { $0.settings.map(\.active) } == [[2, 1, nil, nil, nil, nil], [nil, nil]])
        #expect(read.available.map(\.active) == [2, nil], "a copy confirmed by both settings was counted twice")

        let stale = ConfigurationFlowsTestsHelpers.facts(copies, failed: true, snapshot: settings)
        #expect(stale.reading == .read(stale: true, incomplete: false) && stale.available == read.available)
        let unread = ConfigurationFlowsTestsHelpers.facts(copies, phase: .unread, failed: true, snapshot: settings)
        let unavailable = ConfigurationFlowsTestsHelpers.facts(copies, phase: .unavailable, snapshot: settings)
        let incomplete = ConfigurationFlowsTestsHelpers.facts(copies, incomplete: true, snapshot: settings)
        let preview = ConfigurationFlowsTestsHelpers.facts(copies, phase: nil, snapshot: settings)
        for facts in [unread, unavailable, incomplete, preview] {
            #expect(facts.available.allSatisfy { $0.active == nil && $0.settings.allSatisfy { $0.active == nil } })
        }
    }

@Test func onDemandUsesTheRecordedTemplateOrAPlainPackageAndCountsEachCopyOnce() {
        let settings = ConfigurationFlowsTestsHelpers.snapshot([
            Self.setting("@example/mapped", runs: "on_demand", templateID: "recorded-template", flowIDs: ["plain"]),
            Self.setting("@example/alias", runs: "on_demand", templateID: "recorded-template"),
            Self.setting("plain", runs: "on_demand"),
            Self.setting("@example/unmapped", runs: "on_demand"),
            Self.setting("empty-mapping", runs: "on_demand", templateID: ""),
            Self.setting("", runs: "on_demand"),
        ])
        let owned = FlowSummary(flowId: "m1", owner: "cedar", template: "recorded-template")
        let copies = [owned, owned, FlowSummary(flowId: "m2", owner: "cedar", template: "recorded-template"),
                      FlowSummary(flowId: "foreign", owner: "another", template: "recorded-template"),
                      FlowSummary(flowId: "unowned", template: "recorded-template"),
                      FlowSummary(flowId: "paused", owner: "cedar", state: FlowState.disabled, template: "recorded-template"),
                      FlowSummary(flowId: "removed", owner: "cedar", state: FlowState.removed, template: "recorded-template"),
                      FlowSummary(flowId: "plain", owner: "cedar", template: "plain"),
                      FlowSummary(flowId: "mapped-package", owner: "cedar", template: "@example/mapped"),
                      FlowSummary(flowId: "unmapped-package", owner: "cedar", template: "@example/unmapped"),
                      FlowSummary(flowId: "guessed", owner: "cedar", template: "example--unmapped"),
                      FlowSummary(flowId: "empty-mapping", owner: "cedar", template: "empty-mapping"),
                      FlowSummary(flowId: "no-template", owner: "cedar"),
                      FlowSummary(flowId: "empty-template", owner: "cedar", template: "")]
        let read = ConfigurationFlowsTestsHelpers.facts(copies, snapshot: settings)
        #expect(read.available.map(\.kind) == [.onDemand])
        #expect(read.available.map { $0.settings.map(\.active) } == [[2, 2, 1, nil, nil, nil]])
        #expect(read.available.map(\.active) == [3], "settings mapped to the same template double-counted its copies")
    }

@Test func settingsSplitBySavedStateAndThePersonasRowWins() {
        let locked = Self.setting("board-tidy", runs: "automatic", checked: true, locked: true, need: "mandatory")
        let shadow = Self.setting("board-tidy", runs: "on_demand", checked: false)
        let ready = Self.setting("memory-keeper", runs: "automatic")
        let enabled = Self.setting("hello-flow", runs: "automatic", checked: true)
        let unknown = Self.setting("mystery", runs: "scheduled")
        let facts = ConfigurationFlowsTestsHelpers.facts([], snapshot: ConfigurationFlowsTestsHelpers.snapshot([locked], other: [shadow, ready, enabled, unknown]))
        #expect(facts.readyToAdd.map(\.package) == ["memory-keeper", "mystery"])
        #expect(facts.available.map(\.kind) == [.automatic])
        #expect(facts.available.flatMap(\.settings).map(\.item) == [locked, enabled], "a duplicate showed twice or unlocked")
    }

@Test func theDraftHonorsEachRowsOwnGateAcrossBothLists() throws {
        let locked = Self.setting("board-tidy", runs: "automatic", checked: true, locked: true, need: "mandatory")
        let shadow = Self.setting("board-tidy", runs: "automatic", checked: false)
        let ready = Self.setting("memory-keeper", runs: "automatic")
        let refused = Self.setting("refused-flow", runs: "automatic", state: "provider_missing")
        let snapshot = ConfigurationFlowsTestsHelpers.snapshot([locked], other: [shadow, ready, refused])
        let model = ConfigurationModel(client: .init(management: ConfigurationTestHost()),
                                       agent: .init(id: "cedar", name: "Cedar", persona: nil, computer: "Studio", elsewhere: false),
                                       snapshot: snapshot)
        model.change(locked.key) { $0.checked = false }
        #expect(model.draft.count == 0, "the unlocked duplicate in other.flows unlocked the persona's row")
        model.change(refused.key) { $0.checked = true }
        #expect(model.draft.count == 0, "a flow whose provider is missing was turned on")
        model.change(ready.key) { $0.checked = true }
        #expect(model.draft.items[ready.key] == ConfigurationFlowsTestsHelpers.Wire.Change(checked: true))
        #expect(snapshot.permits(ConfigurationFlowsTestsHelpers.Wire.Change(checked: true), for: ready.key))
        let saved = ConfigurationFlowsTestsHelpers.snapshot([locked], other: [shadow, Self.setting("memory-keeper", runs: "automatic", checked: true)])
        var draft = model.draft
        draft.rebase(on: saved)
        #expect(draft.items.isEmpty, "a change the computer already shows stayed staged")
    }

@Test func aMandatoryFlowCannotBeSwitchedOffEvenByAnOlderControl() async throws {
        let host = ConfigurationTestHost()
        // A configuration refresh can make a formerly optional flow mandatory
        // while its old checkbox or a staged change still asks to turn it off.
        let optional = Self.setting("tidy", runs: "automatic", checked: true)
        let required = Self.setting("tidy", runs: "automatic", checked: true, need: "mandatory")
        let model = ConfigurationModelTestsHelpers.makeModel(host, snapshot: ConfigurationFlowsTestsHelpers.snapshot([required], other: [optional]))
        let page = ConfigurationPage(model: model, startRead: false, initialTab: .flows)
        let hosted = try await Hosted(page: page)
        defer { hosted.close() }
        try hosted.openFlowGroup("Automatic")
        let control = try #require(hosted.check(required.title))
        #expect(!control.isEnabled)
        #expect(control.accessibilityValue == "Locked")
        model.change(optional.key) { $0.checked = false }
        #expect(!model.canSave)
        #expect(model.draft.items.isEmpty)
        await model.save()
        #expect(await host.writes.isEmpty)

        var old = ConfigurationDraft()
        old.set(optional.key, in: ConfigurationFlowsTestsHelpers.snapshot([optional])) { $0.checked = false }
        try #require(old.items[optional.key]?.checked == false)
        let latest = ConfigurationFlowsTestsHelpers.snapshot([required])
        old.rebase(on: latest)
        #expect(old.items.isEmpty)
        #expect(latest.remaining(.init(checked: false), for: required.key)?.isEmpty != true,
                "Dropping an obsolete edit must not confirm a lost Turn off reply")
    }

@Test func anAlreadyOffMandatoryFlowCanBeTurnedOnButNotTurnedBackOff() async throws {
        let host = ConfigurationTestHost()
        let off = Self.setting("tidy", runs: "automatic", need: "mandatory", state: "off")
        let snapshot = ConfigurationFlowsTestsHelpers.snapshot([off])
        #expect(!snapshot.permits(.init(checked: false), for: off.key))
        let model = ConfigurationModelTestsHelpers.makeModel(host, snapshot: snapshot)
        let page = ConfigurationPage(model: model, startRead: false, initialTab: .flows)
        let hosted = try await Hosted(page: page)
        defer { hosted.close() }
        try hosted.openFlowGroup("Automatic")
        let check = try #require(hosted.check(off.title))
        try #require(check.isEnabled && check.accessibilityValue == "Off")
        #expect(hosted.visibleLabels.contains("Mandatory"))
        check.sendActions(for: .touchUpInside)
        let undo = try #require(hosted.check(off.title))
        try #require(undo.isEnabled && undo.accessibilityValue == "On")
        undo.sendActions(for: .touchUpInside)
        #expect(!model.canSave && model.draft.items.isEmpty)
        #expect(await host.writes.isEmpty)

        let enabled: [String: Any] = ["package": off.package, "title": off.title, "runs": "automatic",
                                      "need": "mandatory", "checked": true, "locked": true, "state": "on"]
        let result: [String: Any] = ["revision": 2, "persona": ["id": "swe-head"], "capabilities": [],
                                     "skills": [], "flows": [enabled]]
        await host.serveConfiguration(try ConfigurationSamples.reply(["result": result], .agentConfiguration))
        try #require(hosted.check(off.title)).sendActions(for: .touchUpInside)
        try #require(model.canSave)
        await model.save()
        let params = try #require(await host.configuredParams)
        guard case let .array(changes)? = params["changes"], case let .object(change)? = changes.first else {
            Issue.record("Missing the flow change")
            return
        }
        #expect(changes.count == 1)
        #expect(change.dictionary == ["id": .string(off.package), "kind": .string("flow"), "checked": .boolean(true)])
        let locked = try #require(hosted.check(off.title))
        #expect(!locked.isEnabled && locked.accessibilityValue == "Locked")
        undo.sendActions(for: .touchUpInside)
        #expect(!model.canSave && model.draft.items.isEmpty)
        await model.save()
        #expect(await host.writes == [.agentConfigure])
    }

@Test func aMandatoryFlowStillRequiresAnUnlockedAndAvailableSwitch() {
        for item in [Self.setting("tidy", runs: "automatic", locked: true, need: "mandatory"),
                     Self.setting("tidy", runs: "automatic", need: "mandatory", state: "provider_missing"),
                     Self.setting("tidy", runs: "automatic", need: "mandatory", state: "future"),
                     Self.setting("tidy", runs: "automatic", need: "future")] {
            #expect(!item.editable)
            #expect(!ConfigurationFlowsTestsHelpers.snapshot([item]).permits(.init(checked: true), for: item.key))
        }
    }

    /// Agent Coordination's row for an automation that runs because an ability is on.
    @Test func anAutomationThatComesWithAnAbilitySaysSoBesideItsLock() async throws {
        let row = #"{"can_turn_off":false,"can_turn_on":false,"checked":true,"from_ability":"@example/ability-watch","locked":true,"need":"optional","package":"@example/flow-watch","requires":{"modules":[]},"runs":"automatic","state":"needs_setup","template_id":"example--flow-watch","title":"@example/flow-watch"}"#
        let flow = try JSONDecoder().decode(ConfigurationFlowsTestsHelpers.Wire.Flow.self, from: Data(row.utf8))
        #expect(flow.fromAbility == "@example/ability-watch" && !flow.editable)
        let mail = ConfigurationFlowsTestsHelpers.Wire.Ability(ability: "@example/ability-watch", acts: false, state: "granted", title: "Mail",
                                version: "1.0.0", unavailable: nil)
        #expect(ConfigurationWords.comesWith(flow, abilities: [mail]) == "Comes with Mail")
        #expect(ConfigurationWords.comesWith(Self.setting("tidy", runs: "automatic"), abilities: [mail]) == nil)
        let model = ConfigurationModelTestsHelpers.makeModel(ConfigurationTestHost(), snapshot: ConfigurationFlowsTestsHelpers.snapshot([flow]))
        let hosted = try await Hosted(page: ConfigurationPage(model: model, startRead: false, initialTab: .flows))
        defer { hosted.close() }
        try hosted.openFlowGroup("Automatic")
        #expect(hosted.visibleLabels.contains("Comes with @example/ability-watch"), "the abilities aren't read yet")
        let check = try #require(hosted.check(flow.title))
        #expect(!check.isEnabled && check.accessibilityValue == "Locked")
    }

@Test func aMissingFlowProviderNamesTheServingComputer() async throws {
        let flow = ConfigurationFlowsTestsHelpers.Wire.Flow(package: "tidy", title: "Tidy", purpose: nil, checked: true, locked: true,
                             need: "mandatory", state: "provider_missing", runs: "automatic",
                             requires: .init(modules: ["basal"]), templateID: nil, flowIDs: nil)
        let model = ConfigurationModelTestsHelpers.makeModel(ConfigurationTestHost(), snapshot: ConfigurationFlowsTestsHelpers.snapshot([flow]))
        let hosted = try await Hosted(page: ConfigurationPage(model: model, startRead: false, initialTab: .flows))
        defer { hosted.close() }
        try hosted.openFlowGroup("Automatic")
        #expect(hosted.visibleLabels.contains("Needs \(ModuleNames.name(for: "basal")), which home-mac doesn’t run."))
    }

@Test func theOfferedDirectionAppliesToBothListsAndCanBeUndoneBeforeSave() async throws {
        func row(_ id: String, checked: Bool, allowed: Bool) throws -> ConfigurationFlowsTestsHelpers.Wire.Flow {
            let object: [String: Any] = ["package": id, "title": id, "runs": "automatic", "need": "optional",
                                         "checked": checked, "locked": false, "state": allowed ? "needs_setup" : "served",
                                         "can_turn_on": !checked && allowed, "can_turn_off": checked && allowed]
            return try JSONDecoder().decode(ConfigurationFlowsTestsHelpers.Wire.Flow.self, from: JSONSerialization.data(withJSONObject: object))
        }
        let on = try row("Calendar", checked: true, allowed: true)
        let extra = try row("Reminder", checked: false, allowed: true)
        let denied = try row("Summary", checked: false, allowed: false)
        let snapshot = ConfigurationFlowsTestsHelpers.snapshot([on], other: [extra, denied])
        let host = ConfigurationTestHost()
        let model = ConfigurationModelTestsHelpers.makeModel(host, snapshot: snapshot)
        let hosted = try await Hosted(page: ConfigurationPage(model: model, startRead: false, initialTab: .flows))
        defer { hosted.close() }
        try hosted.openFlowGroup("Automatic")
        #expect(hosted.visibleLabels.contains("Needs setup"))
        for item in [on, extra] {
            let toggle = try #require(hosted.check(item.title))
            try #require(toggle.isEnabled)
            toggle.sendActions(for: .touchUpInside)
            #expect(model.draft.items[item.key]?.checked == !item.checked)
            let undo = try #require(hosted.check(item.title))
            try #require(undo.isEnabled)
            undo.sendActions(for: .touchUpInside)
            #expect(model.draft.items.isEmpty)
        }
        #expect(try #require(hosted.check(denied.title)).isEnabled == false)
        model.change(denied.key) { $0.checked = true }
        await model.save()
        #expect(await host.writes.isEmpty)

        var draft = ConfigurationDraft()
        draft.set(extra.key, in: snapshot) { $0.checked = true }
        let unavailable = ConfigurationFlowsTestsHelpers.snapshot([], other: [try row(extra.title, checked: false, allowed: false)])
        try #require(draft.count == 1)
        draft.rebase(on: unavailable)
        #expect(draft.items.isEmpty)
        #expect(unavailable.remaining(.init(checked: true), for: extra.key) == nil)
    }

@Test func otherFlowsDecodeFromTheRecordedSamples() throws {
        let preview = try ConfigurationSamples.snapshot("persona_defaults")
        #expect(preview.other?.flows?.map(\.package) == ["phone-template"])
        #expect(preview.allFlows.count == preview.flows.count + 1)
        #expect(try ConfigurationSamples.snapshot("fresh").other?.flows == [])
        let without = try ConfigurationTabsTests().overlay { result in
            result["other"] = ["capabilities": [Any](), "skills": [Any]()]
        }
        #expect(without.other?.flows == nil && without.allFlows == without.flows)
    }

    // MARK: Hosted

    @Test func confirmedIDsJoinOnlyTheOverviewForThisAgentOnThisComputer() async throws {
        let configuration = try ConfigurationSamples.configurationBody("default_head_configuration")
        let docs = ConfigurationFlowsTestsHelpers.copy("sample-docs-proposals-copy", template: "docs-proposals")
        let board = ConfigurationFlowsTestsHelpers.copy("board-tidy_5439ff4579b8eead", template: "board-tidy")
        let studio = try MadeOfComputer(configuration: configuration, overview: ConfigurationFlowsTestsHelpers.overview([docs]))
        let lodge = try MadeOfComputer(configuration: configuration, overview: ConfigurationFlowsTestsHelpers.overview([docs, board]))
        let here = ConfigurationPage(model: ConfigurationFlowsTestsHelpers.live(studio), startRead: false, initialTab: .flows)
        let there = ConfigurationPage(model: ConfigurationFlowsTestsHelpers.live(lodge, computerName: "Lodge"), startRead: false, initialTab: .flows)
        await here.model.refresh()
        await there.model.refresh()
        await there.flows?.refresh()
        #expect(here.flowFacts().available.first { $0.kind == .automatic }?.active == nil,
                "the unread page used the other computer's list")
        #expect(there.flowFacts().available.first { $0.kind == .automatic }?.active == 2)

        await here.flows?.refresh()
        let automatic = try #require(here.flowFacts().available.first { $0.kind == .automatic })
        #expect(automatic.settings.first { $0.item.package == "board-tidy" }?.active == nil,
                "the board copy was only listed on the other computer")
        #expect(automatic.settings.first { $0.item.package == "docs-proposals" }?.active == 1)
        #expect(automatic.active == 1)
        for computer in [studio, lodge] {
            #expect(await computer.overviewAgents == ["cedar"])
            #expect(await computer.configurationAgents == ["cedar"])
            #expect(!(await computer.methods).contains("persona.flows.list"))
            #expect(await computer.writes.isEmpty)
        }
    }

    /// Flows are read through the page's own computer only while the Flows tab shows; another tab and a closed
    /// page stop the reads, the template list is read once with the settings, and nothing is changed.
    @Test func flowsAreReadOnlyWhileTheirTabShowsAndNeverTwiceForTemplates() async throws {
        let computer = try MadeOfComputer(overview: ConfigurationFlowsTestsHelpers.overview([ConfigurationFlowsTestsHelpers.copy("r1", template: "phone-template")]))
        let model = ConfigurationFlowsTestsHelpers.live(computer)
        let page = ConfigurationPage(model: model)
        let flows = try #require(page.flows)
        flows.sleep = { _ in try? await Task.sleep(for: .milliseconds(25)) }
        let hosted = try await Hosted(page: page)
        defer { hosted.close(); model.stop() }
        try #require(page.view.window?.windowScene?.activationState == .foregroundActive, "the test scene isn't in the foreground")
        try await ConfigurationFlowsTestsHelpers.until { await computer.count(.agentConfiguration) >= 1 && model.snapshot != nil }
        try await Task.sleep(for: .milliseconds(250))
        #expect(await computer.count(.flowOverview) == 0, "the Tools tab read flows")

        try hosted.tap("Automations")
        try await ConfigurationFlowsTestsHelpers.until { await computer.count(.flowOverview) >= 3 }
        try hosted.tap("Tools")
        try await Task.sleep(for: .milliseconds(120))
        let away = await computer.count(.flowOverview)
        try await Task.sleep(for: .milliseconds(300))
        #expect(await computer.count(.flowOverview) == away, "flows kept being read on another tab")

        try hosted.tap("Automations")
        try await ConfigurationFlowsTestsHelpers.until { await computer.count(.flowOverview) > away }
        hosted.navigation.setViewControllers([UIViewController()], animated: false)
        try await Task.sleep(for: .milliseconds(120))
        let closed = await computer.count(.flowOverview)
        try await Task.sleep(for: .milliseconds(300))
        #expect(await computer.count(.flowOverview) == closed, "a closed page kept reading flows")
        #expect(await computer.count(.flowTemplates) == (await computer.count(.agentConfiguration)),
                "the Flows tab read the templates on its own")
        #expect(await computer.writes.isEmpty, "reading the Flows tab changed something")
        #expect(await computer.overviewAgents.allSatisfy { $0 == "cedar" }, "flows were read for another agent")
    }

@Test func aHirePreviewShowsOnlyWhatWillBeAvailableAndReadsNothing() async throws {
        let model = ConfigurationModel(preview: try ConfigurationSamples.snapshot("persona_defaults"), personaTitle: "SWE head", name: "CORAL")
        let page = ConfigurationPage(model: model)
        #expect(page.flows == nil, "a hire preview has flows to read")
        let hosted = try await Hosted(page: page)
        defer { hosted.close() }
        try hosted.tap("Automations")
        #expect(hosted.flowSections == ["Ready to add, 1", "Available to CORAL, 10"])
        #expect(!hosted.visibleLabels.contains("Reading automations…"))
        #expect(hosted.check("Fixture flow")?.isEnabled == false, "a preview row can be checked")
    }

    /// A failed first read says so and offers a retry, a failed refresh keeps the last list marked as older with
    /// its counts, an incomplete list says so and drops its counts, and a computer that doesn't share flows says
    /// so. None of them shows a zero it doesn't know.
    @Test func unreadStaleIncompleteAndUnavailableListsStayHonest() async throws {
        let computer = try MadeOfComputer(overview: ConfigurationFlowsTestsHelpers.overview([ConfigurationFlowsTestsHelpers.copy("r1", template: "phone-template")]))
        await computer.failOverview()
        let model = ConfigurationFlowsTestsHelpers.live(computer)
        await model.refresh()
        let page = ConfigurationPage(model: model, startRead: false, initialTab: .flows)
        let flows = try #require(page.flows)
        let hosted = try await Hosted(page: page)
        defer { hosted.close() }
        await flows.refresh()
        try await ConfigurationFlowsTestsHelpers.until { hosted.visibleLabels.contains("The automations could not be read yet.") }
        #expect(hosted.flowSections.first == "Active for CORAL", "an unread list showed a count")

        await computer.serveOverview(ConfigurationFlowsTestsHelpers.overview([ConfigurationFlowsTestsHelpers.copy("r1", template: "phone-template")]))
        try #require(hosted.button("Try again")).sendActions(for: .primaryActionTriggered)
        try await ConfigurationFlowsTestsHelpers.until { hosted.flowSections.first == "Active for CORAL, 1" }
        try hosted.openFlowGroup("On demand")
        #expect(hosted.flowGroups.contains("On demand, 1, CORAL can use the same automation more than once., 1 active"))

        await computer.failOverview()
        await flows.refresh()
        try await ConfigurationFlowsTestsHelpers.until { hosted.visibleLabels.contains("Showing the last automations read. The latest refresh failed.") }
        #expect(hosted.flowSections.first == "Active for CORAL, 1", "a failed refresh dropped the list it had")
        #expect(hosted.flowGroups.contains { $0.hasSuffix("1 active") }, "the older list lost its count")
        #expect(hosted.button("Try again") != nil)

        await computer.serveOverview(ConfigurationFlowsTestsHelpers.overview([ConfigurationFlowsTestsHelpers.copy("r1", template: "phone-template")], membership: "unavailable"))
        await flows.refresh()
        try await ConfigurationFlowsTestsHelpers.until { hosted.visibleLabels.contains(FlowsPage.membershipNote(computerName: "Studio")) }
        #expect(hosted.flowSections.first == "Active for CORAL", "an incomplete list was presented as a total")
        #expect(!hosted.flowGroups.contains { $0.contains("active") }, "an incomplete list was counted")
        #expect(hosted.check("Fixture flow")?.isEnabled == true, "a partial read took away a setting")

        let refused = try MadeOfComputer(overview: ConfigurationFlowsTestsHelpers.overview([]))
        await refused.stopOffering()
        let other = ConfigurationPage(model: ConfigurationFlowsTestsHelpers.live(refused), startRead: false, initialTab: .flows)
        let unavailable = try await Hosted(page: other)
        defer { unavailable.close() }
        await other.flows?.refresh()
        try await ConfigurationFlowsTestsHelpers.until { unavailable.visibleLabels.contains("Studio doesn't share its automations with this phone.") }
        #expect(unavailable.flowSections.first == "Active for CORAL")
        #expect(await refused.count(.flowOverview) == 0, "a computer without the read was called")
    }

@Test func aRepeatedCheckShowsItsScheduleAndStopConditionAndDoesNotCountDuplicates() async throws {
        let body = try FlowSamples.served("overview-first-match.json", method: .flowOverview)
        let overview = try JSONDecoder().decode(FlowOverview.self, from: body)
        let copy = try #require(overview.flows.first)
        #expect(ConfigurationFlowsTestsHelpers.facts([copy, copy]).active.map(\.id) == [copy.flowId])

        let computer = try MadeOfComputer(overview: body)
        let model = ConfigurationFlowsTestsHelpers.live(computer)
        await model.refresh()
        let page = ConfigurationPage(model: model, startRead: false, initialTab: .flows)
        let hosted = try await Hosted(page: page)
        defer { hosted.close() }
        let flows = try #require(page.flows)
        await flows.refresh()
        try await ConfigurationFlowsTestsHelpers.until { hosted.flowSections.first == "Active for CORAL, 1" }
        let row = try #require(hosted.foldControl("Check for the first review"))
        #expect(row.accessibilityLabel?.contains("A pull request gets feedback") == true)
        row.sendActions(for: .touchUpInside)
        #expect(hosted.visible.contains { $0.accessibilityLabel == "Runs, A pull request gets feedback" })
        #expect(hosted.visible.contains { $0.accessibilityLabel == "Stops, After the first match" })
    }

    /// Headings, kinds and copies fold on their own, and a repeat read keeps every fold, the staged change
    /// and the place on the page. An opened copy uses the template title from the settings' own read.
    @Test func foldsStagedChangesAndPlaceSurviveARepeatRead() async throws {
        let computer = try MadeOfComputer(overview: ConfigurationFlowsTestsHelpers.overview([
            ConfigurationFlowsTestsHelpers.copy("r1", template: "phone-template", purpose: "Tells CORAL when the report changes.", expires: 1_796_428_800_000),
            ConfigurationFlowsTestsHelpers.copy("p1", title: "Review new issues", state: FlowState.disabled),
        ]))
        let model = ConfigurationFlowsTestsHelpers.live(computer)
        await model.refresh()
        let page = ConfigurationPage(model: model, startRead: false, initialTab: .flows)
        let flows = try #require(page.flows)
        let hosted = try await Hosted(page: page, size: CGSize(width: 393, height: 520))
        defer { hosted.close() }
        await flows.refresh()
        try await ConfigurationFlowsTestsHelpers.until { hosted.flowSections.first == "Active for CORAL, 1" }
        #expect(hosted.flowSections == ["Active for CORAL, 1", "Not active, 1", "Available to CORAL, 3"])
        #expect(hosted.flowCopies == ["Fixture template, Made from Fixture template", "Review new issues, Paused"])

        try hosted.openFlowGroup("On demand")
        try #require(hosted.check("Fixture flow")).sendActions(for: .touchUpInside)
        #expect(model.draft.count == 1)
        #expect(hosted.check("Fixture flow")?.accessibilityValue == "On", "a checked setting moved or lost its check")
        try #require(hosted.foldControl("Fixture template")).sendActions(for: .touchUpInside)
        #expect(hosted.visible.contains { $0.accessibilityLabel == "What it does, Tells CORAL when the report changes." })
        #expect(hosted.visible.contains { $0.accessibilityLabel == "Current version, 1" })
        #expect(hosted.visible.contains { $0.accessibilityLabel?.hasPrefix("Expires, ") == true })
        try #require(hosted.foldControl("Not active")).sendActions(for: .touchUpInside)
        #expect(hosted.flowCopies == ["Fixture template, Made from Fixture template"], "closing a heading closed another")
        #expect(hosted.foldControl("Fixture template")?.accessibilityValue == "Expanded")
        #expect(hosted.foldControl("On demand")?.accessibilityValue == "Expanded")

        let scroll = try #require(hosted.scroll("flows"))
        scroll.contentOffset.y = max(0, min(80, scroll.contentSize.height - scroll.bounds.height))
        let place = scroll.contentOffset.y
        await flows.refresh()
        try await Task.sleep(for: .milliseconds(100))
        hosted.window.layoutIfNeeded()
        #expect(model.draft.count == 1, "a repeat read dropped the staged change")
        #expect(hosted.check("Fixture flow")?.accessibilityValue == "On")
        #expect(hosted.foldControl("Fixture template")?.accessibilityValue == "Expanded")
        #expect(hosted.foldControl("Not active, 1")?.accessibilityValue == "Collapsed")
        #expect(hosted.foldControl("On demand")?.accessibilityValue == "Expanded")
        #expect(scroll.contentOffset.y == place, "a repeat read moved the page")
        #expect(await computer.count(.flowTemplates) == 1, "a flows read read the templates again")
        #expect(await computer.writes.isEmpty)
    }

    /// Automation details opens the menu's flow sheet without a link back to these settings, and Uninstall hides while
    /// a change to the copy's own template waits, but not for an unrelated change.
    @Test func flowDetailsOpenTheSameSheetAndHideUninstallWhileItsTemplateChanges() async throws {
        let computer = try MadeOfComputer(overview: ConfigurationFlowsTestsHelpers.overview([ConfigurationFlowsTestsHelpers.copy("r1", template: "phone-template"),
                                                                    ConfigurationFlowsTestsHelpers.copy("i1", title: "Installed flow")]))
        let model = ConfigurationFlowsTestsHelpers.live(computer)
        await model.refresh()
        let page = ConfigurationPage(model: model, startRead: false, initialTab: .flows)
        let flows = try #require(page.flows)
        let hosted = try await Hosted(page: page)
        defer { hosted.close() }
        await flows.refresh()
        let templated = try #require(flows.flows.first { $0.flowId == "r1" })
        let installed = try #require(flows.flows.first { $0.flowId == "i1" })
        #expect(!page.flowChangePending(templated) && !page.flowChangePending(installed))
        model.change(.init(kind: .flow, id: "phone-template")) { $0.checked = true }
        #expect(page.flowChangePending(templated), "a staged change to the copy's template left Uninstall")
        #expect(!page.flowChangePending(installed), "an unrelated change hid Uninstall")

        try #require(hosted.foldControl("Installed flow")).sendActions(for: .touchUpInside)
        #expect(try await hosted.sheetOffersUninstall(page, from: "Automation details") == true)
        try #require(hosted.foldControl("Installed flow")).sendActions(for: .touchUpInside)
        try #require(hosted.foldControl("Fixture template")).sendActions(for: .touchUpInside)
        #expect(try await hosted.sheetOffersUninstall(page, from: "Automation details") == false)
        #expect(await computer.writes.isEmpty)
    }

@Test(arguments: FlowKeyWaitSamples.Event.allCases)
    func projectedCopiesShowTheirStatusButOfferNoDetails(_ event: FlowKeyWaitSamples.Event) async throws {
        let computer = try MadeOfComputer(overview: FlowKeyWaitSamples.served(event.firstFile))
        let flow = try FlowKeyWaitSamples.overviewRow(event.firstFile)
        let agentID = try #require(flow.owner)
        let model = ConfigurationModel(client: .init(management: computer),
                                       agent: .init(id: agentID, name: "CORAL", persona: nil, computer: "Studio", elsewhere: false))
        let flows = AgentFlowsModel(agentID: agentID, client: computer)
        let page = ConfigurationPage(model: model, startRead: false, initialTab: .flows, flows: flows)
        let hosted = try await Hosted(page: page, size: CGSize(width: 402, height: 874))
        defer { hosted.close() }
        await flows.refresh()
        try await ConfigurationFlowsTestsHelpers.until { hosted.flowCopies.contains { $0.contains(event.firstLine) } }
        let purpose = try #require(flow.purpose)
        let header = try #require(hosted.foldControl(purpose))
        #expect(header.accessibilityLabel?.hasPrefix(purpose + ", " + event.firstLine) == true)
        #expect(hosted.foldControl(flow.flowId) == nil)
        header.sendActions(for: .touchUpInside)
        hosted.window.layoutIfNeeded()
        #expect(hosted.foldControl(purpose)?.accessibilityValue == "Expanded")
        #expect(hosted.visibleLabels.filter { $0 == purpose }.count == 1)
        #expect(!hosted.visible.contains { $0.accessibilityLabel == "What it does, \(purpose)" })
        #expect(hosted.button("Automation details") == nil)
        #expect(!flows.offersUninstall(flow))
        page.presentFlowDetails(flow)
        #expect(page.presentedViewController == nil)
        #expect(await computer.count(.flowDetails) == 0)
    }

    /// A flow the persona doesn't declare shows under Ready to add with the purpose from the settings' own template
    /// read, and checking it stages the change in place for Save.
    @Test func readyToAddUsesTheTemplatePurposeAndStagesInPlace() async throws {
        let computer = try MadeOfComputer(configuration: ConfigurationSamples.configurationBody("default_head_configuration"),
                                          overview: ConfigurationFlowsTestsHelpers.overview([]))
        let model = ConfigurationFlowsTestsHelpers.live(computer)
        await model.refresh()
        let page = ConfigurationPage(model: model, startRead: false, initialTab: .flows)
        let hosted = try await Hosted(page: page)
        defer { hosted.close() }
        #expect(hosted.flowSections.contains("Ready to add, 1"))
        #expect(hosted.visibleLabels.contains("A test flow."), "the template's purpose is missing")
        let check = try #require(hosted.check("Fixture flow"))
        #expect(check.isEnabled && check.accessibilityValue == "Off")
        check.sendActions(for: .touchUpInside)
        #expect(model.draft.items[.init(kind: .flow, id: "phone-template")] == ConfigurationFlowsTestsHelpers.Wire.Change(checked: true))
        #expect(hosted.flowSections.contains("Ready to add, 1"), "a checked row moved out of Ready to add")
        #expect(hosted.check("Fixture flow")?.accessibilityValue == "On")
        #expect(hosted.labels.contains("1 change"))
        #expect(!hosted.visibleLabels.contains("Requires approval"), "approval was guessed")
        #expect(await computer.writes.isEmpty)
    }

    /// Review pictures of the tab in light, dark and the largest text, from recorded samples. They are written
    /// only when a picture folder is set.
    @Test(.enabled(if: TestRenders.isEnabled))
    func drawTheFlowsTabForReview() async throws {
        var copies: [Any] = []
        for file in ["overview-own-docs-proposals.json", "overview-own-remind-at.json", "overview-persona-title.json",
                     "overview-persona-off.json"] {
            let body = try #require(try JSONSerialization.jsonObject(with: FlowSamples.data(file)) as? [String: Any])
            let listed = try #require(body["flows"] as? [[String: Any]])
            copies += listed.filter { $0["owner"] as? String == "agent_phone_owner" }
        }
        let overview = try JSONSerialization.data(withJSONObject: ["as_of_ms": 1_777_593_600_000, "flows": copies])
        let computer = try MadeOfComputer(configuration: ConfigurationSamples.configurationBody("default_head_configuration"),
                                          overview: overview)
        let model = ConfigurationModel(client: .init(management: computer),
                                       agent: .init(id: "agent_phone_owner", name: "CORAL", persona: "SWE head", computer: "Studio", elsewhere: false))
        await model.refresh()
        let folder = try #require(try TestRenders.folder("single-flows-built-1213"))
        for (name, style, category) in [("light", UIUserInterfaceStyle.light, UIContentSizeCategory.large),
                                        ("dark", .dark, .large), ("largest-text", .light, .accessibilityExtraExtraExtraLarge)] {
            let page = ConfigurationPage(model: model, startRead: false, tint: CreatureTint(hue: 0.785, accentSaturation: 0.50),
                                         initialTab: .flows)
            let hosted = try await Hosted(page: page, size: CGSize(width: 402, height: 874), category: category, style: style)
            defer { hosted.close() }
            await page.flows?.refresh()
            try await ConfigurationFlowsTestsHelpers.until { hosted.flowSections.first?.hasPrefix("Active for CORAL, ") == true }
            if category == .large {
                try #require(hosted.foldControl("Review docs proposals")).sendActions(for: .touchUpInside)
                if style == .light { try hosted.openFlowGroup("Automatic") }
            }
            try await Task.sleep(for: .milliseconds(400))
            hosted.window.layoutIfNeeded()
            let capture = try UIKitComparison.capture(hosted.window)
            try capture.png.write(to: folder.appendingPathComponent("flows-tab-\(name).png"))
        }
    }

    static func setting(_ package: String, runs: String?, checked: Bool = false, locked: Bool = false,
                        need: String? = "optional", state: String = "served", purpose: String? = nil,
                        templateID: String? = nil, flowIDs: [String]? = nil) -> ConfigurationFlowsTestsHelpers.Wire.Flow {
        ConfigurationFlowsTestsHelpers.Wire.Flow(package: package, title: package, purpose: purpose, checked: checked, locked: locked, need: need,
                  state: state, runs: runs, requires: nil, templateID: templateID, flowIDs: flowIDs)
    }
}
