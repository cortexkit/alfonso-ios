import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor
struct DetailsTeamTests {
    @Test func supervisorNoteNamesTheComputerWhenKnown() {
        #expect(DetailsTeam.changeSupervisorNote(computerName: " Studio ") == "Change it on Studio.")
        #expect(DetailsTeam.changeSupervisorNote(computerName: nil) == "Change it on its computer.")
        #expect(DetailsTeam.changeSupervisorNote(computerName: " ") == "Change it on its computer.")
    }

    @Test func reportingTreeDecodesAndDrawsOnlyDirectReports() async throws {
        let client = try DetailsSample.details("reporting-tree")
        let page = try await client.agentDetails(agentId: "agent_00000002", limit: 1)
        let fleet = try DetailsSample.reportingFleet()
        let parent = try #require(fleet.first { $0.id == "agent_00000002" })
        #expect(page.seat == "workspace_head")
        #expect(page.workspace?.name == "Ocean Lab")
        #expect(parent.workspace?.name == "Ocean Lab")
        #expect(page.reports?.map(\.agentId) == ["agent_00000004", "agent_00000005", "agent_00000003"])
        let team = DetailsTeam(current: parent, details: page, fleet: fleet, purposes: [:])
        #expect(team.supervisor?.name == "You")
        #expect(team.purpose == "Triage new GitHub issues for this project.")
        #expect(team.workspaceName == "Ocean Lab")
        #expect(team.reports.map(\.name) == ["alpha", "project", "zulu"])
        #expect(team.reports.first?.detail == "Workspace head")
        #expect(team.project.isEmpty)
    }

    @Test func hiresJoinTheirProjectHeadAndGetPurposeFromTheirOwnDetails() async throws {
        let fleet = try DetailsSample.reportingFleet()
        let head = try #require(fleet.first { $0.id == "agent_00000005" })
        let hire = try #require(fleet.first { $0.id == "agent_00000006" })
        let projectDetails = try await DetailsSample.details("project-report").agentDetails(agentId: head.id, limit: 1)
        let hireDetails = try await DetailsSample.hireDetails("details-supervised-alfonso").agentDetails(agentId: "agent_00000004", limit: 1)
        #expect(projectDetails.reportsTo?.agentId == "agent_00000002")
        #expect(head.reportsTo?.agentId == "agent_00000002")
        #expect(hire.supervisorAgentId == head.id)
        #expect(hireDetails.supervisorAgentId == "agent_00000002")
        let purpose = try #require(hireDetails.purpose)
        let fromHead = DetailsTeam(current: head, details: projectDetails, fleet: fleet, purposes: [hire.id: purpose])
        let fromHire = DetailsTeam(current: hire, details: nil, fleet: fleet, purposes: [hire.id: purpose])
        #expect(fromHead.supervisor?.detail == "Workspace head of the Ocean Lab workspace")
        #expect(fromHead.project.map(\.id) == [head.id, hire.id])
        #expect(fromHead.project.map(\.detail) == ["Head", "Triage new GitHub issues for this project."])
        #expect(fromHire.supervisor?.id == head.id)
        #expect(fromHire.projectHeadID == head.id)
        #expect(fromHire.project.map(\.id) == [head.id, hire.id])
    }

