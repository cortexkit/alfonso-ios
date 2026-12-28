import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// A room's message bar slides in with the room, as part of its page, and
/// the transcript keeps the bar's space clear from the start.
@MainActor
struct RoomBarArrivalTests: RoomTestWaits {

    /// A room the reader may post in, already read, as a room opened before
    /// is: its bar shows from the screen's first frame, so it is on screen
    /// while the room slides in, and the transcript keeps the same space
    /// clear for it during the slide and after.
    @Test func theBarSlidesInWithTheRoom() async throws {
        let scene = try #require(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let model = RoomsViewModel(client: RoomsFixtureClient())
        await model.openRoom("room_fixture_channel")
        #expect(RoomScreenController.composerState(of: model).mayPost,
                "setup: the fixture channel doesn't take posts")

        let root = AppearanceProbe()
        let navigation = UINavigationController(rootViewController: root)
        let window = UIWindow(windowScene: scene)
        window.frame = scene.screen.bounds
        window.rootViewController = navigation
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        // A push made before the stack's first screen has appeared isn't
        // animated.
        #expect(await eventually { root.hasAppeared }, "setup: the stack never appeared")

        let screen = RoomScreenController(model: model, roomId: "room_fixture_channel")
        navigation.pushViewController(screen, animated: true)

        var sawSlide = false
        var hiddenDuringSlide = false
        var clearanceDuringSlide: CGFloat?
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while ContinuousClock.now < deadline {
            if navigation.transitionCoordinator != nil {
                sawSlide = true
                hiddenDuringSlide = hiddenDuringSlide || (Self.bar(in: screen.view)?.isHidden ?? true)
                clearanceDuringSlide = screen.transcriptClearance
            } else if sawSlide {
                break
            }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(sawSlide, "setup: the push wasn't animated")
        #expect(!hiddenDuringSlide, "the bar wasn't on screen while the room slid in")

        let reserved = try #require(clearanceDuringSlide)
        #expect(reserved > screen.view.window?.safeAreaInsets.bottom ?? 0,
                "the transcript kept no room for the bar while the room slid in")
        // Every value the clearance takes once the room has settled. The
        // clearance follows where the bar is drawn, which can land a fraction
        // of a point off its resting place under a loaded test run. Less than
        // one device pixel can't be seen, so only a change of a pixel or more
        // counts as moving; a bar whose space wasn't kept moves the transcript
        // by the bar's whole height.
        let pixel = 1 / max(screen.view.window?.screen.scale ?? 3, 1)
        var moved: [CGFloat] = []
        let settled = ContinuousClock.now.advanced(by: .milliseconds(600))
        while ContinuousClock.now < settled {
            if abs(screen.transcriptClearance - reserved) >= pixel { moved.append(screen.transcriptClearance) }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(moved.isEmpty, "the transcript moved after the room slid in: \(reserved) → \(moved)")
    }

    /// The message bar in a room screen's page, shown or not.
    private static func bar(in root: UIView) -> ScreenComposerContainer? {
        if let bar = root as? ScreenComposerContainer { return bar }
        for child in root.subviews {
            if let bar = bar(in: child) { return bar }
        }
        return nil
    }
}
