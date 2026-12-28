import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The title row's trailing buttons share one interactive glass capsule. On
/// the simulator its hidden buttons stayed in the accessibility tree ("Add a
/// secret" and "Search chat" over the bell, "Chat detail" over
/// Filter), and only taking them out of the view tree removed them. These
/// tests pin that the capsule holds exactly the buttons that show, in the
/// order they read from left to right.
@MainActor
@Suite(.serialized)
struct TitleRowAccessibilityTests {
    final class Pages: HomePageProviding {
        func chatController(for agentID: String) -> UIViewController { EmptyChatPane(levelWiring: .fixture(level: nil)) }
        func boardController(for agentID: String) -> UIViewController { UIViewController() }
    }

    @Test func theCapsuleHoldsOnlyTheButtonsThatShow() throws {
        let pages = Pages()
        let home = HomeViewController(pageProvider: pages)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        window.rootViewController = home
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        home.setFleet([DockItem(agentID: "a", displayName: "Alfonso", avatar: nil, waitingCount: 0, isBlocking: false)],
                      focusedID: "a", mainAgentID: "a")
        home.setAttention(count: 1, showsBell: true)
        home.view.layoutIfNeeded()
        let capsule = try #require(home.bellButton.superview)
        func held() -> [String] {
            capsule.subviews.compactMap { ($0 as? UIButton)?.accessibilityLabel }
        }

        // The board shows the bell and the filter, read in that order.
        #expect(held() == ["Needs you", "Filter"])
        #expect(home.sectionAddButton.superview == nil && home.searchButton.superview == nil)

        // The chat swaps the filter for the Chat detail gear.
        home.revealChat(animated: false)
        home.view.layoutIfNeeded()
        #expect(held() == ["Needs you", "Chat detail"])

        // Rooms keeps only the bell; with nothing for the bell either, the
        // capsule holds nothing.
        home.show(.rooms)
        home.view.layoutIfNeeded()
        #expect(held() == ["Needs you"])
        home.setAttention(count: 0, showsBell: false)
        home.view.layoutIfNeeded()
        #expect(held().isEmpty)

        // Shown again, a button goes back to its own place on the left.
        home.setAttention(count: 1, showsBell: true)
        home.setSectionAddAction {}
        home.view.layoutIfNeeded()
        #expect(held() == ["New room", "Needs you"])
        withExtendedLifetime(pages) {}
    }
}
