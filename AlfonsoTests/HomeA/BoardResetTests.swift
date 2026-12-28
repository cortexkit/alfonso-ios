import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// An agent's board goes back to its top once it has been off screen for
/// three seconds, while it is still off screen, and keeps the reader's place
/// when they come back sooner. Off screen means another agent's board in its
/// place, the chat page over it, or another section shown.
@MainActor
struct BoardResetTests: TenYieldTestScheduling {
    /// Boards built once per agent, each a tall page to scroll.
    @MainActor
    final class Pages: HomePageProviding {
        var boards: [String: UIViewController] = [:]

        func boardController(for agentID: String) -> UIViewController {
            if let board = boards[agentID] { return board }
            let board = UIViewController()
            let scroll = UIScrollView(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
            scroll.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            scroll.contentSize = CGSize(width: 402, height: 4_000)
            board.view.addSubview(scroll)
            boards[agentID] = board
            return board
        }

        func chatController(for agentID: String) -> UIViewController { HomeChatMountTestsHelpers.Page() }
    }

    /// A home screen over agents A, B and C, resting on A's board, with both
    /// of its waits held until the test ends them.
    private func makeHome() -> (HomeViewController, Pages, HomeChatMountTestsHelpers.Rest) {
        let pages = Pages()
        let resets = HomeChatMountTestsHelpers.Rest()
        let chatRest = HomeChatMountTestsHelpers.Rest()
        let home = HomeViewController(pageProvider: pages)
        home.restSleep = { await chatRest.sleep($0) }
        home.boardResetSleep = { await resets.sleep($0) }
        home.loadViewIfNeeded()
        home.view.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        home.view.layoutIfNeeded()
        let items = ["a", "b", "c"].map {
            DockItem(agentID: $0, displayName: $0.uppercased(), avatar: nil,
                     waitingCount: 0, isBlocking: false)
        }
        home.setFleet(items, focusedID: "a", mainAgentID: "a")
        home.view.layoutIfNeeded()
        return (home, pages, resets)
    }

    /// A's board, scrolled well down it.
    private func scrolledBoard(_ pages: Pages) throws -> UIScrollView {
        let board = try #require(pages.boards["a"], "setup: A's board was never built")
        let scroll = try #require(HomeViewController.pageScrollView(in: board.view))
        scroll.contentOffset.y = 900
        return scroll
    }

    private func isAtTop(_ scroll: UIScrollView) -> Bool {
        scroll.contentOffset.y == -scroll.adjustedContentInset.top
    }

    private func focus(_ home: HomeViewController, on index: Int) {
        home.dock.focus(index: index, animated: false, notify: true)
        home.dockDidSettle(home.dock)
    }

    @Test func anotherAgentsBoardInItsPlaceSendsItBackToItsTop() async throws {
        let (home, pages, resets) = makeHome()
        let a = try scrolledBoard(pages)

        focus(home, on: 1)
        await drain()
        #expect(resets.waiting == 1, "no wait started when A's board left the screen")
        #expect(a.contentOffset.y == 900, "A's board moved before its wait ended")

        resets.end()
        await drain()
        #expect(isAtTop(a), "A's board didn't go back to its top: \(a.contentOffset.y)")
    }

    @Test func comingBackBeforeTheWaitEndsKeepsTheReadersPlace() async throws {
        let (home, pages, resets) = makeHome()
        let a = try scrolledBoard(pages)

        focus(home, on: 1)
        await drain()
        focus(home, on: 0)
        await drain()
        resets.end()
        await drain()
        #expect(a.contentOffset.y == 900, "A's board lost its place though the reader came back in time")
    }

