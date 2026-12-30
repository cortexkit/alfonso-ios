import Foundation
import Network
import SubcFed
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor @Suite(.serialized) struct CatalogJourneyTests {
    @Test(arguments: CatalogWindowMode.allCases)
    func menuFiltersSearchAndDirectory(_ mode: CatalogWindowMode) async throws {
        let viewport = try viewport(for: mode)
        try await withCatalogNetwork { @MainActor in
            let first = "https://catalog.cortexkit.io/v1/browse?limit=50"
            let second = "https://catalog.cortexkit.io/v1/browse?limit=50&cursor=next-page"
            let cancelled = CatalogReplyGate(), completed = CatalogReplyGate(), exiting = CatalogReplyGate()
            defer { cancelled.release(); completed.release(); exiting.release() }
            CatalogURLStub.install([
                .init(url: first, body: catalogPage(rows: firstPage, cursor: "next-page")),
                .init(url: second, body: catalogPage(rows: secondPage)),
                .init(url: snapshotURL, body: directorySnapshot, gate: cancelled),
                .init(url: snapshotURL, body: directorySnapshot, gate: completed),
                .init(url: snapshotURL, body: directorySnapshot),
                .init(url: snapshotURL, body: directorySnapshot, gate: exiting),
                .init(url: first, body: catalogPage(rows: [])),
            ])
            let profile = ProfileComputer(read: profileReply(1), operations: [.userGet])
            let store = UserProfileStore(computers: { [.init(id: "profile", client: profile)] }, permitsWrites: false)
            try await withHost(viewport, profile: store) { host in
                let (list, visit) = try await openCatalog(host, menuCapture: true)
                try #require(await ready(host, list) { visit.browse?.state == .complete })
                #expect(list.traitCollection.userInterfaceStyle == viewport.style)
                #expect(list.traitCollection.preferredContentSizeCategory == viewport.category)
                #expect(list.traitCollection.horizontalSizeClass == viewport.widthClass)
                #expect(abs(list.view.bounds.width - CGFloat(viewport.width)) < 1)
                try capture("a2-catalog-all", host: host)

                let plugins = ["@cortexkit/plugin-files", "@outside/Plugin-BOARD"] + fillerNames
                let filters: [(String, Set<String>)] = [
                    ("Plugins", Set(plugins)), ("Skills", ["@cortexkit/skill-Read"]),
                    ("Automations", ["@cortexkit/flow-standup"]), ("Personas", ["@cortexkit/persona-lead"]),
                    ("Memory packs", ["@cortexkit/memory-base", "@cortexkit/memory-agent", "@cortexkit/memory-project", "@cortexkit/memory-untyped"]),
                    ("Abilities", ["@cortexkit/ability-calendar"]),
                    ("All", Set(plugins + ["@cortexkit/skill-Read", "@cortexkit/flow-standup", "@cortexkit/persona-lead",
                                           "@cortexkit/memory-base", "@cortexkit/memory-agent", "@cortexkit/memory-project", "@cortexkit/memory-untyped",
                                           "@cortexkit/ability-calendar", "@cortexkit/role-helper"])),
                ]
                for (title, names) in filters {
                    try await selectFilter(title, in: list)
                    if title == "Plugins" {
                        // None of them has a category or is in use.
                        #expect(hasCategory("Other, \(names.count), ", in: list))
                        continue
                    }
                    let rows = packageLabels(in: list)
                    #expect(Set(rows.keys) == names, "\(title)")
                    if title == "All" {
                        #expect(rows["@cortexkit/role-helper"]?.contains(", Package") == true)
                    }
                    if title == "Memory packs" {
                        for role in ["base", "agent", "project"] {
                            #expect(rows["@cortexkit/memory-\(role)"]?.contains("Memory pack · \(role)") == true)
                        }
                        #expect(rows["@cortexkit/memory-untyped"]?.contains("Memory pack ·") == false)
                    }
                    if title == "Abilities" {
                        try capture("b1-abilities", host: host)
                        let calendar = try await openPackage("@cortexkit/ability-calendar", from: list, host: host)
                        #expect(texts(in: calendar.view).contains("Read tools"))
                        assertNoActions(calendar)
                        try capture("b2-calendar-new", host: host)
                        try await back(from: calendar, to: list, host: host)
                    }
                }

                try await selectFilter("Plugins", in: list)
                #expect(!hasDirectorySwitch(in: list), "An unread profile must not offer the directory")
                store.refresh()
                try #require(await WatchTestSupport.eventually { store.hasRead })
                #expect(!hasDirectorySwitch(in: list), "An Everyday profile must not offer the directory")
                await profile.setRead(nil)
                store.refresh()
                try #require(await WatchTestSupport.eventually { store.offline })
                #expect(!hasDirectorySwitch(in: list), "An offline profile must not offer the directory")
                #expect(CatalogURLStub.sent().map(\.url) == [first, second])

                for query in ["C", "Café", "CAFE %_!"] { try await type(query, in: list) }
                let searchResults = Set(fillerNames + ["@outside/Plugin-BOARD"])
                #expect(Set(packageLabels(in: list).keys) == searchResults)
                let outside = try await openPackage("@outside/Plugin-BOARD", from: list, host: host)
                let offset = visit.scrollOffset
                #expect(offset > 0)
                let outsideText = pageTexts(outside)
                #expect(outsideText.contains("Not from CortexKit. @outside published this package and wrote what it says about itself. CortexKit hasn't reviewed it."))
                #expect(!outsideText.contains { $0.hasPrefix("Install packages from other publishers") })
                assertNoActions(outside)
                try capture("a6-other-publisher", host: host)
                try await back(from: outside, to: list, host: host)
                #expect(abs(list.scroll.contentOffset.y - offset) < 1)
                let selected = try revealButton(in: list, prefix: "@outside/Plugin-BOARD,")
                #expect(selected.accessibilityValue == "Selected")
                #expect(Set(packageLabels(in: list).keys) == searchResults)
                scroll(list.scroll, to: top(of: list.scroll))
                #expect(try search(in: list).text == "CAFE %_!")
                try await type("", in: list)
                #expect(hasCategory("Other, \(plugins.count), ", in: list))
                #expect(CatalogURLStub.sent().map(\.url) == [first, second], "Filtering and typing must not send requests")

                await profile.setRead(profileReply(2))
                store.refresh()
                try #require(await ready(host, list) { hasDirectorySwitch(in: list) })
                list.scroll.setContentOffset(.zero, animated: false)
                try capture("a3-plugins", host: host)
                try await type("plugin-files", in: list)
                let plugin = try await openPackage("@cortexkit/plugin-files", from: list, host: host)
                #expect(texts(in: plugin.view).contains("Changes"))
                assertNoActions(plugin)
                try capture("a7-plugin", host: host)
                try await back(from: plugin, to: list, host: host)
                try await type("", in: list)

                try setDirectory(true, in: list)
                try #require(await cancelled.waitUntilHeld())
                try setDirectory(false, in: list)
                cancelled.release()
                try #require(await ready(host, list) { visit.directoryState == .off })
                #expect(!hasDirectoryEntry(in: list))

                try setDirectory(true, in: list)
                try #require(await completed.waitUntilHeld())
                completed.release()
                try #require(await ready(host, list) {
                    visit.directoryEntry(0) != nil && hasDirectoryEntry(in: list)
                })
                let entryButton = try revealButton(in: list, prefix: "Open Notes,")
                try capture("a4-plugins-directory", host: host)
                entryButton.sendActions(for: .touchUpInside)
                let entry = try await shown(CatalogDirectoryPage.self, host: host)
                #expect(texts(in: entry.view).contains("Browser"))
                assertNoActions(entry)
                try capture("a8-directory-entry", host: host)
                try await back(from: entry, to: list, host: host)
                #expect(try revealButton(in: list, prefix: "Open Notes,").accessibilityValue == "Selected")
                #expect(visit.directoryEnabled)
                #expect(CatalogURLStub.sent().map(\.url) == [first, second, snapshotURL, snapshotURL])
                try setDirectory(false, in: list)
                try #require(await ready(host, list) { !hasDirectoryEntry(in: list) })
                #expect(visit.directoryState == .off && visit.selection == nil)

                try setDirectory(true, in: list)
                try #require(await ready(host, list) {
                    visit.directoryEntry(0) != nil && hasDirectoryEntry(in: list)
                })
                try revealButton(in: list, prefix: "Open Notes,").sendActions(for: .touchUpInside)
                _ = try await shown(CatalogDirectoryPage.self, host: host)
                await profile.setRead(profileReply(1))
                store.refresh()
                try #require(await ready(host, list) { !hasDirectorySwitch(in: list) })
                #expect(visit.directoryState == .off && visit.selection == nil)

                await profile.setRead(profileReply(2))
                store.refresh()
                try #require(await ready(host, list) { hasDirectorySwitch(in: list) })
                try setDirectory(true, in: list)
                try #require(await exiting.waitUntilHeld())
                let home = try #require(host.router.home)
                try await back(from: list, to: home, host: host)
                exiting.release()
                try #require(await ready(host, home) { visit.browse == nil && visit.directoryState == .off && visit.selection == nil })
                let (reopened, fresh) = try await openCatalog(host)
                try #require(await ready(host, reopened) { texts(in: reopened.view).contains("No packages to show.") })
                #expect(fresh !== visit && fresh.query.isEmpty && fresh.filter == .all && fresh.scrollOffset == 0)
                try await selectFilter("Plugins", in: reopened)
                let reopenedToggle = try reveal(in: reopened.scroll, find: { directorySwitch(in: reopened) })
                #expect(!reopenedToggle.isOn && fresh.directoryState == .off)
                #expect(visit.browse == nil && visit.directoryState == .off)
                #expect(CatalogURLStub.sent().map(\.url) == [first, second, snapshotURL, snapshotURL, snapshotURL, snapshotURL, first])
                assertOnlyUnconditionalGETs()
            }
        }
    }

    @Test(arguments: CatalogWindowMode.allCases)
    func offlineCatalogCanRetryToAnEmptyResult(_ mode: CatalogWindowMode) async throws {
        let viewport = try viewport(for: mode)
        try await withCatalogNetwork { @MainActor in
            let first = "https://catalog.cortexkit.io/v1/browse?limit=50"
            CatalogURLStub.install([
                .init(url: first, status: 503, body: Data()),
                .init(url: first, body: catalogPage(rows: [])),
            ])
            try await withHost(viewport) { host in
                let (list, _) = try await openCatalog(host)
                try #require(await ready(host, list) { button(in: list.view, prefix: "Try again") != nil })
                #expect(texts(in: list.view).contains("The catalog can't be reached right now."))
                #expect(!texts(in: list.view).contains("No packages to show."))
                try capture("a5-offline", host: host)
                try revealButton(in: list, prefix: "Try again").sendActions(for: .touchUpInside)
                try #require(await ready(host, list) { texts(in: list.view).contains("No packages to show.") })
                try await type(" No Match %_! ", in: list)
                #expect(texts(in: list.view).contains("Nothing in the catalog matches “ No Match %_! ”."))
                #expect(button(in: list.view, prefix: "Try again") == nil)
                #expect(CatalogURLStub.sent().map(\.url) == [first, first])
                assertOnlyUnconditionalGETs()
            }
        }
    }

    @Test(arguments: CatalogWindowMode.allCases)
    func installedVersionsAndPersonaUseStaySeparateFromThePublicTitle(_ mode: CatalogWindowMode) async throws {
        let viewport = try viewport(for: mode)
        try await withCatalogNetwork { @MainActor in
            CatalogURLStub.install([.init(url: "https://catalog.cortexkit.io/v1/browse?limit=50", body: catalogPage(rows: firstPage))])
            let peer = CatalogJourneyPeer()
            let owner = try await peer.pairedClient(byte: 7, name: "Studio")
            try await withHost(viewport, clients: [owner]) { host in
                let home = try #require(host.router.homeCoordinatorForTesting)
                try #require(await home.pollOnce())
                let (list, visit) = try await openCatalog(host)
                visit.setForeground(true)
                try #require(await ready(host, list) {
                    visit.browse?.state == .complete && !visit.content.computerResultsPartial
                })
                try await selectFilter("Abilities", in: list)
                let calendar = try await openPackage("@cortexkit/ability-calendar", from: list, host: host)
                let words = pageTexts(calendar)
                for expected in ["Calendar", "Calendar reader", "Ready to use", "Not ready yet", "Waiting for Automations"] {
                    #expect(words.contains(expected), "Missing \(expected)")
                }
                #expect(words.contains("Selected: 2.0.0"))
                #expect(visit.package(.init(kind: "ability", name: "@cortexkit/ability-calendar"))?.versions
                    .first { $0.version == "2.0.0" }?.displayTitle == "@cortexkit/ability-calendar")
                assertNoActions(calendar)
                try capture("b4-calendar-installed", host: host)
                scrollToEnd(calendar)
                #expect(texts(in: calendar.view).contains("Remove this ability in Alfonso on a computer."))
                try capture("b4b-calendar-installed-scrolled", host: host)
                try await back(from: calendar, to: list, host: host)

                try await selectFilter("Personas", in: list)
                let persona = try await openPackage("@cortexkit/persona-lead", from: list, host: host)
                #expect(texts(in: persona.view).contains("Used by 2 Fonsos"))
                #expect(texts(in: persona.view).contains { $0.hasPrefix("To remove this persona, first move") })
                assertNoActions(persona)
                try capture("d7-persona", host: host)
                #expect(await peer.unexpectedCalls.isEmpty)
                #expect(CatalogURLStub.sent().map(\.url) == ["https://catalog.cortexkit.io/v1/browse?limit=50"])
                assertOnlyUnconditionalGETs()
            }
        }
    }

    @Test(arguments: CatalogWindowMode.allCases)
    func detailsReadsOnlyFromItsPairedProjectHolder(_ mode: CatalogWindowMode) async throws {
        let viewport = try viewport(for: mode)
        try await withCatalogNetwork { @MainActor in
            CatalogURLStub.install([])
            let other = CatalogJourneyPeer(), owner = CatalogJourneyPeer()
            let first = try await other.pairedClient(byte: 4, name: "Desk")
            let second = try await owner.pairedClient(byte: 7, name: "Studio")
            try await withHost(viewport, clients: [first, second]) { host in
                let home = try #require(host.router.homeCoordinatorForTesting)
                try #require(await home.pollOnce())
                let key = second.computer.id
                #expect(host.router.permissionsFleet.agents[CatalogJourneyPeer.agentID]?.computerID == nil)
                var route = DetailsRoute(computerKey: key, harness: "opencode", session: "reef-session",
                                         agentName: "Reef lead", tint: .neutral, agentID: CatalogJourneyPeer.agentID)
                route.requestedTab = .team
                host.router.open(.details(route))
                let details = try await shown(DetailsScreen.self, host: host)
                try #require(await ready(host, details) {
                    scans(details.list) { button(in: details.list, prefix: "Project").map { [$0] } ?? [] }.isEmpty == false
                })
                let projectRow = try reveal(in: details.list, find: { button(in: details.list, prefix: "Project") })
                projectRow.sendActions(for: .touchUpInside)
                let project = try await shown(CatalogProjectPage.self, host: host)
                // A path carries invisible marks where it may break into lines.
                #expect(texts(in: project.view).contains {
                    $0.filter { !["\u{200B}", "\u{2060}"].contains($0) } == "/projects/reef"
                })
                #expect(texts(in: project.view).contains("Studio"))
                #expect(await owner.projectCalls.isEmpty)
                #expect(await other.projectCalls.isEmpty)

                await owner.setHolder(true, epoch: 1)
                try #require(await home.pollOnce())
                try #require(await ready(host, project) {
                    let words = texts(in: project.view)
                    return words.contains("Marine research") && words.contains("Reef memory") && words.contains("Verified first-party version")
                })
                #expect(host.router.permissionsFleet.agents[CatalogJourneyPeer.agentID]?.computerID == key)
                let initial = await owner.projectCalls
                #expect(initial.count == CatalogJourneyPeer.projectBatch.count)
                #expect(Set(initial) == CatalogJourneyPeer.projectBatch)
                #expect(await other.projectCalls.isEmpty)
                assertNoActions(project)
                try capture("d1b-project-read-only", host: host)

                // The other computer can report that it now runs this Alfonso.
                // The open page must not start reading from that computer.
                await owner.setHolder(false, epoch: 2)
                await other.setHolder(true, epoch: 2)
                try #require(await home.pollOnce())
                try #require(await ready(host, project) { !texts(in: project.view).contains("Marine research") })
                #expect(host.router.permissionsFleet.agents[CatalogJourneyPeer.agentID]?.computerID == first.computer.id)
                #expect(!texts(in: project.view).contains("Reef memory"))
                #expect(!texts(in: project.view).contains("Verified first-party version"))
                #expect(await other.projectCalls.isEmpty)

                #expect(await owner.projectCalls == initial, "Losing the project must not start another read")
                await owner.holdNextPackReply()
                await other.setHolder(false, epoch: 3)
                await owner.setHolder(true, epoch: 3)
                try #require(await home.pollOnce())
                try #require(await WatchTestSupport.eventually { await owner.isHoldingPack })
                try #require(await ready(host, project) { texts(in: project.view).contains("Marine research") })
                try #require(await WatchTestSupport.eventually {
                    await owner.projectCalls.count >= 2 * CatalogJourneyPeer.projectBatch.count
                })
                let returning = await owner.projectCalls
                #expect(returning.count == 2 * CatalogJourneyPeer.projectBatch.count)
                #expect(Set(returning.dropFirst(initial.count)) == CatalogJourneyPeer.projectBatch)
                try await back(from: project, to: details, host: host)
                try #require(project.parent == nil && project.viewIfLoaded?.window == nil)
                try await owner.releasePackReply()
                await owner.setHolder(false, epoch: 4)
                try #require(await home.pollOnce())
                await owner.setHolder(true, epoch: 5)
                try #require(await home.pollOnce())
                await WatchTestSupport.settle()
                let finished = await owner.projectCalls
                #expect(finished == returning, "A late pack reply or a holder change after Back must not start another read")
                #expect(finished.count == 2 * CatalogJourneyPeer.projectBatch.count)
                #expect(Set(finished) == CatalogJourneyPeer.projectBatch)
                #expect(await other.projectCalls.isEmpty)
                #expect(await WatchTestSupport.eventually { !texts(in: project.view).contains("Reef memory") })
                #expect(await owner.unexpectedCalls.isEmpty)
                #expect(await other.unexpectedCalls.isEmpty)
                #expect(CatalogURLStub.sent().isEmpty)
            }
        }
    }
}

