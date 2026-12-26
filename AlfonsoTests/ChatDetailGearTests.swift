import Testing
import UIKit
@testable import Alfonso

@MainActor @Suite(.serialized)
struct ChatDetailGearTests {
    @Test func aWidthChangeInvalidatesRowMetricsButAHeightChangeKeepsTheUsualContext() throws {
        let layout = TranscriptExactFlowLayout()
        let frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        let collection = TranscriptCollectionView(frame: frame, collectionViewLayout: layout)
        let width = CGRect(x: 0, y: 0, width: 560, height: frame.height)
        let height = CGRect(x: 0, y: 0, width: frame.width, height: 460)
        let widthContext = try #require(layout.invalidationContext(forBoundsChange: width) as? UICollectionViewFlowLayoutInvalidationContext)
        let heightContext = try #require(layout.invalidationContext(forBoundsChange: height) as? UICollectionViewFlowLayoutInvalidationContext)
        #expect(widthContext.invalidateFlowLayoutDelegateMetrics)
        #expect(!heightContext.invalidateFlowLayoutDelegateMetrics)
        withExtendedLifetime(collection) {}
    }

    @Test func aReadOnlyChatGearEnablesWhenItsAgentArrivesAndStillAnchorsTheImageViewer() async throws {
        let fixture = try ChatDetailGearFixture()
        defer { fixture.tearDown() }
        let directory = AgentCreatureDirectory()
        let screen = fixture.pushReadOnlyChat(directory: directory)
        let gear = try fixture.gear(in: screen.navigationController!.navigationBar)
        #expect(screen.chat.isReadOnly)
        #expect(!gear.isEnabled)
        gear.sendActions(for: .touchUpInside)
        #expect(screen.presentedViewController == nil)

        directory.update([.init(agentID: fixture.agentID, name: "CKIOS", harness: "pi", session: screen.chat.session,
                                 creature: nil)])
        try await ChatDetailSheetFixture.wait("the pushed gear to enable") { gear.isEnabled }
        let geometry = try #require(ConversationNavigationChromeGeometry.captured(by: screen.chat, in: fixture.window))
        let frame = fixture.window.convert(gear.accessibilityFrame, from: nil)
        #expect(geometry.trailingFrame == frame)
        let sheet = try await fixture.tapGear(in: screen)
        #expect(sheet.sheetPresentationController?.selectedDetentIdentifier == .medium)
        #expect(fixture.visibleControl("width.focused", in: sheet) == nil)
    }

    @Test func aPeerThreadDoesNotGetAChatDetailGear() throws {
        let fixture = try ChatDetailGearFixture()
        defer { fixture.tearDown() }
        fixture.pages.peer = PeerThreadPage(route: PeerThreadRoute(computerKey: "fixture", agentID: "ckios", otherAgentID: "alf",
            agentName: "CKIOS", otherName: "ALF"), client: nil, openAgent: {})
        let home = try #require(fixture.container.shell as? HomeViewController)
        home.rebuildChat(for: fixture.agentID)
        fixture.window.layoutIfNeeded()
        #expect(!WindowAccessibilityTree.contains(label: "Chat detail", in: fixture.window))
    }

