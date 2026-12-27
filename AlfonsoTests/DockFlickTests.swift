import Testing
import SwiftUI
import UIKit
@testable import Alfonso

/// Where a flick on the creature strip comes to rest. A flick carries the
/// strip as far as any scroll view would carry it, and the snap stops it on
/// the last avatar it reached. Positions are in slots: 0 is the first
/// avatar's centre.
struct DockRestingIndexTests {
    @Test func aFlickStopsOnTheLastAvatarItsMomentumReaches() {
        // Momentum alone would leave the lens 0.9 of a slot past avatar 12:
        // it stops on 12, a little early, and is never pulled on to 13.
        #expect(AlfonsoDockView.restingIndex(current: 4, projected: 12.9, velocity: 2, count: 30) == 12)
        #expect(AlfonsoDockView.restingIndex(current: 12, projected: 4.1, velocity: -2, count: 30) == 5)
    }

    @Test func aGentleFlickStillMovesOneAvatar() {
        #expect(AlfonsoDockView.restingIndex(current: 4, projected: 4.6, velocity: 0.5, count: 30) == 5)
        #expect(AlfonsoDockView.restingIndex(current: 4, projected: 3.4, velocity: -0.5, count: 30) == 3)
    }

    @Test func aDragLetGoWithoutAFlickSettlesOnTheNearestAvatar() {
        #expect(AlfonsoDockView.restingIndex(current: 4.4, projected: 4.4, velocity: 0.1, count: 30) == 4)
        #expect(AlfonsoDockView.restingIndex(current: 4.6, projected: 4.6, velocity: -0.1, count: 30) == 5)
    }

    @Test func theStripNeverRestsPastEitherEnd() {
        #expect(AlfonsoDockView.restingIndex(current: 28, projected: 45, velocity: 5, count: 30) == 29)
        #expect(AlfonsoDockView.restingIndex(current: 29, projected: 29.2, velocity: 1, count: 30) == 29)
        #expect(AlfonsoDockView.restingIndex(current: 1, projected: -12, velocity: -5, count: 30) == 0)
        #expect(AlfonsoDockView.restingIndex(current: 0, projected: 0, velocity: 0, count: 0) == 0)
    }

    /// The momentum is the system's normal scroll deceleration. The fast rate
    /// the strip had before carried a flick about a fifth as far.
    @Test func aFlickDeceleratesLikeAnyScrollView() {
        #expect(AlfonsoDockView.decelerationRate == .normal)
    }
}

/// The chat of the agent the strip rests on is built only after the strip has
/// rested a moment, and its message bar stays off while the board shows, so a
/// flick right after a settle is never held up or swallowed.
@MainActor
struct HomeChatMountTests: TenYieldTestScheduling {
    @MainActor
    final class Pages: HomePageProviding {
        var boardsBuilt: [String] = []
        var chatsBuilt: [String] = []
        var detailsBuilt: [String] = []
        var chats: [String: Page] = [:]
        /// Whether a chat built from here has yet to draw what it holds.
        var chatsStartUnpainted = false

        func boardController(for agentID: String) -> UIViewController {
            boardsBuilt.append(agentID)
            return UIViewController()
        }

        func detailsController(for agentID: String) -> UIViewController {
            detailsBuilt.append(agentID)
            return UIViewController()
        }

        func chatController(for agentID: String) -> UIViewController {
            chatsBuilt.append(agentID)
            let page = Page()
            page.hasFirstPaint = !chatsStartUnpainted
            chats[agentID] = page
            return page
        }
    }

    final class Page: UIViewController, HomeChatPage {
        var isInView = true { didSet { inViewTellings += 1 } }
        /// How many times the home screen told the page whether it shows.
        var inViewTellings = 0
        var paintsFirstPageGradually = false
        var hasFirstPaint = true
        private var paintActions: [() -> Void] = []

