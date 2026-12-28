import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// What the person sees once a service has said that this version of the app
/// is too old, and how the window keeps it above everything else.
@MainActor @Suite(.serialized)
struct AppTooOldNoticeTests {
    // MARK: Strip or whole screen

    @Test func aConnectedComputerACallOrADeletedAccountKeepsThePagesInReach() {
        typealias Facts = AppTooOldPresentation.Facts
        for facts in [Facts(isConnected: true), Facts(isInCall: true), Facts(accountIsDeleted: true),
                      Facts(hasComputers: false, isInCall: true), Facts(hasComputers: false, accountIsDeleted: true)] {
            #expect(AppTooOldPresentation.notice(facts, waited: true) == .bar, "\(facts)")
        }
        #expect(AppTooOldPresentation.notice(Facts(), waited: false) == .bar)
        #expect(AppTooOldPresentation.notice(Facts(), waited: true) == .screen)
        // A phone with no computer has nothing to wait for.
        #expect(AppTooOldPresentation.notice(Facts(hasComputers: false), waited: false) == .screen)
    }

    @Test func theWholeScreenComesAfterAWaitAndGoesWhenAComputerConnects() throws {
        try withWindow { window in
            let state = AppTooOld()
            var time = ContinuousClock.now
            var facts = AppTooOldPresentation.Facts(isConnected: true)
            let notice = AppTooOldPresentation(appTooOld: state, window: window, now: { time }, facts: { facts })
            defer { notice.stop() }
            notice.refresh()
            #expect(window.tooOldNotice == nil, "nobody has said that the app is too old")

            state.rendezvousRefusedThisVersion()
            notice.refresh()
            #expect(window.tooOldNotice == .bar)
            facts.isConnected = false
            notice.refresh()
            time += AppTooOldPresentation.patience - .seconds(1)
            notice.refresh()
            #expect(window.tooOldNotice == .bar)
            time += .seconds(1)
            notice.refresh()
            #expect(window.tooOldNotice == .screen)

            // Neither coming back from the background nor waiting on brings the pages back.
            notice.updateState(.foregroundActive)
            notice.refresh()
            #expect(window.tooOldNotice == .screen)
            facts.isConnected = true
            notice.refresh()
            #expect(window.tooOldNotice == .bar)
        }
    }

    // MARK: The window

