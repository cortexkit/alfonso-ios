import Foundation
import Security
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The way from the first page into the demo and back, and what must not
/// happen on it. Each test gives the app a temporary container as its own
/// stores, so none of them reads or changes what the test host keeps.
@MainActor @Suite(.serialized)
struct DemoEntranceTests: AsyncPredicateTestWaits {
    @Test func enteringAndLeavingTwiceLeavesNothingBehind() async throws {
        try await withFirstPage { own, scene in
            let before = try Snapshot(own)
            for round in 1 ... 2 {
                try scene.tap("Look around first")
                try #require(await eventually { scene.delegate.demo != nil }, "round \(round)")
                let demo = try #require(scene.delegate.demo)
                let root = try #require(scene.root)
                #expect(AppStores.current === demo.stores && demo.stores !== own)
                try #require(await eventually { root.router.home != nil })
                #expect(demo.environment.computerClients.map(\.computer.name) == ["Studio"])
                #expect(FileManager.default.fileExists(atPath: demo.folder.url.path))

                try await leaveTraces()
                #expect(scene.window.overrideUserInterfaceStyle == .dark)
                try scene.tap("Leave")

                #expect(scene.delegate.demo == nil && AppStores.current === own)
                #expect(scene.root !== root)
                try #require(await eventually { scene.root?.showsFirstPage == true })
                #expect(scene.control("Look around first") != nil, "round \(round)")
                #expect(scene.window.onLeaveDemo == nil)
                #expect(scene.window.overrideUserInterfaceStyle == .unspecified)
                #expect(!FileManager.default.fileExists(atPath: demo.folder.url.path))
                let changes = try before.changes(to: Snapshot(own))
                #expect(changes == [], "round \(round)")
            }
        }
    }

    /// Leaving in the same moment: what the demo had only begun to start must
    /// not start with the app's own stores.
    @Test func aDemoLeftAtOnceStartsNothingAfterwards() async throws {
        try await withFirstPage { own, scene in
            let before = try Snapshot(own)
            #expect(await scene.delegate.enterDemo())
            let environment = try #require(scene.delegate.demo?.environment)
            scene.delegate.leaveDemo()
            await environment.queuesHaveStarted()
            try #require(await eventually { scene.root?.showsFirstPage == true })
            let changes = try before.changes(to: Snapshot(own))
            #expect(changes == [])
            let computer = try #require(environment.computerClients.first?.client)
            #expect(await eventually { computer.presenceSessionSerial() == nil })
        }
    }

    @Test func theDemoUsesNoNetworkKeychainOrFileOutsideItsFolder() async throws {
        AccountRequests.start()
        defer { AccountRequests.stop() }
        try await withFirstPage { own, scene in
            let before = try Snapshot(own)
            #expect(await scene.delegate.enterDemo())
            let demo = try #require(scene.delegate.demo), root = try #require(scene.root)
            try #require(await eventually { root.router.home != nil })
            try await leaveTraces()
            let menu = try #require(root.router.homeCoordinatorForTesting?.makeMenu() as? MenuDrawerViewController)
            for page in try rows(of: menu).indices {
                menu.tableView(menu.tableView, didSelectRowAt: IndexPath(row: page, section: 0))
                try await Task.sleep(for: .milliseconds(200))
                root.router.navigation.popToRootViewController(animated: false)
            }

            #expect(AccountRequests.seen.isEmpty)
            #expect(demo.stores.keychain.calls is MemoryKeychain)
            let changes = try before.changes(to: Snapshot(own))
            #expect(changes == [])
            #expect(!demo.stores.reachesOutside)
            #expect(demo.environment.loginModel == nil && demo.environment.accountEmails == nil)
            #expect(demo.environment.accountDeletion == nil && !demo.environment.didStartShareServicesForTesting)
            #expect(!demo.stores.chatLinks.canOpenWeb)
            // An alert that arrives goes through `LiveUpdateBridge` to one hub, which stays the app's own.
            #expect(LiveUpdateBridge.shared.hub !== demo.environment.liveHub)
        }
    }

