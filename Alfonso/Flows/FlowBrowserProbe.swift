#if DEBUG
import os
import UIKit

/// Opens the real pages with a local fixture as large as a computer's flow
/// inventory, so Instruments can record without a paired computer.
@MainActor
final class FlowBrowserProbe: UIViewController {
    static let argument = "-flows-browser-profile-fixture"
    private static let signposter = OSSignposter(subsystem: "io.cortexkit.alfonso", category: "flows-open")
    private var started = false

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !started, let window = view.window else { return }
        started = true
        view.backgroundColor = PaperPalette.paper
        Task { await run(in: window) }
    }

    private func run(in window: UIWindow) async {
        let file = URL.documentsDirectory.appendingPathComponent("flows-browser-profile.txt")
        do {
            let client = FlowBrowserFixture(productionSize: true)
            let computer = FlowsModel.Computer(id: "studio", name: "Studio", client: client)
            let model = FlowsModel(computers: [computer])
            let catalog = FlowCatalog()
            await model.refresh()
            await catalog.refresh([computer])
            let now = FlowBrowserFixture.now
            let clock = MenuPageClock(now: { now }, sleep: { _ in try await Task.sleep(for: .seconds(600)) })
            let agents = FlowBrowserFixture.agentIDs + (7...32).map { "Agent \($0)" }
            let page = FlowsPage(model: model, agents: agents.map { .init(id: $0, name: $0, computerID: "studio") },
                                 sceneState: .foregroundInactive, zoneID: { FlowBrowserFixture.zone }, catalog: catalog, clock: clock)
            let navigation = UINavigationController(rootViewController: page)
            navigation.setNavigationBarHidden(true, animated: false)
            navigation.modalPresentationStyle = .fullScreen
            let names = FlowDateText(now: now, zoneID: FlowBrowserFixture.zone)
            let firstName = "Remind MO at \(names.namePart(FlowBrowserFixture.ms(now) + 3_600_000))"
            let browser = FlowBrowserData(model: model, catalog: catalog, zoneID: { FlowBrowserFixture.zone }, agentName: { $0 }, personaName: { $0 },
                                          avatar: { _ in nil })
            let rows = browser.rows(browser.locatedFlows(unfiltered: false), now: now)
            let reminders = rows.main(removed: true, links: true).cards.flatMap(\.rows).first { $0.target == .kind("remind-at", title: $0.title) }
            let due = rows.kind("remind-at")?.cards.flatMap(\.rows).first { $0.title == firstName }
            var measurements = ["Fixture: \(client.activeCount) active flows; 41 Reminders; 369 removed"]
            measurements.append(try await measure("Flows", in: window,
                label: [reminders?.title, reminders?.small, reminders?.trailing].compactMap(\.self).joined(separator: ", ")) {
                    page.setBar("Flows")
                    present(navigation, animated: false)
                })
            let group = try find("Reminders,", in: window)
            measurements.append(try await measure("Group", in: window,
                label: "\(firstName), \(due?.trailing ?? "")") {
                    group.sendActions(for: .touchUpInside)
                })
            try find("Back", in: window).sendActions(for: .touchUpInside)
            let removedButton = try await revealRemoved(page, in: window)
            measurements.append(try await measure("Removed", in: window,
                label: "Docs proposals for MO's project, Docs proposals for one project, 30 min ago") {
                removedButton.sendActions(for: .touchUpInside)
            })
            try measurements.joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)
        } catch {
            let labels = WindowAccessibilityTree.elements(in: window).compactMap(\.accessibilityLabel).prefix(20)
            try? "\(error)\n\(labels)".write(to: file, atomically: true, encoding: .utf8)
        }
    }

    private func measure(_ name: StaticString, in window: UIWindow, label: String, open: () -> Void) async throws -> String {
        let id = Self.signposter.makeSignpostID()
        let interval = Self.signposter.beginInterval(name, id: id)
        defer { Self.signposter.endInterval(name, interval) }
        let result = try await ScreenOpenProbe.measure(in: window, contentLabel: label, open: open)
        return "\(name): content \(result.contentShows * 1_000) ms; longest main iteration \(result.longestIteration * 1_000) ms"
    }

    private func find(_ prefix: String, in window: UIWindow) throws -> UIButton {
        guard let button = WindowAccessibilityTree.elements(in: window).compactMap({ $0 as? UIButton }).first(where: {
            $0.accessibilityLabel?.hasPrefix(prefix) == true
        }) else { throw ManagementCallError(message: "Probe cannot find \(prefix)") }
        return button
    }

    private func revealRemoved(_ page: FlowsPage, in window: UIWindow) async throws -> UIButton {
        // Back animates. Wait for the overview to be visible before using its
        // scroll offset; during the pop the accessibility tree is still the group.
        for _ in 0..<100 {
            window.layoutIfNeeded()
            if WindowAccessibilityTree.contains(label: "Flows", in: window) {
                let scroll = page.scroll
                let bottom = scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom
                scroll.setContentOffset(CGPoint(x: 0, y: max(0, bottom)), animated: false)
                scroll.layoutIfNeeded()
                if let button = try? find("Removed", in: window) { return button }
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        return try find("Removed", in: window)
    }
}
#endif
