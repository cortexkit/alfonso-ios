import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor
@Suite(.serialized)
struct HomePresenceTests {
    final class Pages: HomePageProviding {
        var chats: [String: UIViewController] = [:]
        func boardController(for agentID: String) -> UIViewController { UIViewController() }
        func chatController(for agentID: String) -> UIViewController {
            let chat = chats[agentID] ?? UIViewController()
            chats[agentID] = chat
            return chat
        }
    }

    @Test func onlyTheFocusedAgentsWholeChatCounts() {
        let pages = Pages()
        let home = HomeViewController(pageProvider: pages)
        home.loadViewIfNeeded()
        home.view.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        home.view.layoutIfNeeded()
        let items = ["registry-a", "registry-b"].map {
            DockItem(agentID: $0, displayName: "Display name", avatar: nil, waitingCount: 0, isBlocking: false)
        }
        home.setFleet(items, focusedID: "registry-a", mainAgentID: "registry-a")
        home.viewDidAppear(false)
        defer { home.viewWillDisappear(false) }
        #expect(home.presenceAgentID == nil)
        home.revealChat(animated: false)
        #expect(home.presenceAgentID == "registry-a")
        home.setCovered(true)
        #expect(home.presenceAgentID == nil)
        home.setCovered(false)
        #expect(home.presenceAgentID == "registry-a")
        home.show(.rooms)
        #expect(home.presenceAgentID == nil)
        home.show(.alfonsos)
        #expect(home.presenceAgentID == "registry-a")
        home.pager.contentOffset.x = home.pager.bounds.width / 2
        home.scrollViewDidScroll(home.pager)
        #expect(home.presenceAgentID == nil)
        home.openBoard("registry-b")
        #expect(home.presenceAgentID == nil)
        // A real swipe mounts the adjacent chat before it starts moving.
        home.scrollViewWillBeginDragging(home.pager)
        home.revealChat(animated: false)
        #expect(home.presenceAgentID == "registry-b")
        home.viewWillDisappear(false)
        #expect(home.presenceAgentID == nil)
    }

    @Test(arguments: [false, true])
    func aChatSheetKeepsFocusButAHomeCoverClearsIt(fullScreen: Bool) async throws {
        let pages = Pages()
        let home = HomeViewController(pageProvider: pages)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        window.rootViewController = home
        window.makeKeyAndVisible()
        defer { home.viewWillDisappear(false); window.isHidden = true }
        home.view.layoutIfNeeded()
        home.setFleet([DockItem(agentID: "registry-a", displayName: "Name", avatar: nil,
                                waitingCount: 0, isBlocking: false)],
                      focusedID: "registry-a", mainAgentID: "registry-a")
        home.revealChat(animated: false)
        home.viewDidAppear(false)
        #expect(home.presenceAgentID == "registry-a")
        var reports: [String?] = []
        home.onPresenceChatChanged = { reports.append($0) }
        let chat = try #require(pages.chats["registry-a"])
        let sheet = UIViewController()
        sheet.modalPresentationStyle = fullScreen ? .fullScreen : .pageSheet
        await withCheckedContinuation { continuation in
            chat.present(sheet, animated: false) { continuation.resume() }
        }
        home.updatePresenceChat()
        #expect(home.presenceAgentID == "registry-a")
        #expect(reports.isEmpty)
        home.setCovered(true)
        #expect(home.presenceAgentID == nil)
        #expect(reports == [nil])
        home.setCovered(false)
        #expect(home.presenceAgentID == "registry-a")
        #expect(reports == [nil, "registry-a"])
        await withCheckedContinuation { continuation in
            sheet.dismiss(animated: false) { continuation.resume() }
        }
        home.updatePresenceChat()
        #expect(home.presenceAgentID == "registry-a")
        #expect(reports == [nil, "registry-a"])
    }
}