    /// Its folder is deleted when the person leaves. A log that writes a moment later would make it again.
    @Test func theDemoKeepsNoConnectionLog() async throws {
        try await withTemporaryFolder { folder in
            let demo = AppStores(temporaryFolder: folder.appendingPathComponent("demo"), reachesOutside: false)
            try FileManager.default.removeItem(at: folder.appendingPathComponent("demo"))
            #expect(await demo.connectionLog.storedBytes() == 0)
            #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("demo").path))
        }
    }

    /// The things that iOS asks the person about before the app may use them.
    @Test func nothingInTheDemoLeadsToAQuestionFromIOS() async throws {
        try await withTemporaryFolder { folder in
            try await withOwnStoresInUse {
                @MainActor func offers() -> [String: Bool] {
                    let voice = VoiceInputButton(field: UITextView(), transport: nil)
                    voice.setCanSend(true)
                    return ["the microphone": !voice.isHidden, "another icon": AppIconSetting().isAvailable()]
                }
                AppStores.use(AppStores(temporaryFolder: folder.appendingPathComponent("a"), reachesOutside: false))
                #expect(offers() == ["the microphone": false, "another icon": false])
            }
        }
    }

    @Test func aPairedPhoneFindsNoWayIn() async throws {
        try await withFirstPage(paired: true) { own, scene in
            let root = try #require(scene.root)
            try #require(await eventually { root.router.home != nil })
            #expect(!root.showsFirstPage)
            #expect(scene.control("Look around first") == nil)
            #expect(await !scene.delegate.enterDemo())
            #expect(scene.root === root && AppStores.current === own)
        }
    }

    @Test func thereIsNoLinkWithoutAWorld() async throws {
        try await withFirstPage(hasWorld: false) { _, scene in
            #expect(scene.control("Get started") != nil)
            #expect(scene.control("Look around first") == nil)
            #expect(await !scene.delegate.enterDemo())
        }
    }

    @Test func thereIsNoLinkToAnUnreadableWorld() async throws {
        try await withTemporaryFolder { folder in
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data("{}".utf8).write(to: folder.appendingPathComponent("index.json"))
            try await withFirstPage(world: folder) { _, scene in
                #expect(scene.control("Get started") != nil)
                #expect(scene.control("Look around first") == nil)
                #expect(await !scene.delegate.enterDemo())
            }
        }
    }

    @Test func aTappedAlertEndsTheDemo() async throws {
        try await withFirstPage { own, scene in
            #expect(await scene.delegate.enterDemo())
            scene.report.enqueueTap(NotificationTapRouting(claim: .ask("ask")))
            try #require(await eventually { scene.delegate.demo == nil })
            #expect(AppStores.current === own)
            // The app's own root takes it, as it always does.
            #expect(await eventually { scene.report.pendingTaps.isEmpty })
        }
    }

    @Test func foldersOfAnEndedAppAreRemovedAtTheStart() async throws {
        try await withTemporaryFolder { parent in
            let ours = DemoFolder(in: parent).url
            let old = parent.appendingPathComponent("Demo-\(UUID().uuidString)/Caches"), other = parent.appendingPathComponent("Demonstration")
            for folder in [ours, old, other] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
            await DemoFolder.removeThoseLeftBehind(in: parent).value
            #expect(try Set(FileManager.default.contentsOfDirectory(atPath: parent.path)) == [ours.lastPathComponent, "Demonstration"])
        }
    }

    // MARK: What the menu leaves out

