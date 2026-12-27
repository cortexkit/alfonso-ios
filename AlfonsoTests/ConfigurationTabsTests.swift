import Testing
import UIKit
@testable import Alfonso

/// The configuration page's tabs, drawn with the Work tab item, and the grouped rows on them.
/// Hosted tests drive the real page in a window and activate its controls as a tap does.
@MainActor
@Suite(.serialized)
struct ConfigurationTabsTests {
    typealias S = ConfigurationSamples
    typealias Wire = ConfigurationWire
    static let all = ["Tools", "Automations", "Skills", "Workers", "Plugins", "Abilities", "Memory"]

    // MARK: Tabs

    @Test func tabsFollowTheDesktopOrderAndOnlyThoseThatApplyShow() async throws {
        let live = try await Hosted(page: ConfigurationPage(model: makeModel(snapshot: try S.snapshot()), startRead: false))
        defer { live.close() }
        #expect(live.tabTitles == Self.all)
        #expect(live.tab("Tools")?.accessibilityTraits.contains(.selected) == true)
        #expect(live.tab("Automations")?.accessibilityTraits.contains(.selected) == false)

        let elsewhere = try await Hosted(page: ConfigurationPage(model: makeModel(snapshot: try S.snapshot(), elsewhere: true), startRead: false))
        defer { elsewhere.close() }
        #expect(elsewhere.tabTitles == ["Tools", "Automations", "Skills", "Workers", "Plugins", "Abilities"])

        let bare = try overlay { result in
            result["flows"] = []
            result["skills"] = []
            let other = result["other"] as? [String: Any]
            result["other"] = ["capabilities": other?["capabilities"] ?? [Any]()]
        }
        let toolsOnly = try await Hosted(page: ConfigurationPage(model: makeModel(snapshot: bare), startRead: false))
        defer { toolsOnly.close() }
        // A live Alfonso keeps its Flows tab with no flow settings, for the flows that run for it.
        #expect(toolsOnly.tabTitles == Self.all)
        try toolsOnly.tap("Skills")
        #expect(toolsOnly.visibleLabels.contains(ConfigurationWords.skillsUnavailable))
    }

    @Test func aFlowLinkKeepsItsDestinationWhileReadingAndHonorsAnEarlyTabChange() async throws {
        let host = ConfigurationTestHost()
        let model = ConfigurationModelTests.makeModel(host)
        let cold = try await Hosted(page: ConfigurationPage(model: model, startRead: false, initialTab: .flows))
        defer { cold.close() }
        #expect(cold.page.selectedTab == .flows)
        #expect(cold.visibleLabels.contains("Reading automations…"))
        try cold.tap("Tools")
        await model.refresh()
        #expect(cold.page.selectedTab == .tools)
        #expect(cold.visibleLabels.contains("Code reading"))

        let empty = makeModel(snapshot: try overlay { $0["flows"] = [] })
        let gone = try await Hosted(page: ConfigurationPage(model: empty, startRead: false, initialTab: .flows))
        defer { gone.close() }
        #expect(gone.page.selectedTab == .flows)
        #expect(gone.visibleLabels.contains("No automations in these settings."))
    }

    @Test func theHirePreviewShowsOnlyThePersonasTabsReadOnly() async throws {
        let model = ConfigurationModel(preview: try S.snapshot("persona_defaults"), personaTitle: "SWE head", name: "CKIOS")
        let hosted = try await Hosted(page: ConfigurationPage(model: model, startRead: false))
        defer { hosted.close() }
        #expect(hosted.tabTitles == ["Tools", "Automations"])
        #expect(hosted.labels.contains("SWE head persona · nothing is made until you hire"))
        for title in ["Tools", "Automations"] {
            try hosted.tap(title)
            #expect(hosted.page.selectedTab.title == title)
            let checks = hosted.visible.compactMap { $0 as? UIButton }.filter { ["On", "Off", "Locked"].contains($0.accessibilityValue ?? "") }
            #expect(!checks.isEmpty, "\(title) shows its items")
            #expect(checks.allSatisfy { !$0.isEnabled }, "\(title) can't be edited in a preview")
            #expect(!hosted.all.compactMap { $0 as? UIButton }.contains { $0.configuration?.title == "Save" })
        }
    }