    @Test func absentFieldsAndUnknownSeatDoNotClaimAPlacement() throws {
        let unknown = try JSONDecoder().decode(AgentFleetRow.self,
            from: Data(#"{"agentId":"future","displayName":"Future","seat":"new_seat","project":{"id":"a"}}"#.utf8))
        let team = DetailsTeam(current: unknown, details: AgentDetailsPage(), fleet: [unknown], purposes: [:])
        #expect(unknown.seat == "new_seat")
        #expect(team.supervisor == nil)
        #expect(team.workspaceName == nil)
        #expect(team.project.isEmpty)
        #expect(team.reports.isEmpty)
        #expect(team.purpose == nil)
    }

    @Test func lastRowHookSharesTheProjectCardAndNavigatesByID() throws {
        let fleet = try DetailsSample.reportingFleet()
        let head = try #require(fleet.first { $0.id == "agent_00000005" })
        let content = DetailsTeam(current: head, details: nil, fleet: fleet, purposes: [:])
        let layout = DetailsTabRows(width: 366, category: .large, scale: 3)
        var actions: [String] = []
        let rows = layout.team(content, face: { _ in nil }, open: { id in { actions.append(id) } },
                               projectAction: .init(title: "Last row", perform: { actions.append("last") }), reportsAction: nil)
        let card = try #require(rows.first { $0.0 == "project-team" }?.1.make())
        func controls(_ view: UIView) -> [UIButton] {
            (view as? UIButton).map { [$0] } ?? view.subviews.flatMap(controls)
        }
        let buttons = controls(card)
        #expect(buttons.map(\.accessibilityLabel) == ["project", "hiree", "Last row"])
        for button in buttons { button.sendActions(for: .touchUpInside) }
        #expect(actions == [head.id, "agent_00000006", "last"])
    }

    @Test func teamHiringRowsOpenTheRightPlaceOnTheAlfonsosComputer() async throws {
        let desk = try DetailsHiringComputer(id: "desk", hasPlaces: false)
        let studio = try DetailsHiringComputer(id: "studio")
        let home = HomeShellLiveCoordinator(client: desk, fleetClients: [desk, studio], computerNames: ["Desk", "Studio"],
            chatLinks: ChatLinks(), fleetCache: nil)
        try #require(await home.pollOnce())
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }

        for (agent, name, label) in [("agent_00000006", "hiree", "Hire a Fonso…"),
                                     ("agent_00000002", "parent", "Hire under parent…")] {
            let page = try teamPage(home: home, agent: agent, name: name)
            window.rootViewController = page
            window.makeKeyAndVisible()
            window.layoutIfNeeded()
            #expect(teamButton(label, in: page.view) == nil)
            await home.offerDetailsHiring(on: page, open: { route, presenter in
                #expect(route.computerID == "studio")
                home.openHire(route, from: presenter)
            })
            try #require(await WatchTestSupport.eventually {
                window.layoutIfNeeded()
                return teamButton(label, in: page.view) != nil
            })
            if let output = try TestRenders.folder("details-hiring-actions") {
                let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                    window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
                }
                try #require(image.pngData()).write(to: output.appendingPathComponent("\(name).png"))
            }
            try #require(teamButton(label, in: page.view)).sendActions(for: .touchUpInside)
            try #require(await WatchTestSupport.eventually { page.presentedViewController?.viewIfLoaded?.window != nil })
            let form = try #require(page.presentedViewController as? HiringForm)
            let place = try #require(form.seat?.place)
            #expect(teamTexts(in: form.view).contains(place.name) && teamTexts(in: form.view).contains("Studio"))
            switch place.kind {
            case .project(let id, let head):
                #expect(name == "hiree" && id == "project-reef" && head?.id == "agent_00000005")
                #expect(place.name == "Reef")
            case .workspace(let id, _):
                #expect(name == "parent" && id == "workspace-ocean")
                #expect(place.name == "Ocean Lab")
                #expect(teamButton("Reports to", in: form.view)?.accessibilityValue == "parent")
            case .new: Issue.record("The form offers to make a project that is already there")
            }
            await withCheckedContinuation { done in page.dismiss(animated: false) { done.resume() } }
        }
        #expect(await desk.inventoryReads == 0)
        #expect(await studio.inventoryReads == 4)
    }

    @Test(arguments: ["not offered", "unapproved", "no folder"])
    func teamHiringRowsRequireAnOfferAndAnApprovedWorkspaceFolder(_ condition: String) async throws {
        let computer = try DetailsHiringComputer(id: "studio", condition: condition)
        let home = HomeShellLiveCoordinator(client: computer, computerNames: ["Studio"], chatLinks: ChatLinks(), fleetCache: nil)
        try #require(await home.pollOnce())
        let project = try teamPage(home: home, agent: "agent_00000005", name: "project")
        let workspace = try teamPage(home: home, agent: "agent_00000002", name: "parent")
        project.loadViewIfNeeded()
        workspace.loadViewIfNeeded()
        await home.offerDetailsHiring(on: project, open: { _, _ in })
        await home.offerDetailsHiring(on: workspace, open: { _, _ in })
        #expect((project.projectLastRow?("agent_00000005") != nil) == (condition != "not offered"))
        #expect(workspace.reportsLastRow?("agent_00000002") == nil)
        #expect(await computer.inventoryReads == (condition == "not offered" ? 0 : 2))
    }

    private func teamPage(home: HomeShellLiveCoordinator, agent: String, name: String) throws -> DetailsScreen {
        let agents = try #require(home.detailsAgents(for: agent))
        let route = DetailsRoute(computerKey: nil, harness: "opencode2", session: "sample",
            agentName: name, tint: .neutral, agentID: agent)
        return DetailsScreen(route: route, steps: nil, context: nil, agents: agents, tab: .team)
    }

    private func teamButton(_ label: String, in view: UIView) -> UIButton? {
        if let button = view as? UIButton, button.accessibilityLabel == label { return button }
        return view.subviews.lazy.compactMap { teamButton(label, in: $0) }.first
    }

    @Test func forcedContextAndRememberedTabsAreIndependentForEachAlfonso() throws {
        let suite = "details-tabs-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let tabs = DetailsTabPreferences(defaults: defaults)
        var route = DetailsRoute(computerKey: nil, harness: "opencode", session: "sample",
                                 agentName: "MO", tint: .neutral, agentID: "mo")
        #expect(tabs.opening(route) == .team)
        tabs.remember(.setup, agentID: "mo")
        #expect(DetailsTabPreferences(defaults: defaults).opening(route) == .setup)
        route.requestedTab = .context
        #expect(tabs.opening(route) == .context)
        tabs.remember(.context, agentID: "mo")
        route.requestedTab = nil
        #expect(tabs.opening(route) == .context)
        route.agentID = "other"
        #expect(tabs.opening(route) == .team)
    }
}

