import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The home screen's burger drawer.
///
/// The drawer chooses what the home screen shows, and opens Settings from
/// the gear at its bottom. Every row it shows must open something: a control
/// that looks live and does nothing reads as a broken app.
@MainActor
@Suite struct MenuDrawerTests {

    @Test func everyRowShowsItsSection() {
        let drawer = MenuDrawerViewController()
        drawer.loadViewIfNeeded()
        let (titles, opened) = selectEveryRow(of: drawer)

        #expect(titles == ["Fonsos", "Rooms", "Automations", "Catalog", "Computers", "Sign-ins & keys", "Quotas", "Budgets", "Permissions"])
        #expect(
            opened == [.alfonsos, .rooms, .flows, .catalog, .computers, .signIns, .quotas, .budgets, .permissions],
            "a row opened the wrong section: \(opened)")
        #expect(opened.map(\.section) == [.alfonsos, .rooms, .flows, nil, .computers, nil, .quotas, nil, nil])
    }

    /// A new Fonso is hired with the plus on the Fonsos row, and only once a paired computer offers it. It opens its page and not the
    /// row's.
    @Test func thePlusOnTheFonsosRowHires() throws {
        let drawer = MenuDrawerViewController(current: .rooms)
        drawer.loadViewIfNeeded()
        func buttons() -> [UIButton?] {
            (0..<drawer.tableView(drawer.tableView, numberOfRowsInSection: 0)).map {
                drawer.tableView(drawer.tableView, cellForRowAt: IndexPath(row: $0, section: 0)).accessoryView as? UIButton
            }
        }
        #expect(buttons().allSatisfy { $0 == nil })
        var hired = 0, opened: [MenuDrawerViewController.Destination] = []
        drawer.onSelect = { opened.append($0) }
        drawer.offerHiring { hired += 1 }
        #expect(buttons().dropFirst().allSatisfy { $0 == nil })
        let plus = try #require(buttons().first ?? nil)
        #expect(plus.accessibilityLabel == "Hire a Fonso…" && plus.frame.width >= 44 && plus.frame.height >= 44)
        plus.sendActions(for: .touchUpInside)
        #expect(hired == 1 && opened.isEmpty)
    }

    /// The section the screen shows now is marked, to VoiceOver too.
    @Test func theSectionShownIsMarked() {
        let rooms = MenuDrawerViewController(current: .rooms)
        rooms.loadViewIfNeeded()
        #expect(selectedTitles(of: rooms) == ["Rooms"])
    }

    @Test func pressingARowDrawsOnlyTheRoundedBand() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        for style in [UIUserInterfaceStyle.light, .dark] {
            let appearance = style == .light ? "light" : "dark"
            let drawer = MenuDrawerViewController(current: .flows)
            try await AppearanceProbe.withWindow(in: scene, style: style, category: .large, make: { drawer }) { window, _ in
                let table = drawer.tableView
                let pressed = try #require(table.cellForRow(at: IndexPath(row: 1, section: 0)))
                let current = try #require(table.cellForRow(at: IndexPath(row: 2, section: 0)))
                let plain = try #require(table.cellForRow(at: IndexPath(row: 3, section: 0)))
                try #require((pressed.contentConfiguration as? UIListContentConfiguration)?.text == "Rooms")
                try #require(current.accessibilityTraits.contains(.selected))
                pressed.setHighlighted(true, animated: false)
                try #require(pressed.configurationState.isHighlighted)

                let format = UIGraphicsImageRendererFormat()
                format.scale = window.traitCollection.displayScale
                format.opaque = true
                format.preferredRange = .standard
                var drawn = false
                let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
                    drawn = window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
                }
                try #require(drawn, "the menu didn't render in \(appearance) appearance")
                if let folder = try TestRenders.folder("highlighted") {
                    try #require(image.pngData()).write(to: folder.appendingPathComponent("\(appearance).png"))
                }

                let traits = drawer.view.traitCollection
                let paper = PaperPalette.paper.resolvedColor(with: traits)
                let ink = PaperPalette.ink.resolvedColor(with: traits)
                for (cell, row, opacity) in [(pressed, "pressed", 0.1), (current, "current", 0.06), (plain, "plain", 0.0)] {
                    let frame = cell.convert(cell.bounds, to: window)
                    let middle = frame.midY
                    let edgeGutters = (1...11).flatMap { offset in
                        [CGPoint(x: frame.minX + CGFloat(offset), y: middle),
                         CGPoint(x: frame.maxX - CGFloat(offset), y: middle)]
                    }
                    // Inside the inset rectangle but outside a rounded corner.
                    let corners = [frame.minX + 16, frame.maxX - 16].flatMap { x in
                        [CGPoint(x: x, y: frame.minY + 5), CGPoint(x: x, y: frame.maxY - 5)]
                    }
                    let endGutters = [CGPoint(x: frame.midX, y: frame.minY + 1),
                                      CGPoint(x: frame.midX, y: frame.maxY - 1)]
                    let band = (13...32).map { CGPoint(x: frame.maxX - CGFloat($0), y: middle) }
                        + [CGPoint(x: frame.midX, y: middle)]
                    try expectPixels(in: image, at: edgeGutters + corners + endGutters,
                                     matching: paper, over: paper, label: "\(appearance) \(row) outside band")
                    try expectPixels(in: image, at: band,
                                     matching: ink.withAlphaComponent(opacity), over: paper,
                                     label: "\(appearance) \(row) inside band")
                }
            }
        }
    }

    private func expectPixels(in image: UIImage, at points: [CGPoint], matching color: UIColor,
                              over paper: UIColor, label: String) throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        format.preferredRange = .standard
        let size = CGSize(width: 1, height: 1)
        let reference = UIGraphicsImageRenderer(size: size, format: format).image { context in
            context.cgContext.setBlendMode(.normal)
            paper.setFill()
            context.cgContext.fill(CGRect(origin: .zero, size: size))
            color.setFill()
            context.cgContext.fill(CGRect(origin: .zero, size: size))
        }
        let expected = try pixel(in: reference, at: .zero)
        for point in points {
            let actual = try pixel(in: image, at: point)
            // Converting both captures to sRGB can round the channels differently.
            if zip(actual, expected).contains(where: { abs(Int($0.0) - Int($0.1)) > 2 }) {
                Issue.record("\(label) at \(point): expected \(expected), got \(actual)")
                return
            }
        }
    }

    private func pixel(in image: UIImage, at point: CGPoint) throws -> [UInt8] {
        let bounds = CGRect(x: (point.x * image.scale).rounded(.down),
                            y: (point.y * image.scale).rounded(.down), width: 1, height: 1)
        let source = try #require(image.cgImage)
        let cropped = try #require(source.cropping(to: bounds))
        var pixel = [UInt8](repeating: 0, count: 4)
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        try pixel.withUnsafeMutableBytes { bytes in
            let context = try #require(CGContext(data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                                                bytesPerRow: 4, space: space,
                                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(cropped, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        }
        return pixel
    }

    /// The gear at the bottom opens Settings.
    @Test func theGearOpensSettings() {
        let drawer = MenuDrawerViewController()
        drawer.loadViewIfNeeded()
        var opened: [MenuDrawerViewController.Destination] = []
        drawer.onSelect = { opened.append($0) }
        #expect(drawer.settingsButton.accessibilityLabel == "Settings")
        drawer.settingsButton.sendActions(for: .touchUpInside)
        #expect(opened == [.settings])
        #expect(MenuDrawerViewController.Destination.settings.section == nil,
                "Settings would switch the screen instead of opening over the menu")
    }

    /// The footer names the account this phone is signed in to, and shows
    /// nothing in its place while the phone doesn't know it.
    @Test func theFooterShowsTheSignedInAccountOnlyWhenKnown() {
        let signedIn = MenuDrawerViewController(account: "robin@example.com")
        signedIn.loadViewIfNeeded()
        #expect(signedIn.accountLabel.text == "robin@example.com")
        #expect(!signedIn.accountLabel.isHidden)
        #expect(signedIn.accountLabel.accessibilityLabel == "Signed in as robin@example.com")

        for unknown in [nil, ""] as [String?] {
            let drawer = MenuDrawerViewController(account: unknown)
            drawer.loadViewIfNeeded()
            #expect(drawer.accountLabel.isHidden, "an unknown account still showed: \(String(describing: unknown))")
        }
    }

    private func selectEveryRow(
        of drawer: MenuDrawerViewController
    ) -> (titles: [String], opened: [MenuDrawerViewController.Destination]) {
        let table = drawer.tableView
        var opened: [MenuDrawerViewController.Destination] = []
        drawer.onSelect = { opened.append($0) }
        var titles: [String] = []
        for row in 0..<drawer.tableView(table, numberOfRowsInSection: 0) {
            let path = IndexPath(row: row, section: 0)
            titles.append(titleOfRow(at: path, in: drawer, table: table))
            drawer.tableView(table, didSelectRowAt: path)
        }
        return (titles, opened)
    }

    private func selectedTitles(of drawer: MenuDrawerViewController) -> [String] {
        let table = drawer.tableView
        return (0..<drawer.tableView(table, numberOfRowsInSection: 0)).compactMap { row in
            let path = IndexPath(row: row, section: 0)
            let cell = drawer.tableView(table, cellForRowAt: path)
            return cell.accessibilityTraits.contains(.selected)
                ? titleOfRow(at: path, in: drawer, table: table) : nil
        }
    }

    /// Each row is announced to VoiceOver as a button.
    @Test func everyRowIsAnnouncedAsAButton() {
        let drawer = MenuDrawerViewController()
        drawer.loadViewIfNeeded()
        let table = drawer.tableView

        for row in 0..<drawer.tableView(table, numberOfRowsInSection: 0) {
            let path = IndexPath(row: row, section: 0)
            let cell = drawer.tableView(table, cellForRowAt: path)
            #expect(cell.accessibilityTraits.contains(.button))
            #expect(!cell.accessibilityTraits.contains(.notEnabled))
        }
    }

    /// The close button at the top of the menu closes it.
    @Test func theCloseButtonClosesTheMenu() throws {
        let drawer = MenuDrawerViewController()
        drawer.loadViewIfNeeded()
        var closed = 0
        drawer.requestClose = { closed += 1 }
        let close = try #require(drawer.view.subviews.flatMap(\.subviews)
            .compactMap { $0 as? UIButton }.first { $0.accessibilityLabel == "Close menu" })
        close.sendActions(for: .touchUpInside)
        #expect(closed == 1)
    }

    private func titleOfRow(
        at path: IndexPath, in drawer: MenuDrawerViewController, table: UITableView
    ) -> String {
        let cell = drawer.tableView(table, cellForRowAt: path)
        return (cell.contentConfiguration as? UIListContentConfiguration)?.text ?? "?"
    }
}

