import Testing
import UIKit
import SubcChatAskSupport
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor
@Suite(.serialized)
struct PadHomeShellTests {
    private final class Pages: HomePageProviding {
        class TrackedPage: UIViewController {
            private(set) var attachedAcrossParents = false
            private(set) var completedMoves: [ObjectIdentifier?] = []

            override func willMove(toParent parent: UIViewController?) {
                if let parent, let previous = self.parent, parent !== previous { attachedAcrossParents = true }
                super.willMove(toParent: parent)
            }

            override func didMove(toParent parent: UIViewController?) {
                super.didMove(toParent: parent)
                completedMoves.append(parent.map(ObjectIdentifier.init))
            }
        }

        final class Board: TrackedPage, HomeBoardPage { var isInView = false }
        final class Chat: TrackedPage, HomeChatPage {
            var isInView = false
            var paintsFirstPageGradually = false
            let composer = UITextField()

            override func viewDidLoad() {
                super.viewDidLoad()
                composer.frame = CGRect(x: 4, y: 4, width: 160, height: 44)
                view.addSubview(composer)
            }
        }

        let boards = ["a": Board(), "b": Board(), "c": Board()]
        let chats = ["a": Chat(), "b": Chat(), "c": Chat()]
        let details = ["a": TrackedPage(), "b": TrackedPage(), "c": TrackedPage()]
        func boardController(for agentID: String) -> UIViewController { boards[agentID]! }
        func chatController(for agentID: String) -> UIViewController { chats[agentID]! }
        func detailsController(for agentID: String) -> UIViewController { details[agentID]! }
    }

    private func dock(_ id: String, _ name: String, waiting: Int = 0, blocking: Bool = false) -> DockItem {
        DockItem(agentID: id, displayName: name, avatar: nil, waitingCount: waiting, isBlocking: blocking)
    }

    private func makeContainer(pages: Pages, onVisibilityChanged: ((Bool) -> Void)? = nil)
        -> HomeShellContainerViewController {
        let items = [dock("a", "Aster"), dock("b", "Birch"), dock("c", "Clover")]
        let attention = AttentionModel()
        let container = HomeShellContainerViewController(
            makePhone: { HomeViewController(pageProvider: pages) },
            makePad: { PadShellViewController(pageProvider: pages, attention: attention, openAsk: { _ in }) },
            configure: { shell, selection in
                shell.onVisibilityChanged = onVisibilityChanged
                shell.makeSectionPage = { _ in UIViewController() }
                shell.setFleet(items, focusedID: selection?.agentID ?? "a", mainAgentID: "a")
                if let selection { shell.restoreSelection(selection) }
            })
        container.traitOverrides.horizontalSizeClass = .regular
        container.view.frame.size = CGSize(width: 1_180, height: 820)
        return container
    }

    private func width(_ sizeClass: UIUserInterfaceSizeClass, on container: HomeShellContainerViewController) {
        container.traitOverrides.horizontalSizeClass = sizeClass
        container.updateShell()
    }

    @Test func sizeClassChoosesPhoneOrPadAndKeepsFocusedAgentAndSection() throws {
        let pages = Pages()
        let container = makeContainer(pages: pages)
        width(.regular, on: container)
        let pad = try #require(container.shell as? PadShellViewController)
        #expect(pad.showsGrid)
        pad.openBoard("b")
        pad.show(.rooms)

        width(.compact, on: container)
        let phone = try #require(container.shell as? HomeViewController)
        #expect(phone.focusedAgentID == "b")
        #expect(phone.section == .rooms)
        phone.openBoard("c")
        phone.show(.computers)

        width(.regular, on: container)
        let resized = try #require(container.shell as? PadShellViewController)
        #expect(resized.focusedAgentID == "c")
        #expect(resized.section == .computers)
        #expect(!resized.showsGrid)
    }

