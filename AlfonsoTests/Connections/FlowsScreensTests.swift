import Foundation
import SwiftUI
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The rules the Flows screens draw by: that the details page has no Flows tab, whom a flow
/// reaches seen from an agent's page, how an install reads, and that the screens read only
/// while they show.
@MainActor
struct FlowsScreensTests {
    @Test func heldRowIsMeasuredWithItsAdditionalLine() {
        let normal = FlowSummary(flowId: "flow", title: "Synthetic flow", purpose: "A test flow.")
        let held = FlowSummary(flowId: "flow", title: "Synthetic flow", purpose: "A test flow.",
                               installHold: FlowInstallHold(reason: "catalog_status_stale"))
        func height(_ flow: FlowSummary) -> CGFloat {
            FlowRow.box(flow: flow, audience: "Every Fonso", lastRun: FlowPresentation.lastRunLine(flow.lastRun),
                        computerName: "Studio", width: 320, open: {}).size.height
        }
        #expect(height(held) > height(normal))
    }

    @Test func heldFlowPageAndSheetRenderInBothAppearances() async throws {
        let computer = FlowComputer()
        await computer.serve(try FlowSamples.data("overview-held.json"))
        let model = FlowsModel(computers: [.init(id: "studio", name: "Studio", client: computer)])
        await model.refresh()
        let flow = try #require(model.lists.first?.flows.first)
        let details = try FlowDetails(reply: FlowSamples.data("details-held.json"))
        for style in [UIUserInterfaceStyle.light, .dark] {
            let suffix = style == .dark ? "dark" : "light"
            try await render(FlowsPage(model: model), name: "page-\(suffix)", style: style)
            try await render(FlowSheet(flow: flow, audience: "Every Fonso", computerName: "Studio",
                                       loadDetails: { details }, uninstall: nil),
                             name: "sheet-\(suffix)", style: style)
        }
    }

    @Test func aRowThatCantBeReadIsNamedBelowTheList() async throws {
        let computer = FlowComputer()
        await computer.serve(FlowComputer.overview([FlowComputer.flow("fine", title: "Readable"), ["flow_id": "odd", "state": 7]]))
        let model = FlowsModel(computers: [.init(id: "studio", name: "studio", client: computer)])
        await model.refresh()
        let page = FlowsPage(model: model, sceneState: .foregroundInactive)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        window.frame = scene.screen.bounds
        defer { window.isHidden = true; previous?.makeKey() }
        try await AppearanceProbe().show(page, in: window)
        window.layoutIfNeeded()
        let texts = ConfigurationModelTestsHelpers.descendants(page.view).compactMap { ($0 as? UILabel)?.text }
        let row = try #require(texts.firstIndex { $0.contains("Readable") })
        let note = try #require(texts.firstIndex(of: "1 on studio can't be read."))
        #expect(row < note)
    }