extension StoredFedSettingsTests {
    @Test @MainActor static func menuOpensTheFormWithoutWaitingForFacts() async throws {
        let desk = try DetailsHiringComputer(id: "menu-desk", readsFacts: true)
        let studio = try DetailsHiringComputer(id: "menu-studio", readsFacts: true)
        UserDefaults.standard.set(["menu-desk": "desk-machine", "menu-studio": "studio-machine"],
                                  forKey: ComputerMachineIDs.defaultsKey)
        defer { Task { await desk.finishFacts(); await studio.finishFacts() } }
        let home = HomeShellLiveCoordinator(client: desk, fleetClients: [desk, studio], computerNames: ["", "Studio"],
            chatLinks: ChatLinks(), fleetCache: nil)
        try #require(await home.pollOnce())
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
        let menu = try #require(home.makeMenu() as? MenuDrawerViewController)
        window.rootViewController = menu
        window.makeKeyAndVisible()
        func plus() -> UIButton? {
            let fonsos = menu.tableView(menu.tableView, cellForRowAt: IndexPath(row: 0, section: 0))
            return (fonsos.accessoryView as? UIButton).flatMap { $0.accessibilityLabel == "Hire a Fonso…" ? $0 : nil }
        }
        try #require(await WatchTestSupport.eventually { plus() != nil })
        let hire = try #require(plus())
        hire.sendActions(for: .touchUpInside)
        hire.sendActions(for: .touchUpInside)
        try #require(await WatchTestSupport.eventually {
            let deskWaiting = await desk.hasPendingFacts
            let studioWaiting = await studio.hasPendingFacts
            return deskWaiting && studioWaiting
        })
        try #require(await WatchTestSupport.eventually { menu.presentedViewController?.viewIfLoaded?.window != nil })
        let form = try #require(menu.presentedViewController as? HiringForm)
        func value(_ row: String) -> String? {
            form.view.layoutIfNeeded()
            return teamViews(in: form.view).compactMap { $0 as? UIButton }.first { $0.accessibilityLabel == row }?.accessibilityValue
        }
        func pick(_ title: String, from row: String) async throws {
            try #require(teamViews(in: form.view).compactMap { $0 as? UIButton }.first { $0.accessibilityLabel == row }).sendActions(for: .touchUpInside)
            try #require(await WatchTestSupport.eventually { form.presentedViewController?.viewIfLoaded?.window != nil })
            let list = try #require(form.presentedViewController)
            func rows() -> [UIButton] {
                list.view.layoutIfNeeded()
                return teamViews(in: list.view).compactMap { $0 as? UIButton }
            }
            // A computer's name can still be on its way when the list opens.
            _ = await WatchTestSupport.eventually { rows().contains { $0.accessibilityLabel == title } }
            try #require(rows().first { $0.accessibilityLabel == title }, "\(title) isn't among \(rows().map(\.accessibilityLabel))").sendActions(for: .touchUpInside)
            try #require(await WatchTestSupport.eventually { form.presentedViewController == nil })
        }
        try #require(await WatchTestSupport.eventually { await desk.modelReads == 1 }, "the first computer that answers says which models there are")
        // On a slow machine the other one can have answered before it, and was asked then.
        let studioReads = await studio.modelReads
        try await pick("Ocean Lab", from: "Workspace")
        try await pick("Head of Ocean Lab", from: "Workspace")
        // Both computers can take it. The one with a name comes first, as the other's isn't known yet.
        #expect(value("Computer") == "Studio")
        try #require(await WatchTestSupport.eventually { await studio.modelReads == studioReads + 1 })
        await desk.finishFacts(try workspaceFacts([
            ["machine": "desk-machine", "name": "Desk"], ["machine": "annex-machine", "name": "Annex"],
        ]))
        try #require(await WatchTestSupport.eventually { form.view.layoutIfNeeded(); return value("Computer") == "Studio" })
        #expect(await studio.hasPendingFacts)
        try await pick("Desk", from: "Computer")
        #expect(value("Computer") == "Desk")
        try #require(await WatchTestSupport.eventually { await desk.modelReads == 2 })
        await withCheckedContinuation { done in menu.dismiss(animated: false) { done.resume() } }
        await studio.finishFacts(try workspaceFacts([["machine": "elsewhere-machine", "name": "Elsewhere"]]))
        await WatchTestSupport.settle()

        home.openHire(.workspace(workspaceID: "workspace-ocean", computerID: "menu-desk", reportsTo: nil), from: menu)
        try #require(await WatchTestSupport.eventually { menu.presentedViewController?.viewIfLoaded?.window != nil })
        let direct = try #require(menu.presentedViewController as? HiringForm)
        #expect(teamTexts(in: direct.view).contains("Ocean Lab") && teamTexts(in: direct.view).contains("Desk"))
        try #require(await WatchTestSupport.eventually { await desk.modelReads == 3 })
        #expect(await desk.factReads == 1)
        #expect(await studio.factReads == 1)
        await withCheckedContinuation { done in menu.dismiss(animated: false) { done.resume() } }
    }

    private static func workspaceFacts(_ computers: [[String: String]]) throws -> Data {
        try JSONSerialization.data(withJSONObject: [
            "generation": 1, "projects": [],
            "workspaces": [["workspaceId": "workspace-ocean", "computers": computers]],
        ])
    }

}

