#if DEBUG
import SignedKit
import UIKit

/// Opens the same offline inputs in the hosted and native versions of the pages.
@MainActor
final class MenuPagesLaunchFixture: UIViewController {
    static let argument = "-menu-pages-profile-fixture"

    enum State: String, CaseIterable {
        case computers, computersEmpty, computer, computerChecking, computerUnavailable, computerRemove, computerConfirm
        case flows, flowsLoading, flowsUnavailable, flowsFailed, flowsStale, flowsEmpty, flowsRemovedEmpty
        case flowsWorkspaceEmpty, flowsAgentEmpty, flowsMembership, flowSheet, flowSheetLoading, flowSheetFailed
        case shellLines, shellWaiting, shellEmpty, shellUnavailable, shellEnded, shellPTY
        case permissions, permissionsLoading, permissionsFailed, permissionsEmpty, permissionsExpanded, permissionsConfirm

        var contentLabel: String {
            switch self {
            case .computers: "Computer 01, Checking…"
            case .computersEmpty: "Add a computer"
            case .computer, .computerChecking, .computerUnavailable, .computerRemove, .computerConfirm: "Alert me when it isn't answering"
            case .flows, .flowsStale, .flowsMembership: "Flow 01"
            case .flowsLoading: "Reading automations…"
            case .flowsUnavailable: "doesn't share its automations"
            case .flowsFailed: "The automations could not be read."
            case .flowsEmpty: "No automations are installed."
            case .flowsRemovedEmpty: "No automations."
            case .flowsWorkspaceEmpty: "No automations reach this workspace."
            case .flowsAgentEmpty: "No automations reach this Fonso."
            case .flowSheet, .flowSheetLoading, .flowSheetFailed: "Flow 01"
            case .shellLines: "Report line 30"
            case .shellWaiting: "Waiting for output…"
            case .shellEmpty: "Nothing printed."
            case .shellUnavailable: "Live output isn't available yet."
            case .shellEnded: "Finished · exit 0"
            case .shellPTY: "3 items reviewed"
            case .permissions: "Cedar"
            case .permissionsExpanded: "Workers' access"
            case .permissionsLoading, .permissionsFailed, .permissionsEmpty, .permissionsConfirm: "Permissions"
            }
        }

        var probeLabel: String {
            switch self {
            case .flows, .flowsStale, .flowsMembership:
                "Flow 01, Keeps the report current., Needs reconciling · Reaches Reports, Waiting for Studio to confirm this version"
            default: contentLabel
            }
        }

        var dynamicType: Bool {
            switch self {
            case .computer, .computerChecking, .computerUnavailable, .computerRemove, .computerConfirm,
                 .permissions, .permissionsLoading, .permissionsFailed, .permissionsEmpty, .permissionsExpanded, .permissionsConfirm: true
            default: false
            }
        }
    }

    private let state: State
    private var started = false

    init(arguments: [String]) {
        let value = arguments.firstIndex(of: Self.argument).flatMap { arguments.dropFirst($0 + 1).first }
        state = value.flatMap(State.init(rawValue:)) ?? .computers
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !started, let window = view.window else { return }
        started = true
        view.backgroundColor = AgentPagePalette.UIColors.paper
        Task { await run(in: window) }
    }

    private func run(in window: UIWindow) async {
        let url = URL.documentsDirectory.appendingPathComponent("menus-\(state.rawValue).txt")
        do {
            var lines: [String] = []
            for index in 1...5 {
                let input = try await Self.Input(state: state, minimum: true)
                let sample = try await ScreenOpenProbe.measure(in: window, contentLabel: state.probeLabel) {
                    let page = Self.page(input)
                    page.modalPresentationStyle = .fullScreen
                    present(page, animated: false)
                }
                lines.append("\(state.rawValue) open \(index): content \(sample.contentShows * 1_000) ms; longest iteration \(sample.longestIteration * 1_000) ms")
                if index < 5 {
                    await withCheckedContinuation { continuation in dismiss(animated: false) { continuation.resume() } }
                }
            }
            try lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
        } catch {
            let labels = WindowAccessibilityTree.elements(in: window).compactMap(\.accessibilityLabel).prefix(15)
            try? "\(error)\nVisible labels: \(labels)".write(to: url, atomically: true, encoding: .utf8)
        }
    }