        func whenFirstPainted(_ action: @escaping () -> Void) {
            if hasFirstPaint { action() } else { paintActions.append(action) }
        }

        /// Draws what the page holds, as a chat does once it has read its
        /// saved copy and drawn its rows.
        func paint() {
            hasFirstPaint = true
            let actions = paintActions
            paintActions = []
            for action in actions { action() }
        }
    }

    /// Holds every rest-delay wait until the test ends it.
    @MainActor
    final class Rest {
        private var waiters: [CheckedContinuation<Void, Never>] = []
        var waiting: Int { waiters.count }

        func sleep(_ duration: Duration) async {
            await withCheckedContinuation { waiters.append($0) }
        }

        func end() {
            let ended = waiters
            waiters = []
            for waiter in ended { waiter.resume() }
        }
    }

    /// A home screen over agents A, B and C, resting on A.
    private func makeHome() -> (HomeViewController, Pages, Rest) {
        let pages = Pages()
        let rest = Rest()
        let home = HomeViewController(pageProvider: pages)
        home.restSleep = { await rest.sleep($0) }
        home.loadViewIfNeeded()
        home.view.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        home.view.layoutIfNeeded()
        let items = ["a", "b", "c"].map {
            DockItem(agentID: $0, displayName: $0.uppercased(), avatar: nil,
                     waitingCount: 0, isBlocking: false)
        }
        home.setFleet(items, focusedID: "a", mainAgentID: "a")
        return (home, pages, rest)
    }

    private func makeRestedHome() async -> (HomeViewController, Pages, Rest) {
        let home = makeHome()
        await drain()
        home.2.end()
        await drain()
        return home
    }

    private func settle(_ home: HomeViewController, on index: Int) {
        home.dock.focus(index: index, animated: false, notify: true)
        home.dockDidSettle(home.dock)
    }

    @Test func aSettledStripBuildsTheChatOnlyAfterResting() async {
        let (home, pages, rest) = makeHome()
        #expect(pages.boardsBuilt == ["a"], "the first board must mount at once")
        #expect(pages.chatsBuilt.isEmpty && pages.detailsBuilt.isEmpty, "hidden companions stalled the first fleet")
        await drain()
        #expect(rest.waiting == 1)
        rest.end()
        await drain()
        #expect(pages.chatsBuilt == ["a"] && pages.detailsBuilt == ["a"], "the first rest did not mount both companions")

        settle(home, on: 1)
        await drain()
        #expect(pages.chatsBuilt == ["a"], "the chat was built the moment the strip settled")
        #expect(rest.waiting == 1)

        rest.end()
        await drain()
        #expect(pages.chatsBuilt == ["a", "b"])
    }

    @Test func aRestoredChatMountsImmediatelyBeforeTheFirstRest() throws {
        let (home, pages, rest) = makeHome()
        defer { rest.end() }
        home.restoreSelection(HomeShellSelection(agentID: "a", section: .alfonsos, pane: .chat))
        #expect(pages.chatsBuilt == ["a"])
        #expect(try #require(pages.chats["a"]).isInView)
        #expect(pages.detailsBuilt.isEmpty)
    }

    @Test func restoredDetailsMountImmediatelyBeforeTheFirstRest() {
        let (home, pages, rest) = makeHome()
        defer { rest.end() }
        home.restoreSelection(HomeShellSelection(agentID: "a", section: .alfonsos, pane: .details))
        #expect(pages.detailsBuilt == ["a"])
        #expect(home.selection.pane == .details)
        #expect(pages.chatsBuilt.isEmpty)
    }

    @Test func aChatOpenedDirectlyDoesNotWaitForTheFirstRest() throws {
        let (home, pages, rest) = makeHome()
        defer { rest.end() }
        _ = home.openChat("b")
        #expect(pages.chatsBuilt == ["b"])
        #expect(try #require(pages.chats["b"]).isInView)
    }