    @Test func theMenuListsOnlyWhatTheComputersServe() {
        let some = AppPages.served(by: [FedOperation.usageGet.rawValue, FedOperation.flowOverview.rawValue])
        #expect(some.menu == [.alfonsos, .computers, .settings, .quotas, .flows])
        #expect(!some.account && !some.phone && !some.personalization && !some.phoneOperations)
        let menu = MenuDrawerViewController(pages: some.menu)
        #expect(rows(of: menu) == ["Fonsos", "Automations", "Computers", "Quotas"])

        let everything = AppPages.served(by: Set(FedOperation.allCases.map(\.rawValue)))
        #expect(everything.menu == AppPages.all.menu.subtracting([.catalog]), "the Catalog comes from the internet")
        #expect(rows(of: MenuDrawerViewController()).count == 9)
    }

    @Test func settingsWithoutAnAccountListOnlyWhatWorks() throws {
        let page = SettingsPage(content: .init(email: "", phoneName: "Phone", build: "1.0"), phoneRemoval: UIViewController(),
                                pages: .served(by: []))
        page.loadViewIfNeeded()
        page.view.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        page.view.layoutIfNeeded()
        let labels = descendants(page.view).compactMap { ($0 as? UIButton)?.accessibilityLabel }
        #expect(labels.contains("Look & Feel") && labels.contains("Licenses"))
        for absent in ["App Permissions", "Storage", "Vault recovery", "Diagnostics", "Personalization"] {
            #expect(!labels.contains(absent), "\(absent)")
        }
        #expect(!descendants(page.view).contains { ($0 as? UILabel)?.text == "Phone" })
    }

    // MARK: The world that ships