    static func page(_ input: Input, clock: MenuPageClock = MenuPageClock()) -> MenuScrollPage {
        switch input.state {
        case .computers, .computersEmpty:
            return ComputersController(model: input.computers, attention: input.attention, clock: clock)
        case .computer, .computerChecking, .computerUnavailable, .computerRemove, .computerConfirm:
            return ComputerScreen(computerKey: "fixture", model: input.computers, attention: input.attention,
                snapshot: input.snapshot, canRemove: { input.canRemove }, clock: clock)
        case .flows, .flowsLoading, .flowsUnavailable, .flowsFailed, .flowsStale, .flowsEmpty, .flowsRemovedEmpty,
             .flowsWorkspaceEmpty, .flowsAgentEmpty, .flowsMembership:
            return FlowsPage(model: input.flows, agents: input.agents, sceneState: .foregroundInactive, clock: clock)
        case .flowSheet, .flowSheetLoading, .flowSheetFailed:
            return FlowSheet(flow: input.detailFlow, audience: "Cedar", computerName: "Studio", ownerName: "Cedar",
                             loadDetails: input.details, uninstall: { .notSent }, clock: clock)
        case .shellLines, .shellWaiting, .shellEmpty, .shellUnavailable, .shellEnded, .shellPTY:
            guard let row = input.shell, let output = input.output else { preconditionFailure("Missing shell fixture") }
            return ShellScreenView(row: row, list: input.shells, output: output, tint: .neutral, who: "Cedar", place: "Studio",
                                   sceneState: input.state == .shellUnavailable ? .foregroundActive : .foregroundInactive, clock: clock)
        case .permissions, .permissionsLoading, .permissionsFailed, .permissionsEmpty, .permissionsExpanded, .permissionsConfirm:
            let route: PermissionsRoute = switch input.state {
            case .permissionsExpanded, .permissionsConfirm: .holder(.fonso(id: "fixture-agent"))
            default: .holders
            }
            // A page in the foreground reads the list as soon as it shows, and the loading one stays before that.
            let page = PermissionsScreen(driver: input.permissions, fleet: PermissionsFleetContext(), route: route,
                                         sceneState: input.state == .permissionsLoading ? .foregroundInactive : .foregroundActive, clock: clock)
            page.pressesTheFirstRow = input.state == .permissionsConfirm
            return page
        }
    }
}
#endif

#if DEBUG
extension MenuPagesLaunchFixture {
    @MainActor
    final class Input {
        let state: State
        let computers = ComputersModel()
        let attention: AttentionModel
        let flows: FlowsModel
        let permissions: PermissionDriver
        let shells: ShellsTabModel
        let agents = [FlowsAgentChoice(id: "fixture-agent", name: "Cedar", computerID: "fixture")]
        var shell: ShellRow?
        var output: ShellOutputModel?
        let detailFlow = FlowSummary(flowId: "fixture-flow", title: "Flow 01", purpose: "Keeps the report current.",
            audience: .init(kind: FlowAudience.agent, id: "fixture-agent"), trigger: "every 5 minutes")

        var canRemove: Bool { state == .computerRemove || state == .computerConfirm }
        var snapshot: ComputerConnectionSnapshot {
            switch state {
            case .computer: .init(isReady: true, connectedVia: .lanDirect)
            case .computerRemove, .computerConfirm: .init(isReady: true, connectedVia: .relay, lanPathUnavailable: true)
            default: .disconnected
            }
        }