enum CatalogWindowMode: String, CaseIterable, Sendable { case standard, constrained }

private enum CatalogViewport: String, Sendable {
    case phone, narrowDark, compactPad, regularPad

    var width: Int {
        switch self {
        case .phone: 402
        case .narrowDark: 320
        case .compactPad: 500
        case .regularPad: 820
        }
    }
    var height: Int { self == .phone ? 874 : self == .regularPad ? 1_000 : 690 }
    var style: UIUserInterfaceStyle { self == .narrowDark ? .dark : .light }
    var category: UIContentSizeCategory { self == .phone ? .large : .accessibilityExtraExtraExtraLarge }
    var widthClass: UIUserInterfaceSizeClass { self == .regularPad ? .regular : .compact }
}

@MainActor private extension CatalogJourneyTests {
    func windowScene() throws -> UIWindowScene {
        try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    }

    func viewport(for mode: CatalogWindowMode) throws -> CatalogViewport {
        let idiom = try windowScene().traitCollection.userInterfaceIdiom
        return switch (idiom, mode) {
        case (.pad, .standard): .regularPad
        case (.pad, .constrained): .compactPad
        case (_, .standard): .phone
        case (_, .constrained): .narrowDark
        }
    }

    final class Host {
        let router: RootRouter
        let window: UIWindow
        let viewport: CatalogViewport
        var visits: [CatalogSessionModel] { models.visits }
        private let models: Models

