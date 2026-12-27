import Testing
import UIKit
@testable import Alfonso

@MainActor @Suite(.serialized)
struct FlowBrowserTests {
    @Test func namesUseTheProfileZoneAndPhoneLocale() throws {
        let iso = ISO8601DateFormatter()
        func date(_ string: String) throws -> Date { try #require(iso.date(from: string)) }
        let now = try date("2026-12-03T16:00:00Z")
        let berlin = FlowDateText(now: now, zoneID: "Europe/Berlin", locale: Locale(identifier: "en_GB"), phoneZone: .gmt)
        let phone = FlowDateText(now: now, zoneID: nil, locale: Locale(identifier: "en_US"), phoneZone: .gmt)
        #expect(berlin.namePart(FlowBrowserFixture.ms(try date("2026-12-03T17:00:00Z"))) == "18:00")
        #expect(berlin.namePart(FlowBrowserFixture.ms(try date("2026-12-04T04:00:00Z"))) == "05:00 tomorrow")
        #expect(berlin.namePart(FlowBrowserFixture.ms(try date("2026-12-02T13:00:00Z"))) == "14:00 yesterday")
        #expect(berlin.namePart(FlowBrowserFixture.ms(try date("2026-12-05T17:00:00Z"))) == "18:00 on 5 Dec")
        #expect(berlin.namePart(FlowBrowserFixture.ms(try date("2027-12-05T17:00:00Z"))) == "18:00 on 5 Dec 2027")
        let formatted = phone.namePart(FlowBrowserFixture.ms(try date("2026-12-03T18:00:00Z")))
        #expect(formatted.replacingOccurrences(of: "\u{202F}", with: " ") == "6:00 PM")
        let copy = FlowSummary(flowId: "copy-id", template: "remind-at")
        let template = FlowTemplate(name: "remind-at", title: "Reminders", purpose: nil, icon: nil, version: 1,
                                    copies: 1, params: [], madeBy: .init())
        #expect(FlowPresentation.name(copy, template: template, dates: berlin) == "Reminders")
        let parts = FlowName(text: "Basal's UTC fallback", parts: [
            .init(text: "Remind MC at "), .init(timeMs: FlowBrowserFixture.ms(try date("2026-12-03T17:00:00Z"))),
        ])
        #expect(FlowPresentation.name(.init(flowId: "copy-id", name: parts), template: nil, dates: berlin) == "Remind MC at 18:00")
    }

    @Test func aCopyUsesItsTemplateTitleOrRecordedTitleRatherThanAPackageKey() throws {
        func first(_ file: String) throws -> FlowSummary {
            let body = try FlowSamples.served(file, method: .flowOverview)
            return try #require(JSONDecoder().decode(FlowOverview.self, from: body).flows.first)
        }
        let docs = try first("overview-own-docs-proposals.json")
        let off = try first("overview-persona-off.json")
        let template = FlowTemplate(name: "phone-persona", title: "Project updates", purpose: nil, icon: nil,
                                    version: 1, copies: 1, params: [], madeBy: .init())
        let index = FlowCatalogIndex(computers: [("studio", "Studio", [template])])
        let dates = FlowDateText(now: FlowBrowserFixture.now, zoneID: nil)
        let lookup = FlowLookup(catalog: index, dates: dates, agentName: { _ in nil })
        #expect(lookup.name(.init(flow: off, computerID: "studio", computerName: "Studio")) == "Project updates")
        #expect(FlowPresentation.name(docs, template: nil, dates: dates) == "Review docs proposals")
        #expect(FlowPresentation.name(off, template: nil, dates: dates) == off.flowId)
    }

    @Test func provenanceNeverAttributesAnOperatorCopyToItsTarget() {
        let dates = FlowDateText(now: FlowBrowserFixture.now, zoneID: FlowBrowserFixture.zone)
        func origin(_ maker: FlowMaker?) -> String? {
            FlowPresentation.cameFrom(.init(flowId: "copy", owner: "ALF", template: "remind-at", madeBy: maker),
                                      template: nil, personaName: { $0 }, agentName: { $0 }, dates: dates)
        }
        #expect(origin(.init(kind: "operator")) == "Made from remind-at by you")
        #expect(origin(.init(kind: "agent", agentID: "MC")) == "Made from remind-at by MC")
        #expect(origin(nil) == "Made from remind-at", "The copy's owner is not evidence of who made it")
        #expect(origin(.init(kind: "new_kind")) == "Made from remind-at")
        let off = FlowSummary(flowId: "persona", owner: "ALF", persona: .init(id: "alfonso", package: "tidy", off: true))
        #expect(!FlowPresentation.offersUninstall(off, computerServesUninstall: true))
        #expect(FlowPresentation.cardStatus(off, audience: "ALF", agentName: { $0 }) == "Turned off for ALF")
        #expect(FlowPresentation.makers(.init(agents: true, personas: ["alfonso"]), personaName: { $0 }) == "Every Fonso may make one")
        #expect(FlowPresentation.makers(.init(personas: ["alfonso", "docs", "review"]), personaName: { $0 })
                == "Every Fonso with the alfonso, docs or review persona may make one")
    }