    /// Opening a tool in the preview shows its single tools read-only.
    @Test func thePreviewOpensAToolsNamesWithoutControls() async throws {
        let snapshot = try S.snapshot("persona_defaults")
        let item = try #require(snapshot.capabilities.first { $0.tag == "code.read/v1" })
        let hosted = try await Hosted(page: ConfigurationPage(model: .init(preview: snapshot, personaTitle: "SWE head"), startRead: false))
        defer { hosted.close() }
        let row = try #require(hosted.openControl(item.title))
        row.sendActions(for: .touchUpInside)
        try await hosted.waitForPushedPage()
        let child = try #require(hosted.navigation.topViewController)
        #expect(child !== hosted.page)
        let views = ConfigurationModelTests.descendants(child.view)
        let names = views.compactMap { ($0 as? UILabel)?.text }
        for tool in item.tools { #expect(names.contains(tool.name)) }
        #expect(!views.contains { $0 is UISegmentedControl })
        let checks = views.compactMap { $0 as? UIButton }.filter { ["On", "Off"].contains($0.accessibilityValue ?? "") }
        #expect(checks.allSatisfy { !$0.isEnabled })
        #expect(!views.compactMap { $0 as? UIButton }.contains { $0.configuration?.title == "Save" })
    }

    @Test func everyTabOpensByTapEvenWhenItStartsOutOfView() async throws {
        let hosted = try await Hosted(page: ConfigurationPage(model: makeModel(snapshot: try S.snapshot()), startRead: false),
                            size: CGSize(width: 375, height: 667))
        defer { hosted.close() }
        let strip = try #require(hosted.strip)
        let memory = try #require(hosted.tab("Memory"))
        #expect(!strip.bounds.contains(memory.convert(memory.bounds, to: strip)), "Memory starts out of view at this width")
        for title in Self.all {
            let button = try #require(hosted.tab(title))
            #expect(button.isAccessibilityElement && button.accessibilityTraits.contains(.button) && !button.accessibilityElementsHidden,
                    "VoiceOver reaches \(title)")
        }
        for title in Self.all.reversed() + Self.all {
            try hosted.tap(title)
            // The titles slide to the chosen one.
            try await Task.sleep(for: .milliseconds(450))
            hosted.window.layoutIfNeeded()
            #expect(hosted.page.selectedTab.title == title)
            let button = try #require(hosted.tab(title))
            #expect(button.accessibilityTraits.contains(.selected))
            #expect(strip.bounds.insetBy(dx: -0.5, dy: -0.5).contains(button.convert(button.bounds, to: strip)),
                    "\(title) is brought fully into view")
            hosted.expectWholeTitles()
        }
    }

    /// A real tap on a title must land on its button: the hit test walks the strip's views as a touch
    /// does, which sending the button's action directly skips.
    @Test func aTapOnATabTitleLandsOnItsButton() async throws {
        let hosted = try await Hosted(page: ConfigurationPage(model: makeModel(snapshot: try S.snapshot()), startRead: false),
                            size: CGSize(width: 402, height: 874))
        defer { hosted.close() }
        let strip = try #require(hosted.strip)
        let titles = try #require(ConfigurationModelTests.descendants(strip).compactMap { $0 as? UIScrollView }.first)
        let cell = try #require(ConfigurationModelTests.descendants(titles).compactMap { $0 as? AgentDetailsCell }.first)
        #expect(cell.contentView.frame == cell.bounds, "the titles' cell is \(cell.bounds), its content \(cell.contentView.frame)")
        for title in ["Memory", "Tools", "Abilities"] {
            let button = try #require(hosted.tab(title))
            titles.scrollRectToVisible(button.convert(button.bounds, to: titles), animated: false)
            hosted.window.layoutIfNeeded()
            let hit = hosted.window.hitTest(hosted.frame(button).center, with: nil)
            #expect(hit === button, "a tap on \(title) lands on \(String(describing: hit))")
        }
    }

    @Test func eachTabKeepsItsPlaceAndEditsCountAcrossTabs() async throws {
        let model = makeModel(snapshot: try ConfigurationClient.decode(S.skillBody(S.skillInventory("one", [S.skill()]))))
        let hosted = try await Hosted(page: ConfigurationPage(model: model, startRead: false))
        defer { hosted.close() }
        let tools = try #require(hosted.scroll("tools"))
        #expect(tools.contentSize.height > tools.bounds.height + 200)
        tools.contentOffset.y = 200

        try hosted.tap("Automations")
        #expect(tools.isHidden)
        let flows = try #require(hosted.scroll("flows"))
        #expect(!flows.isHidden && flows.contentOffset.y == 0)
        try hosted.tap("Tools")
        #expect(tools.contentOffset.y == 200)

        let shell = try #require(model.snapshot?.capabilities.first { $0.tag == "shell.exec/v1" })
        try #require(hosted.check(shell.title)).sendActions(for: .touchUpInside)
        #expect(model.draft.count == 1)
        #expect(tools.contentOffset.y == 200, "a redraw keeps the tab's place")

        try hosted.tap("Skills")
        let choice = try #require(hosted.visible.compactMap { $0 as? UISegmentedControl }.first)
        #expect(choice.selectedSegmentIndex == 1)
        choice.selectedSegmentIndex = 2
        choice.sendActions(for: .valueChanged)
        #expect(model.draft.count == 2)
        for title in ["Plugins", "Workers", "Tools"] {
            try hosted.tap(title)
            #expect(hosted.labels.contains("2 changes"), "the Save bar counts every tab's changes on \(title)")
            let save = try #require(hosted.all.compactMap { $0 as? UIButton }.first { $0.configuration?.title == "Save" })
            #expect(!hosted.inTabScroll(save), "Save stays below the tab's content")
        }
        #expect(hosted.check(shell.title)?.accessibilityValue == "On")
        #expect(tools.contentOffset.y == 200)
    }

    @Test func howToolsWorkIsClosedUntilOpened() async throws {
        let hosted = try await Hosted(page: ConfigurationPage(model: makeModel(snapshot: try S.snapshot()), startRead: false))
        defer { hosted.close() }
        let meanings = ["CKIOS sees the tools in its tool list.", "A short note tells CKIOS how to call the tools from code.",
                        "CKIOS looks up the tools when it needs them.", ConfigurationWords.notAPermission]
        func disclosure() throws -> UIButton {
            try #require(hosted.visible.compactMap { $0 as? UIButton }.first { $0.accessibilityLabel == "How tools work" })
        }
        #expect(try disclosure().accessibilityValue == "Collapsed")
        #expect(meanings.allSatisfy { !hosted.visibleLabels.contains($0) })
        try disclosure().sendActions(for: .primaryActionTriggered)
        #expect(try disclosure().accessibilityValue == "Expanded")
        #expect(meanings.allSatisfy { hosted.visibleLabels.contains($0) })
        let heading = try #require(hosted.heading("Mandatory, 6"))
        let first = try #require(hosted.visibleLabel("board/v1"))
        let note = try #require(hosted.visibleLabel(ConfigurationWords.notAPermission))
        #expect(hosted.y(heading) < hosted.y(note) && hosted.y(note) < hosted.y(first), "the explanation opens under the first heading")
        try hosted.tap("Automations")
        try hosted.tap("Tools")
        #expect(try disclosure().accessibilityValue == "Expanded")
        try disclosure().sendActions(for: .primaryActionTriggered)
        #expect(meanings.allSatisfy { !hosted.visibleLabels.contains($0) })
    }

    // MARK: Groups

    @Test func toolsGroupByWhatThePersonaSaysInTheComputersOrder() async throws {
        let snapshot = try S.snapshot()
        let model = makeModel(snapshot: snapshot)
        let hosted = try await Hosted(page: ConfigurationPage(model: model, startRead: false))
        defer { hosted.close() }
        #expect(hosted.headings == ["Mandatory, 6", "Recommended, 7", "Optional, 1", "Other tools, 1"])
        let order = ["mandatory", "recommended", "optional"].flatMap { need in snapshot.capabilities.filter { $0.need == need } }
            + (snapshot.other?.capabilities ?? [])
        #expect(hosted.rowTitles == order.map(\.title))
        #expect(!hosted.visibleLabels.contains { ["Mandatory", "Recommended", "Optional", "Not in the persona"].contains($0) },
                "no badge repeats the heading")
        #expect(!hosted.visibleLabels.contains { $0.hasPrefix("Always in the tool list") }, "the lock and heading say it already")
        let reading = try #require(snapshot.capabilities.first { $0.tag == "code.read/v1" })
        #expect(!hosted.visibleLabels.contains { label in reading.tools.contains { label.contains("\($0.name) ·") || label == $0.name } },
                "single tools stay on the tool's own page")
        let shell = try #require(snapshot.capabilities.first { $0.tag == "shell.exec/v1" })
        try #require(hosted.check(shell.title)).sendActions(for: .touchUpInside)
        #expect(hosted.rowTitles == order.map(\.title), "turning a tool on never moves it")
    }

    @Test func skillsShowOneListWithSeparateRowsForIdenticalTitles() async throws {
        let first = S.skill("pkg-a/notes", title: "Notes", source: "A · Plugin package", kind: "plugin_package",
                            allowed: ["off", "search"], defaultDelivery: "pinned", saved: "pinned", pin: "unknown", reason: "pin_limit",
                            says: "Only 8 skills can be pinned at once.")
        let second = S.skill("pkg-b/notes", title: "Notes", source: "B · Plugin package", kind: "plugin_package",
                             effective: "pinned", allowed: ["pinned"], pin: "pending_add", reason: "persona_required", need: "mandatory")
        let body = try S.skillBody(S.skillInventory("inventory-1", [first, second]))
        let model = makeModel(snapshot: try ConfigurationClient.decode(body))
        let hosted = try await Hosted(page: ConfigurationPage(model: model, startRead: false, initialTab: .skills))
        defer { hosted.close() }

        #expect(hosted.headings == ["Skills, 2"])
        #expect(hosted.visibleLabels.filter { $0 == "Notes" }.count == 2)
        #expect(hosted.visibleLabels.contains(
            "Off hides a skill. Search lets CKIOS find it when needed. Pinned also puts a shortcut in the prompt."))
        #expect(!hosted.visibleLabels.contains("fixture-skill"))
        #expect(!hosted.visibleLabels.contains("Extra fixture skill"))
        #expect(!hosted.visibleLabels.contains("test-source:A · Plugin package"))
        #expect(hosted.visibleLabels.contains("Saved as Pinned. Only 8 skills can be pinned at once."))
        #expect(hosted.visibleLabels.contains("Required by SWE head"))
        #expect(hosted.visibleLabels.contains("Couldn’t check whether the prompt has its shortcut."))
        #expect(hosted.visibleLabels.contains("Waiting to add the shortcut to the prompt."))
        let choices = hosted.visible.compactMap { $0 as? UISegmentedControl }
        #expect(choices.map(\.selectedSegmentIndex) == [1, 2])
        #expect(choices.map(\.frame.width).allSatisfy { $0 == choices[0].frame.width })
        let capped = try #require(choices.first)
        #expect(capped.isEnabledForSegment(at: 1))
        #expect(!capped.isEnabledForSegment(at: 2))
        let locked = try #require(choices.last)
        #expect(!locked.isEnabled && capped.isEnabled)
        #expect(hosted.visible.contains { $0.accessibilityLabel == "Notes, B · Plugin package, locked" })
        func buttons(_ start: String) -> [UIButton] {
            hosted.visible.compactMap { $0 as? UIButton }.filter { $0.accessibilityLabel?.hasPrefix(start) == true }
        }
        let useSearch = buttons("Use Search for ")
        #expect(useSearch.map(\.accessibilityLabel) == ["Use Search for Notes, A · Plugin package"])
        try #require(useSearch.first).sendActions(for: .primaryActionTriggered)
        #expect(model.draft.items[.init(kind: .skill, id: "pkg-a/notes")]?.delivery == "search")
        #expect(buttons("Use Search for ").isEmpty, "it goes once Search waits for Save")
        let reset = buttons("Reset ")
        #expect(reset.map(\.accessibilityLabel) == ["Reset Notes, A · Plugin package to Pinned"])
        try #require(reset.first).sendActions(for: .primaryActionTriggered)
        #expect(model.draft.items[.init(kind: .skill, id: "pkg-a/notes")]?.delivery == "default")
        #expect(hosted.visibleLabels.contains("Resets to the default, Pinned."), "Pinned isn't offered, so no choice can show it")
        #expect(buttons("Reset ").isEmpty)
        #expect(model.draft.items[.init(kind: .skill, id: "pkg-b/notes")] == nil)

        let details = try #require(hosted.visible.compactMap { $0 as? UIControl }.first {
            !($0 is UISegmentedControl) && $0.accessibilityLabel?.hasPrefix("Notes, A · Plugin package") == true
        })
        details.sendActions(for: .touchUpInside)
        try await hosted.waitForPushedPage()
        let page = try #require(hosted.navigation.topViewController)
        let labels = ConfigurationModelTests.descendants(page.view).compactMap { ($0 as? UILabel)?.text }
        #expect(labels.contains("test-source:A · Plugin package"))
        #expect(!labels.contains("test-source:B · Plugin package"))
    }

    @Test func anUnfamiliarNeedKeepsItsOwnReadOnlyGroupAndAMissingTitleShowsTheTag() async throws {
        let snapshot = try overlay { result in
            var capabilities = result["capabilities"] as? [[String: Any]] ?? []
            for index in capabilities.indices where capabilities[index]["tag"] as? String == "code.read/v1" {
                capabilities[index]["need"] = "experimental"
            }
            for index in capabilities.indices where capabilities[index]["tag"] as? String == "shell.exec/v1" {
                capabilities[index]["title"] = ""
            }
            result["capabilities"] = capabilities
        }
        let model = makeModel(snapshot: snapshot)
        let hosted = try await Hosted(page: ConfigurationPage(model: model, startRead: false))
        defer { hosted.close() }
        let unfamiliar = ConfigurationWords.need("experimental")
        #expect(hosted.headings == ["Mandatory, 6", "Recommended, 6", "Optional, 1", "\(unfamiliar), 1", "Other tools, 1"])
        #expect(hosted.visibleLabels.contains("Code reading"))
        #expect(hosted.check("Code reading") == nil, "an unfamiliar need offers no check box")
        #expect(hosted.rowTitles.contains("shell.exec/v1"))
        let item = try #require(snapshot.capabilities.first { $0.tag == "code.read/v1" })
        model.change(item.key) { $0.checked = false }
        #expect(model.draft.count == 0)
    }

    @Test func aMissingProviderSaysNotAvailableAndAnOutageStaysDistinct() async throws {
        let recorded = try S.snapshot("provider_down")
        let browser = try #require(recorded.capabilities.first { $0.tag == "browser.use/v1" })
        #expect(browser.state == "provider_missing")
        #expect(browser.title == "Browser Use")
        #expect(recorded.capabilities.first { $0.tag == "web.search/v1" }?.state == "provider_down")
        // Exercise an outage for the browser alongside a missing provider.
        let outage = try overlay("provider_down") { result in
            var capabilities = result["capabilities"] as? [[String: Any]] ?? []
            for index in capabilities.indices where capabilities[index]["tag"] as? String == "browser.use/v1" {
                capabilities[index]["state"] = "provider_down"
            }
            result["capabilities"] = capabilities
        }
        let hosted = try await Hosted(page: ConfigurationPage(model: makeModel(snapshot: outage), startRead: false))
        defer { hosted.close() }
        let labels = hosted.visibleLabels
        #expect(labels.contains("Not available on home-mac."))
        #expect(!labels.contains { $0.contains("which home-mac doesn’t run") })
        #expect(labels.contains { $0.hasSuffix("isn’t running right now.") }, "an outage keeps its own line")
        let missing = try #require(hosted.openControl("basal:flow.manage/v1"))
        #expect(missing.accessibilityLabel?.contains("Not available on home-mac.") == true)
        let down = try #require(hosted.openControl(browser.title))
        #expect(down.accessibilityLabel?.contains("isn’t running right now.") == true)
    }

    @Test func flowsGroupByHowTheyStartAndNeverGuess() async throws {
        func runs(_ values: [String: String?]) throws -> Wire.Snapshot {
            try overlay { result in
                var flows = result["flows"] as? [[String: Any]] ?? []
                for index in flows.indices {
                    if let value = values[flows[index]["package"] as? String ?? ""] { flows[index]["runs"] = value }
                }
                result["flows"] = flows
            }
        }
        let mixed = try await Hosted(page: ConfigurationPage(model: makeModel(snapshot: try runs(["board-tidy": "automatic", "remind-at": "on_demand",
                                                                                         "phone-template": "scheduled"])), startRead: false))
        defer { mixed.close() }
        try mixed.tap("Automations")
        #expect(mixed.flowGroups == ["Automatic, 1, CortexKit sets these up for CKIOS.",
                                     "On demand, 1, CKIOS can use the same automation more than once.", "Other automations, 1"])
        #expect(mixed.rowTitles.isEmpty, "each kind starts folded")
        for group in ["Automatic", "On demand", "Other automations"] { try mixed.openFlowGroup(group) }
        #expect(mixed.rowTitles == ["Tidy this agent's board", "Reminder at a set time", "Fixture flow"])
        #expect(!mixed.visibleLabels.contains("Mandatory"))
        #expect(mixed.visible.compactMap { $0 as? UIButton }.filter { $0.accessibilityValue == "Locked" }.count == 2)

        let missingStarts = try runs(["board-tidy": nil, "remind-at": nil, "phone-template": nil])
        try #require(missingStarts.flows.count == 3 && missingStarts.flows.allSatisfy { $0.runs == nil })
        let unknown = try await Hosted(page: ConfigurationPage(model: makeModel(snapshot: missingStarts), startRead: false))
        defer { unknown.close() }
        try unknown.tap("Automations")
        #expect(unknown.flowGroups == ["Other automations, 3"], "no kind is guessed for a flow whose start isn't known")
        #expect(!unknown.visibleLabels.contains { $0.hasPrefix("CortexKit sets") })

        let known = try await Hosted(page: ConfigurationPage(model: makeModel(snapshot: try runs(["board-tidy": "automatic", "remind-at": "automatic",
                                                                                         "phone-template": "on_demand"])), startRead: false))
        defer { known.close() }
        try known.tap("Automations")
        #expect(known.flowGroups == ["Automatic, 2, CortexKit sets these up for CKIOS.",
                                     "On demand, 1, CKIOS can use the same automation more than once."])
    }

    @Test func longTitlesAndValuesNeverOverlap() async throws {
        let long = "A capability with a long title that has to wrap onto more than one line"
        let snapshot = try overlay { result in
            var capabilities = result["capabilities"] as? [[String: Any]] ?? []
            for index in capabilities.indices {
                switch capabilities[index]["tag"] as? String {
                case "shell.exec/v1": capabilities[index]["title"] = long + " (off)"
                case "web.search/v1":
                    capabilities[index]["title"] = long + " (on)"
                    capabilities[index]["checked"] = true
                    capabilities[index]["delivery"] = "pinned"
                default: break
                }
            }
            result["capabilities"] = capabilities
        }
        let hosted = try await Hosted(page: ConfigurationPage(model: makeModel(snapshot: snapshot), startRead: false), size: CGSize(width: 320, height: 640))
        defer { hosted.close() }
        let tools = try #require(hosted.scroll("tools"))
        tools.contentOffset.y = max(0, tools.contentSize.height - tools.bounds.height)
        hosted.window.layoutIfNeeded()
        for suffix in [" (off)", " (on)"] {
            let title = try #require(hosted.visibleLabel(long + suffix))
            hosted.expectWhole(title)
            for value in hosted.visible.compactMap({ $0 as? UILabel }) where ["Direct", "Pinned", "Search"].contains(value.text ?? "") {
                #expect(!hosted.frame(value).intersects(hosted.frame(title)), "\(value.text ?? "") overlaps \(title.text ?? "")")
                hosted.expectWhole(value)
            }
        }
        hosted.expectWholeTitles()
    }

    @Test func theLargestTextPutsTheControlsAboveFullWidthTitles() async throws {
        let model = makeModel(snapshot: try S.snapshot())
        let hosted = try await Hosted(page: ConfigurationPage(model: model, startRead: false), category: .accessibilityExtraExtraExtraLarge)
        defer { hosted.close() }
        let reading = try #require(model.snapshot?.capabilities.first { $0.tag == "code.read/v1" })
        let tools = try #require(hosted.scroll("tools"))
        let title = try #require(hosted.visibleLabel(reading.title))
        tools.scrollRectToVisible(title.convert(title.bounds, to: tools).insetBy(dx: 0, dy: -120), animated: false)
        hosted.window.layoutIfNeeded()
        let check = try #require(hosted.check(reading.title))
        let value = try #require(hosted.visible.compactMap { $0 as? UILabel }.first {
            $0.text == "Direct" && abs(hosted.frame($0).midY - hosted.frame(check).midY) < 30
        })
        #expect(hosted.frame(check).maxY <= hosted.frame(title).minY + 1)
        #expect(hosted.frame(value).maxY <= hosted.frame(title).minY)
        #expect(hosted.frame(title).width > tools.bounds.width * 0.7, "the title takes the row's full width")
        hosted.expectWhole(title)
        hosted.expectWholeTitles()

        // The check box and chevron keep their fixed sizes rather than growing with the text.
        #expect((check.imageView?.image?.size.height ?? 0) <= 34)
        let chevron = try #require(hosted.visible.compactMap { $0 as? UIImageView }.first {
            abs(hosted.frame($0).midY - hosted.frame(check).midY) < 30 && hosted.frame($0).minX > hosted.frame(value).maxX
        })
        #expect((chevron.image?.size.width ?? 0) <= 16 && (chevron.image?.size.height ?? 0) <= 24)

        // A tap on the text opens the tool; a tap on the check box edits it.
        let titleCenter = hosted.frame(title).center
        let opener = try #require(hosted.window.hitTest(titleCenter, with: nil) as? UIControl)
        #expect(!(opener is UIButton))
        #expect(hosted.window.hitTest(hosted.frame(check).center, with: nil) === check)
        check.sendActions(for: .touchUpInside)
        #expect(model.draft.count == 1)

        let heading = try #require(hosted.heading("Mandatory, 6"))
        let disclosure = try #require(hosted.visible.compactMap { $0 as? UIButton }.first { $0.accessibilityLabel == "How tools work" })
        #expect(hosted.frame(disclosure).minY >= hosted.frame(heading).maxY, "How tools work goes under the heading")

        // The page's title and persona line stay compact; the list keeps the full system size.
        let pageTitle = try #require(hosted.visibleLabel("What CKIOS is made of"))
        let persona = try #require(hosted.visibleLabel("SWE head persona"))
        #expect(pageTitle.font.pointSize == 27 && persona.font.pointSize == 22)
        #expect(title.font.pointSize == PaperText.font(.subheadline, category: .accessibilityExtraExtraExtraLarge, weight: .semibold).pointSize)
        #expect(title.font.pointSize > 27)
    }

    @Test func normalTextKeepsItsSizes() async throws {
        let hosted = try await Hosted(page: ConfigurationPage(model: makeModel(snapshot: try S.snapshot()), startRead: false))
        defer { hosted.close() }
        #expect(hosted.visibleLabel("What CKIOS is made of")?.font.pointSize
                == PaperText.font(.headline, category: .large, weight: .semibold).pointSize)
        #expect(hosted.visibleLabel("SWE head persona")?.font.pointSize == PaperText.font(.footnote, category: .large).pointSize)
    }

    /// On a short phone at the largest text, with a change waiting, Save and the first row's control
    /// can still be reached.
    @Test func aShortPhoneAtTheLargestTextKeepsSaveAndTheFirstRowReachable() async throws {
        let model = makeModel(snapshot: try S.snapshot())
        let hosted = try await Hosted(page: ConfigurationPage(model: model, startRead: false), size: CGSize(width: 375, height: 667),
                            category: .accessibilityExtraExtraExtraLarge)
        defer { hosted.close() }
        let shell = try #require(model.snapshot?.capabilities.first { $0.tag == "shell.exec/v1" })
        model.change(shell.key) { $0.checked = true }
        hosted.window.layoutIfNeeded()
        let save = try #require(hosted.visible.compactMap { $0 as? UIButton }.first { $0.configuration?.title == "Save" })
        let saveFrame = hosted.frame(save)
        #expect(hosted.window.bounds.contains(saveFrame), "Save is on screen")
        #expect(hosted.window.hitTest(saveFrame.center, with: nil)?.isDescendant(of: save) == true, "Save takes a tap")
        let tools = try #require(hosted.scroll("tools"))
        let viewport = hosted.frame(tools)
        #expect(viewport.maxY <= saveFrame.minY, "the list ends above the save bar")
        #expect(viewport.height > 250, "the list keeps room between the compact title and the save bar")
        tools.setContentOffset(CGPoint(x: 0, y: -tools.adjustedContentInset.top), animated: false)
        hosted.window.layoutIfNeeded()
        let lock = try #require(hosted.check("board/v1"))
        #expect(viewport.contains(hosted.frame(lock)), "the first row's lock shows without scrolling")
        // The first check box that edits, and the last row, scroll into view above Save and take a tap.
        for title in ["Code reading", "Code search"] {
            let check = try #require(hosted.check(title))
            tools.scrollRectToVisible(check.convert(check.bounds, to: tools), animated: false)
            hosted.window.layoutIfNeeded()
            #expect(viewport.insetBy(dx: -0.5, dy: -0.5).contains(hosted.frame(check)), "\(title) scrolls into view")
            #expect(hosted.window.hitTest(hosted.frame(check).center, with: nil) === check, "\(title) takes a tap")
        }
    }

    /// A capability's page shows the save bar under its content only while there is something to save.
    @Test func aCapabilityPageShowsItsSaveBarOnlyWithAChange() async throws {
        let model = makeModel(snapshot: try S.snapshot())
        let hosted = try await Hosted(page: ConfigurationPage(model: model, startRead: false))
        defer { hosted.close() }
        try #require(hosted.openControl("Code reading")).sendActions(for: .touchUpInside)
        try await hosted.waitForPushedPage()
        let child = try #require(hosted.navigation.topViewController)
        try #require(child !== hosted.page)
        func views() -> [UIView] {
            func walk(_ view: UIView) -> [UIView] { view.isHidden ? [] : [view] + view.subviews.flatMap(walk) }
            return walk(child.view)
        }
        hosted.window.layoutIfNeeded()
        #expect(!views().contains { ($0 as? UIButton)?.configuration?.title == "Save" })
        let scroll = try #require(views().compactMap { $0 as? UIScrollView }.first)
        let before = hosted.frame(scroll)
        #expect(abs(before.maxY - child.view.safeAreaLayoutGuide.layoutFrame.maxY) < 1, "with nothing to save the content reaches the bottom")
        let outline = try #require(views().compactMap { $0 as? UIButton }.first { $0.accessibilityLabel == "outline" })
        outline.sendActions(for: .touchUpInside)
        hosted.window.layoutIfNeeded()
        #expect(model.draft.count == 1)
        let labels = views().compactMap { ($0 as? UILabel)?.text }
        #expect(labels.contains("1 change") && labels.contains("unchecked by you"))
        let save = try #require(views().compactMap { $0 as? UIButton }.first { $0.configuration?.title == "Save" })
        #expect(views().contains { ($0 as? UIButton)?.configuration?.title == "Cancel" })
        let saveFrame = hosted.frame(save)
        #expect(hosted.window.bounds.contains(saveFrame) && hosted.frame(scroll).maxY <= saveFrame.minY)
        #expect(hosted.frame(scroll).height > 300)
    }

    /// Details and the Work tabs draw the same row; the strip only widens it when the titles need room.
    @Test func detailsAndWorkTabsKeepTheirGeometry() throws {
        let row = AgentDetailsRowPreparer.tabRow(DetailsTab.allCases.map { ($0.title, nil, $0 == .setup, .detailsTab($0)) },
                                                 width: 357, scale: 3)
        #expect(row.id == .tabs && row.bodyHeight == 43 && row.before == 8 && row.after == 8)
        #expect(row.pieces.first?.frame == CGRect(x: 0, y: 0, width: 357, height: 43))
        let segment = (357 - 8 - 2 * 2) / 3.0
        let buttons = row.pieces.filter { $0.action != nil }
        #expect(buttons.map(\.frame) == (0..<3).map { CGRect(x: 4 + CGFloat($0) * (segment + 2), y: 4, width: segment, height: 35) })
        #expect(buttons.map(\.accessibilityLabel) == DetailsTab.allCases.map(\.title))
        #expect(row.pieces.contains { $0.content == .tabSelection && $0.frame == buttons[1].frame })

        let tabs = ConfigurationTab.allCases
        let fits = ConfigurationTabStrip.geometry(Array(tabs.prefix(3)), width: 357, scale: 3)
        #expect(fits.full == 357 && fits.fitting == 3, "titles that fit use Details' own widths")
        let slides = ConfigurationTabStrip.geometry(tabs, width: 343, scale: 3)
        #expect(slides.fitting < tabs.count && slides.full > 343)
        #expect(abs(slides.step * CGFloat(slides.fitting) + 6 - 343) < 0.01, "whole titles fill the capsule at rest")
    }

    // MARK: Capability pages

    @Test func anOpenCapabilityLosesItsDetailControlsWhenItsCatalogBecomesUnavailable() async throws {
        let host = ConfigurationTestHost()
        let snapshot: Wire.Snapshot = try ConfigurationClient.decode(S.catalogGroupBody(state: "served"))
        let model = ConfigurationModelTests.makeModel(host, snapshot: snapshot)
        let group = try #require(snapshot.capabilities.first)
        let hosted = try await Hosted(page: ConfigurationPage(model: model, startRead: false))
        defer { hosted.close() }
        let open = try #require(hosted.visible.compactMap { $0 as? UIControl }.first {
            !($0 is UIButton) && $0.accessibilityLabel == group.title
        })
        open.sendActions(for: .touchUpInside)
        try #require(await WatchTestSupport.eventually {
            hosted.navigation.topViewController !== hosted.page && hosted.navigation.transitionCoordinator == nil
        })
        let child = try #require(hosted.navigation.topViewController)
        try #require(child !== hosted.page)
        func views() -> [UIView] { ConfigurationModelTests.descendants(child.view) }
        func editable(_ title: String) -> Bool {
            views().compactMap { $0 as? UIButton }.contains { $0.accessibilityLabel == title && $0.isEnabled }
        }
        #expect(views().contains { $0 is UISegmentedControl })
        #expect(editable(ModuleNames.name(for: "alt-provider")))
        #expect(editable("cached_read"))

        await host.serveConfiguration(try S.catalogGroupBody())
        await model.refresh()
        #expect(views().contains { ($0 as? UILabel)?.text == "Couldn’t list these tools right now." })
        #expect(!views().contains { $0 is UISegmentedControl })
        #expect(!editable(ModuleNames.name(for: "alt-provider")))
        #expect(!editable("cached_read"))
        #expect(await host.writes.isEmpty)
    }

    /// A capability's page lays its content out in a viewport of real height, and its words and single
    /// tools are on screen, not only somewhere in the view tree.
    @Test func aCapabilityPageShowsItsContentOnScreen() async throws {
        let unavailable = "Not available on home-mac."
        let cases: [(model: ConfigurationModel, title: String, shown: [String], absent: [String])] = [
            (makeModel(snapshot: try S.snapshot()), "Code reading",
             ["Reads file contents, whole or by line range.", "read", "outline"], []),
            (makeModel(snapshot: try availableMandatory()), "board/v1",
             ["Keeps the board in the tool list.", "Always in the tool list.", "board.read"], [unavailable]),
            (makeModel(snapshot: try S.snapshot()), "magic-context:notes/v1", [unavailable], ["Always in the tool list."]),
            (.init(preview: try S.snapshot("persona_defaults"), personaTitle: "SWE head"), "Code reading",
             ["Reads file contents, whole or by line range.", "read"], []),
        ]
        for item in cases {
            let hosted = try await Hosted(page: ConfigurationPage(model: item.model, startRead: false))
            defer { hosted.close() }
            try #require(hosted.openControl(item.title), "\(item.title) opens").sendActions(for: .touchUpInside)
            try await hosted.waitForPushedPage()
            let child = try #require(hosted.navigation.topViewController)
            try #require(child !== hosted.page)
            hosted.window.layoutIfNeeded()
            let views = ConfigurationModelTests.descendants(child.view)
            let scroll = try #require(views.compactMap { $0 as? UIScrollView }.first)
            let viewport = hosted.frame(scroll)
            #expect(viewport.height > 300, "\(item.title)'s content has a viewport, not \(viewport.height) points")
            let labels = views.compactMap { $0 as? UILabel }
            for text in item.shown {
                let label = try #require(labels.first { $0.text == text }, "\(item.title) shows \(text)")
                let frame = hosted.frame(label)
                #expect(frame.height > 0 && viewport.contains(frame), "\(text) is on screen on \(item.title)'s page")
            }
            for text in item.absent { #expect(!labels.contains { $0.text == text }, "\(item.title) doesn't say \(text)") }
        }
    }

    // MARK: Helpers

    /// The recorded samples' mandatory tools are all unavailable; this one is served, with a tool.
    func availableMandatory() throws -> Wire.Snapshot {
        try overlay { result in
            var capabilities = result["capabilities"] as? [[String: Any]] ?? []
            for index in capabilities.indices where capabilities[index]["tag"] as? String == "board/v1" {
                capabilities[index]["state"] = "served"
                capabilities[index]["summary"] = "Keeps the board in the tool list."
                capabilities[index]["tools"] = [["name": "board.read", "unticked": false]]
            }
            result["capabilities"] = capabilities
        }
    }
    func makeModel(snapshot: Wire.Snapshot, elsewhere: Bool = false) -> ConfigurationModel {
        ConfigurationModel(client: .init(management: ConfigurationTestHost()),
                           agent: .init(id: "agent_00000002", name: "CKIOS", persona: "SWE head", computer: "home-mac", elsewhere: elsewhere),
                           snapshot: snapshot)
    }

    /// A sample read with a test-only change, for shapes not present in the recorded samples.
    func overlay(_ name: String = "fresh", _ change: (inout [String: Any]) -> Void) throws -> Wire.Snapshot {
        let all = try S.dictionary("agent-configuration-v1/samples.json")
        let reply = try #require((all[name] as? [String: Any])?["reply"] as? [String: Any])
        var result = try #require(reply["result"] as? [String: Any])
        change(&result)
        return try ConfigurationClient.decode(S.reply(["result": result], .agentConfiguration))
    }
}