    /// The agent list, which arrives every few seconds, doesn't build the chat
    /// of an agent the strip has moved to: that chat too waits for the strip
    /// to rest. A chat the list built during a scrub made the dock stutter.
    @Test func theAgentListLeavesTheChatToTheStripsRest() async {
        let (home, pages, rest) = await makeRestedHome()
        home.dock.focus(index: 1, animated: false, notify: true)
        let items = ["a", "b", "c"].map {
            DockItem(agentID: $0, displayName: $0.uppercased(), avatar: nil,
                     waitingCount: 0, isBlocking: false)
        }
        home.setFleet(items, focusedID: home.focusedAgentID, mainAgentID: "a")
        await drain()
        #expect(pages.chatsBuilt == ["a"], "the agent list built the chat of an agent the strip was passing")

        rest.end()
        await drain()
        #expect(pages.chatsBuilt == ["a", "b"])
    }

    @Test func draggingTheStripAgainCancelsTheWaitingChat() async {
        let (home, pages, rest) = await makeRestedHome()
        settle(home, on: 1)
        await drain()
        home.dockWillBeginDragging(home.dock)
        rest.end()
        await drain()
        #expect(pages.chatsBuilt == ["a"], "the chat of an agent the reader flicked past was built")
    }

    /// A chat built beside the board measures its rows a few at a time, so
    /// the build never holds a frame the reader may be flicking the dock in.
    @Test func aChatBuiltBesideTheBoardMeasuresGradually() async throws {
        let (home, pages, rest) = makeHome()
        settle(home, on: 1)
        await drain()
        rest.end()
        await drain()
        #expect(try #require(pages.chats["b"]).paintsFirstPageGradually,
                "a chat built beside the board measured all its rows at once")
    }

    @Test func swipingTowardTheChatBuildsItAtOnce() async {
        let (home, pages, rest) = makeHome()
        defer { rest.end() }
        settle(home, on: 2)
        await drain()
        home.scrollViewWillBeginDragging(home.pager)
        #expect(pages.chatsBuilt == ["c"])
        #expect(pages.detailsBuilt == ["c"])
    }

    /// With the chat page showing, the chat replacing it waits under the one
    /// it replaces until it has drawn what it holds: added on top at once, it
    /// showed no rows for two or three frames between the two agents.
    @Test func aShowingChatStaysUntilItsReplacementHasDrawn() async throws {
        let (home, pages, rest) = await makeRestedHome()
        let first = try #require(pages.chats["a"])
        home.pager.contentOffset = CGPoint(x: home.pager.bounds.width, y: 0)
        pages.chatsStartUnpainted = true
        settle(home, on: 1)
        await drain()
        rest.end()
        await drain()
        let next = try #require(pages.chats["b"])
        #expect(next.parent === home)
        #expect(first.view.superview === home.pager, "the replaced chat left before the new one drew")
        let order = home.pager.subviews
        #expect(try #require(order.firstIndex(of: next.view)) < (try #require(order.firstIndex(of: first.view))),
                "the new chat was put over the one it replaces")
        #expect(!first.view.isUserInteractionEnabled, "the replaced chat still took taps")

        next.paint()
        #expect(first.view.superview == nil, "the replaced chat stayed after the new one drew")
        #expect(first.parent == nil)
        #expect(first.view.isUserInteractionEnabled, "a cached chat came back unable to take taps")
    }

    /// A replacement that doesn't draw within the limit takes the page anyway.
    @Test func aReplacementThatDoesntDrawTakesThePageAfterTheLimit() async throws {
        let (home, pages, rest) = await makeRestedHome()
        let limit = Rest()
        home.chatReplacementSleep = { await limit.sleep($0) }
        let first = try #require(pages.chats["a"])
        home.pager.contentOffset = CGPoint(x: home.pager.bounds.width, y: 0)
        pages.chatsStartUnpainted = true
        settle(home, on: 1)
        await drain()
        rest.end()
        await drain()
        #expect(first.view.superview === home.pager)
        #expect(limit.waiting == 1)
        limit.end()
        await drain()
        #expect(first.view.superview == nil, "the replaced chat outstayed the limit")
    }

    /// With the board showing, the chat built beside it replaces the old one
    /// at once: nobody sees either.
    @Test func aChatBuiltBesideTheBoardReplacesTheOldOneAtOnce() async throws {
        let (home, pages, rest) = await makeRestedHome()
        let first = try #require(pages.chats["a"])
        pages.chatsStartUnpainted = true
        settle(home, on: 1)
        await drain()
        rest.end()
        await drain()
        #expect(pages.chats["b"]?.parent === home)
        #expect(first.view.superview == nil)
    }

    /// A chat page waiting beside the board is out of view, and in view only
    /// while the pager shows some of it.
    @Test func theChatPageIsInViewOnlyWhileItShows() async throws {
        let (home, pages, _) = await makeRestedHome()
        let page = try #require(pages.chats["a"])
        #expect(!page.isInView, "a chat page waiting beside the board counted as in view")

        home.pager.contentOffset = CGPoint(x: 40, y: 0)
        #expect(page.isInView, "the chat page stayed out of view as it came in")

        home.pager.contentOffset = .zero
        #expect(!page.isInView, "the chat page stayed in view with the board back")
    }

    /// Each telling lays out the chat's message bar, so a pager scroll that
    /// keeps the chat page in view tells it nothing more.
    @Test func scrollFramesTellTheChatPageOnlyWhenItsViewChanges() async throws {
        let (home, pages, _) = await makeRestedHome()
        let page = try #require(pages.chats["a"])
        home.pager.contentOffset = CGPoint(x: 40, y: 0)
        page.inViewTellings = 0
        for x in stride(from: 60, through: 400, by: 20) {
            home.pager.contentOffset = CGPoint(x: CGFloat(x), y: 0)
        }
        #expect(page.inViewTellings == 0, "scroll frames told the chat page it shows \(page.inViewTellings) times")
        home.pager.contentOffset = .zero
        #expect(page.inViewTellings == 1)
        #expect(!page.isInView)
    }
}