    @Test func aRepeatedFlowIsNotWaitingForAOneTimeRun() throws {
        let body = Data(#"""
        {"flow_id":"twice","state":"enabled","trigger":"at 2026-05-01 00:30:00 UTC",
         "when":{"schedule":{"at":"2026-05-01T00:30:00Z"},"events":[{"module":"plexus","name":"pull_request_review"}],"repeats":true}}
        """#.utf8)
        let flow = try JSONDecoder().decode(FlowSummary.self, from: body)
        #expect(!FlowPresentation.isWaiting(flow))
    }

    @Test func whenAndWhyAFlowRunsUseTheRecordedTriggerNotTheTemplateTitle() throws {
        let now = try #require(ISO8601DateFormatter().date(from: "2026-04-30T18:00:00Z"))
        let home = try #require(TimeZone(identifier: "Europe/Madrid"))
        let madrid = FlowDateText(now: now, zoneID: "Europe/Madrid", locale: Locale(identifier: "en_GB"), phoneZone: home)
        let away = FlowDateText(now: now, zoneID: "Europe/Madrid", locale: Locale(identifier: "en_GB"), phoneZone: .gmt)
        let utc = FlowDateText(now: now, zoneID: nil, locale: Locale(identifier: "en_GB"), phoneZone: .gmt)
        func first(_ filename: String) throws -> FlowSummary {
            let body = try FlowSamples.served(filename, method: .flowOverview)
            let list = try JSONDecoder().decode(FlowOverview.self, from: body)
            return try #require(list.flows.first)
        }
        let reminder = try first("overview-own-remind-at.json")
        #expect(FlowPresentation.isWaiting(reminder) && FlowPresentation.isReminder(reminder))
        #expect(FlowPresentation.scheduleText(reminder, dates: madrid) == "Tomorrow at 02:30")
        #expect(FlowPresentation.scheduleText(reminder, dates: away) == "Tomorrow at 02:30 (Europe/Madrid)")
        let repeating = try FlowDetails(reply: FlowSamples.served("details-catalog-template.json", method: .flowDetails)).flow
        #expect(!FlowPresentation.isReminder(repeating))
        #expect(FlowPresentation.scheduleText(repeating, dates: madrid) == "Every minute")
        let cron = try first("overview-own-cron.json")
        #expect(FlowPresentation.scheduleText(cron, dates: madrid) == "Weekdays at 09:30")
        #expect(FlowPresentation.scheduleText(cron, dates: away) == "Weekdays at 09:30 (Europe/Madrid)")
        #expect(FlowPresentation.scheduleText(cron, dates: utc) == "Weekdays at 09:30 (Europe/Madrid)")
        let firstMatch = try first("overview-first-match.json")
        let proposal = try first("overview-own-docs-proposals.json")
        for flow in [proposal, firstMatch] {
            #expect(FlowPresentation.scheduleText(flow, dates: madrid) == "A pull request gets feedback")
        }
        #expect(FlowPresentation.stopText(firstMatch) == "After the first match")
        #expect(FlowPresentation.stopText(proposal) == nil)
    }

    /// The desktop's own cases (`times.rs`, `a_schedule_reads_in_words`).
    @Test func aCronScheduleReadsInTheDesktopsWords() throws {
        let home = try #require(TimeZone(identifier: "Europe/Madrid"))
        let dates = FlowDateText(now: FlowBrowserFixture.now, zoneID: "Europe/Madrid", phoneZone: home)
        for (cron, zone, words) in [
            ("* * * * *", "UTC", "Every minute"), ("*/10 * * * *", "UTC", "Every 10 minutes"),
            ("0 */3 * * *", "Europe/Madrid", "Every 3 hours"), ("15 * * * *", "UTC", "Every hour"),
            ("30 9 * * *", "Europe/Madrid", "Daily at 09:30"), ("30 9 * * *", "UTC", "Daily at 09:30 (UTC)"),
            ("0 9 * * 1", "Europe/Madrid", "Every Monday at 09:00"), ("0 8 * * 7", "UTC", "Every Sunday at 08:00 (UTC)"),
            ("0 8 * * 0", "Europe/Madrid", "Every Sunday at 08:00"),
        ] { #expect(dates.recurringTime(cron, zone: zone) == words, "\(cron)") }
        for cron in ["0 9 1 * *", "0 8 * * 1-6", "0 8 * * MON-FRI", "0 8,20 * * *", "60 8 * * *", "0 24 * * *", "0 8 * * 8", "*/0 * * * *", "0 8 * *"] {
            #expect(dates.recurringTime(cron, zone: "UTC") == nil, "\(cron)")
        }
    }

    /// A Fonso's own copy of a template that its persona brings names the
    /// persona, too. It's still the Fonso's own, and can be uninstalled.
    @Test(arguments: [
        ("overview-own-remind-at.json", false), ("overview-managed-by-persona.json", true), ("overview-persona-title.json", true),
    ])
    func onlyWhatThePersonaRunsStandsUnderIt(_ sample: String, isPersonas: Bool) throws {
        let flow = try #require(JSONDecoder().decode(FlowOverview.self, from: FlowSamples.served(sample, method: .flowOverview)).flows.first)
        #expect(flow.persona != nil)
        let group = LocatedFlow(flow: flow, computerID: "a", computerName: "Studio").group
        if case .persona = group { #expect(isPersonas) } else { #expect(!isPersonas && group == .template("remind-at")) }
        #expect(FlowPresentation.offersUninstall(flow, computerServesUninstall: true) != isPersonas)
    }

    @Test func aFlowPausedBecauseItFailsSaysPaused() {
        func flow(_ state: String) -> FlowSummary {
            FlowSummary(flowId: "f", state: state, trigger: "Every hour", lastRun: FlowLastRun(atMs: 0, outcome: "failed"))
        }
        func status(_ state: String) -> String {
            FlowPresentation.cardStatus(flow(state), audience: "Juniper", agentName: { _ in nil })
        }
        #expect(status(FlowState.disabled) == "Paused" && status(FlowState.enabled) == "Last run failed")
        #expect(!FlowListFilter.failed.includes(flow(FlowState.disabled)) && FlowListFilter.failed.includes(flow(FlowState.enabled)))
        #expect(FlowListFilter.paused.includes(flow(FlowState.disabled)))
    }

    @Test func schedulesDoNotLoseTheirZoneOrSecondaryTrigger() {
        let dates = FlowDateText(now: FlowBrowserFixture.now, zoneID: "Europe/Madrid")
        func words(cron: String? = nil, zone: String? = nil, interval: String? = nil, event: FlowTrigger.Event? = nil) -> String? {
            let schedule = cron == nil && interval == nil ? nil : FlowTrigger.Schedule(cron: cron, tz: zone, interval: interval, at: nil)
            let when = FlowTrigger(schedule: schedule, events: event.map { [$0] }, repeats: true)
            let flow = FlowSummary(flowId: "f", trigger: "Full description", when: when)
            return FlowPresentation.scheduleText(flow, dates: dates)
        }
        let proposal = FlowTrigger.Event(module: "magic-context", name: "docs_proposal")
        let review = FlowTrigger.Event(module: "magic-context", name: "memory_keeper_list")
        #expect(words(cron: "0 8 * * *") == "Daily at 08:00 (UTC)")
        #expect(words(interval: "5m") == "Every 5 minutes")
        #expect(words(event: proposal) == "New proposal from Context and Memory Manager")
        #expect(words(event: review) == "When Context and Memory Manager’s memory review has items")
        #expect(words(interval: "1h5m") == "Full description")
        #expect(words(cron: "*/10 8 * * *") == "Full description")
        #expect(words(cron: "0 8 * * *", zone: "Unknown/Zone") == "Full description")
        #expect(words(event: .init(module: "other", name: "docs_proposal")) == "Full description")
        #expect(words(interval: "5m", event: proposal) == "Full description")
    }

    @Test func makerTitlesFollowThePersonaListAndFallBackIndividually() {
        let makers = FlowTemplate.Makers(personas: ["review", "docs", "alfonso"],
                                         personaTitles: ["review": "Reviewer", "alfonso": "Alfonso", "unlisted": "Ignored"])
        #expect(FlowPresentation.makers(makers, personaName: { $0 })
                == "Every Fonso with the Reviewer, docs or Alfonso persona may make one")
    }

    @Test func lucideAcceptsPublishedNamesWithoutAnAppAllowlist() {
        #expect(FlowIcons.image("a-arrow-down") != nil)
        #expect(FlowIcons.image("alarm-clock") != nil)
        #expect(FlowIcons.image("this-icon-is-not-published") == nil)
        #expect(FlowIcons.image(nil) == nil)
    }

    @Test func thePinnedPersonaTemplateOpensItsPersonaGroupAndMixedCopiesStayTogether() throws {
        let overview = try JSONDecoder().decode(FlowOverview.self, from: FlowSamples.served(
            "overview-copies-and-removed.json", method: .flowOverview))
        let templates = try JSONDecoder().decode(FlowTemplates.self, from: FlowSamples.served("templates.json", method: .flowTemplates))
        let catalog = FlowCatalogIndex(computers: [("studio", "Studio", templates.templates)])
        let lookup = FlowLookup(catalog: catalog, dates: FlowDateText(now: FlowBrowserFixture.now, zoneID: nil), agentName: { $0 })
        let item = try #require(catalog.listed.first { $0.id == "phone-persona" })
        let rows = overview.flows.map { LocatedFlow(flow: $0, computerID: "studio", computerName: "Studio") }
        let group = lookup.group(for: item, rows: rows)
        #expect(group.id == .persona(id: "docs", package: "phone-persona"))
        #expect(group.copies.map(\.flow.flowId) == ["phone-persona_44946cad107a11de"])
        #expect(group.badge(personaName: { $0 }) == "docs persona")
        let untitled = try #require(group.copies.first?.flow)
        #expect(FlowPresentation.cameFrom(untitled, template: nil, personaName: { $0 }, agentName: { $0 }, dates: lookup.dates)
                == "Comes with the docs persona")

        let titledOverview = try JSONDecoder().decode(FlowOverview.self, from: FlowSamples.served(
            "overview-persona-title.json", method: .flowOverview))
        let titled = try #require(titledOverview.flows.first)
        let titledGroup = lookup.group(for: item, rows: rows + [LocatedFlow(flow: titled, computerID: "desk", computerName: "Desk")])
        #expect(titledGroup.id == group.id)
        #expect(titledGroup.badge(personaName: { $0 }) == "Docs Helper persona")

        let templateCopy = LocatedFlow(flow: .init(flowId: "another", template: "phone-persona"), computerID: "desk", computerName: "Desk")
        let mixed = lookup.group(for: item, rows: rows + [templateCopy])
        #expect(mixed.id == .template("phone-persona"))
        #expect(mixed.copies.map(\.flow.flowId) == ["phone-persona_44946cad107a11de", "another"])
        #expect(lookup.groups(rows + [templateCopy]).filter { $0.copies.contains(templateCopy) || $0.id == group.id }.count == 2)
    }

    @Test func anUnansweredComputerDoesNotHideTheOthersOrGetAnOldBasalLine() async {
        let models = [FlowBrowserFixture(.old), FlowBrowserFixture(.refused), FlowBrowserFixture(.noBasal),
                      FlowBrowserFixture(.offline), FlowBrowserFixture(.available), FlowBrowserFixture(.available)]
        let names = ["Old computer", "Refused computer", "Without Basal", "Offline computer", "Studio", "Desk"]
        let computers = zip(names, models).map { FlowsModel.Computer(id: $0.0, name: $0.0, client: $0.1) }
        let model = FlowsModel(computers: computers)
        let catalog = FlowCatalog()
        async let overview: Void = model.refresh()
        async let templates: Void = catalog.refresh(computers)
        _ = await (overview, templates)
        #expect(catalog.unavailableNames(computers: computers, answered: model.answeredComputers) == ["Old computer", "Refused computer"])
        #expect(model.served["Without Basal"]?.unavailable == true)
        #expect(model.served["Offline computer"]?.lastReadFailed == true)
        let browser = FlowBrowserData(model: model, catalog: catalog, zoneID: { nil }, agentName: { $0 }, personaName: { $0 }, avatar: { _ in nil })
        let reminders = browser.groups(lookup: browser.lookup(now: FlowBrowserFixture.now)).first { $0.id == .template("remind-at") }
        #expect(reminders?.copies.count == 164)
        #expect(reminders?.singleComputer == nil)
        #expect(Set(reminders?.copies.map(\.id).filter { $0.flow == "remind-at_0" } ?? []).count == 4)
        #expect(catalog.index(computers: computers).listed.first?.copies == 82)
        #expect(await models[2].reads.isEmpty)
    }

    /// With several computers, a missing list looks like a computer without flows unless the page names it.
    @Test func thePageNamesEachComputerWhoseFlowsAreMissingOrOld() async throws {
        let desk = FlowBrowserFixture()
        let host = try await TestPage(client: FlowBrowserFixture(), others: [
            "Workshop": FlowBrowserFixture(.offline), "Attic": FlowBrowserFixture(.noBasal), "Desk": desk,
        ])
        defer { host.close() }
        #expect(host.labels.contains("Workshop didn't answer. Its automations aren't in this list."))
        #expect(host.labels.contains("Attic doesn't share its automations with this phone."))
        #expect(!host.labels.contains { $0.hasPrefix("Desk didn't") || $0.hasPrefix("Studio didn't") })

        await desk.disconnect()
        await host.page.model.refresh()
        let read = Date(timeInterval: -180, since: FlowBrowserFixture.now)
        let line = "Desk didn't answer. Its automations are from \(PermissionsPresentation.clock(read))."
        #expect(await WatchTestSupport.eventually { host.labels.contains(line) }, "\(host.labels.filter { $0.contains("Desk") })")
    }

    @Test func noBasalKeepsTheOldPageInBothTabsButOlderBasalGetsTheTemplatesLine() async throws {
        for variant in [FlowBrowserFixture.Catalog.noBasal, .old, .refused] {
            let fixture = try await TestPage(client: FlowBrowserFixture(variant, removedCount: 0))
            defer { fixture.close() }
            if variant == .noBasal {
                #expect(fixture.labels.contains("Studio doesn't share its automations with this phone."))
            } else {
                #expect(fixture.labels.contains(where: { $0.hasPrefix("remind-at,") }))
            }
            #expect(!fixture.labels.contains("Templates aren't available on Studio."))
            try fixture.tap("Templates")
            #expect(fixture.labels.contains("Templates aren't available on Studio.") == (variant != .noBasal))
            #expect(fixture.labels.contains("Studio doesn't share its automations with this phone.") == (variant == .noBasal))
            #expect(!fixture.labels.contains(where: { $0.contains("Internal test refusal") || $0.contains("not_permitted") }))
        }
    }

    @Test func aPersonaCopyOpensFlowSettingsEvenWhenAlreadyOff() async throws {
        let host = try await TestPage(client: FlowBrowserFixture())
        defer { host.close() }
        let computer = ConfigurationTestHost()
        host.page.configurationTarget = { id, computerID in
            guard id == "AFT", computerID == "studio" else { return nil }
            return (ConfigurationClient(management: computer), .init(id: "agent_00000002", name: id,
                persona: nil, computer: "Studio", elsewhere: false))
        }
        try host.tap("Tidy this Fonso's board,", prefix: true)
        try await host.wait { host.top is FlowGroupPage && host.labels.contains { $0.contains("Turned off for AFT") } }
        try host.tap("Tidy AFT's board,", prefix: true)
        try await host.wait { host.sheet != nil && host.labels.contains("Came from, Comes with the Alfonso persona") }
        #expect(!host.labels.contains { $0.contains("Turn it off") })
        try host.tap("Open AFT’s automation settings")
        let sheet = try #require(host.sheet)
        let nav = try #require(sheet.presentedViewController as? UINavigationController)
        let page = try #require(nav.topViewController as? ConfigurationPage)
        defer { page.model.stop() }
        try await host.wait { page.model.snapshot != nil && nav.transitionCoordinator == nil }
        #expect(page.selectedTab == .flows)
        // The kinds under Available start folded, so the on-demand flow shows once its kind is opened.
        let onDemand = try #require(ConfigurationModelTests.descendants(page.view).compactMap { $0 as? UIControl }
            .first { $0.accessibilityLabel?.hasPrefix("On demand, 1") == true })
        onDemand.sendActions(for: .touchUpInside)
        #expect(host.visibleViews.contains { ($0 as? UILabel)?.text == "Fixture flow" })
        try ConfigurationModelTests.tapTab("Tools", in: page)
        await page.model.refresh()
        #expect(page.selectedTab == .tools)
        #expect(await computer.writes.isEmpty)
        await withCheckedContinuation { done in nav.dismiss(animated: false) { done.resume() } }
        await withCheckedContinuation { done in sheet.dismiss(animated: false) { done.resume() } }
    }

    @Test func settingsOpenedFromAFlowDoNotAcceptSaveAfterTheFonsoMovesAwayAndBack() async throws {
        let host = try await TestPage(client: FlowBrowserFixture())
        defer { host.close() }
        let computer = ConfigurationTestHost()
        let skill = ConfigurationWire.ItemKey(kind: .skill, id: "fixture-notes")
        let inventory = ConfigurationSamples.skillInventory("original", [ConfigurationSamples.skill()])
        await computer.serveConfiguration(try ConfigurationSamples.skillBody(inventory))
        var epoch: Int64 = 10
        host.page.configurationTarget = { id, computerID in
            guard id == "AFT", computerID == "studio" else { return nil }
            return (ConfigurationClient(management: computer), .init(id: "agent_00000002", name: id,
                persona: nil, computer: "Studio", elsewhere: false, residenceEpoch: epoch))
        }
        try host.tap("Tidy this Fonso's board,", prefix: true)
        try await host.wait { host.top is FlowGroupPage && host.labels.contains { $0.contains("Turned off for AFT") } }
        try host.tap("Tidy AFT's board,", prefix: true)
        try await host.wait { host.sheet != nil && host.labels.contains("Came from, Comes with the Alfonso persona") }
        try host.tap("Open AFT’s automation settings")
        let sheet = try #require(host.sheet)
        let nav = try #require(sheet.presentedViewController as? UINavigationController)
        let page = try #require(nav.topViewController as? ConfigurationPage)
        defer { page.model.stop() }
        try await host.wait { page.model.snapshot?.skillInventory?.revision == "original" && nav.transitionCoordinator == nil }
        let gate = ConfigurationReplyGate()
        defer { gate.release() }
        await computer.holdConfigureReply(gate)
        page.model.changeSkill(skill, to: "pinned", reviewedRevision: "original")
        let save = Task { await page.model.save() }
        try #require(await WatchTestSupport.eventually { await computer.writes == [.agentConfigure] })
        epoch = 12
        gate.release()
        await save.value

        #expect(page.model.moving)
        #expect(page.model.status == ConfigurationWords.moving)
        #expect(page.model.draft.items[skill] == nil)
        #expect(!page.model.canSave)
        #expect(await computer.configurationReads == 1, "No read back to the old residence after the save reply")
        await page.model.refresh()
        #expect(await computer.configurationReads == 1)
        await withCheckedContinuation { done in nav.dismiss(animated: false) { done.resume() } }
        await withCheckedContinuation { done in sheet.dismiss(animated: false) { done.resume() } }
    }

    @Test func realButtonsOpenAndCloseTheGroupTemplateFlowSheetAndRemovedPages() async throws {
        let host = try await TestPage(client: FlowBrowserFixture(removedCount: 51))
        defer { host.close() }
        let filter = try host.button("Filter: All automations")
        try host.checkHit(filter)
        #expect(filter.showsMenuAsPrimaryAction)
        let menus = try #require(filter.menu?.children as? [UIMenu])
        #expect(menus.map { $0.children.map(\.title) } == [["All", "Running", "Paused", "Failed"],
            ["Every Fonso"] + FlowBrowserFixture.agentIDs])

        try host.tap("Reminders,", prefix: true)
        try await host.wait { host.top is FlowGroupPage }
        try await host.wait { host.labels.contains(where: { $0.hasPrefix("Remind MC at ") }) }
        try host.tap(TestPage.firstReminder + ",", prefix: true)
        try await host.wait { host.sheet != nil && host.labels.contains("Manifest") }
        try host.tap("Manifest")
        #expect(host.labels.contains { $0.contains("\"purpose\"") })
        try host.tap("Uninstall")
        try await host.wait { host.sheet?.presentedViewController is PaperConfirmationController }
        let confirmation = try #require(host.sheet?.presentedViewController)
        let cancel = try #require(host.visibleViews.compactMap { $0 as? PaperButton }.first { $0.accessibilityLabel == "Cancel" })
        try host.checkHit(cancel)
        try #require(cancel.accessibilityActivate())
        try await host.wait {
            confirmation.presentingViewController == nil && confirmation.transitionCoordinator == nil
                && host.sheet?.presentedViewController == nil && host.labels.contains("Close")
        }
        let reminderSheet = try #require(host.sheet)
        try host.tap("Close")
        try await host.wait {
            host.sheet == nil && reminderSheet.presentingViewController == nil && reminderSheet.transitionCoordinator == nil
        }
        try host.tap("Back")
        try await host.wait { host.top === host.page }

        #expect(try host.button("Tidy this Fonso's board,", prefix: true).accessibilityLabel?.contains("Alfonso persona") == true)
        try host.tap("Tidy this Fonso's board,", prefix: true)
        try await host.wait { host.top is FlowGroupPage && host.labels.contains(where: { $0.contains("Turned off for AFT") }) }
        #expect(host.labels.contains("Alfonso persona"))
        try host.tap("Tidy AFT's board,", prefix: true)
        try await host.wait { host.sheet != nil && host.labels.contains("Agent Coordination puts this automation back if it's removed.") }
        #expect(host.labels.contains("Came from, Comes with the Alfonso persona"))
        #expect(!host.labels.contains("Uninstall"))
        let personaSheet = try #require(host.sheet)
        try host.tap("Close")
        try await host.wait {
            host.sheet == nil && personaSheet.presentingViewController == nil && personaSheet.transitionCoordinator == nil
        }
        try host.tap("Back")
        try await host.wait { host.top === host.page }

        try host.tap("Templates")
        let maker = "Every Fonso with the Alfonso persona may make one"
        #expect(try host.button("Reminders,", prefix: true).accessibilityLabel?.contains(maker) == true)
        try host.tap("Reminders,", prefix: true)
        try await host.wait { host.top is FlowTemplatePage && host.labels.contains("Show its automations") }
        #expect(host.labels.contains("Who may use it, \(maker)"))
        try host.tap("Show its automations")
        try await host.wait { host.top is FlowGroupPage }
        try host.tap("Back")
        try await host.wait { host.top is FlowTemplatePage }
        try host.tap("Back")
        try await host.wait { host.top === host.page }
        try host.tap("Automations")

        #expect(await host.client.reads.filter(\.includesRemoved).isEmpty)
        host.scrollToEnd()
        try host.tap("Removed · 51")
        try await host.wait { host.top is RemovedFlowsPage && host.labels.contains { $0.hasPrefix("Remind") } }
        #expect(host.labels.contains { $0.hasPrefix("Docs proposals for MC's project, Alfonso persona,") })
        let first = await host.client.reads.filter(\.includesRemoved)
        #expect(first.map(\.limit) == [50] && first.map(\.cursor) == [nil])
        host.scrollToEnd()
        try await host.wait { await host.client.reads.filter(\.includesRemoved).count == 2 }
        #expect(await host.client.reads.filter(\.includesRemoved).last?.cursor == "50")
        try host.tap("Back")
        try await host.wait { host.top === host.page }
    }

    @Test func removedKeepsEachCursorAndTheServerOrderSeparate() async {
        let studio = FlowBrowserFixture(removedCount: 51)
        let desk = FlowBrowserFixture(removedCount: 53)
        let computers: [FlowsModel.Computer] = [.init(id: "studio", name: "Studio", client: studio), .init(id: "desk", name: "Desk", client: desk)]
        let model = RemovedFlowsModel(computers: computers, counts: ["studio": 51, "desk": 53])
        #expect(await studio.reads.isEmpty)
        #expect(await desk.reads.isEmpty)
        await model.loadFirstPages()
        #expect(model.sections.map(\.name) == ["Studio", "Desk"])
        #expect(model.sections.map(\.footer) == ["Showing the newest 50 of 51.", "Showing the newest 50 of 53."])
        #expect(model.sections[0].rows.map(\.flow.flowId) == (0..<50).map { "removed_\($0)" })
        await model.loadPage("desk")
        #expect(model.sections.map(\.footer) == ["Showing the newest 50 of 51.", nil])
        #expect(model.sections[1].rows.map(\.computerID) == Array(repeating: "desk", count: 53))
        #expect(await studio.reads.map(\.cursor) == [nil])
        #expect(await desk.reads.map(\.cursor) == [nil, "50"])
    }

    @Test func typingSearchKeepsTheSoftwareKeyboardWhileMatchingCopiesChange() async throws {
        guard ProcessInfo.processInfo.environment["ALFONSO_SOFTWARE_KEYBOARD_TESTS"] == "1" else { return }
        let host = try await TestPage(client: FlowBrowserFixture())
        defer { host.close() }
        let field = try #require(host.visibleViews.compactMap { $0 as? UITextField }.first)
        try host.checkHit(field)
        try #require(field.becomeFirstResponder())
        try await host.wait { host.page.view.keyboardLayoutGuide.layoutFrame.height > 100 }
        try await host.wait { host.page.scroll.frame.maxY <= host.page.view.keyboardLayoutGuide.layoutFrame.minY + 1 }
        for letter in "gate" {
            field.insertText(String(letter))
            try await host.wait { field.isFirstResponder && host.page.view.keyboardLayoutGuide.layoutFrame.height > 100 }
        }
        #expect(host.visibleViews.contains { $0 === field })
        #expect(host.labels.contains { $0.contains("Check the gate on release-12.") })
        #expect(host.labels.contains { $0.contains("Check the rc-13 gate.") })
        #expect(!host.labels.contains { $0.hasPrefix("Tidy this Fonso's board") })
        let highlight = host.visibleViews.compactMap { ($0 as? UILabel)?.attributedText }
            .first { $0.string == "Check the gate on release-12." }
        let text = try #require(highlight)
        let range = (text.string as NSString).range(of: "gate")
        let font = try #require(text.attribute(.font, at: range.location, effectiveRange: nil) as? UIFont)
        #expect(font.fontDescriptor.symbolicTraits.contains(.traitBold))
        try host.tap("Clear search")
        #expect(field.isFirstResponder && (field.text ?? "").isEmpty)
        field.insertText("Wednesday priority")
        #expect(host.labels.contains { $0.contains("Wednesday priority") && $0.contains("Remind MC") })
    }
}

@MainActor
final class TestPage {
    static var firstReminder: String {
        let now = FlowBrowserFixture.now
        let dates = FlowDateText(now: now, zoneID: FlowBrowserFixture.zone)
        return "Remind MC at \(dates.namePart(FlowBrowserFixture.ms(now) + 3_600_000))"
    }

    let client: FlowBrowserFixture
    let window: UIWindow
    let page: FlowsPage
    let navigation: UINavigationController
    private weak var previous: UIWindow?

    init(client: FlowBrowserFixture, style: UIUserInterfaceStyle = .light, category: UIContentSizeCategory = .large,
         size: CGSize? = nil, others: KeyValuePairs<String, FlowBrowserFixture> = [:],
         avatar: @escaping (String?) -> UIImage? = { _ in nil }) async throws {
        self.client = client
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let computer = FlowsModel.Computer(id: "studio", name: "Studio", client: client)
        let computers = [computer] + others.map { FlowsModel.Computer(id: $0.key, name: $0.key, client: $0.value) }
        let model = FlowsModel(computers: computers)
        let catalog = FlowCatalog()
        await model.refresh()
        await catalog.refresh(computers)
        let clock = MenuPageClock(now: { FlowBrowserFixture.now }, sleep: { _ in try await Task.sleep(for: .seconds(600)) })
        page = FlowsPage(model: model, agents: FlowBrowserFixture.agentIDs.map {
            FlowsAgentChoice(id: $0, name: $0, computerID: "studio")
        }, sceneState: .foregroundInactive, avatar: avatar, zoneID: { FlowBrowserFixture.zone }, catalog: catalog, clock: clock)
        navigation = UINavigationController(rootViewController: page)
        navigation.setNavigationBarHidden(true, animated: false)
        window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size ?? scene.effectiveGeometry.coordinateSpace.bounds.size)
        window.overrideUserInterfaceStyle = style
        window.traitOverrides.preferredContentSizeCategory = category
        page.setBar("Automations")
        previous = scene.keyWindow
        do { try await AppearanceProbe().show(navigation, in: window) }
        catch { close(); throw error }
    }

    var top: UIViewController? { navigation.topViewController }
    var sheet: FlowSheet? { top?.presentedViewController as? FlowSheet }

    var visibleViews: [UIView] {
        func views(_ view: UIView, clip: CGRect) -> [UIView] {
            guard !view.isHidden, view.alpha > 0.01 else { return [] }
            let frame = view.convert(view.bounds, to: window)
            let visible = frame.intersection(clip)
            guard !visible.isEmpty else { return [] }
            return [view] + view.subviews.flatMap { views($0, clip: view.clipsToBounds ? visible : clip) }
        }
        return views(window, clip: window.bounds)
    }

    var labels: [String] {
        window.layoutIfNeeded()
        return UIKitComparison.accessibility(in: window).compactMap(\.label)
    }

    func button(_ title: String, prefix: Bool = false) throws -> UIButton {
        window.layoutIfNeeded()
        return try #require(findButton(title, prefix: prefix), "Missing button \(title): \(labels)")
    }

    private func findButton(_ title: String, prefix: Bool) -> UIButton? {
        visibleViews.compactMap { $0 as? UIButton }.first {
            let label = $0.accessibilityLabel ?? $0.currentTitle ?? ""
            return (prefix ? label.hasPrefix(title) : label == title) && hits($0)
        }
    }

    private func hits(_ control: UIControl) -> Bool {
        let point = control.convert(CGPoint(x: control.bounds.midX, y: control.bounds.midY), to: window)
        return window.hitTest(point, with: nil)?.isDescendant(of: control) == true
    }

    func checkHit(_ control: UIControl) throws {
        let center = control.convert(CGPoint(x: control.bounds.midX, y: control.bounds.midY), to: window)
        let hit = try #require(window.hitTest(center, with: nil))
        try #require(hit.isDescendant(of: control), "A tap did not reach \(control.accessibilityLabel ?? "the control")")
    }

    func tap(_ title: String, prefix: Bool = false) throws {
        let control = try button(title, prefix: prefix)
        try checkHit(control)
        control.sendActions(for: .touchUpInside)
        window.layoutIfNeeded()
    }

    func wait(_ condition: () async -> Bool) async throws {
        func ready() async -> Bool {
            window.layoutIfNeeded()
            guard navigation.transitionCoordinator == nil else { return false }
            var controller = top
            while let current = controller {
                guard current.transitionCoordinator == nil, !current.isBeingPresented, !current.isBeingDismissed else { return false }
                controller = current.presentedViewController
            }
            return await condition()
        }
        for _ in 0..<120 {
            if await ready() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(await ready(), "The page did not reach the expected state: \(labels)")
    }

    func scrollToEnd() {
        guard let scroll = (top as? MenuScrollPage)?.scroll else { return }
        let y = max(0, scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom)
        scroll.setContentOffset(CGPoint(x: 0, y: y), animated: false)
        scroll.layoutIfNeeded()
    }

    func reveal(_ title: String, prefix: Bool, topAligned: Bool = false) throws {
        guard let scroll = (top as? MenuScrollPage)?.scroll else { return }
        let end = max(0, scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom)
        for offset in stride(from: CGFloat(0), through: end + 1, by: max(1, scroll.bounds.height / 3)) {
            scroll.setContentOffset(CGPoint(x: 0, y: min(offset, end)), animated: false)
            scroll.layoutIfNeeded()
            if let button = findButton(title, prefix: prefix) {
                if topAligned {
                    let top = button.convert(button.bounds, to: scroll).minY
                    scroll.setContentOffset(CGPoint(x: 0, y: min(top - 8, end)), animated: false)
                }
                return
            }
        }
        scrollToEnd()
        try checkHit(button(title, prefix: prefix))
    }

    func close() {
        window.isHidden = true
        previous?.makeKey()
    }
}
