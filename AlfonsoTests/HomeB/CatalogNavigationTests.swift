import Foundation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor struct CatalogNavigationTests {
    @Test(arguments: [320, 500, 820])
    func menuRoutesKeepOneListAndWithdrawAnOpenDirectoryEntry(_ width: Int) async throws {
        try await withCatalogNetwork { @MainActor in
            let browse = CatalogURLStub.browseURL(cursor: nil)
            let snapshot = "https://catalog.cortexkit.io/v1/connectors/snapshot"
            let packages = (0..<22).map { index in
                catalogRow(kind: "plugin", name: "@example/plugin-\(index)", summary: "Literal example \(index)")
            }
            CatalogURLStub.install([
                .init(url: browse, body: catalogPage(rows: packages)),
                .init(url: snapshot, body: catalogData(["entries": [["id": "entry", "status": "active", "state": "listed",
                                                                    "name": "Example directory entry"]]])),
            ])
            let profileClient = ProfileComputer(read: profile(2), operations: [.userGet])
            let profileStore = UserProfileStore(computers: { [.init(id: "paired", client: profileClient)] })
            let key = "catalog-navigation-\(UUID())"
            let defaults = try #require(UserDefaults(suiteName: key))
            defer { defaults.removePersistentDomain(forName: key) }
            let environment = AppEnvironment(managementClient: ChatListComputer(),
                transportDescription: "Catalog fixture", enrollmentService: FixtureEnrollmentService(scenario: .enrolled),
                localNetworkWarmer: FixtureLocalNetworkPermissionWarmer(),
                pairingStateStore: InMemoryPairingStateStore(paired: true), computerClients: [],
                deletionGate: AccountDeletionGate(defaults: defaults))
            var sessions: [CatalogSessionModel] = []
            var account = "catalog-account"
            let router = RootRouter(environment: environment, activity: UserActivityMonitor(), sceneState: .background,
                pushReport: PushRegistrationReport(), pendingAgentCall: PendingLink<String>(), homeCover: HomeCover(),
                projectsPollSleep: nil, profile: profileStore, catalogAccountID: { account }, makeCatalogModel: { id, store in
                    #expect(store === profileStore)
                    let model = CatalogSessionModel(accountID: id, profileStore: store,
                        readers: .init(publicClient: CatalogURLStub.client()), machineIDs: { [:] })
                    sessions.append(model)
                    return model
                }, defaults: defaults, onAddComputer: {}, onUncoverHome: {}, onRevealCallHome: {},
                onPresentSecurityNotice: {}, isSecurityNoticePresented: { false }, onCoverageChanged: { _ in })
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let previous = scene.keyWindow
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: width, height: 690)
            window.traitOverrides.horizontalSizeClass = width > 600 ? .regular : .compact
            window.traitOverrides.userInterfaceStyle = .dark
            window.traitOverrides.preferredContentSizeCategory = .accessibilityExtraExtraExtraLarge
            router.startHome()
            window.rootViewController = router.navigation
            window.makeKeyAndVisible()
            defer { router.stop(); window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }

            let menu = try #require(router.homeCoordinatorForTesting?.makeMenu() as? MenuDrawerViewController)
            menu.loadViewIfNeeded()
            let row = IndexPath(row: 3, section: 0)
            let cell = menu.tableView(menu.tableView, cellForRowAt: row)
            #expect((cell.contentConfiguration as? UIListContentConfiguration)?.text == "Catalog")
            menu.tableView(menu.tableView, didSelectRowAt: row)

            let list = try #require(router.navigation.topViewController as? CatalogListPage)
            let model = try #require(sessions.first)
            try #require(await WatchTestSupport.eventually {
                list.view.window === window && router.navigation.transitionCoordinator == nil && model.browse?.state == .complete
            })
            model.setFilter(.plugins)
            #expect(!model.canOfferDirectory)
            profileStore.refresh()
            try #require(await WatchTestSupport.eventually { model.canOfferDirectory })
            model.query = "Example"
            list.refresh()
            let packageID = CatalogPackageID(kind: "plugin", name: "@example/plugin-17")
            try #require(scrollToButton(in: list, startingWith: "@example/plugin-17,")).sendActions(for: .touchUpInside)
            try #require(await WatchTestSupport.eventually {
                router.navigation.topViewController is CatalogPackagePage && router.navigation.transitionCoordinator == nil
            })
            let package = try #require(router.navigation.topViewController as? CatalogPackagePage)
            #expect(package.navigationController === list.navigationController)
            let offset = model.scrollOffset
            #expect(offset > 0)
            #expect(model.selection == .package(packageID))
            try #require(button(in: package.view, startingWith: "Back")).sendActions(for: .touchUpInside)
            try #require(await WatchTestSupport.eventually {
                router.navigation.topViewController === list && router.navigation.transitionCoordinator == nil
            })
            #expect(model.query == "Example" && model.selection == .package(packageID))
            #expect(abs(list.scroll.contentOffset.y - offset) < 1)

            await model.setDirectoryEnabled(true)?.value
            list.refresh()
            try #require(scrollToButton(in: list, startingWith: "Example directory entry,")).sendActions(for: .touchUpInside)
            try #require(await WatchTestSupport.eventually {
                router.navigation.topViewController is CatalogDirectoryPage && router.navigation.transitionCoordinator == nil
            })
            let directory = try #require(router.navigation.topViewController as? CatalogDirectoryPage)
            router.replaceHome()
            #expect(router.navigation.topViewController === directory)
            #expect(router.navigation.viewControllers.contains(list))
            #expect(model.selection == .directory(0))
            #expect(sessions.count == 1)

            await profileClient.setRead(profile(1))
            profileStore.refresh()
            try #require(await WatchTestSupport.eventually { router.navigation.topViewController === list })
            #expect(model.query == "Example" && model.filter == .plugins && model.browse?.state == .complete)
            #expect(model.selection == nil && !model.directoryEnabled)
            #expect(CatalogURLStub.sent().map(\.url) == [browse, snapshot])

            if width == 820 {
                account = "another-account"
                router.replaceHome()
            } else {
                try #require(button(in: list.view, startingWith: "Back")).sendActions(for: .touchUpInside)
            }
            try #require(await WatchTestSupport.eventually { router.navigation.topViewController === router.home && model.browse == nil })
            #expect(model.query.isEmpty && model.scrollOffset == 0)
            #expect(CatalogURLStub.unscriptedRequestCount() == 0)
        }
    }

    /// A scene's router can stop, and another start on the same environment,
    /// while a review decision is still unconfirmed. The decision belongs to
    /// the environment: neither router's lifetime may revoke its computer's
    /// binding, clear it, or let the package be offered again.
    @Test func anUnconfirmedReviewOutlivesTheRouterThatSentIt() async throws {
        try await withPairingPreferences {
            let computer = PairingBatchTestsHelpers.computer(1)
            PairedComputerList.save([computer])
            let suite = "catalog-review-lifetime-\(UUID())"
            let defaults = try #require(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let transport = AppEnvironment.transport(account: FedSettings(), computers: [computer])
            let environment = AppEnvironment(managementClient: transport.client, transportDescription: "Catalog fixture",
                enrollmentService: FixtureEnrollmentService(scenario: .enrolled),
                localNetworkWarmer: FixtureLocalNetworkPermissionWarmer(),
                pairingStateStore: InMemoryPairingStateStore(paired: true), computerClients: transport.computers,
                link: transport.link, deletionGate: AccountDeletionGate(defaults: defaults), pairingAccount: { "signed-in" })
            @MainActor func makeRouter() -> RootRouter {
                RootRouter(environment: environment, activity: UserActivityMonitor(), sceneState: .background,
                    pushReport: PushRegistrationReport(), pendingAgentCall: PendingLink<String>(), homeCover: HomeCover(),
                    projectsPollSleep: nil, profile: UserProfileStore(computers: { [] }), catalogAccountID: { "signed-in" },
                    defaults: defaults, onAddComputer: {}, onUncoverHome: {}, onRevealCallHome: {},
                    onPresentSecurityNotice: {}, isSecurityNoticePresented: { false }, onCoverageChanged: { _ in })
            }
            let stale = makeRouter()
            stale.startHome()
            let store = environment.catalogReviews
            let binding = try #require(store.binding(accountID: "signed-in", computerKey: computer.id))
            let package = CatalogPackageID(kind: "plugin", name: "@example/unconfirmed")
            let link = CatalogReviewStore.Link(package: package, title: "Unconfirmed")
            store.rememberApplyingReview("review-unconfirmed", on: binding, link: link,
                target: .init(change: .add(name: package.name, version: "1.0.0"), kind: .plugin, installedVersion: nil))
            let unconfirmed = CatalogReviewStore.Pending.ambiguous(computerKey: computer.id, origin: .reviewOnly,
                                                                   canCheck: true, checking: false, readFailed: false)
            try #require(store.pending(for: package, accountID: "signed-in") == unconfirmed)

            stale.stop()
            let fresh = makeRouter()
            fresh.startHome()
            defer { fresh.stop() }
            // The stopped router stops again after the new one has started.
            stale.stop()

            #expect(environment.catalogReviews === store)
            #expect(binding.isLive)
            #expect(store.binding(accountID: "signed-in", computerKey: computer.id)?.installed == binding.installed)
            #expect(store.suppressesOffer(for: package))
            #expect(store.links(accountID: "signed-in") == [link])
            // Its status can still be checked on the same binding; nothing
            // was sent again to make it checkable.
            #expect(store.pending(for: package, accountID: "signed-in") == unconfirmed)
        }
    }

    @Test func teamProjectHasItsOwnRouteAndDoesNotReplaceHiring() async throws {
        let project = ["id": "reef", "name": "Reef", "roots": ["/roots/reef", "/roots/notes"]] as [String: Any]
        let head = try JSONDecoder().decode(AgentFleetRow.self,
            from: catalogData(["agentId": "reef-head", "displayName": "Head", "project": project]))
        let hire = try JSONDecoder().decode(AgentFleetRow.self,
            from: catalogData(["agentId": "reef-hire", "displayName": "Hire", "project": project, "supervisorAgentId": "reef-head"]))
        let unrelated = try JSONDecoder().decode(AgentFleetRow.self,
            from: catalogData(["agentId": "unrelated", "displayName": "Unrelated"]))
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        func page(for row: AgentFleetRow) -> DetailsScreen {
            let route = DetailsRoute(computerKey: "paired-owner", harness: "opencode", session: "test",
                                     agentName: row.displayName ?? "Unknown", tint: .neutral, agentID: row.id)
            let client = ChatListComputer()
            let source = AgentPageSource(row: row, client: client)
            return DetailsScreen(route: route, steps: nil, context: nil,
                agents: .init(source: source, fleet: [head, hire, unrelated], face: { _ in nil }, read: { _ in nil }), tab: .team)
        }

        var selected: CatalogProjectRoute?
        var hired = false
        let details = page(for: hire)
        details.openProject = { selected = $0 }
        details.projectLastRow = { _ in .init(title: "Hire a Fonso…", perform: { hired = true }) }
        try await AppearanceProbe.withWindow(in: scene, make: { details }) { _, _ in
            try #require(button(in: details.view, startingWith: "Project")).sendActions(for: .touchUpInside)
            let route = try #require(selected)
            #expect(route.computerKey == "paired-owner" && route.agentID == hire.id && route.projectID == "reef")
            #expect(route.roots == ["/roots/reef", "/roots/notes"])
            #expect(route.members.map(\.id) == [head.id, hire.id])
            try #require(button(in: details.view, startingWith: "Hire a Fonso…")).sendActions(for: .touchUpInside)
            #expect(hired)
        }

        let noProject = page(for: unrelated)
        noProject.openProject = { _ in Issue.record("A Fonso without a project cannot open it") }
        try await AppearanceProbe.withWindow(in: scene, make: { noProject }) { _, _ in
            #expect(button(in: noProject.view, startingWith: "Project") == nil)
        }
    }

    private func profile(_ savviness: Int) -> Data {
        catalogData(["token": "catalog-\(savviness)", "unchanged": false, "user": ["computerSavviness": savviness], "expertise": []])
    }

    private func button(in view: UIView, startingWith text: String) -> UIButton? {
        if let button = view as? UIButton, button.accessibilityLabel?.hasPrefix(text) == true { return button }
        return view.subviews.lazy.compactMap { button(in: $0, startingWith: text) }.first
    }

    private func scrollToButton(in page: MenuScrollPage, startingWith text: String) -> UIButton? {
        page.view.layoutIfNeeded()
        let scroll = page.scroll
        let bottom = max(0, scroll.contentSize.height + scroll.contentInset.bottom - scroll.bounds.height)
        let step = max(1, scroll.bounds.height / 2)
        for offset in stride(from: min(bottom, step), to: bottom, by: step) {
            scroll.setContentOffset(CGPoint(x: 0, y: offset), animated: false)
            scroll.layoutIfNeeded()
            if let control = button(in: scroll, startingWith: text) { return control }
        }
        scroll.setContentOffset(CGPoint(x: 0, y: bottom), animated: false)
        scroll.layoutIfNeeded()
        return button(in: scroll, startingWith: text)
    }
}
