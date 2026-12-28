import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The list that the dock turns into when it's pulled up.
@MainActor
struct FonsoListTests {
    private static func item(_ name: String, waiting: Int = 0, blocking: Bool = false) -> DockItem {
        DockItem(agentID: name.lowercased(), displayName: name, avatar: nil, waitingCount: waiting, isBlocking: blocking)
    }

    @MainActor
    private final class Pages: HomePageProviding {
        func boardController(for agentID: String) -> UIViewController { UIViewController() }
        func detailsController(for agentID: String) -> UIViewController { UIViewController() }
        func chatController(for agentID: String) -> UIViewController { UIViewController() }
    }

    private static let fleet = ["Finch", "Wren", "Heron", "Alder", "Moss"].map { item($0, waiting: $0 == "Heron" ? 2 : 0) }

    private func home() -> (HomeViewController, Pages) {
        let pages = Pages(), home = HomeViewController(pageProvider: pages)
        home.view.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        home.setFleet(Self.fleet, focusedID: "finch", mainAgentID: "finch")
        home.view.layoutIfNeeded()
        return (home, pages)
    }

    @Test func thoseWhoWaitComeFirstAndTheRestByName() {
        let ordered = FonsoListView.ordered([
            Self.item("Wren"), Self.item("heron", waiting: 1), Self.item("Alder"), Self.item("Moss", waiting: 12),
            Self.item("Finch", waiting: 1, blocking: true), Self.item("Birch 10"), Self.item("Birch 9"),
        ])
        #expect(ordered.map(\.displayName) == ["Finch", "Moss", "heron", "Alder", "Birch 9", "Birch 10", "Wren"])
    }

    /// A count that changes while somebody reads the list changes in its row. The rows themselves don't move.
    @Test func aRowStaysWhereItIsWhenItsCountChanges() {
        let list = FonsoListView(items: Self.fleet, topInset: 100, bottomInset: 100)
        #expect(list.items.map(\.agentID) == ["heron", "alder", "finch", "moss", "wren"])
        list.update(Self.fleet.map { Self.item($0.displayName, waiting: $0.agentID == "wren" ? 5 : 0) })
        #expect(list.items.map(\.agentID) == ["heron", "alder", "finch", "moss", "wren"])
        #expect(list.items.last?.waitingCount == 5)
        // Another filter shows other agents: then the list is a new one.
        list.update([Self.item("Wren"), Self.item("Birch"), Self.item("Moss", waiting: 1)])
        #expect(list.items.map(\.agentID) == ["moss", "birch", "wren"])
    }

    @Test func theGlassGivesLessTheFurtherItIsPulled() {
        let steps = stride(from: CGFloat(0), through: 300, by: 50).map(AlfonsoDockView.lift(forPull:))
        let gains = zip(steps.dropFirst(), steps).map { $0 - $1 }
        #expect(steps.first == 0 && gains.allSatisfy { $0 > 0 } && zip(gains.dropFirst(), gains).allSatisfy { $0 < $1 })
        #expect(AlfonsoDockView.lift(forPull: -40) == 0, "a drag down doesn't bend it")
        let finger: CGFloat = 200
        let rises = [0, 60, 120, 200].map { AlfonsoDockView.rise(lift: 40, at: finger + $0, finger: finger) }
        #expect(abs(rises[0] - 40) < 0.001 && zip(rises.dropFirst(), rises).allSatisfy { $0 < $1 } && rises[3] > 0)
    }

    private final class Touch: UITouch {
        override func location(in view: UIView?) -> CGPoint { CGPoint(x: 250, y: 41) }
    }

    /// A pull that begins with the finger this far above its touch.
    private final class QuickPull: UIPanGestureRecognizer {
        let way: CGFloat, speed: CGFloat, step: State
        init(_ step: State, way: CGFloat, speed: CGFloat) {
            (self.step, self.way, self.speed) = (step, way, speed)
            super.init(target: nil, action: nil)
        }

