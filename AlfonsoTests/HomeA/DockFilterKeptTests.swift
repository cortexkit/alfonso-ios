import Foundation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// A computer serving two agents, "worker" (label Work, project Alpha) and
/// "other" (label Home), whose agent list can be empty instead.
private actor DockFilterFleetClient: ManagementClient {
    private let projects = ProjectsFixtureClient()
    private var servesAgents: Bool

    init(servesAgents: Bool = true) {
        self.servesAgents = servesAgents
    }

    func setServesAgents(_ value: Bool) { servesAgents = value }

    private static func rows() -> [[String: Any]] { [
        ["agentId": "worker", "displayName": "Worker", "labels": ["Work"],
         "project": ["id": "alpha", "name": "Alpha", "canonicalRoot": "/dev/alpha"],
         "residence": ["harness": "opencode", "state": "active", "session": "sess_worker"]],
        ["agentId": "other", "displayName": "Other", "labels": ["Home"],
         "residence": ["harness": "pi", "state": "active", "session": "sess_other"]],
    ] }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        switch method {
        case FedOperation.agentFleetIdentity.rawValue, FedOperation.fleetStatus.rawValue:
            return FleetTestReplies.half(servesAgents ? Self.rows() : [], method: method)
        default:
            return try await projects.call(method: method, params: params)
        }
    }
}

private struct SilentFleetClient: ManagementClient {
    func call(method: String, params: [String: any Sendable]) async throws -> Data { throw URLError(.timedOut) }
}

/// The dock's filter is kept between launches, and a kept value that no
/// agent carries any more stops narrowing the dock. Home says why it has no
/// Fonso to show.
@MainActor
@Suite(.serialized)
struct DockFilterKeptTests {
    private func store() throws -> FleetFilterStore {
        FleetFilterStore(defaults: try #require(UserDefaults(suiteName: "dock-filter-\(UUID().uuidString)")))
    }

    private func filter(labels: Set<String> = [], projects: Set<String> = [], harnesses: Set<String> = []) -> FleetFilter {
        var filter = FleetFilter()
        filter.labels = labels
        filter.projects = projects
        filter.harnesses = harnesses
        return filter
    }

    /// A home screen over `client`, attached and read once.
    private func launch(
        _ client: DockFilterFleetClient, store: FleetFilterStore?
    ) async -> (HomeShellLiveCoordinator, HomeViewController) {
        let coordinator = HomeShellLiveCoordinator(client: client, fleetCache: nil, filterStore: store)
        let controller = HomeViewController(pageProvider: coordinator)
        controller.loadViewIfNeeded()
        coordinator.attach(to: controller)
        await coordinator.pollOnce()
        return (coordinator, controller)
    }

    private var noMatches: FleetFilter { filter(labels: ["Home"], projects: ["Alpha"]) }
    private var emptyMessage: String { "No Fonso matches your filters." }

    private func visibleView<T: UIView>(in root: UIView, matching: (T) -> Bool) -> T? {
        guard !root.isHidden, root.alpha > 0 else { return nil }
        if let view = root as? T, matching(view) { return view }
        for child in root.subviews {
            if let view = visibleView(in: child, matching: matching) { return view }
        }
        return nil
    }

    private func hasFilteredMessage(in root: UIView) -> Bool { shows(emptyMessage, in: root) }

    private func shows(_ words: String, in root: UIView) -> Bool {
        visibleView(in: root) { (label: UILabel) in label.text == words } != nil
    }

    @Test func homeWithFonsosDoesNotBuildTheEmptyView() {
        func containsEmptyView(_ view: UIView) -> Bool {
            view is HomeEmptyView || view.subviews.contains(where: containsEmptyView)
        }

        let coordinator = HomeShellLiveCoordinator(client: DockFilterFleetClient(), fleetCache: nil, filterStore: nil)
        let controller = HomeViewController(pageProvider: coordinator)
        controller.loadViewIfNeeded()

        #expect(!containsEmptyView(controller.view))
        controller.emptyState = .filterMatchesNone
        #expect(containsEmptyView(controller.view))
        #expect(hasFilteredMessage(in: controller.view))
    }

    @Test func aFleetFilteredToNoMatchesShowsAMessageInsteadOfTheDock() async throws {
        let (coordinator, controller) = await launch(DockFilterFleetClient(), store: nil)
        try #require(controller.focusedAgentID != nil)

        coordinator.chooseFilter(noMatches)

        #expect(controller.dock.isHidden)
        #expect(hasFilteredMessage(in: controller.view))
    }

    /// The button says that a filter is set from the first page on, also one kept from an
    /// earlier launch.
    @Test func theButtonFollowsTheFilter() async throws {
        func isOn(_ controller: UIViewController) -> Bool {
            controller.view.setNeedsLayout()
            controller.view.layoutIfNeeded()
            return visibleView(in: controller.view) { (button: UIButton) in button.accessibilityLabel == "Filter" }?.accessibilityValue == "On"
        }
        let store = try store()
        store.save(noMatches)
        let coordinator = HomeShellLiveCoordinator(client: DockFilterFleetClient(), fleetCache: nil, filterStore: store)
        let controller = HomeViewController(pageProvider: coordinator)
        controller.loadViewIfNeeded()
        coordinator.attach(to: controller)
        #expect(isOn(controller))
        coordinator.chooseFilter(FleetFilter())
        #expect(!isOn(controller))
        coordinator.chooseFilter(noMatches)
        #expect(isOn(controller))
    }

    @Test func showAllRestoresEveryDockAgentAndSavesTheClearedFilter() async throws {
        let store = try store()
        let (coordinator, controller) = await launch(DockFilterFleetClient(), store: store)
        coordinator.chooseFilter(noMatches)
        try #require(store.load() == noMatches)
        let button = try #require(visibleView(in: controller.view) { (button: UIButton) in
            button.configuration?.title == "Show all Fonsos"
        })