    @Test func switchingShellWidthDismissesTheDetailAndRemeasuresTheSameChat() async throws {
        let fixture = try ChatDetailGearFixture(sizeClass: .regular)
        defer { fixture.tearDown() }
        let pad = try #require(fixture.container.shell as? PadShellViewController)
        let collection = try #require(fixture.pages.chat.collectionView)
        func rowHeights() -> [CGFloat] {
            guard collection.numberOfSections > 0 else { return [] }
            return (0..<collection.numberOfItems(inSection: 0)).compactMap { item in
                collection.layoutAttributesForItem(at: IndexPath(item: item, section: 0))?.size.height
            }
        }
        try await ChatDetailSheetFixture.wait("the regular-width transcript row") {
            fixture.window.layoutIfNeeded()
            return rowHeights().count >= 5
        }
        let regularWidth = collection.bounds.width
        let regularHeights = rowHeights()
        let detail = try await fixture.tapGear(in: pad)
        if fixture.isPad {
            let popover = try #require(detail.popoverPresentationController)
            let gear = try fixture.gear(in: pad.view)
            #expect(popover.sourceView === gear)
            #expect(popover.arrowDirection == .up)
            #expect(detail.view.convert(detail.view.bounds, to: fixture.window).minY >= gear.convert(gear.bounds, to: fixture.window).maxY)
            #expect(detail.view.bounds.width == 380)
            #expect(fixture.visibleControl("width.comfortable", in: detail)?.isSelected == true)
        } else {
            #expect(detail.sheetPresentationController != nil)
            #expect(fixture.visibleControl("width.focused", in: detail) == nil)
        }

        fixture.window.traitOverrides.horizontalSizeClass = .compact
        try await ChatDetailSheetFixture.wait("the shell swap and dismissal") {
            fixture.window.layoutIfNeeded()
            return fixture.container.shell is HomeViewController && detail.presentingViewController == nil
        }
        let compact = try #require(fixture.container.shell as? HomeViewController)
        #expect(compact.selection.pane == .chat)
        #expect(fixture.pages.chat.parent === compact)
        try await ChatDetailSheetFixture.wait("the compact-width collection to fill the pager and rewrap") {
            compact.view.layoutIfNeeded()
            fixture.pages.chat.view.layoutIfNeeded()
            collection.layoutIfNeeded()
            return abs(collection.bounds.width - compact.pager.bounds.width) < 1
                && zip(rowHeights(), regularHeights).contains { $0 < $1 }
        }
        let compactHeights = rowHeights()
        #expect(compactHeights.count == regularHeights.count)
        #expect(zip(compactHeights, regularHeights).contains { $0 < $1 },
                "Compact \(collection.bounds.width) pt: \(compactHeights); regular \(regularWidth) pt: \(regularHeights)")
        let sheet = try await fixture.tapGear(in: compact)
        #expect(sheet.modalPresentationStyle == .pageSheet)
        #expect(fixture.visibleControl("width.focused", in: sheet) == nil)