        override var state: State { get { step } set {} }
        override func location(in view: UIView?) -> CGPoint { CGPoint(x: 250, y: 41 - way) }
        override func velocity(in view: UIView?) -> CGPoint { CGPoint(x: 0, y: -speed) }
        /// The system counts this from the moment when it took the drag for a pull.
        override func translation(in view: UIView?) -> CGPoint { .zero }
    }

    /// When the system takes a quick flick for a pull, the finger is most of the way up already, and may leave the glass at once.
    @Test func aQuickFlickOpensTheListByItsWholeWay() {
        for (steps, opens) in [([QuickPull(.began, way: 130, speed: 3_000)], true),
                               ([QuickPull(.began, way: 40, speed: 900), QuickPull(.ended, way: 50, speed: 900)], true),
                               ([QuickPull(.began, way: 12, speed: 900), QuickPull(.ended, way: 20, speed: 900)], false),
                               ([QuickPull(.began, way: 40, speed: 90), QuickPull(.ended, way: 100, speed: 90)], false)] {
            let (home, pages) = home()
            defer { withExtendedLifetime(pages) {} }
            #expect(home.dock.gestureRecognizer(home.dock.pull, shouldReceive: Touch()))
            for step in steps { home.dock.pulled(step) }
            #expect(home.fonsoList.isOpen == opens, "\(steps.map(\.way))")
            // However the pull ended, the strip is on its way back to rest. Otherwise it's still bent when the list closes.
            #expect(home.dock.lift == 0, "\(steps.map(\.way))")
        }
    }

    @Test func aTappedRowGoesToThatAgentsBoard() throws {
        let (home, pages) = home()
        defer { withExtendedLifetime(pages) {} }
        home.dockDidPullOpen(home.dock)
        let list = try #require(home.fonsoList.list)
        #expect(home.titleText == String(localized: .Home.menuFonsos) && !home.dock.isUserInteractionEnabled)
        #expect(list.table.contentOffset.y == -list.table.contentInset.top, "the first row is below the title row")
        list.onPick?("moss")
        #expect(home.focusedAgentID == "moss" && !home.fonsoList.isOpen && home.titleText == "Moss")
        #expect(home.dock.isUserInteractionEnabled && home.boardPageShowing)
    }

    @Test func closingTheListLeavesTheAgentAsItWas() throws {
        let (home, pages) = home()
        defer { withExtendedLifetime(pages) {} }
        home.dockDidPullOpen(home.dock)
        try #require(home.fonsoList.list).onClose?()
        #expect(home.focusedAgentID == "finch" && !home.fonsoList.isOpen && home.titleText == "Finch")
    }

    /// The strip draws its creatures itself again once the last one has landed, or at once without a flight.
    @Test func theStripTakesItsCreaturesBack() async throws {
        let (home, pages) = home()
        defer { withExtendedLifetime(pages) {} }
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = home
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        window.layoutIfNeeded()
        home.dockDidPullOpen(home.dock)
        try #require(home.fonsoList.list).onClose?()
        #expect(await WatchTestSupport.eventually { home.dock.showsFaces })
        home.dockDidPullOpen(home.dock)
        home.fonsoList.close(animated: false)
        #expect(home.dock.showsFaces)
    }

    /// The bell and the menu open another page over the list, and coming back finds the agents as always.
    @Test func anotherPageClosesTheList() {
        let (home, pages) = home()
        defer { withExtendedLifetime(pages) {} }
        home.dockDidPullOpen(home.dock)
        home.openBoard("wren")
        #expect(!home.fonsoList.isOpen && home.focusedAgentID == "wren")
        home.dockDidPullOpen(home.dock)
        #expect(home.fonsoList.isOpen)
        home.show(.rooms)
        #expect(!home.fonsoList.isOpen)
        home.dockDidPullOpen(home.dock)
        #expect(!home.fonsoList.isOpen, "there is no dock on another page")
        home.show(.alfonsos)
        home.dockDidPullOpen(home.dock)
        home.setFleet([], focusedID: nil, mainAgentID: nil)
        #expect(!home.fonsoList.isOpen, "nobody is left to list")
    }
}