        init(router: RootRouter, window: UIWindow, viewport: CatalogViewport, models: Models) {
            self.router = router
            self.window = window
            self.viewport = viewport
            self.models = models
        }
    }

    final class Models {
        var visits: [CatalogSessionModel] = []
    }

    func withHost(_ viewport: CatalogViewport, profile: UserProfileStore? = nil,
                  clients: [AppEnvironment.ComputerClient] = [],
                  run: (Host) async throws -> Void) async throws {
        let key = "catalog-journey-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: key))
        defer { defaults.removePersistentDomain(forName: key) }
        let email = AccountEmailStore(defaults: defaults)
        email.save("catalog@example.test")
        let accountEmails = AccountEmailRefresher(store: email, bearer: { nil })
        let management: any ManagementClient = clients.first.map { $0.client as any ManagementClient } ?? ChatListComputer()
        let environment = AppEnvironment(managementClient: management,
            transportDescription: "Catalog fixture", enrollmentService: FixtureEnrollmentService(scenario: .enrolled),
            localNetworkWarmer: FixtureLocalNetworkPermissionWarmer(), pairingStateStore: InMemoryPairingStateStore(paired: true),
            accountEmails: accountEmails, computerClients: clients, deletionGate: AccountDeletionGate(defaults: defaults),
            pairingAccount: { "catalog-journey" })
        let models = Models()
        let router = RootRouter(environment: environment, activity: UserActivityMonitor(), sceneState: .background,
            pushReport: PushRegistrationReport(), pendingAgentCall: PendingLink<String>(), homeCover: HomeCover(),
            projectsPollSleep: nil, profile: profile, catalogAccountID: { "catalog-journey" }, makeCatalogModel: { id, profile in
                let model = CatalogSessionModel(accountID: id, profileStore: profile,
                    readers: .init(publicClient: CatalogURLStub.client()), installed: .init(pollInterval: .seconds(300)),
                    machineIDs: { [:] })
                models.visits.append(model)
                return model
            }, defaults: defaults, onAddComputer: {}, onUncoverHome: {}, onRevealCallHome: {},
            onPresentSecurityNotice: {}, isSecurityNoticePresented: { false }, onCoverageChanged: { _ in })
        let scene = try windowScene()
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: viewport.width, height: viewport.height)
        window.traitOverrides.horizontalSizeClass = viewport.widthClass
        window.traitOverrides.userInterfaceStyle = viewport.style
        window.traitOverrides.preferredContentSizeCategory = viewport.category
        router.startHome()
        window.rootViewController = router.navigation
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKey()
        }
        let outcome: Result<Void, Error>
        do {
            try await run(Host(router: router, window: window, viewport: viewport, models: models))
            outcome = .success(())
        } catch {
            outcome = .failure(error)
        }
        router.stop()
        for entry in clients { await (entry.client as? FedManagementClient)?.disconnect() }
        try outcome.get()
    }

    func openCatalog(_ host: Host, menuCapture: Bool = false) async throws -> (CatalogListPage, CatalogSessionModel) {
        let home = try #require(host.router.home)
        try #require(await ready(host, home) { button(in: home.view, prefix: "Menu") != nil })
        @MainActor func openedMenu(_ controller: UIViewController) -> MenuDrawerViewController? {
            if let menu = controller as? MenuDrawerViewController, menu.viewIfLoaded?.window === host.window { return menu }
            return controller.children.lazy.compactMap { openedMenu($0) }.first
        }
        if openedMenu(home) == nil {
            let menuButton = try #require(button(in: home.view, prefix: "Menu"))
            try #require(canTap(menuButton))
            menuButton.sendActions(for: .touchUpInside)
        }
        try #require(await WatchTestSupport.eventually {
            guard let menu = openedMenu(home) else { return false }
            return menuHasFinishedSliding(menu)
        })
        let menu = try #require(openedMenu(home))
        let table = menu.tableView
        let startingOffset = table.contentOffset
        let titles = try (0..<table.numberOfRows(inSection: 0)).map { index in
            let cell = try revealMenuCell(.init(row: index, section: 0), in: table)
            return try #require((cell.contentConfiguration as? UIListContentConfiguration)?.text)
        }
        table.setContentOffset(startingOffset, animated: false)
        let index = try #require(titles.firstIndex(of: "Catalog"))
        try #require(index > 0)
        #expect(titles[index - 1] == "Automations")
        let computers = try #require(titles.firstIndex(of: "Computers"))
        let signIns = try #require(titles.firstIndex(of: "Sign-ins & keys"))
        #expect(signIns == computers + 1)
        let row = IndexPath(row: index, section: 0)
        let cell = try revealMenuCell(row, in: table, position: .none)
        try #require(canTap(cell))
        if menuCapture { try capture("a1-menu", host: host) }
        menu.tableView(table, didSelectRowAt: row)
        let list = try await shown(CatalogListPage.self, host: host)
        return (list, try #require(host.visits.last))
    }

    func revealMenuCell(_ row: IndexPath, in table: UITableView, position: UITableView.ScrollPosition = .middle) throws -> UITableViewCell {
        table.scrollToRow(at: row, at: position, animated: false)
        table.layoutIfNeeded()
        let cell = try #require(table.cellForRow(at: row))
        try #require(visibleFrame(of: cell) != nil)
        return cell
    }

    func menuHasFinishedSliding(_ menu: MenuDrawerViewController) -> Bool {
        guard let drawer = menu.view.superview, let host = drawer.superview else { return false }
        let offset = HomeDrawerPresenter.menuPose(progress: 1, width: host.bounds.width).cardOffset
        // The card picture and its shadow animate on siblings of the drawer,
        // not on the table that already has mounted cells.
        let cardLayers = host.subviews.filter { !$0.isUserInteractionEnabled && abs($0.transform.tx - offset) < 0.5 }
        guard cardLayers.count == 2, !menu.tableView.visibleCells.isEmpty else { return false }
        return (cardLayers + [menu.view] + drawer.subviews).allSatisfy { view in
            let layer = view.layer
            guard layer.animationKeys()?.isEmpty != false else { return false }
            guard let shown = layer.presentation() else { return true }
            return abs(shown.frame.minX - layer.frame.minX) < 0.5
                && abs(shown.frame.width - layer.frame.width) < 0.5
                && abs(shown.opacity - layer.opacity) < 0.01
        }
    }

    func ready(_ host: Host, _ page: UIViewController, when condition: @escaping @MainActor () -> Bool = { true }) async -> Bool {
        await WatchTestSupport.eventually {
            host.window.layoutIfNeeded()
            return host.router.navigation.topViewController === page && page.viewIfLoaded?.window === host.window
                && host.router.navigation.transitionCoordinator == nil && condition()
        }
    }

    func shown<T: UIViewController>(_ type: T.Type, host: Host) async throws -> T {
        try #require(await WatchTestSupport.eventually { host.router.navigation.topViewController is T })
        let page = try #require(host.router.navigation.topViewController as? T)
        // Once on GitHub the page never came to rest (29 December 2026), so a failure says what was missing.
        try #require(await ready(host, page), """
            in the window \(page.viewIfLoaded?.window === host.window), on top \(host.router.navigation.topViewController === page), \
            moving \(host.router.navigation.transitionCoordinator.map { "\($0.percentComplete)" } ?? "no"), \
            animations \(UIView.areAnimationsEnabled)
            """)
        return page
    }

    func back(from page: UIViewController, to parent: UIViewController, host: Host) async throws {
        let control = try #require(button(in: page.view, prefix: "Back"))
        try #require(canTap(control))
        control.sendActions(for: .touchUpInside)
        try #require(await ready(host, parent))
    }

    func views(in view: UIView) -> [UIView] { [view] + view.subviews.flatMap { views(in: $0) } }
    func texts(in view: UIView) -> [String] { views(in: view).compactMap { ($0 as? UILabel)?.text ?? $0.accessibilityLabel } }

    func button(in view: UIView, prefix: String) -> UIButton? {
        views(in: view).compactMap { $0 as? UIButton }.first { $0.accessibilityLabel?.hasPrefix(prefix) == true }
    }

    func search(in list: CatalogListPage) throws -> UITextField {
        try #require(views(in: list.view).compactMap { $0 as? UITextField }.first { $0.attributedPlaceholder?.string == "Search the catalog" })
    }

    func type(_ text: String, in list: CatalogListPage) async throws {
        scroll(list.scroll, to: top(of: list.scroll))
        let field = try search(in: list)
        try #require(canTap(field))
        let before = list.snapshotsApplied
        field.text = text
        field.sendActions(for: .editingChanged)
        try #require(await WatchTestSupport.eventually { list.snapshotsApplied > before })
    }

    func selectFilter(_ title: String, in list: CatalogListPage) async throws {
        scroll(list.scroll, to: top(of: list.scroll))
        let chip = try #require(views(in: list.scroll).compactMap { $0 as? UIButton }.first { $0.accessibilityLabel == title })
        let strip = try #require(views(in: list.scroll).compactMap { $0 as? UIScrollView }
            .first { $0 !== list.scroll && chip.isDescendant(of: $0) })
        // Above the filters the list can draw the automatic package updates
        // panel, which at the largest text sizes pushes the filters below the
        // first screen. Scroll the list as a reader would, centring the strip.
        let stripFrame = strip.convert(strip.bounds, to: list.scroll)
        scroll(list.scroll, to: min(bottom(of: list.scroll),
                                    max(top(of: list.scroll), stripFrame.midY - list.scroll.bounds.height / 2)))
        strip.scrollRectToVisible(chip.convert(chip.bounds, to: strip), animated: false)
        strip.layoutIfNeeded()
        try #require(canTap(chip))
        #expect(chip.bounds.height >= 44 && chip.isAccessibilityElement)
        chip.sendActions(for: .touchUpInside)
        try #require(await WatchTestSupport.eventually {
            views(in: list.scroll).contains { ($0 as? UIButton)?.accessibilityLabel == title && $0.accessibilityValue == "Selected" }
        })
    }

    func packageLabels(in list: CatalogListPage) -> [String: String] {
        let rows: [(String, String)] = scans(list.scroll) {
            views(in: list.scroll).compactMap { view in
                guard let label = (view as? UIButton)?.accessibilityLabel, visibleFrame(of: view) != nil,
                      let name = label.components(separatedBy: ", ").first(where: { $0.hasPrefix("@") && $0.contains("/") })
                else { return nil }
                return (name, label)
            }
        }
        return Dictionary(rows, uniquingKeysWith: { first, _ in first })
    }

    func directorySwitch(in list: CatalogListPage) -> UISwitch? {
        views(in: list.scroll).compactMap { $0 as? UISwitch }.first { $0.accessibilityLabel == "More: the open MCP directory" }
    }

    func setDirectory(_ isOn: Bool, in list: CatalogListPage) throws {
        let toggle = try reveal(in: list.scroll, find: { directorySwitch(in: list) })
        toggle.setOn(isOn, animated: false)
        toggle.sendActions(for: .valueChanged)
    }

    func hasDirectorySwitch(in list: CatalogListPage) -> Bool {
        !scans(list.scroll) {
            if let toggle = directorySwitch(in: list), visibleFrame(of: toggle) != nil { return [true] }
            return []
        }.isEmpty
    }

    func hasDirectoryEntry(in list: CatalogListPage) -> Bool {
        !scans(list.scroll) {
            if let entry = button(in: list.scroll, prefix: "Open Notes,"), visibleFrame(of: entry) != nil { return [true] }
            return []
        }.isEmpty
    }

    func revealButton(in page: MenuScrollPage, prefix: String) throws -> UIButton {
        let control = try reveal(in: page.scroll, find: { button(in: page.scroll, prefix: prefix) })
        #expect(control.isAccessibilityElement)
        return control
    }

    func visibleFrame(of view: UIView) -> CGRect? {
        guard let window = view.window, let screen = window.windowScene?.screen else { return nil }
        let display = screen.coordinateSpace.convert(screen.coordinateSpace.bounds, to: window)
        var rect = view.convert(view.bounds, to: window).intersection(window.bounds).intersection(display)
        var current: UIView? = view
        while let ancestor = current {
            if ancestor.isHidden || ancestor.alpha <= 0.01 { return nil }
            if ancestor.clipsToBounds { rect = rect.intersection(ancestor.convert(ancestor.bounds, to: window)) }
            if rect.isEmpty { return nil }
            current = ancestor.superview
        }
        return rect
    }

    func canTap(_ view: UIView) -> Bool {
        guard let window = view.window, let visible = visibleFrame(of: view),
              visible.height >= min(32, view.bounds.height - 1), visible.width >= min(32, view.bounds.width - 1),
              let hit = window.hitTest(.init(x: visible.midX, y: visible.midY), with: nil)
        else { return false }
        return hit === view || hit.isDescendant(of: view)
    }

    func top(of view: UIScrollView) -> CGFloat { -view.adjustedContentInset.top }

    func bottom(of view: UIScrollView) -> CGFloat {
        max(top(of: view), view.contentSize.height + view.adjustedContentInset.bottom - view.bounds.height)
    }

    func scroll(_ view: UIScrollView, to y: CGFloat) {
        view.setContentOffset(.init(x: view.contentOffset.x, y: y), animated: false)
        view.setNeedsLayout()
        view.layoutIfNeeded()
    }

    func offsets(in view: UIScrollView) -> [CGFloat] {
        view.layoutIfNeeded()
        let step = max(1, (visibleFrame(of: view)?.height ?? view.bounds.height) / 2)
        return Array(stride(from: top(of: view), to: bottom(of: view), by: step)) + [bottom(of: view)]
    }

    // The list mounts only nearby rows. Overlapping stops cover the whole
    // viewport range, and restoring the offset leaves the user's place intact.
    func scans<T>(_ view: UIScrollView, collect: () -> [T]) -> [T] {
        let original = view.contentOffset.y
        defer { scroll(view, to: original) }
        return offsets(in: view).flatMap { offset in
            scroll(view, to: offset)
            return collect()
        }
    }

    func reveal<T: UIView>(in view: UIScrollView, sourceLocation: SourceLocation = #_sourceLocation, find: () -> T?) throws -> T {
        view.layoutIfNeeded()
        if let visible = find(), canTap(visible) { return visible }
        for offset in offsets(in: view) {
            scroll(view, to: offset)
            guard let target = find() else { continue }
            let rect = target.convert(target.bounds, to: view)
            scroll(view, to: min(bottom(of: view), max(top(of: view), rect.midY - view.bounds.height / 2)))
            if let mounted = find(), canTap(mounted) { return mounted }
        }
        let shown = view.subviews.compactMap(\.accessibilityLabel).prefix(12).joined(separator: " | ")
        return try #require(nil as T?, """
        No tappable control was found across the scroll range: found \(String(describing: find())) in \(view.bounds), \
        content \(view.contentSize), \(shown)
        """, sourceLocation: sourceLocation)
    }

    func scrollToEnd(_ page: MenuScrollPage) {
        scroll(page.scroll, to: bottom(of: page.scroll))
    }

    func hasCategory(_ prefix: String, in list: CatalogListPage) -> Bool {
        list.view.layoutIfNeeded()
        return views(in: list.scroll).contains { ($0 as? UIButton)?.accessibilityLabel?.hasPrefix(prefix) == true }
    }

    func openPackage(_ name: String, from list: CatalogListPage, host: Host) async throws -> CatalogPackagePage {
        let control = try reveal(in: list.scroll) {
            views(in: list.scroll).compactMap { $0 as? UIButton }.first {
                $0.accessibilityLabel?.components(separatedBy: ", ").contains(name) == true
            }
        }
        #expect(control.isAccessibilityElement)
        control.sendActions(for: .touchUpInside)
        let detail = try await shown(CatalogPackagePage.self, host: host)
        #expect(texts(in: detail.view).contains(name))
        return detail
    }

    func capture(_ id: String, host: Host) throws {
        host.window.layoutIfNeeded()
        if let page = host.router.navigation.topViewController as? MenuScrollPage {
            #expect(page.scroll.contentSize.width <= page.scroll.bounds.width + 1, "\(id) must not scroll horizontally")
            let cuts = UIKitComparison.truncations(in: host.window).filter { $0.visibleFrame.height > .zero }
            let detailCuts = cuts.filter { $0.lineLimit == 0 }
            #expect(detailCuts.isEmpty, "\(id): \(detailCuts.map(\.description))")
        }
        let idiom = host.window.traitCollection.userInterfaceIdiom == .pad ? "ipad" : "iphone"
        guard let folder = try TestRenders.folder("\(idiom)-\(host.viewport.rawValue)") else { return }
        let result = try UIKitComparison.capture(host.window)
        try result.writeAccessibility(to: folder, named: id)
        try result.png.write(to: folder.appendingPathComponent("\(id).png"), options: .atomic)
    }

    func assertNoActions(_ page: MenuScrollPage) {
        let forbidden = ["Install", "Update", "Turn on for", "Turn on", "Add key", "Connect", "Change…", "Remove"]
        let labels = scans(page.scroll) {
            views(in: page.view).compactMap { view in
                visibleFrame(of: view) == nil ? nil : (view as? UIControl)?.accessibilityLabel
            }
        }
        let actions = Set(labels.filter { label in forbidden.contains { label.hasPrefix($0) } })
        #expect(actions.isEmpty, "Read-only pages must not offer \(actions)")
    }

    func pageTexts(_ page: MenuScrollPage) -> Set<String> {
        Set(scans(page.scroll) {
            views(in: page.view).compactMap { view in
                visibleFrame(of: view) == nil ? nil : (view as? UILabel)?.text ?? view.accessibilityLabel
            }
        })
    }

    func assertOnlyUnconditionalGETs() {
        #expect(CatalogURLStub.sent().allSatisfy {
            $0.method == "GET" && $0.value(forHeader: "If-None-Match") == nil && $0.value(forHeader: "If-Modified-Since") == nil
        })
        #expect(CatalogURLStub.unscriptedRequestCount() == 0)
        #expect(CatalogURLStub.forbiddenRequestCount() == 0)
    }

    var snapshotURL: String { "https://catalog.cortexkit.io/v1/connectors/snapshot" }
    var directorySnapshot: Data {
        catalogData(["entries": [["id": "notes", "name": "Open Notes", "category": "documents", "status": "active", "state": "listed",
                                   "plugin": "@cortexkit/plugin-files", "connect": ["auth": ["method": "oauth"], "platforms": ["macos"]],
                                   "icon": ["url": "https://catalog.cortexkit.io/icons/notes.png"]]], "next_cursor": "not-a-browse-cursor"])
    }

    func profileReply(_ level: Int) -> Data {
        catalogData(["token": "catalog-\(level)", "unchanged": false, "user": ["computerSavviness": level], "expertise": []])
    }

    // Both Plugins and the search results exceed the scroll view's eager row limit.
    var fillerNames: [String] { (0..<34).map { "@cortexkit/plugin-notes-\($0)" } }

    var firstPage: [[String: Any]] {
        var plugin = catalogRow(kind: "plugin", name: "@cortexkit/plugin-files", summary: "Browse project files.", title: "Project files")
        plugin["plugin"] = ["reads": 2, "writes": 0]
        var calendar = catalogRow(kind: "ability", name: "@cortexkit/ability-calendar", summary: "Read calendar events.", firstParty: true, title: "Calendar")
        calendar["latest_version"] = "4.0.0"
        calendar["ability"] = ["reads": 3, "acts": 0, "platforms": ["macos", "windows", "linux"]]
        return [plugin, calendar,
                catalogRow(kind: "skill", name: "@cortexkit/skill-Read"),
                catalogRow(kind: "flow", name: "@cortexkit/flow-standup", title: "Standup digest"),
                catalogRow(kind: "persona", name: "@cortexkit/persona-lead", title: "Technical lead"),
                catalogRow(kind: "role", name: "@cortexkit/role-helper")]
    }

    var secondPage: [[String: Any]] {
        let packs: [[String: Any]] = ["base", "agent", "project", "untyped"].map { role in
            var row = catalogRow(kind: "memory-profile", name: "@cortexkit/memory-\(role)")
            if role != "untyped" { row["memory"] = ["role": role] }
            return row
        }
        return packs + fillerNames.map { catalogRow(kind: "plugin", name: $0, summary: "Café %_! notes") }
            + [catalogRow(kind: "plugin", name: "@outside/Plugin-BOARD", summary: "Café %_! review", firstParty: false)]
    }
}

/// A paired peer with a real management session over a byte queue. Its catalog
/// advertises only the reads needed by Home and the project page.
private actor CatalogJourneyPeer: FedSessionByteTransport {
    struct Call: Hashable, Sendable {
        let operation: FedOperation
        let module: String?
        let keys: Set<String>
        let projectID: String?

        init(_ operation: FedOperation, module: String? = "entorhinal", keys: Set<String> = [], projectID: String? = nil) {
            self.operation = operation
            self.module = module
            self.keys = keys
            self.projectID = projectID
        }
    }

    static let agentID = "agent_catalog_reef"
    static let secondAgentID = "agent_catalog_diver"
    static let projectID = "project-catalog-reef"
    static let projectBatch: Set<Call> = [
        .init(.catalogInstalled), .init(.projectKinds),
        .init(.projectGetDomain, keys: ["project_id"], projectID: projectID),
        .init(.projectGetPack, keys: ["project_id"], projectID: projectID),
    ]
    static let reads: [String: [FedOperation]] = [
        "entorhinal": [.agentFleetIdentity, .agentWhereMany, .catalogInstalled, .projectKinds, .projectGetDomain, .projectGetPack],
        "prefrontal": [.fleetStatus],
    ]

    private let wire = FedLoopbackByteTransport()
    private let features: Set<String> = ["mgmt-v1", "effects-v1"]
    private var helloAnswered = false
    private var holder = false
    private var epoch = 0
    private var holdPack = false
    private var packReply: FedFrame?
    private(set) var projectCalls: [Call] = []
    private(set) var unexpectedCalls: [String] = []
    var isHoldingPack: Bool { packReply != nil }

    /// A move raises one epoch that every computer's directory reports.
    func setHolder(_ value: Bool, epoch: Int) { holder = value; self.epoch = epoch }
    func holdNextPackReply() { holdPack = true }
    func releasePackReply() async throws {
        guard let reply = packReply else { return }
        packReply = nil
        try await enqueue(reply, negotiated: true)
    }

    @MainActor func pairedClient(byte: UInt8, name: String) async throws -> AppEnvironment.ComputerClient {
        let key = Data(repeating: byte, count: 32)
        let pair = PairedComputer(peerPublicKeyHex: key.map { String(format: "%02x", $0) }.joined(), name: name)
        let profile = try FedPeerProfile(peerIdentity: "catalog-\(byte)", responderStaticPublicKey: key,
            enrollmentClass: .human, isVerified: true, dialOwnership: .localOriginOnly,
            candidates: [.lanDirect(try FedLANDirectCandidate(candidateID: "fixture", host: "192.168.1.10", port: 7700))])
        let network = FedObservedNetworkSnapshot(subnets: [
            try FedObservedPrivateSubnet(ipv4: IPv4Address("192.168.1.0")!, prefixLength: 24),
        ])
        let session = SubcFedClient(profile: profile,
            keyStore: try FedMemoryPrivateKeyStore(noisePrivateKey: Data(repeating: 1, count: 32)),
            stateStore: FedMemoryStateStore(), observedNetwork: { network }, clock: FedFakeClock(),
            dialFactory: CatalogJourneyDial(peer: self))
        try await session.connect()
        return .init(computer: pair, client: try FedManagementClient(computer: pair, account: FedSettings(), dialOverride: { session }))
    }

    func receive() async throws -> Data { try await wire.receive() }
    func close() async { await wire.close() }

    func send(_ bytes: Data) async throws {
        let request = try FedFrameCodec.decode(bytes, negotiationComplete: helloAnswered, negotiatedFeatures: features)
        let reply: FedFrame
        switch request.knownType {
        case .hello:
            helloAnswered = true
            reply = FedHelloCodec.buildLocalHello(policy: try FedHelloPolicy(features: features.sorted()),
                incarnation: "00000000-0000-4000-8000-0000000000aa", ledgerEpoch: "00000000-0000-4000-8000-0000000000bb",
                connectionAttemptID: String(repeating: "f", count: 32))
        case .catalog:
            let modules: [[String: Any]] = Self.reads.map { module, operations in
                ["module_id": module, "management": ["operations": operations.map { ["name": $0.rawValue, "kind": "query"] }]]
            }
            reply = FedFrame(type: "catalog", fields: ["generation": .integer(1)], body: catalogData(["modules": modules]))
        case .call:
            let call = try #require(JSONSerialization.jsonObject(with: request.body) as? [String: Any])
            let method = try #require(call["method"] as? String)
            let params = try #require(call["params"] as? [String: Any])
            let effect = try #require(request.header["effect"])
            let module: String?
            if case let .string(value) = request.header["module"] { module = value } else { module = nil }
            guard let operation = FedOperation(rawValue: method),
                  let module, Self.reads[module]?.contains(operation) == true else {
                unexpectedCalls.append(method)
                try await enqueue(FedFrame(type: "call_frame", fields: [
                    "effect": effect, "k": .string("error"), "binary": .boolean(false), "last": .boolean(true),
                ], body: catalogData(["code": "unsupported", "message": "No fixture read for \(method)"])), negotiated: true)
                return
            }
            if Self.projectBatch.contains(where: { $0.operation == operation }) {
                projectCalls.append(.init(operation, module: module, keys: Set(params.keys), projectID: params["project_id"] as? String))
            }
            reply = FedFrame(type: "call_frame", fields: [
                "effect": effect, "k": .string("response"), "binary": .boolean(false), "last": .boolean(true),
            ], body: try replyBody(to: operation, params: params))
            if operation == .projectGetPack && holdPack {
                holdPack = false
                packReply = reply
                return
            }
        default: return
        }
        try await enqueue(reply, negotiated: request.knownType != .hello)
    }

    private func enqueue(_ frame: FedFrame, negotiated: Bool) async throws {
        await wire.enqueueInbound(try FedFrameCodec.encode(frame, negotiationComplete: negotiated, negotiatedFeatures: features))
    }

    private func replyBody(to operation: FedOperation, params: [String: Any]) throws -> Data {
        switch operation {
        case .agentFleetIdentity, .fleetStatus:
            let rows: [[String: Any]] = [
                ["agentId": Self.agentID, "displayName": "Reef lead",
                 "project": ["id": Self.projectID, "name": "Reef", "roots": ["/projects/reef"]]],
                ["agentId": Self.secondAgentID, "displayName": "Reef diver"],
            ]
            let result = try JSONSerialization.jsonObject(with: FleetTestReplies.half(rows, method: operation.rawValue))
            return catalogData(["result": result])
        case .agentWhereMany:
            let agents = (params["agentIds"] as? [String] ?? []).map { id -> [String: Any] in
                ["agentId": id, "known": true, "status": holder ? "held_here" : "held_elsewhere",
                 "epoch": max(1, epoch), "stale": false, "readAtMs": epoch + 1]
            }
            return catalogData(["result": ["agents": agents]])
        case .projectKinds:
            return catalogData(["result": ["kinds": [["domain": "marine", "title": "Marine research"]]]])
        case .projectGetDomain:
            return catalogData(["result": ["project_id": Self.projectID, "domain": "marine"]])
        case .projectGetPack:
            return catalogData(["result": ["project_id": Self.projectID, "state": "set", "local": true,
                                           "pack": ["name": "@cortexkit/memory-reef", "version": "1.0.0"],
                                           "status": ["state": "available", "blocked": false]]])
        case .catalogInstalled:
            return catalogData(["result": ["packages": installedRows()]])
        default:
            throw CancellationError()
        }
    }

    private func installedRows() -> [[String: Any]] {
        let people = [Self.agentID, Self.secondAgentID]
        let usedBy = ["agents": people, "projects": [], "computer": []]
        let unused: [String: [String]] = ["agents": [], "projects": [], "computer": []]
        let calendar = "@cortexkit/ability-calendar"
        return [
            ["kind": "memory-profile", "name": "@cortexkit/memory-reef", "version": "1.0.0", "title": "Reef memory",
             "publisher": ["scope": "@cortexkit", "first_party": true], "used_by": unused],
            ["kind": "ability", "name": calendar, "version": "1.0.0", "title": "Calendar reader", "pinned": false,
             "here": "active", "publisher": ["scope": "@cortexkit", "first_party": true], "used_by": usedBy],
            ["kind": "ability", "name": calendar, "version": "2.0.0", "pinned": true, "here": "waiting",
             "waiting_for": ["basal", "automations"], "used_by": unused],
            ["kind": "ability", "name": calendar, "version": "3.0.0", "title": "Calendar for teams", "pinned": false,
             "here": "skipped", "used_by": unused],
            ["kind": "persona", "name": "@cortexkit/persona-lead", "version": "1.0.0", "title": "Reef lead persona",
             "pinned": true, "here": "active", "used_by": usedBy],
        ]
    }
}

private struct CatalogJourneyDial: FedCandidateDialFactory {
    let peer: CatalogJourneyPeer

    func dial(candidate: FedPeerCandidate, context: FedDialAttemptContext) async throws -> FedDialedSession {
        let transport = try await GreetedTransport(to: peer)
        let engine = FedSessionEngine(deps: .init(
            transport: transport, store: context.stateStore, clock: context.clock,
            localPublicKey: context.localPublicKey, responderStaticPublicKey: context.responderStaticPublicKey,
            helloPolicy: context.helloPolicy, connectionAttemptID: context.attemptID))
        return FedDialedSession(engine: engine, transport: transport)
    }
}