    @Test func theShippedWorldLoads() throws {
        let world = try DemoWorld.load(from: #require(DemoSession.shippedWorld))
        #expect(!world.computers.isEmpty)
    }

    @Test func everyPageOfTheShippedMenuOpensWithoutAnError() async throws {
        let shipped = try #require(DemoSession.shippedWorld)
        try await withFirstPage(world: shipped) { _, scene in
            #expect(await scene.delegate.enterDemo())
            let root = try #require(scene.root)
            try #require(await eventually { root.router.home != nil })
            let menu = try #require(root.router.homeCoordinatorForTesting?.makeMenu() as? MenuDrawerViewController)
            @MainActor func check(_ name: String) async throws {
                try await Task.sleep(for: .seconds(2))
                scene.window.layoutIfNeeded()
                let texts = descendants(scene.window).filter { !$0.isHidden }.compactMap { ($0 as? UILabel)?.text ?? $0.accessibilityLabel }
                #expect(texts.count > 2, "\(name) is empty")
                for text in texts where Self.saysError(text) { Issue.record("\(name): \(text)") }
                root.router.navigation.popToRootViewController(animated: false)
            }
            for (index, name) in rows(of: menu).enumerated() {
                menu.tableView(menu.tableView, didSelectRowAt: IndexPath(row: index, section: 0))
                try await check(name)
            }
            menu.onSelect?(.settings)
            try await check("Settings")
        }
    }

    private nonisolated static func saysError(_ text: String) -> Bool {
        let text = text.replacingOccurrences(of: "\u{2019}", with: "'").lowercased()
        return ["couldn't", "can't be read", "isn't answering", "didn't answer", "not connected", "isn't available", "is unavailable",
                "went wrong", "refresh failed", "try again"].contains { text.contains($0) }
    }

    @Test func theErrorScanKnowsAnErrorFromAnOrdinarySentence() {
        #expect(Self.saysError("Studio isn’t answering") && Self.saysError("Its list couldn't be read."))
        #expect(!Self.saysError("Two hotels fit. One question about the train is open."))
    }

    // MARK: Helpers

    /// What a person does in a demo that the app would keep: words that
    /// weren't sent, a message that waits, and another look.
    private func leaveTraces() async throws {
        PairedComputerList.save([PairedComputer(peerPublicKeyHex: DemoTestWorld.key, name: "Studio")])
        let drafts = UnsentDraftStore.shared
        drafts.setText("draft", for: .init(computer: DemoTestWorld.key, place: .chat, id: "session"))
        await drafts.settledForTesting()
        let outbox = AppStores.current.outbox
        let id = OutboxDriver.newID()
        let stored = await outbox.send(.init(id: id, to: .room(
            room: .init(computer: DemoTestWorld.key, room: "an-unavailable-room"), urgent: false, answers: nil),
            text: "post that waits", files: [], written: Int64(Date().timeIntervalSince1970 * 1000)), from: .init())
        #expect(stored == .done(id: id))
        try #require(outbox.message(id) != nil)
        AppearancePreference.shared.select(.dark)
        AccountEmailStore().save("demo@example.com")
        try DeviceTokenStore().store("token")
    }

    private func rows(of menu: MenuDrawerViewController) -> [String] {
        menu.loadViewIfNeeded()
        return (0 ..< menu.tableView(menu.tableView, numberOfRowsInSection: 0)).map { row in
            let cell = menu.tableView(menu.tableView, cellForRowAt: IndexPath(row: row, section: 0))
            return (cell.contentConfiguration as? UIListContentConfiguration)?.text ?? ""
        }
    }

    private func descendants(_ view: UIView) -> [UIView] { view.subviews.flatMap { [$0] + descendants($0) } }

    /// What the app's own stores hold.
    private struct Snapshot {
        let files: [URL: Data]
        let settings: NSDictionary
        let shared: NSDictionary
        let keychainIsEmpty: Bool

        @MainActor init(_ stores: AppStores) throws {
            let paths = [stores.places.support, stores.places.caches, stores.places.group()].compactMap(\.self).flatMap { folder in
                FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey])?.compactMap { $0 as? URL }
                    .filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true }
                    // The app's own log opens on a queue of its own, on a slow computer only once the demo is there.
                    .filter { $0.deletingLastPathComponent().lastPathComponent != "Logs" } ?? []
            }
            files = try Dictionary(uniqueKeysWithValues: paths.map { ($0, try Data(contentsOf: $0)) })
            settings = NSDictionary(dictionary: stores.settings.dictionaryRepresentation())
            shared = NSDictionary(dictionary: stores.groupSettings?.dictionaryRepresentation() ?? [:])
            keychainIsEmpty = stores.keychain.calls.copyAccounts([:]).status == errSecItemNotFound
        }

        /// What differs, by name only, so that a failure says where to look.
        func changes(to later: Snapshot) -> [String] {
            func keys(_ old: NSDictionary, _ new: NSDictionary, _ kind: String) -> [String] {
                Set(old.allKeys + new.allKeys as? [String] ?? []).filter { !((old[$0] as AnyObject).isEqual(new[$0] as AnyObject)) }.map { "\(kind) \($0)" }
            }
            let changed = Set(files.keys).union(later.files.keys).filter { files[$0] != later.files[$0] }
            return changed.map { "file \($0.lastPathComponent)" } + keys(settings, later.settings, "setting") + keys(shared, later.shared, "shared setting")
                + (keychainIsEmpty == later.keychainIsEmpty ? [] : ["keychain"])
        }
    }

    @MainActor
    private struct Scene {
        let delegate: AlfonsoSceneDelegate
        let report: PushRegistrationReport
        let window: AppWindow

        var root: RootViewController? { window.rootViewController as? RootViewController }

        func control(_ label: String) -> UIControl? {
            window.layoutIfNeeded()
            func find(in view: UIView) -> UIControl? {
                if let control = view as? UIControl, control.accessibilityLabel == label { return control }
                return view.subviews.lazy.compactMap(find).first
            }
            return find(in: window)
        }

        func tap(_ label: String) throws { try #require(control(label)).sendActions(for: .touchUpInside) }
    }

    private func withFirstPage(
        paired: Bool = false, hasWorld: Bool = true, world: URL? = nil,
        _ body: @MainActor (_ own: AppStores, _ scene: Scene) async throws -> Void
    ) async throws {
        let windowScene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = windowScene.keyWindow
        try await withTemporaryFolder { folder in
            try await withOwnStoresInUse {
                let own = AppStores(temporaryFolder: folder.appendingPathComponent("own", isDirectory: true))
                AppStores.use(own)
                let written = folder.appendingPathComponent("world", isDirectory: true)
                try DemoTestWorld.write(to: written)
                let environment = AppEnvironment(
                    managementClient: FixtureManagementClient(), transportDescription: "test",
                    enrollmentService: FixtureEnrollmentService(), localNetworkWarmer: FixtureLocalNetworkPermissionWarmer(),
                    pairingStateStore: InMemoryPairingStateStore(paired: paired), pushBridge: LiveUpdateBridge())
                let report = PushRegistrationReport()
                let delegate = AlfonsoSceneDelegate(pushReport: report) { _ in nil }
                delegate.demoWorld = hasWorld ? world ?? written : nil
                // A demo that is still open would go on giving its look to every new window.
                defer { delegate.leaveDemo(); delegate.sceneDidDisconnect(windowScene); previous?.makeKey() }
                delegate.connect(to: windowScene, app: PushAppDelegate(environment: environment), arguments: [],
                                 actions: .withoutAccountOrNetwork)
                let scene = Scene(delegate: delegate, report: report, window: try #require(delegate.window as? AppWindow))
                // What the app itself writes while it starts isn't the demo's.
                await environment.queuesHaveStarted()
                if !paired { try #require(await eventually { scene.root?.showsFirstPage == true }) }
                try await body(own, scene)
            }
        }
    }
}

/// Counts requests to the account service on the session its client uses.
private final class AccountRequests: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) private static var urls: [URL] = []
    private static let lock = NSLock()

    static var seen: [URL] { lock.withLock { urls } }
    static func start() {
        lock.withLock { urls = [] }
        URLProtocol.registerClass(AccountRequests.self)
    }
    static func stop() { URLProtocol.unregisterClass(AccountRequests.self) }

    override static func canInit(with request: URLRequest) -> Bool {
        if let url = request.url, url.host()?.hasSuffix("cortexkit.io") == true { lock.withLock { urls.append(url) } }
        return false
    }
}