    @Test func compactRoundTripOnlyRestoresGridIfFocusPaneAndSectionAreUnchanged() throws {
        let container = makeContainer(pages: Pages())
        width(.regular, on: container)
        width(.compact, on: container)
        width(.regular, on: container)
        #expect((container.shell as? PadShellViewController)?.showsGrid == true)

        width(.compact, on: container)
        let phone = try #require(container.shell as? HomeViewController)
        _ = phone.openChat("a")
        #expect(phone.selection.pane == .chat)
        width(.regular, on: container)
        let pad = try #require(container.shell as? PadShellViewController)
        #expect(!pad.showsGrid)
        #expect(pad.selection.pane == .chat)
        width(.compact, on: container)
        #expect(container.shell?.selection.pane == .chat)
    }

    @Test func aDeskWithTheComposerFocusedNarrowsToTheSameChatPage() async throws {
        let pages = Pages()
        let container = makeContainer(pages: pages)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = container
        window.makeKeyAndVisible()
        defer { window.rootViewController = nil; window.isHidden = true }
        let pad = try #require(container.shell as? PadShellViewController)
        pad.openBoard("a")
        window.layoutIfNeeded()
        let chat = try #require(pages.chats["a"])
        try #require(await WatchTestSupport.eventually { chat.isInView })
        try #require(chat.composer.becomeFirstResponder())
        try #require(chat.composer.isFirstResponder)

        width(.compact, on: container)
        try #require(await WatchTestSupport.eventually {
            window.layoutIfNeeded()
            container.updateShell()
            return container.shell is HomeViewController
        })
        let phone = try #require(container.shell as? HomeViewController)
        #expect(phone.selection.pane == .chat)
        #expect(chat.parent === phone)
        #expect(!pad.children.contains(chat))

        width(.regular, on: container)
        try #require(await WatchTestSupport.eventually {
            window.layoutIfNeeded()
            container.updateShell()
            return container.shell is PadShellViewController
        })
        let anotherPad = try #require(container.shell as? PadShellViewController)
        #expect(chat.parent === anotherPad)
        #expect(!phone.children.contains(chat))
    }

    @Test func changingAgentFocusDoesNotRecreateTheRoomsSection() throws {
        let pages = Pages()
        let pad = PadShellViewController(pageProvider: pages, attention: AttentionModel(), openAsk: { _ in })
        var roomPages: [UIViewController] = []
        pad.makeSectionPage = { _ in
            let page = UIViewController()
            roomPages.append(page)
            return page
        }
        let a = dock("a", "Aster")
        let b = dock("b", "Birch")
        pad.setFleet([a, b], focusedID: "a", mainAgentID: "a")
        pad.loadViewIfNeeded()
        pad.show(.rooms)
        let shown = try #require(roomPages.first)
        pad.setFleet([b], focusedID: "b", mainAgentID: "b")
        #expect(pad.focusedAgentID == "b")
        #expect(roomPages.count == 1)
        #expect(shown.parent === pad)
    }

    @Test func resizingReleasesPresentedDetailsAndCancelsTheOutgoingPhonesDelayedMounts() async throws {
        let pages = Pages()
        var visibility: [Bool] = []
        let container = makeContainer(pages: pages) { visibility.append($0) }
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = container
        window.makeKeyAndVisible()
        defer { window.rootViewController = nil; window.isHidden = true }

        let pad = try #require(container.shell as? PadShellViewController)
        pad.openBoard("a")
        try #require(await WatchTestSupport.eventually { pages.chats["a"]?.isInView == true })
        pad.presentDetails()
        let details = try #require(pages.details["a"])
        try #require(await WatchTestSupport.eventually { details.parent?.viewIfLoaded?.window != nil })
        let sheet = try #require(details.parent)
        try #require(sheet.presentingViewController != nil)
        pad.dismissDetails(animated: true)
        width(.compact, on: container)
        try #require(await WatchTestSupport.eventually {
            window.layoutIfNeeded()
            container.updateShell()
            return container.shell is HomeViewController
        })
        let phone = try #require(container.shell as? HomeViewController)
        #expect(details.parent === phone)
        #expect(!sheet.children.contains(details))
        // UIKit can report the same parent more than once; distinct
        // parents must still be separated by a completed detachment.
        let transitions = details.completedMoves.enumerated().compactMap { index, parent -> [ObjectIdentifier?]? in
            index == 0 || details.completedMoves[index - 1] != parent ? [parent] : nil
        }.flatMap { $0 }
        #expect(transitions == [ObjectIdentifier(sheet), nil, ObjectIdentifier(phone)])
        #expect(pad.children.allSatisfy { $0 !== pages.boards["a"] && $0 !== pages.chats["a"] })

        var delayedMountStarted = false
        var drawAheadStarted = false
        phone.restSleep = { _ in
            delayedMountStarted = true
            try? await Task.sleep(for: .seconds(600))
        }
        phone.boardPreparationSleep = { _ in
            drawAheadStarted = true
            try? await Task.sleep(for: .seconds(600))
        }
        phone.openBoard("b")
        try #require(await WatchTestSupport.eventually { delayedMountStarted && drawAheadStarted })
        let visibleBeforeSwapping = visibility.count
        width(.regular, on: container)
        try #require(await WatchTestSupport.eventually {
            window.layoutIfNeeded()
            container.updateShell()
            return container.shell is PadShellViewController
        })
        let restored = try #require(container.shell as? PadShellViewController)
        await WatchTestSupport.settle()
        #expect(phone.children.isEmpty)
        #expect(pages.boards["b"]?.parent === restored)
        #expect(pages.chats["b"]?.parent === restored)
        #expect(!visibility.dropFirst(visibleBeforeSwapping).contains(false), "a resize must not stop the home poll")
        let reused = pages.boards.values.map { $0 as Pages.TrackedPage }
            + pages.chats.values.map { $0 as Pages.TrackedPage } + Array(pages.details.values)
        #expect(reused.allSatisfy { !$0.attachedAcrossParents })
    }

    @Test func anEmptyCompactDockDetachesItsPreviousBoardAndChat() throws {
        let pages = Pages()
        let phone = HomeViewController(pageProvider: pages)
        phone.view.frame.size = CGSize(width: 390, height: 844)
        phone.setFleet([dock("a", "Aster")], focusedID: "a", mainAgentID: "a")
        _ = phone.openChat("a")
        let board = try #require(pages.boards["a"])
        let chat = try #require(pages.chats["a"])
        try #require(board.parent === phone && chat.parent === phone && chat.isInView)

        phone.setFleet([], focusedID: nil, mainAgentID: nil)
        #expect(phone.focusedAgentID == nil)
        #expect(board.parent == nil && !board.isInView)
        #expect(chat.parent == nil && !chat.isInView)
    }

    @Test func railUsesTheDockAssemblyWithoutReorderingOrReplacingBadges() throws {
        let rows = try ["a", "b", "c"].map { id in
            try JSONDecoder().decode(AgentFleetRow.self, from: Data("""
                {"agentId":"\(id)","displayName":"\(id)","residence":{"harness":"opencode","state":"active","session":"\(id)"}}
                """.utf8))
        }
        let asks = try JSONDecoder().decode([AskRequest].self, from: Data("""
            [{"requestID":"one","askerSessionID":"b","question":"One?","blocking":true,"askedAt":1700000000000},
             {"requestID":"two","askerSessionID":"c","question":"Two?","blocking":false,"askedAt":1700000000000},
             {"requestID":"three","askerSessionID":"c","question":"Three?","blocking":false,"askedAt":1700000000000}]
            """.utf8))
        let assembly = HomeFleetAssembler.assemble(
            rows: rows, pendingAsks: asks, order: nil, filter: FleetFilter(), face: { _ in nil })
        let pages = Pages()
        let pad = PadShellViewController(pageProvider: pages, attention: AttentionModel(), openAsk: { _ in })
        pad.setFleet(assembly.dockItems, focusedID: "a", mainAgentID: "b")
        #expect(pad.railItems == assembly.dockItems)
        #expect(pad.railItems.first { $0.agentID == "b" }?.isBlocking == true)
        #expect(pad.railItems.first { $0.agentID == "c" }?.waitingCount == 2)
    }

    /// Clover waits with an approval, which isn't in the list of questions.
    @Test func whoeverHasABadgeNeedsYouAndTheSearchGoesByName() {
        let content = gridContent()
        #expect(content.agents(.all).map(\.agentID) == ["b", "a", "c"])
        #expect(content.agents(.needsYou).map(\.agentID) == ["b", "a", "c"])
        #expect(content.agents(.working).map(\.agentID) == ["a"])
        #expect(content.agents(.idle).map(\.agentID) == ["b", "c"])
        #expect(content.agents(.all, query: "  aSTeR ").map(\.agentID) == ["a"])
        #expect(content.agents(.needsYou, query: "Clover").map(\.agentID) == ["c"])
    }

    @Test func asksFoldBelowOneThousandPointsAndOnlyFollowMatchingAgentsWhenFolded() {
        let content = gridContent()
        #expect(!PadGridContent.showsAsksColumn(contentWidth: 999))
        #expect(PadGridContent.showsAsksColumn(contentWidth: 1_000))
        #expect(PadGridContent.cardsWidth(contentWidth: 999) == 999)
        #expect(PadGridContent.cardsWidth(contentWidth: 1_138) == 817)
        #expect(content.asks.map(\.id) == ["ask:blocking", "ask:earlier", "ask:later", "ask:other"])
        #expect(content.foldedAsks(query: "").map(\.id) == ["ask:blocking", "ask:earlier", "ask:later"])
        #expect(content.foldedAsks(query: "aster").map(\.id) == ["ask:earlier", "ask:later"])
    }

    @Test func openingAnAgentFromTheGridMountsItsDeskAndReleasesTheLastAgent() {
        let pages = Pages()
        let pad = PadShellViewController(pageProvider: pages, attention: AttentionModel(), openAsk: { _ in })
        pad.setFleet([dock("a", "Aster"), dock("b", "Birch")], focusedID: "a", mainAgentID: "a")
        pad.loadViewIfNeeded()
        pad.beginAppearanceTransition(true, animated: false)
        pad.endAppearanceTransition()
        #expect(pad.showsGrid)
        #expect(pages.boards["a"]?.parent == nil)
        #expect(pages.chats["a"]?.parent == nil)

        pad.openBoard("b")
        #expect(!pad.showsGrid)
        #expect(pad.focusedAgentID == "b")
        #expect(pages.boards["b"]?.parent === pad)
        #expect(pages.boards["b"]?.isInView == true)
        #expect(pages.chats["b"]?.parent === pad)
        #expect(pages.chats["b"]?.isInView == true)

        pad.openGrid()
        #expect(pages.boards["b"]?.parent == nil)
        #expect(pages.boards["b"]?.isInView == false)
        #expect(pages.chats["b"]?.parent == nil)
        #expect(pages.chats["b"]?.isInView == false)
    }

    private func gridContent() -> PadGridContent {
        func note(_ id: String, at time: Int64, blocking: Bool = false) -> AgentPagePresentation.NeedsYouItem {
            .init(source: .ask(requestID: id), question: "A question", options: [],
                  isBlocking: blocking, isHardToUndo: false, raisedAtMs: time)
        }
        let suite = "PadHomeShellTests-\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let attention = AttentionModel(defaults: defaults)
        attention.order = .oldestFirst
        attention.askGroups = [
            .init(agentID: "a", name: "Aster", items: [note("later", at: 50), note("earlier", at: 20)]),
            .init(agentID: "b", name: "Birch", items: [note("blocking", at: 90, blocking: true)]),
        ]
        attention.otherAsks = [note("other", at: 10)]
        return PadGridContent(
            items: [dock("b", "Birch", waiting: 1, blocking: true),
                    dock("a", "Aster", waiting: 2), dock("c", "Clover", waiting: 1)],
            summaries: ["a": PadAgentSummary(state: .init(text: "Working", tone: .working),
                                             isWorking: true, status: nil)], attention: attention)
    }
}