    /// Leaving the board again soon after coming back starts a new wait: the
    /// board has been off screen only since it left the second time. Each
    /// wait here is ended on its own, oldest first, as time would end them.
    @Test func leavingAgainWaitsAFullDelayFromTheLastLeave() async throws {
        let pages = Pages()
        let resets = OneAtATime()
        let home = HomeViewController(pageProvider: pages)
        let chatRest = HomeChatMountTestsHelpers.Rest()
        home.restSleep = { await chatRest.sleep($0) }
        home.boardResetSleep = { await resets.sleep($0) }
        home.loadViewIfNeeded()
        home.view.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        home.view.layoutIfNeeded()
        home.setFleet(["a", "b"].map {
            DockItem(agentID: $0, displayName: $0.uppercased(), avatar: nil, waitingCount: 0, isBlocking: false)
        }, focusedID: "a", mainAgentID: "a")
        home.view.layoutIfNeeded()
        let a = try scrolledBoard(pages)

        home.revealChat(animated: false)
        await drain()
        home.pager.setContentOffset(.zero, animated: false)
        await drain()
        home.revealChat(animated: false)
        await drain()
        // The first wait, begun at the first leave, ends: only it has run its
        // full length.
        resets.endOldest()
        await drain()
        #expect(a.contentOffset.y == 900, "the board went back to its top before a full wait since it last left")
        resets.endOldest()
        await drain()
        #expect(isAtTop(a), "the board didn't go back to its top after a full wait since it last left")
    }

    /// Holds each wait until the test ends it, one at a time.
    @MainActor
    final class OneAtATime {
        private var waiters: [CheckedContinuation<Void, Never>] = []

        func sleep(_ duration: Duration) async {
            await withCheckedContinuation { waiters.append($0) }
        }

        func endOldest() {
            guard !waiters.isEmpty else { return }
            waiters.removeFirst().resume()
        }
    }

    @Test func theChatPageOverTheBoardSendsItBackToItsTop() async throws {
        let (home, pages, resets) = makeHome()
        let a = try scrolledBoard(pages)

        home.revealChat(animated: false)
        await drain()
        #expect(resets.waiting == 1, "no wait started when the chat covered A's board")
        resets.end()
        await drain()
        #expect(isAtTop(a), "A's board didn't go back to its top under the chat")
    }

    /// The details page lies left of the board, so resting on it takes the
    /// board off screen as the chat does.
    @Test func theDetailsPageOverTheBoardSendsItBackToItsTop() async throws {
        let (home, pages, resets) = makeHome()
        let a = try scrolledBoard(pages)

        home.pager.setContentOffset(CGPoint(x: -home.pager.bounds.width, y: 0), animated: false)
        await drain()
        #expect(resets.waiting == 1, "no wait started when the details page covered A's board")
        resets.end()
        await drain()
        #expect(isAtTop(a), "A's board didn't go back to its top beside the details page")
    }

    /// Partway to the details page, part of the board still shows.
    @Test func aBoardPartlyOffToTheRightKeepsItsPlace() async throws {
        let (home, pages, resets) = makeHome()
        let a = try scrolledBoard(pages)

        home.pager.setContentOffset(CGPoint(x: -home.pager.bounds.width / 2, y: 0), animated: false)
        await drain()
        #expect(resets.waiting == 0, "a board half on screen started its wait")
        #expect(a.contentOffset.y == 900)
    }

    /// Partway to the chat, part of the board still shows.
    @Test func aBoardPartlyOnScreenKeepsItsPlace() async throws {
        let (home, pages, resets) = makeHome()
        let a = try scrolledBoard(pages)

        home.pager.setContentOffset(CGPoint(x: home.pager.bounds.width / 2, y: 0), animated: false)
        await drain()
        #expect(resets.waiting == 0, "a board half on screen started its wait")
        #expect(a.contentOffset.y == 900)
    }

    @Test func anotherSectionShownSendsTheBoardBackToItsTop() async throws {
        let (home, pages, resets) = makeHome()
        let a = try scrolledBoard(pages)

        home.show(.rooms)
        await drain()
        #expect(resets.waiting == 1, "no wait started when Rooms took the board's place")
        resets.end()
        await drain()
        #expect(isAtTop(a), "A's board didn't go back to its top under another section")
    }

    @Test func comingBackFromAnotherSectionInTimeKeepsTheReadersPlace() async throws {
        let (home, pages, resets) = makeHome()
        let a = try scrolledBoard(pages)

        home.show(.rooms)
        await drain()
        home.show(.alfonsos)
        await drain()
        resets.end()
        await drain()
        #expect(a.contentOffset.y == 900, "A's board lost its place though the reader came back in time")
    }

    @Test func theWaitIsThreeSeconds() {
        #expect(HomeViewController.boardResetDelay == .seconds(3))
    }
}