/// Neighbours prepare their rows when the strip rests, without mounting
/// controllers or reading a board the reader can't see.
@MainActor
struct BoardPreparationTests {
    @Test func boardsPrepareNearestTheRestingAgentFirst() {
        let order = ["a", "b", "c", "d", "e", "f", "g"]
        #expect(HomeViewController.nearbyBoardIDs(order: order, around: "c") == ["b", "d", "a", "e"])
        #expect(HomeViewController.nearbyBoardIDs(order: order, around: "a") == ["b", "c", "d", "e"])
        #expect(HomeViewController.nearbyBoardIDs(order: order, around: "absent").isEmpty)
    }

    @Test func aPreparedBoardOnlyMountsWhenItsAgentIsFocused() async throws {
        let pages = PolledPages()
        let rest = HomeChatMountTests.Rest()
        let home = HomeViewController(pageProvider: pages)
        home.boardPreparationSleep = { await rest.sleep($0) }
        let window = try show(home)
        defer { window.isHidden = true }
        let agents = ["a", "b", "c"]
        setFleet(agents, in: home)
        try #require(await WatchTestSupport.eventually { rest.waiting > 0 })
        #expect(Set(pages.boards.keys) == ["a"])
        #expect(pages.preparations.isEmpty, "a board prepared before the strip rested")
        rest.end()
        try #require(await WatchTestSupport.eventually { pages.preparations["c"]?.ready != nil })
        #expect(Set(pages.boards.keys) == ["a"], "preparing rows mounted an unseen controller")
        let ready = pages.preparations["c"]?.ready?.rows.map(\.id)
        home.dock.focus(index: 2, animated: false, notify: true)
        let c = try #require(pages.boards["c"])
        try #require(await WatchTestSupport.eventually { !c.rowIDs.isEmpty })
        #expect(c.view.superview === home.pager && c.parent === home)
        #expect(c.rowIDs == ready)
        #expect(c.measurements == 0, "mounting ignored the prepared rows")
    }

