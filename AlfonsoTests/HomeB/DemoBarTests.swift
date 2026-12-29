import Testing
import UIKit
@testable import Alfonso

/// The demo's line above every page: pages begin below it, it cuts no words, and
/// leaves with one tap.
@MainActor @Suite(.serialized)
struct DemoBarTests {
    @Test(arguments: [UIUserInterfaceStyle.light, .dark], [402, 820, 1180] as [CGFloat])
    func thePageBeginsBelowTheLine(style: UIUserInterfaceStyle, width: CGFloat) throws {
        for category in [UIContentSizeCategory.large, .accessibilityExtraExtraExtraLarge] {
            try withWindow { window in
                window.overrideUserInterfaceStyle = style
                window.traitOverrides.preferredContentSizeCategory = category
                window.frame.size.width = width
                window.onLeaveDemo = {}
                window.layoutIfNeeded()
                let bar = try #require(bar(in: window))
                #expect(bar.frame.minY == 0 && bar.frame.width == window.bounds.width)
                #expect(bar.frame.height == window.safeAreaInsets.top + window.stripHeight)
                #expect(window.rootViewController?.view.safeAreaInsets.top == bar.frame.maxY, "\(category.rawValue)")
                window.onLeaveDemo = nil
                window.layoutIfNeeded()
                #expect(window.rootViewController?.additionalSafeAreaInsets.top == 0)
                #expect(self.bar(in: window) == nil)
            }
        }
    }

    @Test(arguments: [402, 820, 1180] as [CGFloat])
    func theSentenceIsNeverCutAndTheButtonIsLargeEnough(width: CGFloat) throws {
        for category in [UIContentSizeCategory.extraSmall, .large, .extraExtraExtraLarge, .accessibilityMedium,
                         .accessibilityExtraExtraExtraLarge] {
            let bar = DemoBar(onLeave: {})
            bar.traitOverrides.preferredContentSizeCategory = category
            bar.updateTraitsIfNeeded()
            bar.frame = CGRect(x: 0, y: 0, width: width, height: bar.contentHeight(width: width))
            bar.layoutIfNeeded()
            let label = try #require(bar.subviews.compactMap { $0 as? UILabel }.first)
            let button = try #require(bar.subviews.compactMap { $0 as? PaperButton }.first)
            #expect(label.text == "This is a demo. Nothing leaves this phone." && label.numberOfLines == 0)
            #expect(label.sizeThatFits(CGSize(width: label.bounds.width, height: .greatestFiniteMagnitude)).height <= label.bounds.height + 1)
            #expect(bar.bounds.contains(label.frame) && !label.frame.intersects(button.frame), "\(category.rawValue)")
            let reach = bar.bounds.intersection(bar.buttonReach)
            #expect(reach.width >= 44 && reach.height >= 44, "\(category.rawValue): \(reach)")
            #expect(bar.hitTest(CGPoint(x: reach.midX, y: reach.minY + 1), with: nil) === button)
        }
    }

    @Test func voiceOverReadsTheSentenceThenTheButton() throws {
        let bar = DemoBar(onLeave: {})
        let elements = try #require(bar.accessibilityElements as? [UIView])
        #expect(elements.map(\.accessibilityLabel) == ["This is a demo. Nothing leaves this phone.", "Leave"])
    }

    @Test func leaveLeaves() throws {
        try withWindow { window in
            var left = 0
            window.onLeaveDemo = { left += 1 }
            let button = try #require(bar(in: window)?.subviews.compactMap { $0 as? PaperButton }.first)
            button.sendActions(for: .touchUpInside)
            #expect(left == 1)
        }
    }

    @Test func theNoticeOfAnOldAppStandsBelowTheLine() throws {
        try withWindow { window in
            window.onLeaveDemo = {}
            window.tooOldNotice = .bar
            window.layoutIfNeeded()
            let line = try #require(bar(in: window)), notice = try #require(window.subviews.compactMap { $0 as? AppTooOldBar }.first)
            #expect(notice.frame.minY == line.frame.maxY && notice.frame.height > 0)
            #expect(window.rootViewController?.view.safeAreaInsets.top == notice.frame.maxY)
        }
    }

    @Test func aSheetLiesOverTheLineAndKeepsItsHeight() async throws {
        let window = try makeWindow()
        defer { window.isHidden = true; window.rootViewController = nil }
        window.onLeaveDemo = {}
        window.layoutIfNeeded()
        let line = try #require(bar(in: window)), root = try #require(window.rootViewController)
        let sheet = UIViewController()
        PaperSheetStyle.apply(to: sheet)
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in root.present(sheet, animated: false) { done.resume() } }
        window.layoutIfNeeded()
        let place = try #require(window.subviews.firstIndex(of: line))
        let above = try #require(window.subviews.firstIndex { sheet.view.isDescendant(of: $0) })
        #expect(above > place)
        #expect(sheet.sheetPresentationController?.detents.map(\.identifier) == [.large])
        #expect(sheet.additionalSafeAreaInsets.top == 0)
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in root.dismiss(animated: false) { done.resume() } }
    }

    /// iOS takes the page below out of the window while a full screen page is
    /// shown, and puts both into one container on the way there.
    @Test(arguments: [false, true])
    func aFullScreenPageBeginsBelowTheLineToo(animated: Bool) async throws {
        let window = try makeWindow()
        defer { window.isHidden = true; window.rootViewController = nil }
        window.onLeaveDemo = {}
        window.layoutIfNeeded()
        let line = try #require(bar(in: window)), root = try #require(window.rootViewController)
        func present(_ page: UIViewController, over presenter: UIViewController) async {
            await withCheckedContinuation { done in presenter.present(page, animated: animated) { done.resume() } }
            window.layoutIfNeeded()
        }
        func dismiss(from presenter: UIViewController) async {
            await withCheckedContinuation { done in presenter.dismiss(animated: animated) { done.resume() } }
            window.layoutIfNeeded()
        }
        /// Whether the line lies over the page.
        func isOver(_ page: UIViewController) throws -> Bool {
            let container = try #require(window.subviews.firstIndex { page.view.isDescendant(of: $0) })
            return try #require(window.subviews.firstIndex(of: line)) > container
        }

        let page = UIViewController()
        page.modalPresentationStyle = .fullScreen
        await present(page, over: root)
        #expect(try isOver(page))
        #expect(page.view.safeAreaInsets.top == line.frame.maxY)

        let sheet = UIViewController()
        PaperSheetStyle.apply(to: sheet)
        await present(sheet, over: page)
        #expect(try !isOver(sheet) && isOver(page))
        await dismiss(from: page)

        await dismiss(from: root)
        #expect(try isOver(root))
        #expect(root.view.safeAreaInsets.top == line.frame.maxY)
        await present(sheet, over: root)
        #expect(try !isOver(sheet))
        await dismiss(from: root)
    }

    // MARK: Helpers

    private func bar(in window: AppWindow) -> DemoBar? { window.subviews.compactMap { $0 as? DemoBar }.first }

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
}
