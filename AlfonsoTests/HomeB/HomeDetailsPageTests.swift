import Foundation
import SwiftUI
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The details page left of each agent's board: the pager rests on the board
/// between it and the chat, the dock flips details pages while one shows, and
/// the creature travels between the board and the details page.
@MainActor
struct HomeDetailsPageTests: TenYieldTestScheduling {
    /// A stand-in page that draws a creature anchor at `creatureFrame`, with
    /// the role (board or details) the real page would give it.
    final class CreaturePage: UIViewController {
        let anchor: CreatureAnchor
        private let creatureFrame: CGRect
        private let image: UIImage?

        init(role: CreatureAnchor.Role, creatureFrame: CGRect, image: UIImage?) {
            anchor = CreatureAnchor(role: role)
            self.creatureFrame = creatureFrame
            self.image = image
            super.init(nibName: nil, bundle: nil)
        }

        required init?(coder: NSCoder) { fatalError("not used") }

        override func viewDidLoad() {
            super.viewDidLoad()
            anchor.frame = creatureFrame
            anchor.replaceImage(image)
            anchor.update(breathes: false)
            view.addSubview(anchor)
        }
    }

    @MainActor
    final class Pages: HomePageProviding {
        var detailsBuilt: [String] = []
        var boards: [String: CreaturePage] = [:]
        var details: [String: CreaturePage] = [:]
        /// Where each page draws its creature, in the page's own coordinates.
        var boardCreature = CGRect(x: 10, y: 160, width: 96, height: 96)
        var detailsCreature = CGRect(x: 18, y: 160, width: 60, height: 60)
        var detailsImage: UIImage? = HomeDetailsPageTests.face

        func boardController(for agentID: String) -> UIViewController {
            if let page = boards[agentID] { return page }
            let page = CreaturePage(role: .board, creatureFrame: boardCreature, image: HomeDetailsPageTests.face)
            boards[agentID] = page
            return page
        }

        func chatController(for agentID: String) -> UIViewController { HomeChatMountTestsHelpers.Page() }

        func detailsController(for agentID: String) -> UIViewController {
            detailsBuilt.append(agentID)
            if let page = details[agentID] { return page }
            let page = CreaturePage(role: .details, creatureFrame: detailsCreature, image: detailsImage)
            details[agentID] = page
            return page
        }
    }