    @Test func preparedBoardsStartNoReadsUntilShown() async throws {
        let pages = PolledPages()
        let rest = HomeChatMountTests.Rest()
        let home = HomeViewController(pageProvider: pages)
        home.boardPreparationSleep = { await rest.sleep($0) }
        let window = try show(home)
        defer { window.isHidden = true }
        let agents = ["a", "b", "c", "d"]
        setFleet(agents, in: home)
        try #require(await WatchTestSupport.eventually { rest.waiting > 0 })
        try #require(await WatchTestSupport.eventually { await pages.client.boardReads.contains("a") },
                     "the visible board must be able to read")
        rest.end()
        try #require(await WatchTestSupport.eventually { pages.preparations["d"]?.ready != nil })
        #expect(Set(pages.sources.keys) == Set(agents))
        #expect(await pages.client.boardReads.allSatisfy { $0 == "a" }, "preparing rows started a board read")
        home.dock.focus(index: 3, animated: false, notify: true)
        #expect(await WatchTestSupport.eventually { await pages.client.boardReads.contains("d") },
                "the prepared board did not read when it was shown")
        #expect(await pages.client.boardReads.allSatisfy { $0 == "a" || $0 == "d" })
    }

    private func show(_ home: HomeViewController) throws -> UIWindow {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        window.rootViewController = home
        window.makeKeyAndVisible()
        home.view.layoutIfNeeded()
        return window
    }

    private func setFleet(_ agents: [String], in home: HomeViewController) {
        home.setFleet(agents.map {
            DockItem(agentID: $0, displayName: $0.uppercased(), avatar: nil, waitingCount: 0, isBlocking: false)
        }, focusedID: agents[0], mainAgentID: agents[0])
    }
}

/// Real agent pages over one computer that counts board reads by session.
@MainActor
private final class PolledPages: HomePageProviding {
    let client = BoardReadCounter()
    let defaults = UserDefaults(suiteName: "board-warm-\(UUID())")!
    var sources: [String: AgentPageSource] = [:]
    var preparations: [String: AgentBoardPreparation] = [:]
    private(set) var boards: [String: AgentBoardPageController] = [:]

    private func source(_ agentID: String) -> AgentPageSource {
        if let held = sources[agentID] { return held }
        let row = try! JSONDecoder().decode(AgentFleetRow.self, from: Data("""
            {"agentId": "\(agentID)", "displayName": "\(agentID)",
             "residence": {"harness": "opencode", "state": "active", "session": "\(agentID)"}}
            """.utf8))
        let source = AgentPageSource(row: row, client: client)
        sources[agentID] = source
        return source
    }

    func prepareBoards(near agentIDs: [String], rowWidth: CGFloat, category: UIContentSizeCategory) {
        for id in agentIDs {
            let prep = AgentBoardPreparation()
            preparations[id] = prep
            let input = source(id).boardInput(width: rowWidth, category: category, defaults: defaults)
            _ = prep.prepare(input, now: Date())
        }
    }

    func boardController(for agentID: String) -> UIViewController {
        if let held = boards[agentID] { return held }
        let page = AgentBoardPageController(source: source(agentID), preparation: preparations[agentID] ?? .init(),
                                            defaults: defaults, openAsk: { _ in }, openConsent: { _ in })
        boards[agentID] = page
        return page
    }

    func chatController(for agentID: String) -> UIViewController { UIViewController() }
}

private actor BoardReadCounter: ManagementClient {
    private(set) var boardReads: [String] = []

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        if method == FedOperation.boardState.rawValue {
            boardReads.append(params["agentId"] as? String ?? "")
            // Keep the initial prepared rows in place until the test has seen them.
            try await Task.sleep(for: .seconds(30))
        }
        throw ManagementCallError(message: "not served by this fixture: \(method)")
    }
}

