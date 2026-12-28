import Testing
import UIKit
@testable import Alfonso

@MainActor
final class ChatDetailGearFixture {
    final class Pages: HomePageProviding {
        let chat: AlfonChatViewController
        var peer: PeerThreadPage?

        init(wiring: ChatLevelWiring, client: any ManagementClient) {
            let session = UUID().uuidString
            chat = AlfonChatViewController(agentLabel: "CORAL", session: session,
                sender: LiveAlfonChatSender(client: client, session: session), client: client, harness: "pi", levelWiring: wiring)
        }

        func boardController(for agentID: String) -> UIViewController {
            let board = UIViewController()
            let title = UILabel()
            title.text = "Harbor preview"
            title.font = .preferredFont(forTextStyle: .headline)
            title.translatesAutoresizingMaskIntoConstraints = false
            board.view.addSubview(title)
            NSLayoutConstraint.activate([
                title.topAnchor.constraint(equalTo: board.view.safeAreaLayoutGuide.topAnchor, constant: 42),
                title.leadingAnchor.constraint(equalTo: board.view.leadingAnchor, constant: 20),
            ])
            return board
        }

        func chatController(for agentID: String) -> UIViewController { peer as UIViewController? ?? chat }
    }

    let agentID = "ckios"
    let window: UIWindow
    let pages: Pages
    let container: HomeShellContainerViewController
    private let profile = UserProfileStore(computers: { [] })
    private let client = ChatListComputer([
        .person("Can you warm up the evening harbor preview? Keep the lighthouse beam readable.", message: 1),
        .passage("I found two good palettes. Amber is warmer; the cooler one keeps a little more detail in the fog.", message: 2),
        .person("Try amber. Keep the labels as clear as they are now, and run the contrast check.", message: 3),
        .passage("The amber preview is ready. The lighthouse still stands out, and all eight labels pass the contrast check.", message: 4),
        .person("Thanks. Keep that version for the review.", message: 5),
        .chat(isWorking: false),
    ])
    private let stores: ChatLevelWiring.Stores
    private let defaults: UserDefaults
    private let defaultsDomain = "ChatDetailGearTests.\(UUID().uuidString)"
    private weak var previous: UIWindow?
    var isPad: Bool { window.traitCollection.userInterfaceIdiom == .pad }

    init(sizeClass: UIUserInterfaceSizeClass = .compact, style: UIUserInterfaceStyle = .light,
         textSize: UIContentSizeCategory = .large) throws {
        let table = try ChatLevelTestSupport.table()
        defaults = try #require(UserDefaults(suiteName: defaultsDomain))
        stores = ChatLevelWiring.Stores(table: table, defaults: defaults)
        let pages = Pages(wiring: ChatLevelWiring(agentID: agentID, profile: profile, stores: stores), client: client)
        self.pages = pages
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        previous = scene.keyWindow
        window = UIWindow(windowScene: scene)
        window.frame = scene.effectiveGeometry.coordinateSpace.bounds
        if sizeClass == .regular && scene.traitCollection.userInterfaceIdiom == .phone {
            window.frame.size = CGSize(width: 820, height: 1180)
        }
        window.overrideUserInterfaceStyle = style
        window.traitOverrides.horizontalSizeClass = sizeClass
        window.traitOverrides.preferredContentSizeCategory = textSize
        let agentID = agentID
        let attention = AttentionModel()
        container = HomeShellContainerViewController(
            makePhone: { HomeViewController(pageProvider: pages) },
            makePad: { PadShellViewController(pageProvider: pages, attention: attention, openAsk: { _ in }) },
            configure: { shell, selection in
                shell.setFleet([DockItem(agentID: agentID, displayName: "CORAL", avatar: nil, waitingCount: 0, isBlocking: false)],
                    focusedID: agentID, mainAgentID: agentID)
                shell.setAttention(count: 0, showsBell: true)
                shell.restoreSelection(selection ?? HomeShellSelection(agentID: agentID, section: .alfonsos, pane: .chat))
            })
        window.rootViewController = container
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
    }

    func pushReadOnlyChat(directory: AgentCreatureDirectory) -> ConversationScreenController {
        let root = UIViewController()
        root.navigationItem.backButtonDisplayMode = .minimal
        let navigation = UINavigationController(rootViewController: root)
        window.rootViewController = navigation
        let screen = ConversationScreenController(label: "CORAL", session: UUID().uuidString,
            sender: ReadOnlyChatSender(), client: client, harness: "pi", readOnly: true,
            levelWiring: ChatLevelWiring(agentID: nil, profile: profile, stores: stores), referenceDirectory: directory)
        navigation.pushViewController(screen, animated: false)
        window.layoutIfNeeded()
        return screen
    }

    func tearDown() {
        window.rootViewController?.dismiss(animated: false)
        window.isHidden = true
        window.rootViewController = nil
        previous?.makeKey()
        defaults.removePersistentDomain(forName: defaultsDomain)
    }

    func offerSearch() async throws {
        let client = MagicContextFakeClient()
        client.script(.sessionDataRead, [.reply(try ChatSearchSamples.reply("session_data.read/token-breakdown-provider.json"))])
        let chat = pages.chat
        await chat.searchAvailability.read(client: client, runner: "pi", harness: "pi", session: chat.session)
        chat.onSearchAvailabilityChanged?()
    }

    func gear(in view: UIView) throws -> UIButton {
        let gear = try #require(chatLevelControls(in: view).first { $0.accessibilityIdentifier == "chat-detail.gear" } as? UIButton)
        #expect(gear.accessibilityLabel == "Chat detail")
        return gear
    }

    func tapGear(in mount: UIViewController) async throws -> ChatDetailSheet {
        let chrome = (mount as? ConversationScreenController)?.navigationController?.navigationBar as UIView? ?? mount.view!
        let gear = try gear(in: chrome)
        #expect(gear.menu == nil && !gear.showsMenuAsPrimaryAction)
        try await tap(gear)
        func presented() -> ChatDetailSheet? {
            (mount.presentedViewController ?? window.rootViewController?.presentedViewController) as? ChatDetailSheet
        }
        try await ChatDetailSheetFixture.wait("the mounted gear's presentation") {
            guard let sheet = presented() else { return false }
            window.layoutIfNeeded()
            return sheet.view.window === window && !sheet.isBeingPresented
        }
        return try #require(presented())
    }

    func tap(_ control: UIControl) async throws {
        try await ChatDetailSheetFixture.wait("a hit on \(control.accessibilityIdentifier ?? "the control")") {
            window.layoutIfNeeded()
            let point = control.convert(CGPoint(x: control.bounds.midX, y: control.bounds.midY), to: window)
            let hit = window.hitTest(point, with: nil)
            return control.isEnabled && (hit === control || hit?.isDescendant(of: control) == true)
        }
        control.sendActions(for: .touchUpInside)
    }

    func visibleControl(_ id: String, in sheet: ChatDetailSheet) -> UIControl? {
        chatLevelControls(in: sheet.view).first { control in
            guard control.accessibilityIdentifier == "chat-detail.\(id)" else { return false }
            var ancestor: UIView? = control
            while let view = ancestor {
                if view.isHidden { return false }
                ancestor = view.superview
            }
            return true
        }
    }
}
