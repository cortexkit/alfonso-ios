import Foundation
import SubcChatAskSupport
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// A tapped notification opens the ask or consent card it names, at every
/// moment a tap can land.
///
/// Drives the real path from the point the app delegate publishes the tapped
/// id: the root view claims it, uncovers the home screen, and pushes the
/// screen that reads that one record by id over home. What is asserted is the
/// resulting UIKit navigation stack, read by screen title, plus which record
/// the pushed screen read, because that is what the reader sees; every
/// intermediate step can be correct while the stack never moves, which is how
/// this failed in the field.
///
/// The fixture fleet is two projects, `alpha` and `beta`, each with one
/// running agent and pending asks that agent raised: ALE in alpha (session
/// `sess_a1`) and MO in beta (session `sess_b1`). One more ask, `ask_unknown`,
/// comes from an agent that is on no board, so no list places it.
@MainActor
@Suite(.serialized)
struct NotificationTapNavigationTests {

    // MARK: Warm: the app is running when the notification is tapped

    @Test func aTapOpensTheAskOverHome() async throws {
        let app = try await TapHarness.mountedAndLoaded()
        defer { app.tearDown() }

        app.tap(.ask("ask_b1"))

        #expect(await app.eventuallyOpens(ask: "ask_b1"), "stack is \(app.stackTitles())")
    }

