import Foundation
import Testing
import UIKit
@testable import Alfonso

/// The message bar stands in its screen's own page, on the page's keyboard
/// layout guide, rather than riding on the keyboard as its accessory.
///
/// A unit test can't raise a keyboard, and the guide follows only the real
/// one, so these check the arrangement that makes iOS carry the bar: its
/// bottom held to the guide's top, and a drag that takes the keyboard down
/// starting at the bar's top edge.
@MainActor
@Suite(.serialized)
struct ComposerPageBarTests {
    private func eventually(_ condition: @MainActor () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: .seconds(30))
        while ContinuousClock.now < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }

    private func shown() throws -> ComposerScreenFixture {
        let screen = try ComposerScreenFixture()
        screen.controller.viewWillAppear(false)
        screen.controller.viewDidAppear(false)
        screen.window.layoutIfNeeded()
        return screen
    }

    /// Whether `bar`'s bottom is held to the top of `page`'s keyboard layout
    /// guide by an active constraint, written either way round.
    static func standsOnKeyboardGuide(_ bar: UIView, in page: UIView) -> Bool {
        let guide = page.keyboardLayoutGuide
        return page.constraints.contains { constraint in
            guard constraint.isActive, constraint.relation == .equal, constraint.constant == 0 else { return false }
            let barBottomToGuideTop = constraint.firstItem === bar && constraint.firstAttribute == .bottom
                && constraint.secondItem === guide && constraint.secondAttribute == .top
            let guideTopToBarBottom = constraint.firstItem === guide && constraint.firstAttribute == .top
                && constraint.secondItem === bar && constraint.secondAttribute == .bottom
            return barBottomToGuideTop || guideTopToBarBottom
        }
    }

    /// The height a screen has given its bar, before any layout pass applies
    /// it: the bar's required height constraint. The bar has no intrinsic
    /// size, so this constraint alone decides its height.
    static func heightConstant(of bar: UIView) -> CGFloat? {
        bar.constraints.first {
            $0.isActive && $0.firstItem === bar && $0.firstAttribute == .height
                && $0.secondItem == nil && $0.priority == .required
        }?.constant
    }

    @Test func theChatsBarStandsInItsPageOnTheKeyboardGuide() throws {
        let screen = try shown()
        defer { screen.finish() }
        let page = try #require(screen.controller.view)

        #expect(screen.controller.inputAccessoryView == nil,
                "the screen offers its bar as the keyboard's accessory again")
        let bar = try #require(ComposerScreenFixture.descendant(of: ScreenComposerContainer.self, in: page),
                               "the bar isn't in the screen's page")
        #expect(Self.standsOnKeyboardGuide(bar, in: page),
                "the bar's bottom isn't held to the top of the page's keyboard layout guide")
        let height = try #require(Self.heightConstant(of: bar), "the bar has no height constraint")
        #expect(page.keyboardLayoutGuide.keyboardDismissPadding == height, """
            a drag takes the keyboard down from \(page.keyboardLayoutGuide.keyboardDismissPadding) points \
            above it, not from the bar's top edge \(height) points above it
            """)
    }

    /// A draft of several lines makes the bar taller, and where a drag starts
    /// taking the keyboard down moves up with the bar's top edge in the same
    /// turn.
    @Test func aTallerBarMovesWhereADragTakesTheKeyboard() throws {
        let screen = try shown()
        defer { screen.finish() }
        let page = try #require(screen.controller.view)
        let bar = try #require(ComposerScreenFixture.descendant(of: ScreenComposerContainer.self, in: page))
        let field = try #require(ComposerScreenFixture.descendant(of: ComposerTextField.self, in: bar))
        let restingHeight = try #require(Self.heightConstant(of: bar))

        field.text = "one\ntwo\nthree\nfour"
        screen.controller.textViewDidChange(field)

        let height = try #require(Self.heightConstant(of: bar))
        #expect(height > restingHeight, "setup: four lines didn't make the bar taller")
        #expect(page.keyboardLayoutGuide.keyboardDismissPadding == height, """
            the bar grew to \(height) points but a drag still takes the keyboard from \
            \(page.keyboardLayoutGuide.keyboardDismissPadding) points above it
            """)
    }

    /// Opening a photo lets the keyboard go. The keyboard is drawn above
    /// every screen, so a focused field would leave it over the photo; the
    /// bar itself is part of the page the photo covers.
    @Test func openingAPhotoLetsTheKeyboardGo() throws {
        let screen = try shown()
        defer { screen.finish() }
        let field = try #require(ComposerScreenFixture.descendant(
            of: ComposerTextField.self, in: screen.controller.view))
        field.becomeFirstResponder()
        #expect(field.isFirstResponder, "setup: the field couldn't take focus")

        let bytes = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 30)).pngData { context in
            UIColor.systemTeal.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 40, height: 30))
        }
        let source = try #require(TranscriptImageSource(
            identity: .attachment(.mediaDigest("att_bar")), bytes: bytes))
        _ = try #require(screen.controller.presentImageViewer(TranscriptImageSelection(
            source: source,
            sourceView: { nil })))
        #expect(!field.isFirstResponder, "the keyboard stayed up over the opening photo")
    }

    /// After the photo grid or a system picker, the field takes focus back if
    /// it had focus before, and only then: the bar stands in the page, so
    /// nothing else has to come back first.
    @Test func thePickerGivesFocusBackOnlyToAFieldThatHadIt() throws {
        let screen = try shown()
        defer { screen.finish() }
        let controller = screen.controller
        let field = try #require(ComposerScreenFixture.descendant(of: ComposerTextField.self, in: controller.view))

        field.becomeFirstResponder()
        #expect(field.isFirstResponder, "setup: the field couldn't take focus")
        controller.rememberComposerFocusForAttachmentFlow()
        // As the photo grid opens, it takes focus from the field.
        field.resignFirstResponder()
        controller.restoreComposerFocusAfterAttachmentFlow()
        #expect(field.isFirstResponder, "the field didn't get its focus back after the picker")

        field.resignFirstResponder()
        controller.rememberComposerFocusForAttachmentFlow()
        controller.restoreComposerFocusAfterAttachmentFlow()
        #expect(!field.isFirstResponder, "the keyboard opened after the picker for a field that had no focus")
    }

    /// The jump control rides just above the bar.
    @Test func theJumpControlSitsJustAboveTheBar() throws {
        let screen = try shown()
        defer { screen.finish() }
        let page = try #require(screen.controller.view)
        let band = try #require(ComposerScreenFixture.descendant(of: ControlOnlyHitTestView.self, in: page))
        let bar = try #require(ComposerScreenFixture.descendant(of: ScreenComposerContainer.self, in: page))
        let bandBottom = band.convert(band.bounds, to: screen.window).maxY
        let barTop = bar.convert(bar.bounds, to: screen.window).minY
        #expect(abs(bandBottom - (barTop - ComposerMetrics.jumpControlSpacing)) < 0.5, """
            the jump control's band ends at \(bandBottom), the bar starts at \(barTop)
            """)
        #expect(ComposerMetrics.jumpControlBandHeight >= 34, "the button is clipped by its parent")
    }

    /// A room the reader may post in stands its message bar in its page as the
    /// chat screen does: the bar's bottom on the page's keyboard layout guide,
    /// and a drag starting to take the keyboard at the bar's top edge.
    @Test func aRoomsBarStandsInItsPageOnTheKeyboardGuide() async throws {
        let scene = try #require(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let model = RoomsViewModel(client: RoomsFixtureClient())
        await model.openRoom("room_fixture_channel")
        #expect(RoomScreenController.composerState(of: model).mayPost,
                "setup: the fixture channel doesn't take posts")
        let screen = RoomScreenController(model: model, roomId: "room_fixture_channel")
        let window = UIWindow(windowScene: scene)
        window.frame = scene.screen.bounds
        window.rootViewController = screen
        window.makeKeyAndVisible()
        defer { window.isHidden = true }

        let page = try #require(screen.view)
        let shownBar = await eventually {
            ComposerScreenFixture.descendant(of: ScreenComposerContainer.self, in: page)?.isHidden == false
        }
        let bar = try #require(ComposerScreenFixture.descendant(of: ScreenComposerContainer.self, in: page))
        #expect(shownBar, "the room's bar isn't shown where the reader may post")
        #expect(screen.inputAccessoryView == nil, "the room offers its bar as the keyboard's accessory again")
        #expect(Self.standsOnKeyboardGuide(bar, in: page),
                "the room's bar isn't held to the top of the page's keyboard layout guide")
        let height = try #require(Self.heightConstant(of: bar))
        #expect(page.keyboardLayoutGuide.keyboardDismissPadding == height,
                "a drag in the room doesn't start taking the keyboard at the bar's top edge")
    }
}