/// A page shown in a test window, phone-sized by default. Lookups built on `visible` skip hidden tabs.
@MainActor
struct Hosted {
    let page: ConfigurationPage
    let navigation: UINavigationController
    let window: UIWindow
    private weak var previous: UIWindow?

    init(page: ConfigurationPage, size: CGSize = CGSize(width: 393, height: 852),
         category: UIContentSizeCategory = .large, style: UIUserInterfaceStyle = .light) async throws {
        self.page = page
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        previous = scene.keyWindow
        window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size)
        window.overrideUserInterfaceStyle = style
        window.traitOverrides.preferredContentSizeCategory = category
        navigation = UINavigationController(rootViewController: page)
        navigation.setNavigationBarHidden(true, animated: false)
        do { try await AppearanceProbe().show(navigation, in: window) }
        catch { close(); throw error }
    }

    func close() {
        window.isHidden = true
        previous?.makeKey()
    }

    func waitForPushedPage() async throws {
        try #require(await WatchTestSupport.eventually {
            guard let child = navigation.topViewController, child !== page else { return false }
            return child.viewIfLoaded?.window === window && navigation.transitionCoordinator == nil
        }, "The capability page did not finish appearing")
    }

    var all: [UIView] { ConfigurationModelTests.descendants(page.view) }
    var strip: ConfigurationTabStrip? { all.compactMap { $0 as? ConfigurationTabStrip }.first }
    var labels: [String] { all.compactMap { ($0 as? UILabel)?.text } }

    /// Views outside hidden views, so a hidden tab's rows are left out.
    var visible: [UIView] {
        func walk(_ view: UIView) -> [UIView] { view.isHidden ? [] : [view] + view.subviews.flatMap(walk) }
        return walk(page.view)
    }

    var visibleLabels: [String] { visible.compactMap { ($0 as? UILabel)?.text } }
    func visibleLabel(_ text: String) -> UILabel? { visible.compactMap { $0 as? UILabel }.first { $0.text == text } }

    var tabTitles: [String] {
        guard let strip else { return [] }
        return ConfigurationModelTests.descendants(strip).compactMap { $0 as? UIButton }.compactMap(\.accessibilityLabel)
    }

    func tab(_ title: String) -> UIButton? {
        strip.flatMap { ConfigurationModelTests.descendants($0).compactMap { $0 as? UIButton }.first { $0.accessibilityLabel == title } }
    }

    func tap(_ title: String) throws {
        try ConfigurationModelTests.tapTab(title, in: page)
        window.layoutIfNeeded()
    }

    func scroll(_ tab: String) -> UIScrollView? {
        all.compactMap { $0 as? UIScrollView }.first { $0.accessibilityIdentifier == "configuration-\(tab)" }
    }

    func inTabScroll(_ view: UIView) -> Bool {
        var next = view.superview
        while let current = next {
            if current.accessibilityIdentifier?.hasPrefix("configuration-") == true { return true }
            next = current.superview
        }
        return false
    }

    var headings: [String] {
        visible.compactMap { $0 as? UILabel }.filter { $0.accessibilityTraits.contains(.header) && inTabScroll($0) }
            .compactMap(\.accessibilityLabel)
    }

    func heading(_ label: String) -> UILabel? {
        visible.compactMap { $0 as? UILabel }.first { $0.accessibilityTraits.contains(.header) && $0.accessibilityLabel == label }
    }

    /// The titles of the rows on the shown tab, top to bottom, read from their check boxes.
    var rowTitles: [String] {
        visible.compactMap { $0 as? UIButton }.filter { ["On", "Off", "Locked"].contains($0.accessibilityValue ?? "") && inTabScroll($0) }
            .compactMap(\.accessibilityLabel)
    }

    func check(_ title: String) -> UIButton? {
        visible.compactMap { $0 as? UIButton }.first { $0.accessibilityLabel == title && ["On", "Off", "Locked"].contains($0.accessibilityValue ?? "") }
    }

    func openControl(_ title: String) -> UIControl? {
        visible.compactMap { $0 as? UIControl }.first { !($0 is UIButton) && $0.accessibilityLabel?.hasPrefix(title + ",") == true }
    }

    func frame(_ view: UIView) -> CGRect { view.convert(view.bounds, to: window) }
    func y(_ view: UIView) -> CGFloat { frame(view).minY }

    /// The label's text fits its frame: nothing is cut off or shortened.
    func expectWhole(_ label: UILabel, sourceLocation: SourceLocation = #_sourceLocation) {
        let needed = label.sizeThatFits(CGSize(width: label.bounds.width, height: .greatestFiniteMagnitude))
        #expect(needed.height <= label.bounds.height + 0.5, "\(label.text ?? "") is cut off", sourceLocation: sourceLocation)
        if label.numberOfLines == 1 {
            #expect(label.intrinsicContentSize.width <= label.bounds.width + 0.5, "\(label.text ?? "") is shortened",
                    sourceLocation: sourceLocation)
        }
    }

    /// Every tab title is drawn in full and is either wholly inside the capsule or wholly outside it.
    func expectWholeTitles(sourceLocation: SourceLocation = #_sourceLocation) {
        guard let strip else { Issue.record("No tab item", sourceLocation: sourceLocation); return }
        let titles = ConfigurationModelTests.descendants(strip).compactMap { $0 as? UILabel }
            .filter { ConfigurationTabsTests.all.contains($0.text ?? "") }
        #expect(!titles.isEmpty, sourceLocation: sourceLocation)
        for title in titles {
            expectWhole(title, sourceLocation: sourceLocation)
            let box = title.convert(title.bounds, to: strip)
            let inside = strip.bounds.insetBy(dx: -0.5, dy: -0.5).contains(box)
            #expect(inside || !strip.bounds.intersects(box), "\(title.text ?? "") is cut by the capsule's edge",
                    sourceLocation: sourceLocation)
        }
    }
}