    static let face = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).image { context in
        UIColor.systemOrange.setFill()
        context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
    }

    /// A home screen whose dock holds agents A, B and C, focused on A, with
    /// the pager on A's board page.
    private func makeHome(_ pages: Pages = Pages()) -> (HomeViewController, Pages, HomeChatMountTestsHelpers.Rest) {
        let rest = HomeChatMountTestsHelpers.Rest()
        let home = HomeViewController(pageProvider: pages)
        home.restSleep = { await rest.sleep($0) }
        home.loadViewIfNeeded()
        home.view.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        home.view.layoutIfNeeded()
        let items = ["a", "b", "c"].map {
            DockItem(agentID: $0, displayName: $0.uppercased(), avatar: nil, waitingCount: 0, isBlocking: false)
        }
        home.setFleet(items, focusedID: "a", mainAgentID: "a")
        // The morph and pager checks start with the companion pages as a swipe would prepare them.
        home.scrollViewWillBeginDragging(home.pager)
        home.view.layoutIfNeeded()
        return (home, pages, rest)
    }

    /// Moves the pager `fraction` of the way from the board to the details
    /// page.
    private func showDetails(_ home: HomeViewController, by fraction: CGFloat = 1) {
        home.pager.contentOffset = CGPoint(x: -home.pager.bounds.width * fraction, y: 0)
    }

    /// How far the details page has come in. A scroll view rounds its offset
    /// to the screen's pixels, so this can differ slightly from the fraction
    /// asked of `showDetails`.
    private func detailsProgress(_ home: HomeViewController) -> CGFloat {
        -home.pager.contentOffset.x / home.pager.bounds.width
    }

    private func lerp(_ from: CGRect, _ to: CGRect, _ progress: CGFloat) -> CGRect {
        CGRect(x: from.minX + (to.minX - from.minX) * progress,
               y: from.minY + (to.minY - from.minY) * progress,
               width: from.width + (to.width - from.width) * progress,
               height: from.height + (to.height - from.height) * progress)
    }

    /// Whether `frame` is `expected` to well under a pixel. A view stores its
    /// frame as a centre and a size, so it reads back with rounding error in
    /// the last digits.
    private func near(_ frame: CGRect?, _ expected: CGRect) -> Bool {
        guard let frame else { return false }
        return abs(frame.minX - expected.minX) < 0.001 && abs(frame.minY - expected.minY) < 0.001
            && abs(frame.width - expected.width) < 0.001 && abs(frame.height - expected.height) < 0.001
    }


    /// Opening an agent's board, as a tap on its heading in the bell's list
    /// does, focuses the agent and rests the pager on its board from the
    /// chat, from the details page and from another section.
    @Test func openingABoardFocusesTheAgentOnItsBoardFromAnywhere() async throws {
        let (home, pages, _) = makeHome()
        let width = home.pager.bounds.width

        home.pager.contentOffset = CGPoint(x: width, y: 0)
        home.openBoard("b")
        home.view.layoutIfNeeded()
        #expect(home.focusedAgentID == "b", "the dock didn't focus the agent")
        #expect(home.pager.contentOffset == .zero, "the pager stayed on the chat")
        #expect(home.boardPageShowing)
        let boardB = try #require(pages.boards["b"])
        let mountedB = boardB.parent === home
        #expect(mountedB, "B's board isn't mounted")

        showDetails(home)
        home.openBoard("c")
        #expect(home.focusedAgentID == "c")
        #expect(home.pager.contentOffset == .zero, "the pager stayed on the details page")

        home.show(.rooms)
        home.openBoard("a")
        #expect(home.boardPageShowing, "the agents didn't come back from Rooms")
        #expect(home.focusedAgentID == "a")

        home.openBoard("zz")
        #expect(home.focusedAgentID == "a", "an agent the dock doesn't hold moved the focus")
    }

    /// A double tap on the dock jumps home to the main agent: the dock focuses
    /// it, the title names it and the pager rests on its board, from another
    /// agent's chat. The dock already holds every agent then, so the jump has
    /// to call `dock.focus`: `dock.setItems` with the unchanged agents leaves
    /// the dock, and its focus, as they were.
    @Test func aDoubleTapOnTheDockJumpsToTheMainAgentsBoard() throws {
        let (home, pages, _) = makeHome()
        home.openBoard("c")
        home.pager.contentOffset = CGPoint(x: home.pager.bounds.width, y: 0)

        home.dockDidRequestMainAlfonso(home.dock)
        home.view.layoutIfNeeded()

        #expect(home.focusedAgentID == "a", "the dock stayed on the agent it showed")
        #expect(home.titleText == "A", "the title still names the previous agent")
        #expect(home.pager.contentOffset == .zero, "the pager stayed on the chat")
        let boardA = try #require(pages.boards["a"])
        let mountedA = boardA.parent === home
        #expect(mountedA, "the main agent's board isn't mounted")
    }

    /// The board keeps offset zero with the chat one width to its right, so
    /// the details page lies one width to its left, reached through the
    /// pager's left inset.
    @Test func theBoardRestsBetweenTheDetailsAndTheChat() throws {
        let (home, pages, _) = makeHome()
        let width = home.pager.bounds.width
        #expect(home.pager.contentOffset == .zero, "the home screen opened off the board")
        #expect(home.pager.adjustedContentInset.left == width, "the pager can't reach left of the board")
        #expect(try #require(pages.details["a"]).view.frame.minX == -width)
        #expect(try #require(pages.boards["a"]).view.frame.minX == 0)
        #expect(home.boardPageShowing)
    }

    /// On the details page the board is out of view, so a swipe from the
    /// right edge goes back to the board instead of opening the filter.
    @Test func theDetailsPageIsNotTheBoard() {
        let (home, pages, _) = makeHome()
        defer { withExtendedLifetime(pages) {} }
        showDetails(home, by: 0.02)
        #expect(!home.boardPageShowing, "a details page sliding in counted as the board")
        showDetails(home)
        #expect(!home.boardPageShowing, "the details page counted as the board")
        home.pager.contentOffset = .zero
        #expect(home.boardPageShowing)
    }

    /// While the board page shows, moving the dock to another agent mounts
    /// that agent's board; while the details page shows, it mounts that
    /// agent's details page instead, so a reader can compare agents on either.
    /// The board under the details page follows once the dock rests.
    @Test func theDockFlipsTheDetailsPageWhileItShows() throws {
        let (home, pages, _) = makeHome()
        #expect(pages.detailsBuilt == ["a"], "the swipe did not prepare A's details page")

        home.dock.focus(index: 1, animated: false, notify: true)
        #expect(pages.detailsBuilt == ["a"], "a details page out of view flipped with the dock")
        #expect(pages.boards["b"] != nil)

        showDetails(home)
        home.dock.focus(index: 2, animated: false, notify: true)
        #expect(pages.detailsBuilt == ["a", "c"], "the details page didn't follow the dock")
        #expect(pages.boards["c"] == nil, "the board flipped under the details page during the scrub")
        home.dockDidSettle(home.dock)
        #expect(pages.boards["c"] != nil, "the resting agent's board wasn't built")
    }

    /// Beside the board, the details page is built once the strip has rested,
    /// with the chat.
    @Test func aRestedStripBuildsTheDetailsPage() async {
        let (home, pages, rest) = makeHome()
        home.dock.focus(index: 1, animated: false, notify: true)
        home.dockDidSettle(home.dock)
        await drain()
        #expect(pages.detailsBuilt == ["a"], "the details page was built the moment the strip settled")
        rest.end()
        await drain()
        #expect(pages.detailsBuilt == ["a", "b"])
    }

    @Test func swipingThePagerBuildsTheDetailsPageAtOnce() async {
        let (home, pages, _) = makeHome()
        home.dock.focus(index: 2, animated: false, notify: true)
        home.dockDidSettle(home.dock)
        await drain()
        home.scrollViewWillBeginDragging(home.pager)
        #expect(pages.detailsBuilt == ["a", "c"])
    }

    /// The board's creature shrinks into the details page's header as the
    /// pager moves, and while it travels both pages' own creatures are
    /// hidden, so one creature shows at every instant.
    @Test func theCreatureTravelsFromTheBoardIntoTheDetailsPage() throws {
        let (home, pages, _) = makeHome()
        let board = try #require(pages.boards["a"]).anchor
        let details = try #require(pages.details["a"]).anchor
        // What the details page hears, which hides its header's words while
        // the travelling copy is drawn.
        var reported: [Bool] = []
        details.onConcealedChange = { reported.append($0) }

        showDetails(home, by: 0.5)
        #expect(near(home.creatureHeroFrame,
                     lerp(pages.boardCreature, pages.detailsCreature, detailsProgress(home))))
        #expect(board.alpha == 0 && details.alpha == 0, "a page's own creature showed beside the travelling one")
        #expect(reported == [true], "the details page wasn't told its creature is hidden")

        showDetails(home)
        #expect(home.creatureHeroFrame == nil, "the travelling creature stayed after it arrived")
        #expect(board.alpha == 1 && details.alpha == 1)
        #expect(reported == [true, false], "the details page wasn't told its creature is back")

        showDetails(home, by: 0.25)
        #expect(abs(detailsProgress(home) - 0.25) < 0.01, "setup: the pager didn't move a quarter of the way")
        #expect(near(home.creatureHeroFrame,
                     lerp(pages.boardCreature, pages.detailsCreature, detailsProgress(home))))

        home.pager.contentOffset = .zero
        #expect(home.creatureHeroFrame == nil)
        #expect(board.alpha == 1 && details.alpha == 1)
    }

    @Test func theTravellingCopyUsesTheLargerEndsPixels() {
        let pages = Pages()
        let detailsImage = UIGraphicsImageRenderer(size: CGSize(width: 120, height: 120)).image { context in
            UIColor.systemGreen.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 120, height: 120))
        }
        pages.detailsImage = detailsImage
        let (boardLarger, _, _) = makeHome(pages)
        showDetails(boardLarger, by: 0.5)
        #expect(boardLarger.creatureHeroImage === Self.face)

        let reversed = Pages()
        reversed.detailsCreature.size = CGSize(width: 120, height: 120)
        reversed.detailsImage = detailsImage
        let (detailsLarger, _, _) = makeHome(reversed)
        showDetails(detailsLarger, by: 0.5)
        #expect(detailsLarger.creatureHeroImage === detailsImage)
    }

    /// A creature scrolled up out of view stays in its page, which just
    /// slides.
    @Test func aCreatureOutOfViewStaysInItsPage() throws {
        let pages = Pages()
        pages.boardCreature = CGRect(x: 10, y: -80, width: 96, height: 96)
        let (home, _, _) = makeHome(pages)
        showDetails(home, by: 0.5)
        #expect(home.creatureHeroFrame == nil, "a creature scrolled out of view travelled")
        #expect(try #require(pages.boards["a"]).anchor.alpha == 1)
    }

    /// Whether the creature travels is decided once, as the swipe leaves a
    /// resting page. When the details page's creature had no picture then, the
    /// creature doesn't start travelling later in the same swipe, even once
    /// the picture arrives.
    @Test func theCreatureNeverStartsTravellingHalfway() throws {
        let pages = Pages()
        pages.detailsImage = nil
        let (home, _, _) = makeHome(pages)
        let details = try #require(pages.details["a"]).anchor

        showDetails(home, by: 0.3)
        #expect(home.creatureHeroFrame == nil)
        details.replaceImage(Self.face)
        details.update(breathes: false)
        showDetails(home, by: 0.6)
        #expect(home.creatureHeroFrame == nil, "the creature started travelling halfway through a swipe")

        showDetails(home)
        showDetails(home, by: 0.5)
        #expect(home.creatureHeroFrame != nil, "the next swipe didn't carry the creature")
    }

    /// The creature travels only between the board and the details page, not
    /// toward the chat.
    @Test func theChatSideCarriesNoBoardCreature() {
        let (home, pages, _) = makeHome()
        defer { withExtendedLifetime(pages) {} }
        home.pager.contentOffset = CGPoint(x: home.pager.bounds.width / 2, y: 0)
        #expect(home.creatureHeroFrame == nil)
    }

    @Test func anotherSectionPutsTheCreaturesBack() throws {
        let (home, pages, _) = makeHome()
        showDetails(home, by: 0.5)
        #expect(home.creatureHeroFrame != nil)
        home.show(.rooms)
        #expect(home.creatureHeroFrame == nil)
        #expect(try #require(pages.boards["a"]).anchor.alpha == 1)
        #expect(try #require(pages.details["a"]).anchor.alpha == 1)
    }

    /// Hiding or showing a creature tells its page once per change, however
    /// often it is asked.
    @Test func aCreatureReportsEachChangeOfConcealmentOnce() {
        let anchor = CreatureAnchor(role: .details)
        var reported: [Bool] = []
        anchor.onConcealedChange = { reported.append($0) }
        anchor.setConcealed(true)
        anchor.setConcealed(true)
        #expect(anchor.alpha == 0)
        anchor.setConcealed(false)
        anchor.setConcealed(false)
        #expect(anchor.alpha == 1)
        #expect(reported == [true, false])
    }

    /// The details page's own creature carries the page's handler, so the
    /// page hears when the travelling copy takes the creature's place.
    @Test func theDetailsPagesCreatureCarriesThePagesHandler() async throws {
        let row = try JSONDecoder().decode(AgentFleetRow.self, from: Data(#"""
            {"agentId": "a", "displayName": "A",
             "residence": {"harness": "opencode", "state": "active", "session": "s"}}
            """#.utf8))
        let source = AgentPageSource(row: row, client: SilentClient())
        source.update(row: row, needsYou: nil, creature: Self.face)
        let host = AgentDetailsPageController(source: source)
        let window = try await AgentDetailsTestPage.show(host)
        defer { window.isHidden = true }
        let anchor = try #require(CreatureAnchor.find(.details, in: host.view), "the page drew no creature")
        #expect(anchor.onConcealedChange != nil, "the details page doesn't hear when its creature is hidden")
    }

    /// The dot of a Fonso that works pulses. What is on the screen counts here, because an animation can show a view whose alpha is 0.
    @Test func everythingBesideTheCreatureIsGoneWhileItTravels() async throws {
        let row = try JSONDecoder().decode(AgentFleetRow.self, from: Data(#"""
            {"agentId": "a", "displayName": "A", "activity": "busy", "project": {"id": "p", "name": "Bakery"},
             "residence": {"harness": "opencode", "state": "active", "session": "s"}}
            """#.utf8))
        let source = AgentPageSource(row: row, client: SilentClient())
        source.update(row: row, needsYou: nil, creature: Self.face)
        let host = AgentDetailsPageController(source: source)
        let window = try await AgentDetailsTestPage.show(host)
        defer { window.isHidden = true }
        let anchor = try #require(CreatureAnchor.find(.details, in: host.view))
        let beside = try #require(anchor.superview).subviews.filter { $0 !== anchor && !$0.isHidden && $0.alpha > 0 && !$0.bounds.isEmpty }
        #expect(beside.contains { ($0 as? UILabel)?.text == "Working" }, "the line beside the creature says that it works")
        #expect(beside.count >= 3)
        anchor.setConcealed(true)
        #expect(await WatchTestSupport.eventually { beside.allSatisfy { ($0.layer.presentation() ?? $0.layer).opacity == 0 } },
                "\(beside.filter { ($0.layer.presentation() ?? $0.layer).opacity > 0 }) can still be seen")
        anchor.setConcealed(false)
        #expect(await WatchTestSupport.eventually { beside.allSatisfy { ($0.layer.presentation() ?? $0.layer).opacity == 1 } })
    }

    /// A creature anchor breathes only while told its agent is working
    /// (`breathes: true`) and while it is in a window.
    @Test func theCreatureBreathesWhileItsAgentWorks() throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true }
        let anchor = CreatureAnchor(role: .board)
        anchor.replaceImage(Self.face)
        anchor.update(breathes: true)
        #expect(!anchor.isBreathing, "a creature out of any window breathed")
        window.addSubview(anchor)
        window.makeKeyAndVisible()
        #expect(anchor.isBreathing == !UIAccessibility.isReduceMotionEnabled)
        anchor.replaceImage(Self.face)
        anchor.update(breathes: false)
        #expect(!anchor.isBreathing, "a resting agent's creature kept breathing")
    }
}

/// A computer that answers nothing; the details page draws without reading.
private actor SilentClient: ManagementClient {
    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        throw ManagementCallError(message: "not served by this fixture: \(method)")
    }
}

/// A computer serving one running agent with a project, for the home
/// screen's details pages.
private actor DetailsComputer: ManagementClient {
    private let projects = ProjectsFixtureClient()

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        switch method {
        case FedOperation.agentFleetIdentity.rawValue, FedOperation.fleetStatus.rawValue:
            return FleetTestReplies.half([
                ["agentId": "kim", "displayName": "Kim",
                 "project": ["id": "alpha", "name": "Alpha", "canonicalRoot": "/dev/alpha"],
                 "residence": ["harness": "opencode", "state": "active", "session": "sess_kim"]],
            ], method: method)
        default:
            return try await projects.call(method: method, params: params)
        }
    }
}

@MainActor
struct HomeDetailsPageCoordinatorTests {
    /// The coordinator keeps one details page per agent, reading the same
    /// page data as that agent's board.
    @Test func eachAgentsDetailsPageSharesItsBoardsData() async throws {
        let coordinator = HomeShellLiveCoordinator(client: DetailsComputer(), fleetCache: nil)
        let controller = HomeViewController(pageProvider: coordinator)
        controller.loadViewIfNeeded()
        coordinator.attach(to: controller)
        await coordinator.pollOnce()

        let details = try #require(coordinator.detailsController(for: "kim") as? AgentDetailsPageController)
        let again = coordinator.detailsController(for: "kim")
        let kept = details === again
        #expect(kept, "the details page was built again")
        let board = try #require(coordinator.boardController(for: "kim") as? AgentBoardPageController)
        let shared = details.source === board.source
        #expect(shared, "the details page and the board read different page data")
        #expect(AgentPagePresentation.projectName(for: details.source.row) == "Alpha")
    }
}
