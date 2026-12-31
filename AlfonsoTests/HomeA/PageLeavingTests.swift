import Observation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// A page that slides away keeps its rows until it's gone, even when leaving
/// ends what it shows.
@MainActor
struct PageLeavingTests {
    @Test func aPageKeepsItsLastDrawingWhileBackTakesItAway() async throws {
        try await withPage { window, navigation, page in
            page.close?()
            #expect(!navigation.viewControllers.contains(page))
            #expect(page.content.text == "Closed")
            await WatchTestSupport.settle()
            window.layoutIfNeeded()
            #expect(page.words == ["Open"])
            // Once it's gone, nothing it gave up stays in its views.
            try await readTestProgress { navigation.transitionCoordinator == nil && page.view.window == nil }
            try await readTestProgress { page.words == ["Closed"] }
        }
    }

    @Test func aCancelledSwipeDrawsWhatChangedMeanwhile() async throws {
        try await withPage { window, navigation, page in
            let back = CatalogKeyInteractiveBack()
            navigation.delegate = back
            defer { navigation.delegate = nil }
            navigation.popViewController(animated: true)
            try await readTestProgress { back.interactionInFlight }
            back.update(0.4)
            page.content.text = "Changed"
            await WatchTestSupport.settle()
            window.layoutIfNeeded()
            #expect(page.words == ["Open"])

            back.cancel()
            try await readTestProgress { navigation.topViewController === page && navigation.transitionCoordinator == nil }
            try await readTestProgress { page.words == ["Changed"] }
            // The page follows its content again, not only once.
            page.content.text = "Changed again"
            try await readTestProgress { page.words == ["Changed again"] }
        }
    }

    /// On a slow device UIKit sometimes says that a page moves away while another page only covers it.
    @Test func aPageThatIsOnlyCoveredHasNotLeftAlsoWhenUIKitSaysItMoves() async throws {
        try await withPage { _, navigation, page in
            page.alwaysMoves = true
            navigation.pushViewController(UIViewController(), animated: true)
            try await readTestProgress { page.left.count == 1 }
            #expect(page.left == [false])

            navigation.popViewController(animated: true)
            try await readTestProgress { navigation.topViewController === page && navigation.transitionCoordinator == nil }
            navigation.popViewController(animated: true)
            try await readTestProgress { page.left.count == 2 }
            #expect(page.left == [false, true])
        }
    }

    private func withPage(run: (UIWindow, UINavigationController, LeavingPage) async throws -> Void) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        try await AppearanceProbe.withWindow(in: scene, style: .light, category: .large, make: {
            let navigation = UINavigationController(rootViewController: UIViewController())
            navigation.setNavigationBarHidden(true, animated: false)
            return navigation
        }) { window, controller in
            let navigation = try #require(controller as? UINavigationController)
            let page = LeavingPage()
            page.close = { [weak navigation, weak page] in
                page?.content.text = "Closed"
                navigation?.popViewController(animated: true)
            }
            navigation.pushViewController(page, animated: false)
            try await readTestProgress { page.words == ["Open"] }
            try await run(window, navigation, page)
        }
    }
}

@MainActor @Observable
private final class LeavingContent {
    var text = "Open"
}

private final class LeavingPage: MenuScrollPage {
    let content = LeavingContent()
    var alwaysMoves = false
    /// Whether the page had left, each time that it disappeared.
    private(set) var left: [Bool] = []

    override var isMovingFromParent: Bool { alwaysMoves || super.isMovingFromParent }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        left.append(hasLeftNavigation)
    }

    var words: [String] { scroll.subviews.compactMap { ($0 as? UILabel)?.text } }

    override func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        [.text(content.text, PaperText.font(.body, category: category), PaperPalette.ink, width: width)]
    }
}