    /// The page before, during and after a tap on Pause.
    @Test func aFlowIsPausedOnItsPageInBothAppearances() async throws {
        let sample = try FlowSamples.served("details-paused-phone.json", method: .flowDetails, in: FlowSamples.folder)
        let paused = try #require(try JSONSerialization.jsonObject(with: sample) as? [String: Any])
        let running = paused.merging(["state": "enabled", "disabled": NSNull(), "allowed_actions": ["pause", "uninstall"]]) { $1 }
        let pages = try [running, paused].map { try FlowDetails(reply: JSONSerialization.data(withJSONObject: $0)) }
        for style in [UIUserInterfaceStyle.light, .dark] {
            let suffix = style == .dark ? "dark" : "light"
            let computer = FlowComputer()
            await computer.serve(FlowComputer.overview([running]))
            await computer.answer(.flowDisable, with: .success(try FlowSamples.data("pause-phone.json", in: FlowSamples.folder)))
            let model = FlowsModel(computers: [.init(id: "studio", name: "studio", client: computer)])
            await model.refresh()
            let id = pages[0].flow.flowId
            let sheet = FlowSheet(flow: pages[0].flow, audience: "Bram", computerName: "studio",
                                  loadDetails: { await computer.switchCalls.isEmpty ? pages[0] : pages[1] },
                                  uninstall: { await model.uninstall(flowID: id, computerID: "studio") })
            sheet.controls = model.controls(flowID: id, computerID: "studio")
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let previous = scene.keyWindow
            let window = UIWindow(windowScene: scene)
            window.frame = scene.screen.bounds
            window.overrideUserInterfaceStyle = style
            defer { window.isHidden = true; previous?.makeKey() }
            try await AppearanceProbe().show(sheet, in: window)
            func button(_ label: String) -> UIButton? {
                sheet.view.layoutIfNeeded()
                return ConfigurationModelTestsHelpers.descendants(sheet.view).compactMap { $0 as? UIButton }.first { $0.accessibilityLabel == label }
            }
            func shows(_ text: String) -> Bool {
                ConfigurationModelTestsHelpers.descendants(sheet.view).contains { ($0 as? UILabel)?.text?.contains(text) == true }
            }
            try #require(await WatchTestSupport.eventually { button("All runs") != nil || shows("It hasn't run yet.") }, "The details were not read")

            let pause = try #require(button("Pause"))
            #expect(pause.accessibilityHint == "Pausing also stops a run that's under way.")
            #expect(try #require(button("Remove…")).isEnabled)
            try draw(window, sheet, name: "paused-flow-running-\(suffix)")

            await computer.hold()
            pause.sendActions(for: .touchUpInside)
            try #require(await WatchTestSupport.eventually { button("Pausing…") != nil })
            #expect(button("Pausing…")?.isEnabled == false && button("Remove…")?.isEnabled == false)
            #expect(!shows("Paused"), "the page said paused before its computer did")

            await computer.serve(FlowComputer.overview([paused]))
            await computer.release()
            try #require(await WatchTestSupport.eventually { button("Resume") != nil && shows("Paused") })
            #expect(button("Resume")?.accessibilityHint == "After Resume, it goes on from its next time.")
            #expect(button("Pause") == nil && button("Remove…")?.isEnabled == true)
            try draw(window, sheet, name: "paused-flow-paused-\(suffix)")
        }
    }

    /// Draws the end of the page, where its buttons are.
    private func draw(_ window: UIWindow, _ page: MenuScrollPage, name: String) throws {
        window.layoutIfNeeded()
        let end = page.scroll.contentSize.height + page.scroll.contentInset.bottom - page.scroll.bounds.height
        page.scroll.setContentOffset(CGPoint(x: 0, y: max(0, end)), animated: false)
        window.layoutIfNeeded()
        try write(window, name: name)
    }