private extension CGRect {
    var center: CGPoint { CGPoint(x: midX, y: midY) }
}

/// Waits for real touches on the tab item, sent from outside the test with AXe (`axe`, the command-line tool that sends touches to a simulator): a swipe that slides the
/// titles, a tap on Memory, then a tap on Tools. Run it on its own with `CONFIG_STRIP_TOUCH` set. Send the
/// taps with `axe tap --tap-style physical`: AXe's default simulator tap didn't reach controls inside scroll
/// views here, while touch down and up events did.
@MainActor
struct ConfigurationStripTouchTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CONFIG_STRIP_TOUCH"] != nil))
    func realTouchesReachMemoryAndReturnToTools() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        window.overrideUserInterfaceStyle = .light
        defer { window.isHidden = true; previous?.makeKey() }
        let model = ConfigurationModel(client: .init(management: ConfigurationTestHost()),
                                       agent: .init(id: "agent_00000002", name: "CKIOS", persona: "SWE head", computer: "home-mac", elsewhere: false),
                                       snapshot: try ConfigurationSamples.snapshot())
        let page = ConfigurationPage(model: model, startRead: false, tint: CreatureTint(hue: 0.785, accentSaturation: 0.50))
        let navigation = UINavigationController(rootViewController: page)
        navigation.setNavigationBarHidden(true, animated: false)
        try await AppearanceProbe().show(navigation, in: window)
        let strip = try #require(ConfigurationModelTests.descendants(page.view).compactMap { $0 as? ConfigurationTabStrip }.first)
        let titles = try #require(ConfigurationModelTests.descendants(strip).compactMap { $0 as? UIScrollView }.first)
        let output = ProcessInfo.processInfo.environment["MOCK_RENDER_DIR"].map(URL.init(fileURLWithPath:))
        func capture(_ name: String) async throws {
            guard let output else { return }
            try await Task.sleep(for: .milliseconds(500))
            try UIKitComparison.capture(window).png.write(to: output.appendingPathComponent("\(name).png"))
        }
        var slid = false, memory = false, back = false
        let deadline = Date.now.addingTimeInterval(240)
        while Date.now < deadline, !back {
            if !slid, page.selectedTab == .tools, titles.contentOffset.x > 1, !titles.isDragging, !titles.isDecelerating {
                slid = true
                for label in ConfigurationModelTests.descendants(strip).compactMap({ $0 as? UILabel }) {
                    let box = label.convert(label.bounds, to: strip)
                    #expect(strip.bounds.insetBy(dx: -0.5, dy: -0.5).contains(box) || !strip.bounds.intersects(box),
                            "\(label.text ?? "") came to rest cut by the capsule's edge")
                }
                try await capture("21-touch-swiped")
            }
            if !memory, page.selectedTab == .memory {
                memory = true
                try await capture("22-touch-memory")
            }
            if memory, page.selectedTab == .tools {
                back = true
                try await capture("23-touch-back-to-tools")
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(slid, "a swipe slid the titles")
        #expect(memory, "a tap chose Memory")
        #expect(back, "a tap went back to Tools")
    }
}