/// The smallest world with a page to open: one computer, one Fonso, no rooms.
enum DemoTestWorld {
    static let key = String(repeating: "5d", count: 32)

    private static let bodies = [
        "identity": #"{"result": {"agents": [{"agentId": "agent_juniper", "displayName": "Juniper", "labels": [], "role": "head", "tag": "travel"}]}}"#,
        "status": """
        {"result": {"agents": [{"activity": "idle", "activityAtMs": 900000, "agentId": "agent_juniper", "latestActivityMs": 900000,
         "pendingAskCount": 0, "unreadNoticeCount": 0}]}}
        """,
        "asks": #"{"result": []}"#,
        "cards": #"{"result": {"records": [], "revision": "1"}}"#,
        "rooms": #"{"result": {"rooms": []}}"#,
    ]

    static func write(to folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (name, body) in bodies { try Data(body.utf8).write(to: folder.appendingPathComponent("\(name).json")) }
        try Data("""
        {"mark": "alfonso-demo-world-v1", "format": 3, "starts_at": 1000000, "still_at": 0, "delay": 0,
         "clock": "now", "moments": ["activityAtMs", "latestActivityMs"], "names": {}, "instead": {}, "posts": [],
         "computers": [{"id": "studio", "key": "\(key)", "name": "Studio", "box": "00"}],
         "lists": {}, "changes": [],
         "steps": [{"at": 0, "computer": "studio", "reachable": true, "answers": {
           "agent.fleet_identity": "identity.json", "fleet.status": "status.json",
           "ask.list_pending_for_user": "asks.json", "consent.list_pending": "cards.json",
           "rooms.list_for_user": "rooms.json"}}]}
        """.utf8).write(to: folder.appendingPathComponent("index.json"))
    }
}