/// Which agent the strip focuses while it moves. Under a dragging finger, and
/// while a flick's momentum carries the strip, the agent under the lens
/// becomes the focus as the lens passes over it, so the page shows each
/// agent's name, creature and status on the way. A strip moved by code, as a
/// tap on an avatar moves it, focuses only the agent it moves to.
@MainActor
struct DockScrubFocusTests {
    @Test func theAgentUnderTheLensIsTheNearestOneOnTheStrip() {
        #expect(AlfonsoDockView.agentUnderLens(slotPosition: 2.4, count: 10) == 2)
        #expect(AlfonsoDockView.agentUnderLens(slotPosition: 2.6, count: 10) == 3)
        // Past either end, the first or last agent stays under the lens.
        #expect(AlfonsoDockView.agentUnderLens(slotPosition: -0.7, count: 10) == 0)
        #expect(AlfonsoDockView.agentUnderLens(slotPosition: 30.2, count: 10) == 9)
    }

    /// Whether a finger is down, and whether momentum carries the strip, are
    /// UIKit's own scroll states, which no test can drive, so this reads the
    /// source: every scroll frame asks for the agent under the lens, and that
    /// goes ahead only under a tracking, dragging finger or during momentum.
    @Test func everyScrollFrameFocusesUnderTheLensWhileAFingerOrAFlickMovesIt() throws {
        // First check the scan itself on planted sources: a call that is only
        // in a comment doesn't count, and a rule that leaves out the finger or
        // the momentum doesn't pass.
        let commented = """
            func scrollViewDidScroll(_ scrollView: UIScrollView) {
                // focusUnderLens()
            }
            """
        #expect(code(of: "func scrollViewDidScroll(", in: commented)?.contains("focusUnderLens()") == false)
        let rule = """
            private func focusUnderLens() {
                let fingerOrMomentum = (scrollView.isTracking && scrollView.isDragging) || scrollView.isDecelerating
                guard fingerOrMomentum else { return }
            }
            """
        #expect(Self.followsFingerAndMomentum(code(of: "private func focusUnderLens()", in: rule)))
        #expect(!Self.followsFingerAndMomentum(code(
            of: "private func focusUnderLens()",
            in: rule.replacingOccurrences(of: " || scrollView.isDecelerating", with: ""))),
                "the check passes a rule that leaves out the momentum")
        #expect(!Self.followsFingerAndMomentum(code(
            of: "private func focusUnderLens()",
            in: rule.replacingOccurrences(of: "(scrollView.isTracking && scrollView.isDragging) || ", with: ""))),
                "the check passes a rule that leaves out the finger")

        let source = try dockSource()
        let didScroll = try #require(code(of: "func scrollViewDidScroll(", in: source))
        #expect(didScroll.contains("focusUnderLens()"),
                "a scroll frame no longer focuses the agent under the lens")
        #expect(Self.followsFingerAndMomentum(code(of: "private func focusUnderLens()", in: source)), """
            the focus doesn't follow the lens both under a finger and during a flick's momentum, \
            or it follows a strip moved by code
            """)
    }

    /// A release sets only where the strip stops. Focusing the resting agent
    /// at the release, as the strip did before flicks followed the lens, would
    /// jump the page there and then back to each agent the momentum passes.
    /// The momentum's end focuses the agent under the lens before the strip
    /// reports its rest, so heavy work is built for the agent it stopped on.
    @Test func aReleaseLeavesTheFocusToTheLensUntilTheStripRests() throws {
        let jumping = """
            func scrollViewWillEndDragging(_ scrollView: UIScrollView) {
                delegate?.dock(self, didFocus: items[index].agentID)
            }
            """
        #expect(code(of: "func scrollViewWillEndDragging(", in: jumping)?.contains("didFocus") == true,
                "the check misses a release that focuses the resting agent")

        let source = try dockSource()
        let release = try #require(code(of: "func scrollViewWillEndDragging(", in: source))
        #expect(!release.contains("didFocus") && !release.contains("focusAgentUnderLens"),
                "a release focuses where the strip will rest before the momentum gets there")
        let rest = try #require(code(of: "func scrollViewDidEndDecelerating(", in: source))
        let focuses = try #require(rest.range(of: "focusAgentUnderLens()"),
                                   "the momentum's end doesn't make sure the resting agent is focused")
        let settles = try #require(rest.range(of: "dockDidSettle"))
        #expect(focuses.lowerBound < settles.lowerBound,
                "the strip reports its rest before focusing the agent it rests on")
    }

    /// A strip moved by code, as a tap on an avatar moves it, scrolls with an
    /// animation that isn't momentum, so the page goes straight to the tapped
    /// agent without the ones between. Driven for real: an animated focus
    /// across seven avatars reports exactly one agent.
    @Test func aStripMovedByCodeFocusesOnlyWhereItGoes() async throws {
        let scene = try #require(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = scene.screen.bounds
        let dock = AlfonsoDockView(frame: CGRect(x: 0, y: 0, width: window.bounds.width, height: 120))
        window.addSubview(dock)
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        let recorder = FocusRecorder()
        dock.delegate = recorder
        let items = (0..<10).map {
            DockItem(agentID: "agent\($0)", displayName: "Agent \($0)", avatar: nil,
                     waitingCount: 0, isBlocking: false)
        }
        dock.setItems(items, focusedID: "agent0")
        dock.layoutIfNeeded()
        recorder.focused = []

        dock.focus(index: 7, animated: true, notify: true)
        var settled = false
        for _ in 0..<200 where !settled {
            try await Task.sleep(for: .milliseconds(10))
            settled = recorder.settles > 0
        }
        #expect(settled, "setup: the animated focus never finished")
        #expect(recorder.focused == ["agent7"], "a tap's scroll focused the agents on the way: \(recorder.focused)")
    }

    @MainActor
    private final class FocusRecorder: AlfonsoDockViewDelegate {
        var focused: [String] = []
        var settles = 0
        func dock(_ dock: AlfonsoDockView, didFocus agentID: String) { focused.append(agentID) }
        func dockDidSettle(_ dock: AlfonsoDockView) { settles += 1 }
        func dockWillBeginDragging(_ dock: AlfonsoDockView) {}
        func dockDidRequestMainAlfonso(_ dock: AlfonsoDockView) {}
        func dockDidPullOpen(_ dock: AlfonsoDockView) {}
    }

    /// Whether a focus rule goes ahead under a tracking, dragging finger and
    /// during momentum, and at no other time.
    private static func followsFingerAndMomentum(_ code: String?) -> Bool {
        guard let code else { return false }
        return code.contains("(scrollView.isTracking && scrollView.isDragging) || scrollView.isDecelerating")
            && code.contains("guard fingerOrMomentum else { return }")
    }

    private func dockSource() throws -> String {
        try String(
            contentsOf: URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Alfonso/Home/AlfonsoDockView.swift"),
            encoding: .utf8)
    }

    /// The code of the function whose declaration starts with `signature`, up
    /// to its closing brace at the declaration's indent, without comment lines.
    private func code(of signature: String, in source: String) -> String? {
        guard let start = source.range(of: signature) else { return nil }
        let lineStart = source[..<start.lowerBound].lastIndex(of: "\n")
            .map { source.index(after: $0) } ?? source.startIndex
        let indent = source[lineStart..<start.lowerBound]
        guard let end = source.range(
            of: "\n" + indent + "}", range: start.upperBound..<source.endIndex)
        else { return nil }
        return source[start.upperBound..<end.lowerBound]
            .split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            .joined(separator: "\n")
    }
}