/// The menu lies beneath the home screen, which slides aside to uncover it.
@MainActor
@Suite struct MenuSlideTests {
    private final class SnapshotCard: UIView {
        var requests: [Bool] = []
        var hasRendered = true

        override func snapshotView(afterScreenUpdates afterUpdates: Bool) -> UIView? {
            // Record the attempt without making UIKit move a detached view
            // that contains a child controller into its snapshot window.
            requests.append(afterUpdates)
            if afterUpdates { hasRendered = true }
            guard hasRendered else { return nil }
            return UIView()
        }
    }

    @Test func anAttachedCardWithoutAFirstFrameGetsARealPicture() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let host = CardHost()
        let card = SnapshotCard()
        host.drawerCard = card
        try await AppearanceProbe.withWindow(in: scene, make: { host }) { window, _ in
            try #require(card.window === window)
            card.hasRendered = false
            let presenter = HomeDrawerPresenter(host: host)
            presenter.present(MenuDrawerViewController(), from: .leading)
            #expect(card.requests == [false, true])
            #expect(presenter.cardStandIn != nil)
            presenter.dismiss()
            #expect(await eventually { host.view.subviews == [card] })
        }
    }

    @Test func aDrawerUnderAPushedPageClosesWithoutTakingADetachedSnapshot() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let host = CardHost()
        let card = SnapshotCard()
        host.drawerCard = card
        let navigation = UINavigationController(rootViewController: host)
        try await AppearanceProbe.withWindow(in: scene, make: { navigation }) { window, _ in
            try #require(card.window === window)
            let presenter = HomeDrawerPresenter(host: host)
            var covered: [Bool] = []
            presenter.onCoverChange = { covered.append($0) }
            let menu = MenuDrawerViewController()
            presenter.present(menu, from: .leading)
            try #require(card.requests == [false] && menu.parent === host)
            navigation.pushViewController(UIViewController(), animated: false)
            try #require(await eventually { card.window == nil && navigation.transitionCoordinator == nil })

            presenter.dismiss(afterChange: true)
            #expect(card.requests == [false])
            #expect(!presenter.isPresenting && menu.parent == nil)
            #expect(host.view.subviews == [card])
            #expect(covered == [true, false])
            #expect(!card.accessibilityElementsHidden)
            navigation.popViewController(animated: false)
            try #require(await eventually { card.window === window })

            // Selecting a section directly from the visible menu still needs
            // the new section's picture for the slide back onto the screen.
            presenter.present(MenuDrawerViewController(), from: .leading)
            presenter.dismiss(afterChange: true)
            #expect(card.requests == [false, false, true])
            #expect(await eventually { covered == [true, false, true, false] })
        }
    }

    /// Closed, the menu sits a little smaller under a shade. Open, the card
    /// and its shadow are off the screen to the right, and the menu is at full
    /// size, unshaded.
    @Test func thePoseRunsFromCoveredToOpen() {
        let covered = HomeDrawerPresenter.menuPose(progress: 0, width: 400)
        #expect(covered == .init(cardOffset: 0, menuScale: 0.92, shadeAlpha: 0.5))
        let open = HomeDrawerPresenter.menuPose(progress: 1, width: 400)
        #expect(open == .init(cardOffset: 448, menuScale: 1, shadeAlpha: 0))
        let half = HomeDrawerPresenter.menuPose(progress: 0.5, width: 400)
        #expect(half.cardOffset == 224)
        #expect(abs(half.menuScale - 0.96) < 0.0001)
        #expect(half.shadeAlpha == 0.25)
        #expect(HomeDrawerPresenter.menuPose(progress: 1.4, width: 400) == open,
                "a drag past fully open isn't held at open")
    }

    /// Opening the menu slides a picture of the screen off to the right, above
    /// the menu, while the screen itself stays where it is, so its pages are
    /// never moved or laid out again. VoiceOver reads only the menu meanwhile.
    /// The close button slides the picture back and leaves only the screen.
    @Test func theMenuSlidesAPictureOfTheScreenAside() async throws {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        let window = scene.map { UIWindow(windowScene: $0) }
            ?? UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        let host = CardHost()
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }

        let presenter = HomeDrawerPresenter(host: host)
        let menu = MenuDrawerViewController()
        presenter.present(menu, from: .leading)

        let width = host.view.bounds.width
        let picture = try #require(presenter.cardStandIn)
        #expect(picture.transform.tx == width + HomeDrawerPresenter.cardShadowReach,
                "the screen's picture isn't headed off the screen")
        #expect(host.drawerCard.transform == .identity, "the screen itself was moved")
        #expect(host.drawerCard.accessibilityElementsHidden, "VoiceOver still reads the covered screen")
        let order = host.view.subviews
        let menuLayer = try #require(menu.view.superview)
        let cardIndex = try #require(order.firstIndex(of: host.drawerCard))
        let layerIndex = try #require(order.firstIndex(of: menuLayer))
        let pictureIndex = try #require(order.firstIndex(of: picture))
        #expect(cardIndex < layerIndex && layerIndex < pictureIndex,
                "the menu isn't between the screen and its picture")
        #expect(menu.view.transform.a == 1, "the open menu isn't at full size")

        menu.requestClose?()
        #expect(await eventually { host.view.subviews == [host.drawerCard] }, "the menu never closed")
        #expect(host.drawerCard.transform == .identity)
        #expect(!host.drawerCard.accessibilityElementsHidden, "VoiceOver can't read the screen again")
    }

    private func eventually(_ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(30)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return condition()
    }
}