    @Test func theStripStaysAboveASheetAndTheSheetStartsBelowIt() async throws {
        try await withWindow { window in
            window.tooOldNotice = .bar
            window.layoutIfNeeded()
            let bar = try #require(window.subviews.last as? AppTooOldBar)
            #expect(bar.frame.minY == 0)
            #expect(bar.frame.height == window.safeAreaInsets.top + window.stripHeight)
            let root = try #require(window.rootViewController)
            #expect(root.view.safeAreaInsets.top == bar.frame.maxY)

            let sheet = UIViewController()
            sheet.view.backgroundColor = PaperPalette.paper
            PaperSheetStyle.apply(to: sheet)
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in root.present(sheet, animated: false) { done.resume() } }
            window.layoutIfNeeded()
            #expect(window.subviews.last === bar)
            let top = sheet.view.convert(sheet.view.bounds, to: window).minY + sheet.view.safeAreaInsets.top
            #expect(top >= bar.frame.maxY, "the strip covers the sheet's top")
            let middle = CGPoint(x: window.bounds.midX, y: bar.frame.maxY - 6)
            #expect(window.hitTest(middle, with: nil)?.isDescendant(of: bar) == true)

            // The sheet gets its own height back when the strip goes.
            window.tooOldNotice = nil
            window.layoutIfNeeded()
            #expect(sheet.sheetPresentationController?.detents.map(\.identifier) == [.large])
            #expect(root.additionalSafeAreaInsets.top == 0)
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in root.dismiss(animated: false) { done.resume() } }
        }
    }

    @Test func theStripCoversNoTextThatSomebodyReads() throws {
        try withWindow { window in
            let root = try #require(window.rootViewController)
            let scroll = UIScrollView(frame: root.view.bounds)
            scroll.contentSize = CGSize(width: 100, height: 4_000)
            root.view.addSubview(scroll)
            window.layoutIfNeeded()
            scroll.contentOffset.y = 900
            // The first line below everything that covers the page's top.
            func firstLine() -> CGFloat { scroll.contentOffset.y + scroll.adjustedContentInset.top }
            let line = firstLine()
            window.tooOldNotice = .bar
            window.layoutIfNeeded()
            #expect(window.stripHeight > 0)
            #expect(firstLine() == line)
        }
    }

    @Test func theMenuStartsBelowTheStrip() throws {
        try withWindow { window in
            let root = try #require(window.rootViewController), menu = MenuDrawerViewController()
            root.addChild(menu)
            root.view.addSubview(menu.view)
            menu.view.frame = root.view.bounds
            menu.didMove(toParent: root)
            @MainActor func top() throws -> CGFloat {
                root.view.setNeedsLayout()
                menu.view.setNeedsLayout()
                window.layoutIfNeeded()
                let views = descendants(menu.view)
                let close = try #require(views.first { $0.accessibilityIdentifier == "menu.close" })
                return close.convert(close.bounds, to: window).minY
            }
            let before = try top()
            window.tooOldNotice = .bar
            window.layoutIfNeeded()
            #expect(window.stripHeight > 0)
            #expect(try top() == before + window.stripHeight)
        }
    }

    @Test func theScreenCoversOpenSheetsAndSaysWhatStays() async throws {
        try await withWindow { window in
            let root = try #require(window.rootViewController)
            let sheet = UIViewController()
            PaperSheetStyle.apply(to: sheet)
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in root.present(sheet, animated: false) { done.resume() } }
            window.tooOldNotice = .screen
            window.layoutIfNeeded()
            let screen = try #require(window.subviews.last as? AppTooOldScreen)
            #expect(screen.frame == window.bounds)
            #expect(screen.accessibilityViewIsModal)
            #expect(texts(in: screen) == [AppTooOld.sentence, "Everything on this phone stays as it is."])
            #expect(button(in: screen)?.title == "Update")
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in root.dismiss(animated: false) { done.resume() } }
        }
    }

    @Test func voiceOverHearsTheSentenceOnce() throws {
        try withWindow { window in
            var announcements: [String] = []
            window.postAccessibility = { kind, argument in
                if kind == .announcement, let text = argument as? String { announcements.append(text) }
            }
            window.tooOldNotice = .bar
            window.tooOldNotice = .screen
            window.tooOldNotice = .bar
            #expect(announcements == [AppTooOld.sentence])
        }
    }

    @Test func atAccessibilitySizesTheButtonGoesBelowTheText() throws {
        for (category, below) in [(UIContentSizeCategory.large, false), (.accessibilityMedium, true),
                                  (.accessibilityExtraExtraExtraLarge, true)] {
            let bar = AppTooOldBar(onUpdate: {})
            bar.traitOverrides.preferredContentSizeCategory = category
            bar.updateTraitsIfNeeded()
            bar.frame = CGRect(x: 0, y: 0, width: 375, height: bar.contentHeight(width: 375))
            bar.layoutIfNeeded()
            let label = try #require(bar.subviews.first { $0 is UILabel })
            let button = try #require(button(in: bar))
            #expect((button.frame.minY >= label.frame.maxY) == below, "\(category.rawValue)")
            #expect(bar.bounds.contains(label.frame) && bar.bounds.contains(button.frame), "\(category.rawValue)")
            #expect(!label.frame.intersects(button.frame), "\(category.rawValue)")
        }
    }

    // MARK: Update

    @Test func updateOpensTestFlightOnlyInATestFlightBuildThatHasIt() async {
        let store = "https://apps.apple.com/app/id6794609541", testFlight = "itms-beta://"
        func opened(_ receipt: ExperimentEligibility.Receipt, testFlightOpens: Bool = true) async -> [String] {
            var urls: [String] = []
            await AppUpdateLink.open(readReceipt: { receipt }, openURL: {
                urls.append($0.absoluteString)
                return $0.absoluteString != testFlight || testFlightOpens
            })
            return urls
        }
        #expect(await opened(.sandbox) == [testFlight])
        #expect(await opened(.sandbox, testFlightOpens: false) == [testFlight, store])
        for receipt in ExperimentEligibility.Receipt.allCases where receipt != .sandbox {
            #expect(await opened(receipt) == [store], "\(receipt)")
        }
    }

    // MARK: Helpers

    private func makeWindow() throws -> AppWindow {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = AppWindow(windowScene: scene)
        window.rootViewController = UIViewController()
        window.postAccessibility = { _, _ in }
        window.isHidden = false
        window.layoutIfNeeded()
        return window
    }

    private func withWindow(_ body: (AppWindow) throws -> Void) throws {
        let window = try makeWindow()
        defer { window.isHidden = true; window.rootViewController = nil }
        try body(window)
    }

    private func withWindow(_ body: (AppWindow) async throws -> Void) async throws {
        let window = try makeWindow()
        defer { window.isHidden = true; window.rootViewController = nil }
        try await body(window)
    }

    private func descendants(_ view: UIView) -> [UIView] { view.subviews.flatMap { [$0] + descendants($0) } }

    private func texts(in view: UIView) -> [String] {
        descendants(view).filter { !($0.superview is PaperButton) }.compactMap { ($0 as? UILabel)?.text }
    }

    private func button(in view: UIView) -> PaperButton? { descendants(view).compactMap { $0 as? PaperButton }.first }
}