@MainActor private func teamViews(in view: UIView) -> [UIView] { [view] + view.subviews.flatMap { teamViews(in: $0) } }

@MainActor private func teamTexts(in view: UIView) -> [String] { teamViews(in: view).compactMap { ($0 as? UILabel)?.text } }

private struct DetailsSample: ManagementClient {
    private static let fixtures = TestFolders.fixtures
    let reply: Data

    static func details(_ name: String) throws -> Self {
        let url = fixtures.appendingPathComponent("agent-details-v1/\(name).json")
        let object = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        return Self(reply: try JSONSerialization.data(withJSONObject: try #require(object["reply"])))
    }

    static func hireDetails(_ name: String) throws -> Self {
        let url = fixtures.appendingPathComponent("hire-app-v1/samples.json")
        let object = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: [String: Any]])
        return Self(reply: try JSONSerialization.data(withJSONObject: try #require(object[name]?["reply"])))
    }

    static func reportingFleet() throws -> [AgentFleetRow] {
        let decoded = try JSONDecoder().decode(AgentFleetResidenceReply.self, from: reportingFleetData())
        // The directory supplies display names; the fleet-status sample supplies the links.
        let names = ["parent", "zulu", "alpha", "project", "hiree"]
        return try zip(try #require(decoded.agents), names).map { row, name in
            let identity = try JSONSerialization.data(withJSONObject: [
                "agentId": row.agentId, "displayName": name, "tag": name, "labels": [], "role": "head",
            ])
            return AgentFleetRow(identity: try JSONDecoder().decode(AgentFleetIdentityRow.self, from: identity), core: row)
        }
    }

    static func reportingFleetData() throws -> Data {
        let raw = try Data(contentsOf: fixtures.appendingPathComponent("fleet-status-v1/response.reporting-tree.json"))
        return try hiringResult(["result": JSONSerialization.jsonObject(with: raw)], method: .fleetStatus)
    }

    static func hiringInventory(condition: String) throws -> Data {
        let path = fixtures.appendingPathComponent("project-resolve-v1/enumerate-workspace-approval.json")
        let records = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: path)) as? [[String: Any]])
        let reply = try #require(records.first?["reply"] as? [String: Any])
        let inventory = try #require(reply["result"] as? [String: Any])
        let workspaces = try #require(inventory["workspaces"] as? [[String: Any]])
        var workspace = try #require(workspaces.first)
        workspace["workspaceId"] = "workspace-ocean"
        workspace["name"] = "Ocean Lab"
        if condition == "unapproved" { workspace["approval"] = ["state": "unapproved"] }
        if condition == "no folder" { workspace["root"] = NSNull() }
        return try hiringResult(["result": ["workspaces": [workspace],
            "projects": [["projectId": "project-reef", "name": "Reef"]]]], method: .userScopeInventory)
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        #expect(method == FedOperation.agentDetails.rawValue)
        return try FedManagementClient.decodeReply(body: reply, method: method)
    }
}