/// A swipe in from the screen's left edge opens the menu under the finger.
/// A swipe that starts further in still moves whatever is under it, such as
/// the pager between an agent's board and chat.
@MainActor
@Suite struct MenuEdgeSwipeTests {
    /// Walks a swipe point by point: the card's leading edge stays under the
    /// finger the whole way, moves only in the finger's direction, never
    /// faster than it, and comes back the same way when the finger does.
    @Test func theCardFollowsTheFingerExactly() {
        let width: CGFloat = 402
        let reach = HomeDrawerPresenter.cardShadowReach
        var previous: CGFloat = 0
        for step in 0...520 {
            let finger = CGFloat(step)
            let progress = HomeDrawerPresenter.edgeSwipeProgress(translation: finger, width: width)
            let card = HomeDrawerPresenter.menuPose(progress: progress, width: width).cardOffset
            #expect(card >= previous, "the card moved back while the finger moved on, at \(finger)")
            #expect(card - previous <= 1.0001, "the card moved faster than the finger, at \(finger)")
            #expect(card <= width + reach, "the card went past fully open, at \(finger)")
            if finger <= width + reach {
                #expect(abs(card - finger) < 0.001, "the card left the finger at \(finger)")
            }
            previous = card
        }
        for step in stride(from: 520, through: 0, by: -1) {
            let finger = CGFloat(step)
            let progress = HomeDrawerPresenter.edgeSwipeProgress(translation: finger, width: width)
            let card = HomeDrawerPresenter.menuPose(progress: progress, width: width).cardOffset
            #expect(card <= previous, "the card moved on while the finger came back, at \(finger)")
            previous = card
        }
        #expect(HomeDrawerPresenter.edgeSwipeProgress(translation: -40, width: width) == 0,
                "a swipe back past the edge moved the card left of the screen")
    }

    /// Letting go: a flick to the right opens it from anywhere; a slow release
    /// opens it only past halfway; a flick back to the left closes it even
    /// past halfway.
    @Test func letGoOpensPastHalfwayOrOnAFlick() {
        #expect(HomeDrawerPresenter.edgeSwipeOpens(progress: 0.1, velocity: 900))
        #expect(!HomeDrawerPresenter.edgeSwipeOpens(progress: 0.4, velocity: 0))
        #expect(HomeDrawerPresenter.edgeSwipeOpens(progress: 0.6, velocity: 0))
        #expect(!HomeDrawerPresenter.edgeSwipeOpens(progress: 0.8, velocity: -900))
    }

    /// The swipe is on the whole screen but takes only touches that start in
    /// the left edge strip, and only while it has a menu to open and none is
    /// open. Every other drag on the screen, the pager's and the dock's
    /// included, waits for it to fail, so a touch that starts at the edge
    /// opens the menu and nothing else. A drag outside the home screen
    /// doesn't wait.
    @Test func theSwipeStartsOnlyAtTheLeftEdgeAndOtherDragsWaitForIt() throws {
        let pages = HomeFixturePages()
        let home = HomeViewController(pageProvider: pages)
        home.loadViewIfNeeded()
        let presenter = HomeDrawerPresenter(host: home)
        presenter.makeMenu = { MenuDrawerViewController() }
        let swipe = presenter.menuEdgeSwipe

        #expect(swipe.view === home.view)
        #expect(presenter.takesEdgeTouch(at: CGPoint(x: 0, y: 400)))
        #expect(presenter.takesEdgeTouch(at: CGPoint(x: HomeDrawerPresenter.edgeWidth, y: 400)))
        #expect(!presenter.takesEdgeTouch(at: CGPoint(x: HomeDrawerPresenter.edgeWidth + 1, y: 400)),
                "a touch past the edge strip was taken")
        #expect(!presenter.takesEdgeTouch(at: CGPoint(x: 200, y: 400)),
                "a mid-screen touch was taken from the pager")
        #expect(HomeDrawerPresenter.edgeSwipeBegins(velocity: CGPoint(x: 600, y: 100)))
        #expect(!HomeDrawerPresenter.edgeSwipeBegins(velocity: CGPoint(x: 100, y: 600)),
                "a vertical scroll from the edge became a menu swipe")
        #expect(!HomeDrawerPresenter.edgeSwipeBegins(velocity: CGPoint(x: -600, y: 0)))
        #expect(presenter.gestureRecognizer(swipe, shouldBeRequiredToFailBy: home.pager.panGestureRecognizer),
                "a swipe from the edge would also move the pager")
        let dockDrags = home.dock.allSubviewsAndSelf.flatMap { $0.gestureRecognizers ?? [] }
            .filter { $0 is UIPanGestureRecognizer }
        #expect(!dockDrags.isEmpty, "the dock has no drag to check")
        for drag in dockDrags {
            #expect(presenter.gestureRecognizer(swipe, shouldBeRequiredToFailBy: drag),
                    "a swipe from the edge would also move the dock")
        }
        let elsewhere = UIScrollView()
        #expect(!presenter.gestureRecognizer(swipe, shouldBeRequiredToFailBy: elsewhere.panGestureRecognizer),
                "a drag outside the home screen waits for the edge swipe")
        presenter.makeMenu = nil
        #expect(!presenter.takesEdgeTouch(at: CGPoint(x: 0, y: 400)), "with no menu to open, the swipe took a touch")
    }

    /// Driven point by point on a real screen: the menu opens under the
    /// finger, the screen's picture tracks it, a release past halfway leaves
    /// the menu open, and a released short swipe slides the screen back and
    /// uncovers it.
    @Test func aSwipeOpensTheMenuUnderTheFingerAndAShortOneSlidesBack() async throws {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        let window = scene.map { UIWindow(windowScene: $0) }
            ?? UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        let host = CardHost()
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        let presenter = HomeDrawerPresenter(host: host)
        presenter.makeMenu = { MenuDrawerViewController() }
        var covered: [Bool] = []
        presenter.onCoverChange = { covered.append($0) }

        presenter.followMenuEdgeSwipe(.began, translation: 0, velocity: 0)
        #expect(presenter.isPresenting)
        #expect(covered == [true])
        for finger in stride(from: CGFloat(10), through: 300, by: 10) {
            presenter.followMenuEdgeSwipe(.changed, translation: finger, velocity: 200)
            let picture = try #require(presenter.cardStandIn)
            #expect(abs(picture.transform.tx - finger) < 0.001, "the screen's picture left the finger at \(finger)")
        }
        presenter.followMenuEdgeSwipe(.ended, translation: 300, velocity: 0)
        let width = host.view.bounds.width
        let picture = try #require(presenter.cardStandIn)
        #expect(await eventually {
            picture.layer.presentation()?.affineTransform().tx ?? picture.transform.tx
                >= width + HomeDrawerPresenter.cardShadowReach - 0.5
        }, "a release past halfway didn't open the menu")
        #expect(presenter.isPresenting)
        #expect(!presenter.takesEdgeTouch(at: .zero), "the open menu's edge took another swipe")
        presenter.dismiss()
        #expect(await eventually { !presenter.isPresenting && host.view.subviews == [host.drawerCard] })
        #expect(covered == [true, false])

        presenter.followMenuEdgeSwipe(.began, translation: 0, velocity: 0)
        presenter.followMenuEdgeSwipe(.changed, translation: 80, velocity: 100)
        presenter.followMenuEdgeSwipe(.ended, translation: 80, velocity: 100)
        #expect(await eventually { host.view.subviews == [host.drawerCard] },
                "a short swipe left the menu open")
        #expect(!presenter.isPresenting)
        #expect(covered == [true, false, true, false], "the screen wasn't uncovered after a short swipe")
        #expect(!host.drawerCard.accessibilityElementsHidden)

        // A swipe the system cancels, as it does when a call comes in, slides
        // back however far it had gone.
        presenter.followMenuEdgeSwipe(.began, translation: 0, velocity: 0)
        presenter.followMenuEdgeSwipe(.changed, translation: 350, velocity: 800)
        presenter.followMenuEdgeSwipe(.cancelled, translation: 350, velocity: 800)
        #expect(await eventually { host.view.subviews == [host.drawerCard] },
                "a cancelled swipe left the menu open")
        #expect(covered == [true, false, true, false, true, false])
    }

    private func eventually(_ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(30)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return condition()
    }
}