    private func render(_ controller: UIViewController, name: String, style: UIUserInterfaceStyle) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        window.frame = scene.screen.bounds
        window.overrideUserInterfaceStyle = style
        defer { window.isHidden = true; previous?.makeKey() }
        try await AppearanceProbe().show(controller, in: window)
        if controller is FlowSheet {
            try #require(await WatchTestSupport.eventually {
                controller.view.layoutIfNeeded()
                return ConfigurationModelTestsHelpers.descendants(controller.view).contains { ["All runs", "It hasn't run yet."].contains($0.accessibilityLabel ?? "") }
            }, "The automation sheet did not finish loading its details")
        }
        window.layoutIfNeeded()
        try write(window, name: "held-flow-\(name)")
    }

    private func write(_ window: UIWindow, name: String) throws {
        let data = UIGraphicsImageRenderer(bounds: window.bounds).pngData { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        #expect(data.count > 10_000)
        let env = ProcessInfo.processInfo.environment
        if let path = env["MOCK_RENDER_DIR"] ?? env["TEST_RUNNER_MOCK_RENDER_DIR"] {
            let directory = URL(fileURLWithPath: path, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: directory.appendingPathComponent("\(name).png"), options: .atomic)
        }
    }

    /// The details page no longer has a Flows tab: a reader who had chosen it before sees Work, and the
    /// flows that reach an Alfonso are on the Flows tab of the page that shows what it is made of.
    @Test func aSavedChoiceOfTheRetiredFlowsTabOpensWork() throws {
        let suite = "retired-flows-tab-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("flows", forKey: "agentDetails.tab")
        let preferences = AgentHistoryPreferences(defaults: defaults)
        #expect(preferences.tab == .work)
        #expect(AgentHistoryTab(rawValue: "flows") == nil)
        #expect(!AgentHistoryTab.allCases.map(\.title).contains("Automations"))
        defaults.set("no-such-tab", forKey: "agentDetails.tab")
        #expect(AgentHistoryPreferences(defaults: defaults).tab == .work)
    }

    @Test func aFlowScopedToThisAgentReadsThisAgent() {
        let own = FlowSummary(flowId: "a", audience: FlowAudience(kind: FlowAudience.agent, id: "agent_me"))
        let owned = FlowSummary(flowId: "b", owner: "agent_me")
        let global = FlowSummary(flowId: "c", owner: "agent_me", audience: FlowAudience(kind: FlowAudience.global))
        let other = FlowSummary(flowId: "d", audience: FlowAudience(kind: FlowAudience.agent, id: "agent_unknown"))
        #expect(FlowPresentation.agentAudience(of: own, agentID: "agent_me", agentName: { _ in nil }) == "This Fonso")
        #expect(FlowPresentation.agentAudience(of: owned, agentID: "agent_me", agentName: { _ in nil }) == "This Fonso")
        #expect(FlowPresentation.agentAudience(of: global, agentID: "agent_me", agentName: { _ in nil }) == "Every Fonso",
                "a global flow owned by the agent read as if it reached the agent alone")
        #expect(FlowPresentation.agentAudience(of: other, agentID: "agent_me", agentName: { _ in nil }) == "agent_unknown")
    }

    @Test func anInstallReadsWhoAskedAndHowItWasApproved() {
        func install(_ approval: FlowApproval?, by requester: FlowPresentation.Requester? = .named("ANTAUTH")) -> String? {
            FlowPresentation.installLine(
                FlowInstall(version: 1, codeHash: nil, requestedBy: "agent_x", requestedAtMs: nil,
                            approval: approval, state: "approved", decidedAtMs: nil),
                requestedBy: requester)
        }
        #expect(install(FlowApproval(kind: "card", rule: nil)) == "Asked by ANTAUTH · on an approval card")
        #expect(install(FlowApproval(kind: "policy", rule: "own-agent-crons"))
                == "Asked by ANTAUTH · by the rule own-agent-crons")
        #expect(install(FlowApproval(kind: "policy", rule: nil)) == "Asked by ANTAUTH · by a rule")
        #expect(install(FlowApproval(kind: "unknown", rule: nil)) == "Asked by ANTAUTH",
                "an approval basal didn't record was spelled out")
        #expect(install(nil, by: .you) == "Asked by you")
        #expect(install(nil, by: .unnamedFonso) == "Asked by a Fonso")
        #expect(install(nil, by: nil) == nil)
    }

    /// basal's `requested_by` is an agent id, `operator` for the person, or
    /// `local`; only an agent's name or "you" may reach the page, never the
    /// raw id.
    @Test func anInstallNamesWhoAskedWithoutRawIDs() {
        let names = ["agent_ant": "ANTAUTH"]
        func who(_ raw: String?) -> FlowPresentation.Requester? { FlowPresentation.requester(raw, agentName: { names[$0] }) }
        #expect(who("agent_ant") == .named("ANTAUTH"))
        #expect(who("operator") == .you)
        #expect(who("agent_gone") == .unnamedFonso)
        #expect(who("local") == nil)
        #expect(who(" ") == nil)
        #expect(who(nil) == nil)
    }

    /// The pages read through their models only while they show; the models
    /// themselves are tested in `FlowsModelTests`. The views' calls aren't
    /// reachable from a unit test, so this reads them from the source.
    @Test func bothScreensTellTheirModelsWhetherTheyShow() throws {
        let page = try Self.source("Alfonso/Flows/FlowsPage.swift")
        #expect(page.contains("override func viewWillAppear(_ animated: Bool)"))
        #expect(page.contains("model.setSceneActive(sceneState == .foregroundActive)\n        model.setInView(true)"))
        #expect(page.contains("override func viewDidDisappear(_ animated: Bool)"))
        #expect(page.contains("model.setInView(false)"))
        #expect(page.contains("func setSceneState(_ state: UIScene.ActivationState)"))
        #expect(page.contains("model.setSceneActive(state == .foregroundActive)"))
        #expect(try Self.source("Alfonso/Home/HomeShellLiveHost.swift").contains("flowsPage?.setSceneState(state)"))
        let madeOf = try Self.source("Alfonso/Configuration/ConfigurationPage.swift")
        #expect(madeOf.contains("let reads = startRead && appeared && selectedTab == .flows"))
        #expect(madeOf.contains("flows.setSceneActive(sceneActive)\n        flows.setInView(reads)"))
        #expect(madeOf.contains("sceneActive = view.window?.windowScene?.activationState == .foregroundActive"))
        let details = try Self.source("Alfonso/Home/AgentDetailsPageController.swift")
        #expect(!details.contains("flows"), "the details page still reads flows")
    }

    private static func source(_ path: String) throws -> String {
        try String(contentsOf: TestFolders.repository.appendingPathComponent(path), encoding: .utf8)
    }
}
