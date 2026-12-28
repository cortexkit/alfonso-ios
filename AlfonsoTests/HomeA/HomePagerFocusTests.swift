import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// A field taking focus on one of the home screen's pages never moves the
/// pager. UIKit scrolls the scroll views around a focused field to bring it
/// into view, and for the pager it worked that scroll out without the pager's
/// left inset (the details page's): focusing the chat's message field moved
/// the pager back toward the board.
@MainActor
@Suite(.serialized)
struct HomePagerFocusTests {
    /// A chat page with a text view where the real message field sits. Like
    /// the real field, it doesn't scroll itself while its text fits, so iOS
    /// keeps its caret in view by scrolling the scroll view around it, the
    /// pager.
    final class FieldPage: UIViewController, HomeChatPage {
        let field = UITextView()
        var isInView = true
        var paintsFirstPageGradually = false

        override func viewDidLoad() {
            super.viewDidLoad()
            field.isScrollEnabled = false
            field.frame = CGRect(x: 106, y: 780, width: 220, height: 36)
            view.addSubview(field)
        }
    }

    @MainActor
    final class Pages: HomePageProviding {
        var chats: [String: FieldPage] = [:]

        func boardController(for agentID: String) -> UIViewController { UIViewController() }

        func chatController(for agentID: String) -> UIViewController {
            let page = chats[agentID] ?? FieldPage()
            chats[agentID] = page
            return page
        }
    }

    @Test(arguments: [31, 52])
    func aLayoutDuringTheDetailsBounceDoesNotMoveThePager(overshoot: Int) throws {
        let pages = Pages()
        let home = HomeViewController(pageProvider: pages)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        window.rootViewController = home
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }
        home.setFleet([DockItem(agentID: "a", displayName: "Alfonso", avatar: nil,
                                waitingCount: 0, isBlocking: false)], focusedID: "a", mainAgentID: "a")
        home.view.layoutIfNeeded()
        let pager = home.pager
        let details = -pager.adjustedContentInset.left
        try #require(details == -pager.bounds.width && details < 0)
        pager.setContentOffset(CGPoint(x: details, y: 0), animated: false)

        // Put UIKit at the offset a rightward drag gives it. A layout pass
        // with no size change must leave that offset for UIKit to animate back.
        let rubberBand = details - CGFloat(overshoot)
        pager.setContentOffset(CGPoint(x: rubberBand, y: 0), animated: false)
        try #require(pager.contentOffset.x == rubberBand)
        home.view.setNeedsLayout()
        home.view.layoutIfNeeded()

        #expect(pager.contentOffset.x == rubberBand, "layout interfered with the native bounce")
    }

    @Test func focusingTheChatsFieldLeavesThePagerOnTheChat() async throws {
        let pages = Pages()
        let home = HomeViewController(pageProvider: pages)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        window.rootViewController = home
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        home.view.layoutIfNeeded()
        let items = ["a", "b"].map {
            DockItem(agentID: $0, displayName: $0.uppercased(), avatar: nil, waitingCount: 0, isBlocking: false)
        }
        home.setFleet(items, focusedID: "a", mainAgentID: "a")
        home.view.layoutIfNeeded()
        home.revealChat(animated: false)
        let page = try #require(pages.chats["a"], "the focused agent's chat was not built")
        home.view.layoutIfNeeded()
        let width = home.pager.bounds.width
        #expect(home.pager.contentOffset.x == width, "the test didn't reach the chat page")

        #expect(page.field.becomeFirstResponder())
        try? await Task.sleep(for: .milliseconds(600))
        home.view.layoutIfNeeded()
        #expect(home.pager.contentOffset.x == width,
                "focusing the chat's field moved the pager to \(home.pager.contentOffset.x)")
        page.field.resignFirstResponder()
    }
}