private actor DetailsHiringComputer: ManagementClient {
    nonisolated let computerID: String?
    private let condition: String
    private let fleet: Data
    private let identity: Data
    private let inventory: Data
    private let readsFacts: Bool
    private let hasPlaces: Bool
    private var pendingFacts: CheckedContinuation<Data, Never>?
    private(set) var inventoryReads = 0
    private(set) var factReads = 0
    private(set) var modelReads = 0
    var hasPendingFacts: Bool { pendingFacts != nil }

    func finishFacts(_ data: Data = Data(#"{"generation":1,"projects":[],"workspaces":[]}"#.utf8)) {
        pendingFacts?.resume(returning: data)
        pendingFacts = nil
    }

    init(id: String, hasPlaces: Bool = true, condition: String = "offered", readsFacts: Bool = false) throws {
        computerID = id
        self.condition = condition
        self.readsFacts = readsFacts
        self.hasPlaces = hasPlaces
        fleet = try hasPlaces ? DetailsSample.reportingFleetData() : FleetTestReplies.half([], method: FedOperation.fleetStatus.rawValue)
        let rows = try hasPlaces ? DetailsSample.reportingFleet() : []
        identity = FleetTestReplies.half(rows.map { ["agentId": $0.id, "displayName": $0.displayName ?? "Alfonso"] },
                                         method: FedOperation.agentFleetIdentity.rawValue)
        inventory = try hasPlaces ? DetailsSample.hiringInventory(condition: condition) : FleetTestReplies.data(["projects": [], "workspaces": []])
    }

    func isOperationAvailable(_ method: String) async -> Bool {
        (method == FedOperation.agentHire.rawValue && condition != "not offered")
            || (method == FedOperation.projectComputers.rawValue && readsFacts)
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        switch FedOperation(rawValue: method) {
        case .agentFleetIdentity: return identity
        case .fleetStatus: return fleet
        case .agentWhereMany:
            return FleetTestReplies.data(["agents": (params["agentIds"] as? [String] ?? []).map {
                ["agentId": $0, "known": true, "status": hasPlaces ? "held_here" : "held_elsewhere", "epoch": 1, "stale": false] as [String: Any]
            }])
        case .userScopeInventory:
            inventoryReads += 1
            return inventory
        case .projectComputers:
            factReads += 1
            guard pendingFacts == nil else { throw ManagementCallError(message: "Duplicate facts read") }
            return await withCheckedContinuation { pendingFacts = $0 }
        case .routeHeadChoices:
            modelReads += 1
            throw ManagementCallError(message: "No models in this fixture")
        default: throw ManagementCallError(message: "Unexpected call: \(method)")
        }
    }
}