        init(state: State, minimum: Bool = false) async throws {
            self.state = state
            let suite = "menu-pages-fixture"
            let defaults = UserDefaults(suiteName: suite) ?? .standard
            defaults.removePersistentDomain(forName: suite)
            attention = AttentionModel(defaults: defaults)
            let client = Client(state: state, minimum: minimum)
            flows = FlowsModel(computers: [.init(id: "fixture", name: "Studio", client: client)])
            permissions = PermissionDriver(computers: [.init(id: "fixture", name: "Studio")],
                hands: AppPermissionHands(client: { _ in client }, clock: { _ in nil }, registry: .shared))
            permissions.know([PermissionRules.Fonso(id: "fixture-agent", name: "Cedar")]
                + (1..<38).map { .init(id: String(format: "fixture-agent-%02d", $0), name: String(format: "Agent %02d", $0)) })
            shells = ShellsTabModel(agentID: "fixture-agent", client: client)
            switch state {
            case .computersEmpty: break
            case .computers:
                let count = minimum ? 10 : 4
                computers.update((1...count).map { index in
                    let status: ComputerStatus.State = switch index % 3 {
                    case 1: .checking
                    case 2: .answering
                    default: .notAnswering(lastAnswered: nil)
                    }
                    let name = index == 4 ? "A longer computer name for the shared project workspace" : String(format: "Computer %02d", index)
                    return ComputerStatus(key: "fixture-\(index)", name: name, state: status, agentCount: index - 1)
                })
                attention.setMuted(true, computerKey: "fixture-3")
            case .computer, .computerChecking, .computerUnavailable, .computerRemove, .computerConfirm:
                let status: ComputerStatus.State = switch state {
                case .computerChecking: .checking
                case .computerUnavailable: .notAnswering(lastAnswered: nil)
                default: .answering
                }
                computers.update([.init(key: "fixture", name: "Studio", state: status, agentCount: 1)])
                if state == .computerUnavailable { attention.setMuted(true, computerKey: "fixture") }
            case .flowsLoading, .flowSheet, .flowSheetLoading, .flowSheetFailed: break
            case .flows, .flowsUnavailable, .flowsFailed, .flowsEmpty, .flowsRemovedEmpty,
                 .flowsWorkspaceEmpty, .flowsAgentEmpty, .flowsMembership, .flowsStale:
                switch state {
                case .flowsRemovedEmpty: flows.setShowRemoved(true)
                case .flowsWorkspaceEmpty: flows.setFilter(.workspace(id: "fixture-workspace"))
                case .flowsAgentEmpty, .flowsMembership: flows.setFilter(.agent(id: "fixture-agent", computerID: "fixture"))
                default: break
                }
                await flows.refresh()
                if state == .flowsStale { await flows.refresh() }
            case .permissionsLoading: break
            case .permissions, .permissionsFailed, .permissionsEmpty, .permissionsExpanded, .permissionsConfirm:
                await permissions.readForTest()
            case .shellLines, .shellWaiting, .shellEmpty, .shellUnavailable, .shellEnded, .shellPTY:
                await shells.refresh()
                guard let row = shells.rows.first(where: { $0.taskId == "shell-01" }) else {
                    throw ManagementCallError(message: "Missing the fixture shell")
                }
                shell = row
                let output = shells.outputModel(for: row.taskId)
                self.output = output
                let start = ShellOutputEntry.start(.init(taskId: row.taskId, ansi: "strip", truncatedBefore: nil))
                switch state {
                case .shellLines:
                    let text = (1...30).map { String(format: "Report line %02d", $0) }.joined(separator: "\n") + "\n"
                    output.receive([start, .chunk(.init(stream: "stdout", offset: 0, endOffset: Int64(text.utf8.count), text: text)),
                                    .chunk(.init(stream: "stdout", offset: Int64(text.utf8.count), endOffset: Int64(text.utf8.count + 10), text: ShellsWire.withheldText))])
                case .shellEmpty: output.receive([start])
                case .shellEnded: output.receive([start, .end(row)])
                case .shellPTY:
                    output.receive([start, .screen(.init(rows: 8, cols: 35, lines: ["Report is ready", "", "3 items reviewed"], cursor: .init(row: 4, col: 0)))])
                default: break
                }
                output.drawNow()
            }
        }

