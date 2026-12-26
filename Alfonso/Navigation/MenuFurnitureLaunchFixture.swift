#if DEBUG
import UIKit

@MainActor
final class MenuFurnitureLaunchFixture: UIViewController {
    static let argument = "-menu-furniture-profile-fixture"

    enum Surface: String {
        case quotas, grid

        var probeLabel: String {
            switch self {
            case .quotas: "Codex, 63 percent of 5 hours left"
            case .grid: "Agent 01, Working, 1 waiting, The first layout is ready. I’m checking the smaller window next."
            }
        }
    }

    enum Reading {
        case loading, unavailable, unavailableMany, failed, stale, populated, multipleComputers
    }

    private let surface: Surface
    private let provider = HomeFixturePages()
    private var started = false

    init(arguments: [String]) {
        let value = arguments.firstIndex(of: Self.argument).flatMap { arguments.dropFirst($0 + 1).first }
        surface = value.flatMap(Surface.init(rawValue:)) ?? .quotas
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !started, let window = view.window else { return }
        started = true
        view.backgroundColor = AgentPagePalette.UIColors.paper
        Task { await measure(in: window) }
    }

    private func measure(in window: UIWindow) async {
        let url = URL.documentsDirectory.appendingPathComponent("menu-furniture-\(surface.rawValue).txt")
        var lines: [String] = []
        do {
            let fleet = Self.fleet(count: 40, withFaces: true)
            let quotas = await Self.quotas(.populated, count: 20)
            for index in 1...5 {
                let sample = try await ScreenOpenProbe.measure(in: window, contentLabel: surface.probeLabel) {
                    let page: UIViewController = switch surface {
                    case .quotas: Self.quotaPage(quotas)
                    case .grid: Self.grid(provider: provider, fleet: fleet)
                    }
                    page.modalPresentationStyle = .fullScreen
                    present(page, animated: false)
                }
                lines.append("\(surface.rawValue) open \(index): content \(sample.contentShows * 1_000) ms; longest iteration \(sample.longestIteration * 1_000) ms")
                if index < 5 {
                    await withCheckedContinuation { continuation in dismiss(animated: false) { continuation.resume() } }
                }
            }
        } catch {
            let labels = WindowAccessibilityTree.elements(in: window).compactMap(\.accessibilityLabel).prefix(30)
            lines.append("\(error)\nVisible labels: \(labels)")
        }
        try? lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
    }

    static func quotaPage(_ model: QuotasModel, clock: MenuPageClock = MenuPageClock()) -> QuotasPage {
        QuotasPage(model: model, sceneState: .foregroundInactive, clock: clock)
    }

    static func grid(provider: HomeFixturePages, fleet: [DockItem], filter: PadGridFilter = .all,
                     query: String = "", searches: Bool = false, selected: String? = nil) -> PadShellViewController {
        provider.prepare(items: fleet)
        provider.attention.askGroups = fleet.first.map { item in
            [.init(agentID: item.agentID, name: item.displayName, items: [
                .init(source: .ask(requestID: "fixture-report"), question: "Should I send the draft report?",
                      options: [], isBlocking: true, isHardToUndo: false, raisedAtMs: nil),
            ])]
        } ?? []
        let shell = PadShellViewController(pageProvider: provider, attention: provider.attention, openAsk: { _ in })
        shell.setFleet(fleet, focusedID: selected, mainAgentID: fleet.first?.agentID)
        shell.setAttention(count: fleet.isEmpty ? 0 : 3, showsBell: true)
        shell.chrome.summaries = provider.summaries
        shell.chrome.filter = filter
        shell.chrome.query = query
        shell.chrome.searches = searches
        return shell
    }

    static func fleet(count: Int, withFaces: Bool) -> [DockItem] {
        (0..<count).map { index in
            let color: UIColor = [.systemTeal, .systemIndigo, .systemOrange, .systemPink][index % 4]
            let image = withFaces && index != 2 ? UIGraphicsImageRenderer(size: CGSize(width: 44, height: 44)).image { context in
                color.setFill()
                context.cgContext.fillEllipse(in: CGRect(x: 3, y: 3, width: 38, height: 38))
                UIColor.white.setFill()
                context.cgContext.fillEllipse(in: CGRect(x: 12, y: 14, width: 5, height: 6))
                context.cgContext.fillEllipse(in: CGRect(x: 27, y: 14, width: 5, height: 6))
            } : nil
            return DockItem(agentID: "agent-\(index)", displayName: String(format: "Agent %02d", index + 1),
                            avatar: image, waitingCount: index % 4 == 2 ? 2 : 0, isBlocking: index == 2)
        }
    }

    static func filterRows(_ fleet: [DockItem]) -> [FleetFilterRow] {
        fleet.enumerated().map { index, item in
            FleetFilterRow(agentID: item.agentID, workspace: "Workspace \(index % 11 + 1)",
                           project: ["Reporting", "Quarterly operations planning with a long project name", "Design"][index % 3],
                           harness: index.isMultiple(of: 2) ? "opencode" : "broca", device: "Studio \(index % 3 + 1)",
                           labels: index.isMultiple(of: 2) ? ["Research", "Work"] : ["Personal"])
        }
    }

    static func quotas(_ state: Reading, count: Int, resetAt: String? = nil) async -> QuotasModel {
        let client = QuotaClient(state: state, count: count, resetAt: resetAt)
        let computers = [.init(id: "studio", name: "Studio", client: client)] as [QuotasModel.Computer]
        let model = QuotasModel(computers: state == .unavailableMany || state == .multipleComputers
            ? computers + [.init(id: "desk", name: "Workstation", client: client)] : computers)
        if state != .loading { await model.refresh() }
        if state == .stale { await model.refresh() }
        return model
    }

    private actor QuotaClient: ManagementClient {
        let state: Reading
        let count: Int
        let resetAt: String?
        var reads = 0

        init(state: Reading, count: Int, resetAt: String?) {
            self.state = state
            self.count = count
            self.resetAt = resetAt
        }

        func isOperationAvailable(_ method: String) async -> Bool {
            switch method {
            case FedOperation.usageGet.rawValue: state != .unavailable && state != .unavailableMany
            case FedOperation.usageUseSavedReset.rawValue: true
            default: false
            }
        }

        func call(method: String, params: [String: any Sendable]) async throws -> Data {
            reads += 1
            guard method == FedOperation.usageGet.rawValue, state != .failed, state != .stale || reads == 1 else {
                throw URLError(.notConnectedToInternet)
            }
            let rows: [[String: Any]] = (0..<count).map { index in
                let provider = index % 5 == 4 ? "claude" : "codex"
                let account = index == 2 ? "reports-and-financial-operations-with-a-very-long-name@example.com"
                    : String(format: "quota-%02d@example.com", index + 1)
                var row: [String: Any] = ["provider": provider, "account": account,
                    "accountInfo": ["email": account, "orgName": "Reporting", "planType": "pro"]]
                if index == 1 {
                    row["errorClass"] = "credential_rejected"
                } else {
                    var primary: [String: Any] = ["usedPercent": 37.5, "windowKind": "five_hour"]
                    primary["resetsAt"] = resetAt
                    row["usage"] = ["primary": primary,
                                    "secondary": ["usedPercent": 10, "windowKind": "weekly"]]
                }
                if index % 5 == 0 { row["savedResets"] = ["availableCount": 2] }
                return row
            }
            return try JSONSerialization.data(withJSONObject: ["result": rows])
        }
    }
}
#endif
