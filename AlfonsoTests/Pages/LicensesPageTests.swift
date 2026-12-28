import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor @Suite(.serialized)
struct LicensesPageTests {
    @Test func loadingThenSuccessShowsOneAccessibleRowPerProjectAndDoesNotReloadOnReturn() async throws {
        let notices = try LicenseNotice.read(LicenseNoticeReaderTestsHelpers.componentsOnly)
        let (ready, release) = AsyncStream<Void>.makeStream()
        let probe = ReadProbe()
        var route: ScreenRoute?
        let page = LicensesPage(navigator: ScreenNavigator(open: { route = $0 }, close: {}), read: {
            await probe.opened()
            for await _ in ready { break }
            return notices
        })
        let navigation = RootNavigationController()
        navigation.setNavigationBarHidden(true, animated: false)
        navigation.setViewControllers([UIViewController(), page], animated: false)
        let window = try show(navigation)
        defer { release.finish(); window.isHidden = true; window.rootViewController = nil }
        try await wait(in: window, for: "Loading licenses")
        #expect(!WindowAccessibilityTree.contains(label: "Widget", in: window))
        #expect(!WindowAccessibilityTree.contains(label: "Couldn't load the licenses.", in: window))

        release.yield(())
        release.finish()
        try await wait(in: window, for: "Widget")
        #expect(!WindowAccessibilityTree.contains(label: "Loading licenses", in: window))
        #expect(WindowAccessibilityTree.contains(label: "Alfonso contains open-source software from these projects.", in: window))
        let elements = WindowAccessibilityTree.elements(in: window)
        let rows = elements.filter { $0.accessibilityLabel == "Widget" }
        #expect(rows.count == 1)
        let button = try #require(rows.first as? UIControl)
        #expect(button.accessibilityTraits.contains(.button))
        #expect(button.accessibilityValue == "1.0 · MIT")
        #expect(!elements.contains { $0.accessibilityLabel == "1.0 · MIT" })
        button.sendActions(for: .touchUpInside)
        let notice = try #require(notices.first)
        #expect(route == .settings(.license(notice)))

        let project = LicenseProjectPage(notice: notice, onBack: {})
        navigation.pushViewController(project, animated: false)
        try await wait(in: window, for: "Version 1.0 · MIT")
        #expect(WindowAccessibilityTree.contains(label: "example.org", in: window))
        let body = try #require(WindowAccessibilityTree.elements(in: window).compactMap { $0 as? UITextView }.first)
        #expect(body.isSelectable && !body.isEditable)
        #expect(body.text == "  Keep my indentation.\n\n---")
        _ = navigation.popViewController(animated: false)
        try await wait(in: window, for: "Widget")
        await Task.yield()
        #expect(await probe.count == 1)
    }

    @Test func unreadableFileShowsOnlyTheErrorAndNoPartialList() async throws {
        let page = LicensesPage(navigator: ScreenNavigator(open: { _ in }, close: {}), read: {
            try LicenseNotice.read(LicenseNoticeReaderTestsHelpers.componentsOnly + "\nMalformed trailing entry")
        })
        let window = try show(page)
        defer { window.isHidden = true; window.rootViewController = nil }
        try await wait(in: window, for: "Couldn't load the licenses.")
        #expect(!WindowAccessibilityTree.contains(label: "Widget", in: window))
        #expect(!WindowAccessibilityTree.contains(label: "Loading licenses", in: window))
    }

    private func show(_ page: UIViewController) throws -> UIWindow {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = page
        window.makeKeyAndVisible()
        return window
    }

    private func wait(in window: UIWindow, for label: String) async throws {
        for _ in 0..<200 {
            window.layoutIfNeeded()
            if WindowAccessibilityTree.contains(label: label, in: window) { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(WindowAccessibilityTree.contains(label: label, in: window), "Missing \(label)")
    }

    private actor ReadProbe {
        private(set) var count = 0
        func opened() { count += 1 }
    }
}