        func details() async throws -> FlowDetails {
            if state == .flowSheetLoading { try await Task.sleep(for: .seconds(30)) }
            if state == .flowSheetFailed { throw ManagementCallError(message: "Offline fixture") }
            return FlowDetails(flow: detailFlow, manifest: Data(#"{"changes":"Reports are grouped by day.","explanation":"This flow prepares the **daily report**."}"#.utf8))
        }
    }

    actor Client: ManagementClient {
        let state: State
        let minimum: Bool
        var overviewReads = 0

        init(state: State, minimum: Bool) {
            self.state = state
            self.minimum = minimum
        }

        func isOperationAvailable(_ method: String) async -> Bool {
            method != FedOperation.flowOverview.rawValue || state != .flowsUnavailable
        }

        func call(method: String, params: [String: any Sendable]) async throws -> Data {
            switch method {
            case FedOperation.flowOverview.rawValue:
                overviewReads += 1
                if state == .flowsFailed || state == .flowsStale && overviewReads > 1 { throw offline }
                let count = [.flows, .flowsStale, .flowsMembership].contains(state) ? (minimum ? 50 : 4) : 0
                var result: [String: Any] = ["as_of_ms": 0, "flows": (0..<count).map { index -> [String: Any] in
                    var row: [String: Any] = ["flow_id": "flow-\(index)", "title": String(format: "Flow %02d", index + 1),
                        "purpose": "Keeps the report current.", "state": index == 0 ? FlowState.needsReconcile : FlowState.enabled,
                        "audience": ["kind": "workspace", "id": "fixture-workspace", "name": "Reports"]]
                    if index == 0 { row["install_hold"] = ["reason": "catalog_status_stale"] }
                    return row
                }]
                if state == .flowsMembership { result["workspace_membership"] = "unavailable" }
                return try JSONSerialization.data(withJSONObject: result)
            case FedOperation.permissionsListAll.rawValue:
                if state == .permissionsFailed { throw offline }
                let count = state == .permissionsEmpty ? 0 : minimum ? 100 : 4
                let rows: [[String: Any]] = (0..<count).map { index in
                    let worker = index >= 2 && !minimum
                    let agent = minimum && index % 38 != 0 ? String(format: "fixture-agent-%02d", index % 38) : "fixture-agent"
                    return ["id": "permission-\(index)", "module": "reports", "agent_id": agent,
                            "holder": ["kind": worker ? "worker" : "agent", "agent_id": agent],
                            "subject_label": String(format: "Report %03d", index + 1), "scope": "report",
                            "scope_label": "Only this report", "granted_at_ms": 1_735_689_600_000, "granted_at_bound": "at_or_before"]
                }
                return try JSONSerialization.data(withJSONObject: ["version": "menu-fixture", "modules": [
                    ["module": "reports", "status": "ok", "grants": rows]
                ]])
            case FedOperation.shellsList.rawValue:
                let rows: [[String: Any]] = (1...(minimum ? 30 : 1)).map { index in
                    var row: [String: Any] = ["task_id": String(format: "shell-%02d", index), "revision": 1,
                        "title": String(format: "Report task %02d", index), "command": "echo Report is ready",
                        "cwd": "/work/reports", "kind": state == .shellPTY ? "pty" : "background",
                        "state": state == .shellEnded ? "ended" : "queued", "started_at_ms": 1_735_689_600_000,
                        "output_bytes": ["stdout": 0, "stderr": 0], "holder": ["kind": "agent", "agent_id": "fixture-agent"]]
                    if state == .shellEnded {
                        row["ended_at_ms"] = 1_735_689_661_000
                        row["end_reason"] = "exited"
                        row["exit"] = ["code": 0]
                    }
                    return row
                }
                return try JSONSerialization.data(withJSONObject: ["rows": rows])
            default: throw offline
            }
        }

        private var offline: ManagementCallError { ManagementCallError(message: "Offline fixture") }
    }
}
#endif