        button.sendActions(for: .touchUpInside)

        #expect(coordinator.filter == FleetFilter())
        #expect(store.load() == FleetFilter())
        #expect(!controller.dock.isHidden)
        #expect(!hasFilteredMessage(in: controller.view))
        let dockIDs = (0..<2).map { index in
            controller.dock.focus(index: index, animated: false, notify: false)
            return controller.dock.focusedAgentID
        }
        #expect(Set(dockIDs.compactMap { $0 }) == ["worker", "other"])
    }

    @Test func aComputerWithoutFonsosSaysHowToGetTheFirstOne() async {
        let coordinator = HomeShellLiveCoordinator(client: DockFilterFleetClient(servesAgents: false), fleetCache: nil, filterStore: nil)
        let controller = HomeViewController(pageProvider: coordinator)
        controller.loadViewIfNeeded()
        coordinator.attach(to: controller)
        #expect(controller.emptyState == .connecting(computers: [nil]))
        #expect(shows("Connecting…", in: controller.view))

        await coordinator.pollOnce()
        coordinator.chooseFilter(noMatches)

        #expect(controller.emptyState == .noFonsos(computers: [nil]))
        #expect(controller.dock.isHidden && controller.pager.isHidden)
        #expect(shows("No Fonsos yet.", in: controller.view))
        #expect(shows("Create the first one in Alfonso on the computer. It shows here by itself.", in: controller.view))
        #expect(!hasFilteredMessage(in: controller.view))
    }

    @Test func theFirstFonsoTakesTheMessageAway() async {
        let client = DockFilterFleetClient(servesAgents: false)
        let (coordinator, controller) = await launch(client, store: nil)
        #expect(controller.emptyState != nil)

        await client.setServesAgents(true)
        await coordinator.pollOnce()

        #expect(controller.emptyState == nil)
        #expect(!controller.dock.isHidden && !controller.pager.isHidden)
    }

    @Test func aSilentComputerIsNamedWithTheWayToItsPage() async throws {
        let coordinator = HomeShellLiveCoordinator(client: SilentFleetClient(), fleetCache: nil, filterStore: nil)
        let controller = HomeViewController(pageProvider: coordinator)
        controller.loadViewIfNeeded()
        coordinator.attach(to: controller)
        controller.makeSectionPage = { _ in UIViewController() }
        await coordinator.pollOnce()

        #expect(controller.emptyState == .notAnswering(silent: [nil], total: 1))
        #expect(shows("The computer isn't answering.", in: controller.view))
        let button = try #require(visibleView(in: controller.view) { (button: UIButton) in
            button.configuration?.title == "Open Computers"
        })
        button.sendActions(for: .touchUpInside)
        #expect(controller.section == .computers)
    }

    @Test(arguments: [
        ([ComputerStatus.State.checking], ["studio"], "Connecting to studio…", nil),
        ([.checking, .checking], ["studio", "laptop"], "Connecting…", nil),
        ([.notAnswering(lastAnswered: nil)], ["studio"], "studio isn't answering.",
         "Your Fonsos show here as soon as it's on and connected."),
        ([.answering, .notAnswering(lastAnswered: nil)], ["studio", "laptop"], "laptop isn't answering.",
         "Your Fonsos show here as soon as it's on and connected."),
        ([.notAnswering(lastAnswered: nil), .notAnswering(lastAnswered: nil)], ["studio", "laptop"],
         "None of the computers is answering.", "Your Fonsos show here as soon as they're on and connected."),
        ([.answering], ["studio"], "No Fonsos yet.", "Create the first one in Alfonso on studio. It shows here by itself."),
        ([.answering, .answering], ["studio", "laptop"], "No Fonsos yet.",
         "Create the first one in Alfonso on one of the computers. It shows here by itself."),
        ([.unconfirmed], ["studio"], "studio hasn't confirmed this app yet.", "Your Fonsos show here as soon as it has."),
        ([.answering, .unconfirmed], ["studio", "laptop"], "laptop hasn't confirmed this app yet.",
         "Your Fonsos show here as soon as it has."),
        ([.unconfirmed, .unconfirmed, .answering], ["studio", "laptop", "cloud"],
         "2 computers haven't confirmed this app yet.", "Your Fonsos show here as soon as they have."),
        ([.unconfirmed, .notAnswering(lastAnswered: nil)], ["studio", "laptop"], "laptop isn't answering.",
         "Your Fonsos show here as soon as it's on and connected."),
        ([.unconfirmed, .checking], ["studio", "laptop"], "Connecting…", nil),
    ] as [([ComputerStatus.State], [String], String, String?)])
    func theWordsNameTheComputer(states: [ComputerStatus.State], names: [String], message: String, detail: String?) throws {
        let state = try #require(HomeEmptyState(computers: zip(states, names).map { state, name in
            ComputerStatus(key: name, name: name, state: state, agentCount: 0)
        }))
        #expect(state.message == message)
        #expect(state.detail == detail)
        let view = HomeEmptyView { _ in }
        view.state = state
        let read = (view.accessibilityElements as? [UIView] ?? []).compactMap { ($0 as? UILabel)?.text ?? ($0 as? UIButton)?.configuration?.title }
        let button = state.action.map { $0 == .showAll ? "Show all Fonsos" : "Open Computers" }
        #expect(read == [message, detail, button].compactMap { $0 }, "VoiceOver reads only what is there to see")
    }

    private let phoneSize = CGSize(width: 390, height: 844)
    private let landscapePadSize = CGSize(width: 1_180, height: 820)

    private func window(
        for controller: UIViewController, size: CGSize, style: UIUserInterfaceStyle = .light,
        category: UIContentSizeCategory = .large
    ) throws -> UIWindow {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size)
        window.overrideUserInterfaceStyle = style
        window.traitOverrides.preferredContentSizeCategory = category
        window.rootViewController = controller
        window.isHidden = false
        window.layoutIfNeeded()
        return window
    }

    private func filteredPadGrid() async -> (HomeShellLiveCoordinator, PadShellViewController) {
        let coordinator = HomeShellLiveCoordinator(client: DockFilterFleetClient(), fleetCache: nil, filterStore: nil)
        let pad = PadShellViewController(pageProvider: coordinator, attention: coordinator.attentionList, openAsk: { _ in })
        coordinator.attach(to: pad)
        await coordinator.pollOnce()
        coordinator.chooseFilter(noMatches)
        coordinator.attentionList.askGroups = [
            .init(agentID: "worker", name: "Worker", items: [
                .init(source: .ask(requestID: "review"), question: "Do you want to review the draft?", options: [],
                      isBlocking: true, isHardToUndo: false, raisedAtMs: nil),
            ]),
        ]
        return (coordinator, pad)
    }

    @Test func tappingShowAllInThePadGridClearsTheFilter() async throws {
        let (coordinator, pad) = await filteredPadGrid()
        let window = try window(for: pad, size: landscapePadSize)
        defer { window.isHidden = true }
        try #require(pad.railItems.isEmpty && pad.showsGrid)
        let messageAppeared = await WatchTestSupport.eventually { hasFilteredMessage(in: pad.view) }
        try #require(messageAppeared)
        let empty = try #require(visibleView(in: pad.view) { (_: HomeEmptyView) in true })
        #expect(empty.actionButton.configuration?.title == "Show all Fonsos")
        #expect(WindowAccessibilityTree.contains(label: "Needs you · 1", in: window))
        try #require(coordinator.filter == noMatches)

        window.layoutIfNeeded()
        let button = empty.actionButton
        let center = button.convert(CGPoint(x: button.bounds.midX, y: button.bounds.midY), to: window)
        let hit = try #require(window.hitTest(center, with: nil))
        try #require(hit === button || hit.isDescendant(of: button))
        button.sendActions(for: .touchUpInside)
        #expect(coordinator.filter.isEmpty)
        #expect(Set(pad.railItems.map(\.agentID)) == ["worker", "other"])
        #expect(await WatchTestSupport.eventually { !hasFilteredMessage(in: pad.view) })
    }

    @Test func rendersFilteredPhoneAndPadWhenRequested() async throws {
        guard let output = try TestRenders.folder("home-filter-empty") else { return }
        for (name, style, category) in [
            ("phone-light", UIUserInterfaceStyle.light, UIContentSizeCategory.large),
            ("phone-dark", .dark, .large),
            ("phone-accessibility-largest", .light, .accessibilityExtraExtraExtraLarge),
        ] {
            let (coordinator, phone) = await launch(DockFilterFleetClient(), store: nil)
            let window = try window(for: phone, size: phoneSize, style: style, category: category)
            defer { window.isHidden = true }
            coordinator.chooseFilter(noMatches)
            phone.view.layoutIfNeeded()
            try #require(phone.dock.isHidden)
            let empty = try #require(visibleView(in: phone.view) { (_: HomeEmptyView) in true })
            let message = empty.messageLabel
            let action = empty.actionButton
            let column = message.convert(message.bounds, to: phone.view).union(action.convert(action.bounds, to: phone.view))
            let safe = phone.view.safeAreaLayoutGuide.layoutFrame
            #expect(abs(column.midX - phone.view.bounds.midX) < 1)
            #expect(abs(column.midY - (safe.minY + 44 + safe.maxY) / 2) < 1)
            #expect(column.width <= min(300, phoneSize.width - 64))
            #expect(abs(action.frame.minY - message.frame.maxY - 16) < 1)
            #expect(message.font.pointSize == UIFont.preferredFont(forTextStyle: .body, compatibleWith: window.traitCollection).pointSize)
            #expect(message.bounds.height >= message.sizeThatFits(CGSize(width: message.bounds.width, height: .greatestFiniteMagnitude)).height - 1)
            try saveRender(of: phone.view, named: name, to: output)
        }

        for (name, state) in [
            ("connecting", HomeEmptyState.connecting(computers: ["studio"])),
            ("not-answering", .notAnswering(silent: ["studio"], total: 1)),
            ("unconfirmed", .unconfirmed(computers: ["studio"])),
            ("no-fonsos", .noFonsos(computers: ["studio"])),
        ] {
            for style in [UIUserInterfaceStyle.light, .dark] {
                let (_, phone) = await launch(DockFilterFleetClient(servesAgents: false), store: nil)
                let window = try window(for: phone, size: phoneSize, style: style)
                defer { window.isHidden = true }
                phone.emptyState = state
                phone.view.layoutIfNeeded()
                try saveRender(of: phone.view, named: "empty-\(name)-\(style == .dark ? "dark" : "light")", to: output)
            }
        }

        for (name, style) in [("ipad-landscape", UIUserInterfaceStyle.light), ("ipad-landscape-dark", .dark)] {
            let (coordinator, pad) = await filteredPadGrid()
            let window = try window(for: pad, size: landscapePadSize, style: style)
            defer { window.isHidden = true }
            let appeared = await WatchTestSupport.eventually {
                hasFilteredMessage(in: pad.view) && visibleView(in: pad.view) { (button: UIButton) in
                    button.accessibilityLabel == "Worker"
                } == nil
            }
            try #require(appeared)
            #expect(coordinator.attentionList.shownAskGroups.first?.agentID == "worker")
            let empty = try #require(visibleView(in: pad.view) { (_: HomeEmptyView) in true })
            let cardsWidth = PadGridContent.cardsWidth(contentWidth: landscapePadSize.width - PadShellViewController.railWidth)
            #expect(abs(empty.convert(empty.bounds, to: pad.view).midX - (PadShellViewController.railWidth + cardsWidth / 2)) < 1)
            try saveRender(of: pad.view, named: name, to: output)
        }
    }

    private func saveRender(of view: UIView, named name: String, to output: URL) throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        format.preferredRange = .standard
        let png = UIGraphicsImageRenderer(bounds: view.bounds, format: format).pngData { _ in
            view.drawHierarchy(in: view.bounds, afterScreenUpdates: true)
        }
        try png.write(to: output.appendingPathComponent("\(name).png"))
    }

    /// The filter the reader chose is the one the next launch starts with.
    @Test func aChosenFilterIsKeptForTheNextLaunch() throws {
        let store = try store()
        let chosen = filter(harnesses: ["pi"])
        HomeShellLiveCoordinator(client: DockFilterFleetClient(), fleetCache: nil, filterStore: store)
            .chooseFilter(chosen)

        let next = HomeShellLiveCoordinator(client: DockFilterFleetClient(), fleetCache: nil, filterStore: store)
        #expect(next.filter == chosen, "the next launch started with every agent shown")
    }

    /// Clearing the filter is kept too: the next launch shows every agent.
    @Test func aClearedFilterIsKept() throws {
        let store = try store()
        let first = HomeShellLiveCoordinator(client: DockFilterFleetClient(), fleetCache: nil, filterStore: store)
        first.chooseFilter(filter(harnesses: ["pi"]))
        first.chooseFilter(FleetFilter())

        let next = HomeShellLiveCoordinator(client: DockFilterFleetClient(), fleetCache: nil, filterStore: store)
        #expect(next.filter.isEmpty, "a cleared filter came back on the next launch")
    }

    /// A kept filter narrows the dock from the first agent list, and a kept
    /// value no agent carries any more is dropped there, and from what is
    /// kept for the launch after.
    @Test func aKeptFilterNarrowsTheDockWithoutItsGoneValues() async throws {
        // Which agent an unfiltered dock focuses first, so the kept filter
        // can choose the other one: a dock still unfiltered would then focus
        // the wrong agent.
        let (_, unfiltered) = await launch(DockFilterFleetClient(), store: nil)
        let first = try #require(unfiltered.focusedAgentID, "setup: the dock showed no agent")
        let target = first == "worker" ? "other" : "worker"
        let label = target == "worker" ? "Work" : "Home"

        let store = try store()
        store.save(filter(labels: [label, "Gone"], projects: ["Old"]))
        let (coordinator, controller) = await launch(DockFilterFleetClient(), store: store)

        #expect(controller.focusedAgentID == target, "the kept filter didn't narrow the dock")
        #expect(coordinator.filter == filter(labels: [label]), "a value no agent carries stayed chosen")
        #expect(store.load() == filter(labels: [label]), "the gone values were kept for the next launch")
    }

    /// An empty agent list doesn't count as the check: against it every kept
    /// value would be dropped.
    @Test func anEmptyAgentListLeavesTheKeptFilterAlone() async throws {
        let store = try store()
        let kept = filter(labels: ["Work"])
        store.save(kept)
        let client = DockFilterFleetClient(servesAgents: false)
        let (coordinator, _) = await launch(client, store: store)
        #expect(coordinator.filter == kept, "an empty agent list emptied the kept filter")

        await client.setServesAgents(true)
        await coordinator.pollOnce()
        #expect(coordinator.filter == kept)
        #expect(store.load() == kept)
    }

    /// Tapping an agent's heading in the bell's list closes the list and
    /// shows that agent's board. An agent the filter hides is shown by
    /// clearing the filter; one the dock already shows keeps it.
    @Test func openingAnAgentFromTheBellShowsItsBoard() async throws {
        let store = try store()
        store.save(filter(labels: ["Work"]))
        let (coordinator, controller) = await launch(DockFilterFleetClient(), store: store)
        #expect(controller.focusedAgentID == "worker", "setup: the filter didn't narrow the dock to Worker")

        coordinator.attentionList.isPresented = true
        coordinator.attentionList.onOpenAgent?("worker")
        #expect(coordinator.attentionList.isPresented == false, "the bell's list stayed open over the board")
        #expect(controller.focusedAgentID == "worker")
        #expect(coordinator.filter == filter(labels: ["Work"]), "an agent the dock showed cleared the filter")

        coordinator.attentionList.onOpenAgent?("other")
        #expect(coordinator.filter.isEmpty, "an agent the filter hid stayed hidden")
        #expect(store.load().isEmpty, "the cleared filter wasn't kept")
        #expect(controller.focusedAgentID == "other", "the dock didn't focus the agent")
        #expect(controller.boardPageShowing)
    }

    /// Only the values no agent carries are dropped; the axes keep the rest.
    @Test func keepingValuesCarriedDropsOnlyTheGoneValues() {
        let rows = [
            FleetFilterRow(agentID: "a", project: "Alpha", harness: "opencode", labels: ["Work"]),
            FleetFilterRow(agentID: "b", project: "Beta", harness: "pi", labels: []),
        ]
        let kept = filter(labels: ["Work", "Gone"], projects: ["Beta", "Old"], harnesses: ["pi"])
            .keepingValuesCarried(by: rows)
        #expect(kept == filter(labels: ["Work"], projects: ["Beta"], harnesses: ["pi"]))
    }

    /// The live home screen keeps its filter in the app's own settings. The
    /// coordinator is built by the shell owner. This test checks that live
    /// wiring without touching the app's saved filter. It first shows
    /// that the scan fails on a home screen built without the filter store.
    @Test func theLiveHomeScreenKeepsItsFilter() throws {
        func keeps(_ source: String) -> Bool {
            guard let start = source.range(of: "func makeCoordinator()"),
                  let end = source.range(of: "func makeContainer()", range: start.upperBound..<source.endIndex)
            else { return false }
            return source[start.upperBound..<end.lowerBound].contains("filterStore: FleetFilterStore(defaults: AppStores.current.settings)")
        }
        #expect(keeps("""
            func makeCoordinator() -> HomeShellLiveCoordinator {
                HomeShellLiveCoordinator(client: c, fleetCache: .standard, filterStore: FleetFilterStore(defaults: AppStores.current.settings))
            }
            func makeContainer() -> HomeShellContainerViewController {
            """))
        #expect(!keeps("""
            func makeCoordinator() -> HomeShellLiveCoordinator {
                HomeShellLiveCoordinator(client: c, fleetCache: .standard)
            }
            func makeContainer() -> HomeShellContainerViewController {
            """), "the check passes a home screen that keeps no filter")

        let source = try String(contentsOf: TestFolders.repository
            .appendingPathComponent("Alfonso/Home/HomeShellLiveHost.swift"), encoding: .utf8)
        #expect(keeps(source), "the live home screen forgets its filter on every launch")
    }
}