/// The filter lies beneath the home screen too, on the right. Opening it
/// slides the screen left by the filter's width and leaves a strip of the
/// screen in view, which closes the filter. A swipe in from the right edge
/// opens it, but only while the board page shows.
@MainActor
@Suite struct FilterSlideTests {
    private static let bounds = CGRect(x: 0, y: 0, width: 402, height: 874)

    /// Closed, the filter sits a little smaller under a shade. Open, the card
    /// has moved left by exactly the filter's width, which leaves a strip of
    /// the screen.
    @Test func thePoseRunsFromCoveredToOpen() {
        let width = HomeDrawerPresenter.filterWidth(for: Self.bounds)
        #expect(width == 346, "the filter leaves no strip of the screen in view")
        let covered = HomeDrawerPresenter.filterPose(progress: 0, filterWidth: width)
        #expect(covered == .init(cardOffset: 0, menuScale: 0.92, shadeAlpha: 0.5))
        let open = HomeDrawerPresenter.filterPose(progress: 1, filterWidth: width)
        #expect(open == .init(cardOffset: -346, menuScale: 1, shadeAlpha: 0))
        #expect(HomeDrawerPresenter.filterPose(progress: 1.4, filterWidth: width) == open,
                "a drag past fully open isn't held at open")
    }

    /// Opening the filter slides the screen's picture left by the filter's
    /// width and puts the filter on the right, beside it. The strip of the
    /// screen left in view is covered by a catcher that closes on a tap.
    /// Closing leaves only the screen.
    @Test func theFilterSlidesTheScreenLeftAndLeavesAStripThatClosesIt() async throws {
        let (window, host) = Self.makeHost()
        defer { window.isHidden = true }
        let presenter = HomeDrawerPresenter(host: host)
        let filter = UIViewController()
        filter.view.backgroundColor = .white
        presenter.present(filter, from: .trailing)

        let bounds = host.view.bounds
        let width = HomeDrawerPresenter.filterWidth(for: bounds)
        let picture = try #require(presenter.cardStandIn)
        #expect(picture.transform.tx == -width, "the screen's picture isn't headed left by the filter's width")
        #expect(abs(filter.view.center.x - (bounds.width - width / 2)) < 0.001,
                "the filter isn't on the right, beside the screen's strip")
        let catcher = try #require(presenter.cardCatcher)
        #expect(catcher.frame == CGRect(x: 0, y: 0, width: bounds.width - width, height: bounds.height),
                "the catcher doesn't cover the strip of screen left in view")
        let order = host.view.subviews
        let pictureIndex = try #require(order.firstIndex(of: picture))
        let catcherIndex = try #require(order.firstIndex(of: catcher))
        #expect(pictureIndex < catcherIndex, "the screen's picture covers the catcher")
        #expect(catcher.gestureRecognizers?.contains { $0 is UITapGestureRecognizer } == true,
                "a tap on the strip doesn't close the filter")

        presenter.dismiss()
        #expect(await Self.eventually { host.view.subviews == [host.drawerCard] }, "the filter never closed")
        #expect(presenter.cardCatcher == nil)
    }

    /// A drag to the right closes the filter: past halfway or with a flick to
    /// the right; a flick back to the left keeps it open. The menu still
    /// closes toward the left.
    @Test func aDragToTheRightClosesTheFilter() {
        let b = Self.bounds
        #expect(HomeDrawerPresenter.closingProgress(side: .trailing, translation: 0, bounds: b) == 1)
        #expect(HomeDrawerPresenter.closingProgress(side: .trailing, translation: 173, bounds: b) == 0.5)
        #expect(HomeDrawerPresenter.closingProgress(side: .trailing, translation: -50, bounds: b) == 1,
                "a drag left pushed the filter past open")
        #expect(HomeDrawerPresenter.closingDragCloses(side: .trailing, progress: 0.9, velocity: 900))
        #expect(HomeDrawerPresenter.closingDragCloses(side: .trailing, progress: 0.4, velocity: 0))
        #expect(!HomeDrawerPresenter.closingDragCloses(side: .trailing, progress: 0.6, velocity: 0))
        #expect(!HomeDrawerPresenter.closingDragCloses(side: .trailing, progress: 0.3, velocity: -900),
                "a flick back open closed the filter")
        #expect(HomeDrawerPresenter.closingDragCloses(side: .leading, progress: 0.9, velocity: -900))
        #expect(!HomeDrawerPresenter.closingDragCloses(side: .leading, progress: 0.9, velocity: 900))
    }

    /// Walks a swipe in from the right edge point by point: the card's
    /// trailing edge stays under the finger, moves only with it, and stops at
    /// fully open. Letting go opens past halfway or on a flick to the left.
    @Test func theCardFollowsTheFingerFromTheRightEdge() {
        let width = HomeDrawerPresenter.filterWidth(for: Self.bounds)
        var previous: CGFloat = 0
        for step in 0...420 {
            let finger = -CGFloat(step)
            let progress = HomeDrawerPresenter.filterEdgeSwipeProgress(translation: finger, filterWidth: width)
            let card = HomeDrawerPresenter.filterPose(progress: progress, filterWidth: width).cardOffset
            #expect(card <= previous, "the card moved back while the finger moved on, at \(finger)")
            #expect(previous - card <= 1.0001, "the card moved faster than the finger, at \(finger)")
            #expect(card >= -width, "the card went past fully open, at \(finger)")
            if -finger <= width {
                #expect(abs(card - finger) < 0.001, "the card left the finger at \(finger)")
            }
            previous = card
        }
        #expect(HomeDrawerPresenter.filterEdgeSwipeProgress(translation: 40, filterWidth: width) == 0,
                "a swipe back past the edge moved the card off the screen's right")
        #expect(HomeDrawerPresenter.filterEdgeSwipeOpens(progress: 0.1, velocity: -900))
        #expect(!HomeDrawerPresenter.filterEdgeSwipeOpens(progress: 0.4, velocity: 0))
        #expect(HomeDrawerPresenter.filterEdgeSwipeOpens(progress: 0.6, velocity: 0))
        #expect(!HomeDrawerPresenter.filterEdgeSwipeOpens(progress: 0.8, velocity: 900))
    }

    /// The swipe takes only touches that start in the right edge strip, only
    /// while the home screen allows it and there is a filter to open. Other
    /// drags on the screen, the pager's included, wait for it to fail.
    @Test func theSwipeStartsOnlyAtTheRightEdgeWhileAllowed() {
        let pages = HomeFixturePages()
        let home = HomeViewController(pageProvider: pages)
        home.loadViewIfNeeded()
        home.view.frame = Self.bounds
        let presenter = HomeDrawerPresenter(host: home)
        presenter.makeMenu = { MenuDrawerViewController() }
        presenter.makeFilter = { UIViewController() }
        var allowed = true
        presenter.filterEdgeSwipeAllowed = { allowed }
        let right = home.view.bounds.width
        let edge = HomeDrawerPresenter.edgeWidth

        #expect(presenter.filterEdgeSwipe.view === home.view)
        #expect(presenter.takesFilterEdgeTouch(at: CGPoint(x: right - 1, y: 400)))
        #expect(presenter.takesFilterEdgeTouch(at: CGPoint(x: right - edge, y: 400)))
        #expect(!presenter.takesFilterEdgeTouch(at: CGPoint(x: right - edge - 1, y: 400)),
                "a touch past the edge strip was taken")
        #expect(!presenter.takesFilterEdgeTouch(at: CGPoint(x: 200, y: 400)),
                "a mid-screen touch was taken from the pager")
        #expect(!presenter.takesEdgeTouch(at: CGPoint(x: right - 1, y: 400)),
                "the menu's swipe took a touch at the right edge")
        #expect(HomeDrawerPresenter.filterEdgeSwipeBegins(velocity: CGPoint(x: -600, y: 100)))
        #expect(!HomeDrawerPresenter.filterEdgeSwipeBegins(velocity: CGPoint(x: -100, y: 600)),
                "a vertical scroll from the edge became a filter swipe")
        #expect(!HomeDrawerPresenter.filterEdgeSwipeBegins(velocity: CGPoint(x: 600, y: 0)))
        #expect(presenter.gestureRecognizer(
            presenter.filterEdgeSwipe, shouldBeRequiredToFailBy: home.pager.panGestureRecognizer),
            "a swipe from the right edge would also move the pager")

        allowed = false
        #expect(!presenter.takesFilterEdgeTouch(at: CGPoint(x: right - 1, y: 400)),
                "the swipe took a touch while the home screen didn't allow it")
        allowed = true
        presenter.makeFilter = nil
        #expect(!presenter.takesFilterEdgeTouch(at: CGPoint(x: right - 1, y: 400)),
                "with no filter to open, the swipe took a touch")
    }

    /// Driven point by point on a real screen: the filter opens under the
    /// finger and stays open past halfway; a short swipe slides back and
    /// leaves only the screen.
    @Test func aSwipeOpensTheFilterUnderTheFingerAndAShortOneSlidesBack() async throws {
        let (window, host) = Self.makeHost()
        defer { window.isHidden = true }
        let presenter = HomeDrawerPresenter(host: host)
        presenter.makeFilter = { UIViewController() }
        presenter.filterEdgeSwipeAllowed = { true }

        presenter.followFilterEdgeSwipe(.began, translation: 0, velocity: 0)
        #expect(presenter.isPresenting)
        for finger in stride(from: CGFloat(-10), through: -300, by: -10) {
            presenter.followFilterEdgeSwipe(.changed, translation: finger, velocity: -200)
            let picture = try #require(presenter.cardStandIn)
            #expect(abs(picture.transform.tx - finger) < 0.001, "the screen's picture left the finger at \(finger)")
        }
        presenter.followFilterEdgeSwipe(.ended, translation: -300, velocity: 0)
        let width = HomeDrawerPresenter.filterWidth(for: host.view.bounds)
        let picture = try #require(presenter.cardStandIn)
        #expect(await Self.eventually {
            (picture.layer.presentation()?.affineTransform().tx ?? picture.transform.tx) <= -width + 0.5
        }, "a release past halfway didn't open the filter")
        #expect(presenter.isPresenting)
        presenter.dismiss()
        #expect(await Self.eventually { !presenter.isPresenting && host.view.subviews == [host.drawerCard] })

        presenter.followFilterEdgeSwipe(.began, translation: 0, velocity: 0)
        presenter.followFilterEdgeSwipe(.changed, translation: -60, velocity: -100)
        presenter.followFilterEdgeSwipe(.ended, translation: -60, velocity: -100)
        #expect(await Self.eventually { host.view.subviews == [host.drawerCard] },
                "a short swipe left the filter open")
        #expect(!presenter.isPresenting)
    }

    private static func makeHost() -> (UIWindow, CardHost) {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        let window = scene.map { UIWindow(windowScene: $0) } ?? UIWindow(frame: bounds)
        let host = CardHost()
        window.rootViewController = host
        window.isHidden = false
        return (window, host)
    }

    private static func eventually(_ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(30)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return condition()
    }
}

private extension UIView {
    var allSubviewsAndSelf: [UIView] { [self] + subviews.flatMap(\.allSubviewsAndSelf) }
}