        fixture.window.traitOverrides.horizontalSizeClass = .regular
        try await ChatDetailSheetFixture.wait("the restored shell and row measurements") {
            fixture.window.layoutIfNeeded()
            return fixture.container.shell is PadShellViewController && sheet.presentingViewController == nil
                && collection.bounds.width == regularWidth && rowHeights() == regularHeights
        }
        let restored = try #require(fixture.container.shell as? PadShellViewController)
        #expect(restored !== pad && fixture.pages.chat.parent === restored)
        let restoredDetail = try await fixture.tapGear(in: restored)
        #expect((fixture.visibleControl("width.comfortable", in: restoredDetail) != nil) == fixture.isPad)
    }

    @Test func iPadWidthPicksLimitTheColumnAndRemeasureRows() async throws {
        let fixture = try ChatDetailGearFixture(sizeClass: .regular)
        defer { fixture.tearDown() }
        guard fixture.isPad else { return }
        let directory = AgentCreatureDirectory()
        let screen = fixture.pushReadOnlyChat(directory: directory)
        directory.update([.init(agentID: fixture.agentID, name: "CKIOS", harness: "pi", session: screen.chat.session,
                        creature: nil)])
        let sheet = try await fixture.tapGear(in: screen)
        let collection = try #require(screen.chat.collectionView)
        func rowHeights() -> [CGFloat] {
            guard collection.numberOfSections > 0 else { return [] }
            return (0..<collection.numberOfItems(inSection: 0)).compactMap { item in
                collection.layoutAttributesForItem(at: IndexPath(item: item, section: 0))?.size.height
            }
        }
        let focused = try #require(fixture.visibleControl("width.focused", in: sheet))
        let wide = try #require(fixture.visibleControl("width.wide", in: sheet))
        try await fixture.tap(focused)
        let rowMargins = 2 * TranscriptRowView.horizontalPadding
        try await ChatDetailSheetFixture.wait("the Focused column and measured rows") {
            fixture.window.layoutIfNeeded()
            collection.layoutIfNeeded()
            return abs(collection.bounds.width - rowMargins - 560) < 1 && rowHeights().count >= 5
        }
        let focusedHeights = rowHeights()
        try await fixture.tap(wide)
        let expected = min(960, screen.view.safeAreaLayoutGuide.layoutFrame.width - rowMargins)
        try await ChatDetailSheetFixture.wait("the Wide column and newly wrapped row") {
            fixture.window.layoutIfNeeded()
            collection.layoutIfNeeded()
            return abs(collection.bounds.width - rowMargins - expected) < 1
                && zip(rowHeights(), focusedHeights).contains { $0 < $1 }
        }
        let wideHeights = rowHeights()
        #expect(wideHeights.count == focusedHeights.count)
        #expect(zip(wideHeights, focusedHeights).contains { $0 < $1 },
                "Wide: \(wideHeights); Focused: \(focusedHeights)")
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["ALFONSO_CHAT_DETAIL_GEAR_OUTSIDE_TAP"] == "1"))
    func iPadOutsideTapDismissesTheHomePopover() async throws {
        let fixture = try ChatDetailGearFixture(sizeClass: .regular)
        defer { fixture.tearDown() }
        try #require(fixture.isPad)
        let pad = try #require(fixture.container.shell as? PadShellViewController)
        let sheet = try await fixture.tapGear(in: pad)
        try #require(sheet.popoverPresentationController != nil && sheet.presentingViewController != nil)
        print("Waiting for the simulator outside tap on the home Chat detail popover")
        try await ChatDetailSheetFixture.wait("UIKit to dismiss after an outside tap", attempts: 1200) {
            sheet.presentingViewController == nil
        }
        #expect(try fixture.gear(in: pad.view).isEnabled)
    }

    @Test func mountedGearAndChatDetailRenderInLightDarkAndLargestText() async throws {
        let folder = try TestRenders.folder("s08-gear")
        for style in [UIUserInterfaceStyle.light, .dark] {
            for size in [UIContentSizeCategory.large, .accessibilityExtraExtraExtraLarge] {
                let fixture = try ChatDetailGearFixture(sizeClass: UIDevice.current.userInterfaceIdiom == .pad ? .regular : .compact,
                    style: style, textSize: size)
                defer { fixture.tearDown() }
                let shell = try #require(fixture.container.shell)
                try await fixture.offerSearch()
                let collection = try #require(fixture.pages.chat.collectionView)
                try await ChatDetailSheetFixture.wait("the render transcript") {
                    fixture.window.layoutIfNeeded()
                    return collection.visibleCells.count >= 3
                }
                let theme = style == .light ? "light" : "dark"
                let geometry = "\(Int(fixture.window.bounds.width))x\(Int(fixture.window.bounds.height))"
                let stem = "\(geometry)-\(theme)-\(size == .large ? "default" : "axxxl")"
                #expect(UIKitComparison.accessibility(in: fixture.window).contains { $0.accessibilityIdentifier == "chat-detail.gear" })
                try capture("\(stem)-chat", in: fixture.window, folder: folder)
                let sheet = try await fixture.tapGear(in: shell)
                if fixture.isPad && size == .large, let activity = fixture.visibleControl("level.activity", in: sheet) {
                    try await fixture.tap(activity)
                }
                #expect(UIKitComparison.accessibility(in: fixture.window).contains { $0.accessibilityIdentifier == "chat-detail.title" })
                try capture("\(stem)-detail", in: fixture.window, folder: folder)
            }
        }
    }

    private func capture(_ name: String, in window: UIWindow, folder: URL?) throws {
        window.layoutIfNeeded()
        let truncations = UIKitComparison.truncations(in: window)
        #expect(truncations.isEmpty, "\(name): \(truncations.map(\.description))")
        guard let folder else { return }
        let capture = try UIKitComparison.capture(window)
        try capture.png.write(to: folder.appendingPathComponent("\(name).png"), options: .atomic)
        try capture.writeAccessibility(to: folder, named: name)
    }
}

@MainActor
final class ChatDetailGearFixture {
    final class Pages: HomePageProviding {
        let chat: AlfonChatViewController
        var peer: PeerThreadPage?

        init(wiring: ChatLevelWiring, client: any ManagementClient) {
            let session = UUID().uuidString
            chat = AlfonChatViewController(agentLabel: "CKIOS", session: session,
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
                shell.setFleet([DockItem(agentID: agentID, displayName: "CKIOS", avatar: nil, waitingCount: 0, isBlocking: false)],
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
        let screen = ConversationScreenController(label: "CKIOS", session: UUID().uuidString,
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