    /// A notice on screen goes at the tap, not at the end of its six seconds:
    /// the ask the tap opens sits beneath it, and the notice would cover its
    /// question.
    @Test func aTapPutsAwayTheNoticeOnScreen() async throws {
        let app = try await TapHarness.mountedAndLoaded()
        defer { app.tearDown() }
        let toasts = app.environment.toasts
        toasts.show("New ask waiting.", route: ToastRoute(ask: AskRoute(requestID: "ask_a1")))
        try #require(toasts.current != nil, "setup: no notice on screen")

        app.tap(.ask("ask_b1"))

        // Well inside the notice's own time on screen, so only the tap can
        // have put it away.
        #expect(await eventually(timeout: 10) { toasts.current == nil },
                "the notice stayed over the ask the tap opened")
        #expect(await app.eventuallyOpens(ask: "ask_b1"), "stack is \(app.stackTitles())")
    }

    /// An ask is open, and a second notification is tapped as soon as its
    /// screen appears. The second ask replaces the first rather than stacking
    /// on it, and the screen reads the second ask: the stack keeps its shape,
    /// which is exactly when a screen could be kept with the first ask's
    /// record under the second ask's route.
    @Test func aTapOverAnOpenAskReplacesIt() async throws {
        let app = try await TapHarness.mountedAndLoaded()
        defer { app.tearDown() }

        app.tap(.ask("ask_a1"))
        try #require(await app.eventuallyOpens(ask: "ask_a1"), "setup: stack is \(app.stackTitles())")

        app.tap(.ask("ask_b1"))

        let opened = await app.eventuallyOpens(ask: "ask_b1")
        let reads = await app.fixture.askGetRequestIDs
        #expect(opened, """
            stack is \(app.stackTitles()), reads were \(reads), \
            tap left unclaimed: \(app.unclaimedID ?? "none")
            """)
    }

    /// Taps on two asks in turn, each published one display frame (about
    /// 16 ms) after the previous one's screen appears, all land.
    ///
    /// A frame is the soonest a second tap can follow the first: the reader's
    /// taps are separate input events. Taps that soon after a navigation have
    /// been lost when they were handed to the screens with `onChange`, which
    /// SwiftUI can skip. The loss is a race, so one run rarely shows it; run
    /// the test many times (xcodebuild's `-test-iterations`) to catch that
    /// hand-off coming back.
    @Test func rapidTapsOverEachOthersAsksAllLand() async throws {
        let app = try await TapHarness.mountedAndLoaded()
        defer { app.tearDown() }

        try await app.tapInTurn(
            ["ask_a1", "ask_b1"],
            publish: { app.tap(.ask($0)) },
            landed: { await app.opens(ask: $0) },
            unclaimed: { app.unclaimedID })
    }

    /// Settings is pushed over home. A notification replaces it rather than
    /// stacking an ask above it, so Back from the ask still returns home.
    @Test func aTapWithSettingsOpenOpensTheAsk() async throws {
        let app = try await TapHarness.mountedAndLoaded()
        defer { app.tearDown() }

        try await app.openFromMenu(.settings)
        try #require(await eventually { app.stackTitles() == ["Home", "Settings"] },
                     "setup: Settings never opened on the home stack")
        #expect(!app.sheetShowing(), "the gear opened a sheet instead of the Settings page")

        app.tap(.ask("ask_b1"))

        #expect(await eventually { !app.sheetShowing() }, "a sheet is covering the notification destination")
        #expect(await app.eventuallyOpens(ask: "ask_b1"), "stack is \(app.stackTitles())")
    }

    @Test func aTapWithSettingsOpenOpensTheConsentCard() async throws {
        let app = try await TapHarness.mountedAndLoaded()
        defer { app.tearDown() }

        try await app.openFromMenu(.settings)
        try #require(await eventually { app.stackTitles() == ["Home", "Settings"] },
                     "setup: Settings never opened on the home stack")
        #expect(!app.sheetShowing(), "the gear opened a sheet instead of the Settings page")

        app.tap(.elicitation("eli_b1"))

        #expect(await eventually { !app.sheetShowing() }, "a sheet is covering the notification destination")
        #expect(await app.eventuallyOpens(card: "eli_b1"), "stack is \(app.stackTitles())")
    }

    /// Rooms is a page of the home screen, not a sheet over it, so a tap made
    /// on it opens the ask straight over home.
    @Test func aTapOnTheRoomsPageOpensTheAsk() async throws {
        let app = try await TapHarness.mountedAndLoaded()
        defer { app.tearDown() }

        try await app.openFromMenu(.rooms)
        try #require(await eventually { app.showsRooms() }, "setup: Rooms never showed")
        #expect(!app.sheetShowing(), "Rooms opened as a sheet")

        app.tap(.ask("ask_b1"))

        #expect(await app.eventuallyOpens(ask: "ask_b1"), "stack is \(app.stackTitles())")
    }

    /// The ask was raised after the app last read the list — the usual case,
    /// since the notification is what announced it. The screen reads the ask
    /// itself, so it does not matter that no list has it yet.
    @Test func aTapOnAnAskNewerThanTheLastReadOpensTheAsk() async throws {
        let app = try await TapHarness.mountedAndLoaded()
        defer { app.tearDown() }

        await app.fixture.addAsk(id: "ask_new", session: "sess_b1", question: "Newer than the list?")
        try #require(!app.environment.projects.pendingAsks.contains { $0.requestID == "ask_new" },
                     "setup: the list already carried the new ask, so this is not the stale case")

        app.tap(.ask("ask_new"))

        #expect(await app.eventuallyOpens(ask: "ask_new"), "stack is \(app.stackTitles())")
    }

    // MARK: Cold: the id is published before the root view exists

    /// A tap that launches the app delivers its id before the root view
    /// exists, so the root must claim a value that was already there.
    @Test func aColdTapOpensTheAsk() async throws {
        let app = try TapHarness()
        defer { app.tearDown() }

        app.tap(.ask("ask_b1"))
        try app.mount()

        #expect(await app.eventuallyOpens(ask: "ask_b1"), "stack is \(app.stackTitles())")
    }

    @Test func coldTapsAreClaimedOnceInOrder() async throws {
        let app = try TapHarness()
        defer { app.tearDown() }
        app.tap(.ask("ask_a1"))
        app.tap(.ask("ask_b1"))
        try app.mount()

        #expect(await app.eventuallyOpens(ask: "ask_b1"), "stack is \(app.stackTitles())")
        #expect(app.root?.router.externalRoutesForTesting == [
            .ask(AskRoute(requestID: "ask_a1")), .ask(AskRoute(requestID: "ask_b1")),
        ])
        #expect(app.root?.router.links.ask.values.isEmpty == true)
        #expect(app.report.pendingTaps.isEmpty)
    }

    @Test func aTapDuringAPushIsClaimedOnceInOrder() async throws {
        let app = try await TapHarness.mountedAndLoaded()
        defer { app.tearDown() }
        app.tap(.ask("ask_a1"))
        try #require(await eventually {
            app.root?.router.navigation.viewControllers.count == 2
                && app.root?.router.navigation.transitionCoordinator != nil
        }, "setup: the first push never started")

        app.tap(.ask("ask_b1"))

        #expect(await app.eventuallyOpens(ask: "ask_b1"), "stack is \(app.stackTitles())")
        #expect(app.root?.router.externalRoutesForTesting == [
            .ask(AskRoute(requestID: "ask_a1")), .ask(AskRoute(requestID: "ask_b1")),
        ])
        #expect(app.root?.router.links.ask.values.isEmpty == true)
    }

    @Test func tapsDuringSheetDismissalAreClaimedOnceInOrder() async throws {
        let app = try await TapHarness.mountedAndLoaded()
        defer { app.tearDown() }
        app.root?.showConnectionSettings()
        try #require(await eventually { app.root?.currentCover == .connectionSettings })

        app.tap(.ask("ask_a1"))
        app.tap(.ask("ask_b1"))

        #expect(await app.eventuallyOpens(ask: "ask_b1"), "stack is \(app.stackTitles())")
        #expect(app.root?.router.externalRoutesForTesting == [
            .ask(AskRoute(requestID: "ask_a1")), .ask(AskRoute(requestID: "ask_b1")),
        ])
        #expect(app.root?.router.links.ask.values.isEmpty == true)
        #expect(app.report.pendingTaps.isEmpty)
    }

    // MARK: Asks that are no longer pending

    /// The ask was answered elsewhere before the tap. It still opens, read by
    /// id, so the reader sees how it ended rather than nothing.
    @Test func aTapOnAnAlreadyAnsweredAskOpensTheAsk() async throws {
        let app = try await TapHarness.mountedAndLoaded()
        defer { app.tearDown() }
        await app.fixture.settleAsk(id: "ask_b1")
        await app.environment.projects.refresh()
        try #require(!app.environment.projects.pendingAsks.contains { $0.requestID == "ask_b1" && $0.isPending },
                     "setup: the list still carries the answered ask as pending")

        app.tap(.ask("ask_b1"))

        #expect(await app.eventuallyOpens(ask: "ask_b1"), "stack is \(app.stackTitles())")
    }

    /// The asking alfonso is not on the fleet. The ask is still live, so it
    /// opens where it can be answered.
    @Test func aTapOnAnAskFromAnUnlistedAlfonsoOpensTheAsk() async throws {
        let app = try await TapHarness.mountedAndLoaded()
        defer { app.tearDown() }

        app.tap(.ask("ask_unknown"))

        #expect(await app.eventuallyOpens(ask: "ask_unknown"), "stack is \(app.stackTitles())")
    }

    // MARK: Consent requests

    @Test func aTapFromARemovedComputerNeverFallsBackToAnotherCard() async throws {
        let app = try await TapHarness.mountedAndLoaded()
        defer { app.tearDown() }
        app.report.enqueueTap(.init(claim: .elicitation("eli_b1"), verifiedComputerID: String(repeating: "c1", count: 32), round: 1))
        #expect(await app.keepsShowing(["Home"]))
        #expect(await app.client.cardReads.isEmpty)
    }

    @Test func aConsentTapOpensTheCardOverHome() async throws {
        let app = try await TapHarness.mountedAndLoaded()
        defer { app.tearDown() }

        app.tap(.elicitation("eli_b1"))

        #expect(await app.eventuallyOpens(card: "eli_b1"), "stack is \(app.stackTitles())")
    }

    @Test func aVaultAccessNotificationWithAnElIDOpensTheApprovalCard() async throws {
        let app = try await TapHarness.mountedAndLoaded()
        defer { app.tearDown() }

        let claim = NotificationTapClaim(userInfo: [PushPayloadKeys.elicitationID: "el_1"])
        #expect(claim == .elicitation("el_1"))
        app.tap(claim)

        #expect(await eventuallyAsync(timeout: 20) {
            guard let page = app.homeStack()?.topViewController as? ElicitationScreen,
                  page.elicitationID == "el_1" else { return false }
            return page.view.subviews.contains { $0 is ApprovalPageView }
        })
        #expect(await app.client.cardReads.last == "el_1")
    }

    /// A card is open, and a second consent notification is tapped as soon as
    /// it appears, the same timing as the ask tap above.
    @Test func aConsentTapOverAnOpenCardReplacesIt() async throws {
        let app = try await TapHarness.mountedAndLoaded()
        defer { app.tearDown() }

        app.tap(.elicitation("eli_a1"))
        try #require(await app.eventuallyOpens(card: "eli_a1"), "setup: stack is \(app.stackTitles())")

        app.tap(.elicitation("eli_b1"))

        let opened = await app.eventuallyOpens(card: "eli_b1")
        let reads = await app.client.cardReads
        #expect(opened, """
            stack is \(app.stackTitles()), reads were \(reads), \
            tap left unclaimed: \(app.unclaimedID ?? "none")
            """)
    }

    /// Taps on two consent cards in turn, each published one display frame
    /// after the previous card's screen appears, all land. A frame is the
    /// soonest a reader's second tap can follow the first.
    @Test func rapidTapsOverEachOthersConsentCardsAllLand() async throws {
        let app = try await TapHarness.mountedAndLoaded()
        defer { app.tearDown() }

        try await app.tapInTurn(
            ["eli_a1", "eli_b1"],
            publish: { app.tap(.elicitation($0)) },
            landed: { await app.opens(card: $0) },
            unclaimed: { app.unclaimedID })
    }

    // MARK: A request opens once

    // A tapped id waits in the root view's pending link until the step that
    // pushes its screen, and that step clears it. If it stayed after its
    // screen was pushed, the next change the root's observation loop sees
    // would push it again and undo the reader's Back. These tests go back
    // after the tap lands, change the asks, and check the stack stays put.

    @Test func goingBackFromAnAskIsNotUndoneByTheNextFleetChange() async throws {
        let app = try await TapHarness.mountedAndLoaded()
        defer { app.tearDown() }
        app.tap(.ask("ask_unknown"))
        try #require(await app.eventuallyOpens(ask: "ask_unknown"), "setup: stack is \(app.stackTitles())")

        try await app.goBackHome()
        try await app.changeTheFleet()

        #expect(await app.keepsShowing(["Home"]),
                "the ask was pushed again after going back, stack is \(app.stackTitles())")
    }

    @Test func goingBackFromAConsentCardIsNotUndoneByTheNextFleetChange() async throws {
        let app = try await TapHarness.mountedAndLoaded()
        defer { app.tearDown() }
        app.tap(.elicitation("eli_nowhere"))
        try #require(await app.eventuallyOpens(card: "eli_nowhere"), "setup: stack is \(app.stackTitles())")

        try await app.goBackHome()
        try await app.changeTheFleet()

        #expect(await app.keepsShowing(["Home"]),
                "the card was pushed again after going back, stack is \(app.stackTitles())")
    }
}

/// The Projects fixture plus consent cards and the agent directory that
/// places them: `eli_a1` under ALE in alpha, `eli_b1` under MO in beta, and
/// `eli_nowhere`, whose agent is on no board. Records which card the card
/// screen read, the way the Projects fixture records which ask was read.
private actor TapFixtureClient: ManagementClient {
    let inner: ProjectsFixtureClient

    /// The title every fixture card's screen shows.
    static let cardTitle = "Copy a login"

    /// The ids of the consent cards read by id, in order.
    private(set) var cardReads: [String] = []

    init(inner: ProjectsFixtureClient) {
        self.inner = inner
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        switch method {
        case FedOperation.consentListPending.rawValue:
            return ConsentFixture.list([
                ConsentFixture.record(id: "eli_a1", head: "agt_ale"),
                ConsentFixture.record(id: "eli_b1", head: "agt_mo"),
                ConsentFixture.record(id: "eli_nowhere", head: "agt_dormant"),
            ])
        case FedOperation.consentGet.rawValue:
            if params[ElicitationWireKeys.paramElicitationID] as? String == "el_1" {
                cardReads.append("el_1")
                return Data(try VaultAccessSamples.bodyText("grant-with-computer-get-reply", method: .consentGet).utf8)
            }
            // Recorded, then left to the Projects fixture, which does not
            // answer it. A failed read keeps the card the pending list gave.
            cardReads.append(params[ElicitationWireKeys.paramElicitationID] as? String ?? "")
            return try await inner.call(method: method, params: params)
        case FedOperation.agentFleetIdentity.rawValue, FedOperation.fleetStatus.rawValue:
            return FleetTestReplies.half([
                ["agentId": "agt_ale", "residence": ["harness": "opencode", "state": "active", "session": "sess_a1"]],
                ["agentId": "agt_mo", "residence": ["harness": "claude", "state": "active", "session": "sess_b1"]],
                ["agentId": "agt_dormant"],
            ], method: method)
        default:
            return try await inner.call(method: method, params: params)
        }
    }
}

/// One app root in its own window, fed by the Projects fixture.
@MainActor
private final class TapHarness {
    let fixture = ProjectsFixtureClient()
    let client: TapFixtureClient
    /// A report of its own rather than the shared one, so the app's own root —
    /// also running in the test host — cannot claim the tap before this one.
    let report = PushRegistrationReport()

    func tap(_ claim: NotificationTapClaim) { report.enqueueTap(.init(claim: claim)) }

    var unclaimedID: String? {
        switch report.pendingTaps.last?.claim {
        case let .ask(id)?, let .elicitation(id)?: id
        default: nil
        }
    }
    let environment: AppEnvironment
    private(set) var root: RootViewController?
    private var window: UIWindow?

    init() throws {
        client = TapFixtureClient(inner: fixture)
        environment = AppEnvironment(
            managementClient: client,
            transportDescription: "fixtures",
            enrollmentService: FixtureEnrollmentService(scenario: .enrolled),
            localNetworkWarmer: FixtureLocalNetworkPermissionWarmer(),
            pairingStateStore: InMemoryPairingStateStore(paired: true))
    }

    /// Mounted, with the asks and consent cards read and the home screen
    /// showing.
    static func mountedAndLoaded() async throws -> TapHarness {
        let app = try TapHarness()
        try app.mount()
        let model = app.environment.projects
        try #require(await eventually {
            model.asksEverLoaded && model.elicitations.everLoaded && app.stackTitles() == ["Home"]
        }, "setup: the asks never loaded, stack is \(app.stackTitles())")
        return app
    }

    func mount() throws {
        let scene = try #require(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first,
            "no window scene to host the app root in")
        let root = RootViewController(
            environment: environment,
            activity: UserActivityMonitor(),
            sceneState: .foregroundActive,
            pushReport: report)
        let window = UIWindow(windowScene: scene)
        window.frame = scene.screen.bounds
        window.rootViewController = root
        self.root = root
        window.makeKeyAndVisible()
        self.window = window
    }

    func tearDown() {
        root?.dismantle()
        environment.projects.stopPolling()
        window?.isHidden = true
        window = nil
    }

    // MARK: Reading the screen

    private var controllers: [UIViewController] {
        guard let root = window?.rootViewController else { return [] }
        var found: [UIViewController] = []
        var pending = [root]
        while let next = pending.popLast() {
            found.append(next)
            pending.append(contentsOf: next.children)
            if let presented = next.presentedViewController { pending.append(presented) }
        }
        return found
    }

    /// The home screen's stack: the one whose root screen is titled Home.
    func homeStack() -> UINavigationController? {
        controllers.compactMap { $0 as? UINavigationController }
            .first { $0.viewControllers.first?.navigationItem.title == "Home" }
    }

    /// The titles of the screens on the home stack, outermost first.
    func stackTitles() -> [String] {
        homeStack()?.viewControllers.map { $0.navigationItem.title ?? "?" } ?? []
    }

    /// Whether the home screen shows its Rooms page in place of the agents.
    func showsRooms() -> Bool {
        controllers.compactMap { $0 as? HomeViewController }.first?.section == .rooms
    }

    /// Whether a sheet is presented over the app's root.
    func sheetShowing() -> Bool {
        window?.rootViewController?.presentedViewController != nil
    }

    /// Opens a menu destination the way the reader does: the burger button
    /// opens the drawer, and the drawer's row, or its gear, is chosen.
    func openFromMenu(_ destination: MenuDrawerViewController.Destination) async throws {
        // The home screen may mount a beat after launch settles, so wait for it
        // as for the drawer.
        try #require(await eventually {
            self.controllers.contains { $0 is HomeViewController }
        }, "no home screen")
        let home = try #require(controllers.compactMap { $0 as? HomeViewController }.first)
        home.onMenu?()
        try #require(await eventually {
            self.controllers.contains { $0 is MenuDrawerViewController }
        }, "the menu drawer never opened")
        let drawer = try #require(controllers.compactMap { $0 as? MenuDrawerViewController }.first)
        drawer.onSelect?(destination)
    }

    /// Whether the home stack shows exactly an ask over home, and the last ask
    /// read was this one.
    func opens(ask requestID: String) async -> Bool {
        guard stackTitles() == ["Home", "Ask"] else { return false }
        let reads = await fixture.askGetRequestIDs
        return reads.last == requestID
    }

    /// Whether the home stack shows exactly a consent card over home, and the
    /// last card read was this one.
    func opens(card id: String) async -> Bool {
        guard stackTitles() == ["Home", TapFixtureClient.cardTitle] else { return false }
        let reads = await client.cardReads
        return reads.last == id
    }

    func eventuallyOpens(ask requestID: String) async -> Bool {
        await eventuallyAsync(timeout: 20) { await self.opens(ask: requestID) }
    }

    func eventuallyOpens(card id: String) async -> Bool {
        await eventuallyAsync(timeout: 20) { await self.opens(card: id) }
    }

    /// Publishes each tap in turn, alternating between `ids` for eight
    /// rounds, and requires each one to land before the next.
    ///
    /// The next tap goes out one display frame after the previous screen
    /// first appears. Not sooner: a second same-shaped replacement of the path
    /// published within a millisecond or so of the first can be dropped by
    /// SwiftUI itself, with no UIKit call made, and a reader cannot tap that
    /// fast. A failure names the tap, the stack, and whether the tap was ever
    /// claimed.
    func tapInTurn(
        _ ids: [String],
        publish: (String) -> Void,
        landed: (String) async -> Bool,
        unclaimed: () -> String?
    ) async throws {
        for round in 0..<8 {
            for id in ids {
                publish(id)
                let deadline = Date().addingTimeInterval(30)
                var didLand = false
                while Date() < deadline {
                    didLand = await landed(id)
                    if didLand { break }
                    try? await Task.sleep(for: .milliseconds(1))
                }
                try #require(didLand, """
                    round \(round): the tap on \(id) left the stack at \(stackTitles()), \
                    tap left unclaimed: \(unclaimed() ?? "none")
                    """)
                await nextDisplayFrame()
            }
        }
    }

    /// Adds a pending ask to the fixture and reads the asks again, so the
    /// list the home screen watches really changes.
    func changeTheFleet() async throws {
        let model = environment.projects
        let before = model.pendingAsks.map(\.requestID)
        await fixture.addAsk(id: "ask_later", session: "sess_a1", question: "Raised after the tap?")
        await model.refresh()
        try #require(model.pendingAsks.map(\.requestID) != before, "setup: the asks did not change")
    }

    /// Pops the home stack to its root, as the reader's Back does.
    func goBackHome() async throws {
        let stack = try #require(homeStack(), "no home stack")
        stack.popToRootViewController(animated: false)
        try #require(await eventually { self.stackTitles() == ["Home"] },
                     "going back left the stack at \(stackTitles())")
    }

    /// Whether the stack shows `titles` throughout the next `seconds`.
    ///
    /// Proves something does NOT happen, so it has to watch for a while rather
    /// than return at the first match. One second covers the change a test
    /// makes, which completes in milliseconds against this local fixture.
    func keepsShowing(_ titles: [String], for seconds: Double = 1) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            guard stackTitles() == titles else { return false }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return stackTitles() == titles
    }
}

@MainActor
private func eventuallyAsync(
    timeout: Double = 20, _ condition: @MainActor () async -> Bool
) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(20))
    }
    return await condition()
}

@MainActor
private func eventually(
    timeout: Double = 20, _ condition: @MainActor () -> Bool
) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(20))
    }
    return condition()
}

/// Resumes at the next display frame.
@MainActor
private func nextDisplayFrame() async {
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
        let waiter = FrameWaiter(continuation)
        let link = CADisplayLink(target: waiter, selector: #selector(FrameWaiter.tick))
        waiter.link = link
        link.add(to: .main, forMode: .common)
    }
}

/// The display link's target: resumes once and stops the link.
private final class FrameWaiter: NSObject {
    private let continuation: CheckedContinuation<Void, Never>
    var link: CADisplayLink?

    init(_ continuation: CheckedContinuation<Void, Never>) {
        self.continuation = continuation
    }

    @objc func tick() {
        link?.invalidate()
        link = nil
        continuation.resume()
    }
}
