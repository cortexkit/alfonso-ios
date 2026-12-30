#if DEBUG
import UIKit

/// Runs both home shells with a twelve-agent fleet and offline sample pages.
@MainActor
struct HomeShellFixtureHost {
    func makeContainer(provider: HomeFixturePages = HomeFixturePages()) -> HomeShellContainerViewController {
        HomeShellContainerViewController(
            makePhone: { HomeViewController(pageProvider: provider) },
            makePad: {
                PadShellViewController(pageProvider: provider, attention: provider.attention, openAsk: { _ in })
            },
            configure: { controller, selection in
                configure(controller, with: provider, restoring: selection)
            })
    }

    private func configure(_ controller: any HomeShell, with provider: HomeFixturePages,
                           restoring selection: HomeShellSelection?) {

        let palette: [UIColor] = [
            .systemTeal, .systemIndigo, .systemOrange, .systemPink,
            .systemGreen, .systemBrown, .systemPurple, .systemCyan,
        ]
        // The first Fonso in the middle, and the ones that wait for the person beside it.
        let order = [10, 2, 9, 7, 8, 0, 3, 4, 6, 1, 5, 11]
        let items = order.enumerated().map { place, index in
            DockItem(
                agentID: "agent-\(index)", displayName: "Alfonso \(index)", avatar: Self.face(color: palette[place % palette.count]),
                waitingCount: [3: 1, 4: 1, 8: 2][index] ?? 0, isBlocking: index == 3)
        }
        provider.prepare(items: items)
        if let pad = controller as? PadShellViewController {
            pad.chrome.summaries = provider.summaries
            pad.setAttention(count: 2, showsBell: true)
        }
        let filterRows = Self.filterRows
        let filteredIDs = Set(provider.filter.apply(to: filterRows).map(\.agentID))
        let visible = items.filter { filteredIDs.contains($0.agentID) }
        controller.setFleet(
            visible,
            focusedID: selection?.agentID ?? "agent-0",
            mainAgentID: "agent-0")
        if let selection { controller.restoreSelection(selection) }

        // Drawer wiring: the fixture owns the presenter and filter state so
        // the shell controller stays a pure surface.
        let presenter = HomeDrawerPresenter(host: controller)
        let faces = Dictionary(uniqueKeysWithValues: items.map { ($0.agentID, $0.avatar ?? UIImage()) })
        // The presenter keeps this closure, so it holds the presenter weakly:
        // a strong reference back would keep both alive forever.
        let makeMenu: () -> UIViewController = { [weak presenter] in
            let menu = MenuDrawerViewController()
            // The fixture has no live surfaces behind the drawer, so a row that
            // would open one simply closes it here.
            menu.onSelect = { _ in presenter?.dismiss() }
            return menu
        }
        presenter.makeMenu = makeMenu
        controller.onMenu = { presenter.present(makeMenu(), from: .leading) }
        let makeFilter: () -> UIViewController = { [weak controller] in
            let drawer = FilterDrawerViewController(
                filter: provider.filter, rows: filterRows, faces: faces)
            drawer.onChange = { [weak controller] newFilter in
                provider.filter = newFilter
                let surviving = Set(newFilter.apply(to: filterRows).map(\.agentID))
                let visible = items.filter { surviving.contains($0.agentID) }
                controller?.setFleet(
                    visible,
                    focusedID: visible.first?.agentID,
                    mainAgentID: "agent-0")
            }
            return drawer
        }
        presenter.makeFilter = makeFilter
        presenter.filterEdgeSwipeAllowed = { [weak controller] in controller?.boardPageShowing ?? false }
        controller.onFilter = { presenter.present(makeFilter(), from: .trailing) }
    }

    private static var filterRows: [FleetFilterRow] {
        (0..<12).map { index in
            FleetFilterRow(
                agentID: "agent-\(index)",
                workspace: index < 8 ? "cortexkit" : "sandbox",
                project: ["alfonso-ios", "prefrontal", "subconscious"][index % 3],
                harness: index % 4 == 1 ? "broca" : "opencode",
                device: index < 6 ? "MacBook" : "Hetzner VPS",
                labels: index % 2 == 0 ? ["Work"] : ["Personal"])
        }
    }

    private static func face(color: UIColor) -> UIImage {
        let size = CGSize(width: 88, height: 88)
        return UIGraphicsImageRenderer(size: size).image { context in
            color.setFill()
            context.cgContext.fillEllipse(in: CGRect(origin: .zero, size: size))
            UIColor.white.withAlphaComponent(0.9).setFill()
            context.cgContext.fillEllipse(in: CGRect(x: 24, y: 30, width: 10, height: 14))
            context.cgContext.fillEllipse(in: CGRect(x: 54, y: 30, width: 10, height: 14))
        }
    }
}
#endif
