import Foundation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Pages pushed over the home screen draw their own `PaperPageTopBar`.
/// The home screen hides the system navigation bar, and a pushed page that
/// showed it had the bar animated apart from the page, so its back button
/// jumped while the reader went back to the chat.
@MainActor
@Suite struct PageTopBarTests {
    private static func source(_ path: String) throws -> String {
        let root = TestFolders.repository
        return try UserFacingCopyTestsHelpers.sourceWithCatalogCopy(at: root.appendingPathComponent(path))
    }

    @Test func chatDetailsDrawsItsOwnBarInsteadOfTheSystemOne() throws {
        let screen = try Self.source("Alfonso/SessionDiagnostics/DetailsScreen.swift")
        #expect(screen.contains("PaperPageTopBar(title: \"Details\")"))
        #expect(!screen.contains("navigationItem.title"))
    }

    /// Settings and the pages it leads to share the bar, so going back from
    /// any of them, to Settings or to home, moves no separate system bar.
    @Test func theSettingsPagesDrawTheSameBar() throws {
        for (path, call) in [
            ("Alfonso/Settings/SettingsPage.swift", "super.init(title: \"Settings\""),
            ("Alfonso/Settings/SettingsMenuLayout.swift", "setBar(title)"),
            ("Alfonso/Settings/LookAndFeelPage.swift", "super.init(title: \"Look & Feel\""),
            ("Alfonso/Settings/AppPermissionsPage.swift", "super.init(title: \"App Permissions\""),
            ("Alfonso/Computers/ComputerScreen.swift", "setBar(copy.title)"),
            ("Alfonso/Permissions/PermissionsScreen.swift", "setBar(\"Permissions\")"),
            ("Alfonso/Fed/ConnectionSettingsView.swift", "setBar(\"Diagnostics\")"),
        ] {
            #expect(try Self.source(path).contains(call), "\(path)")
        }
        #expect(try Self.source("Alfonso/Base/Home/MenuPageLayout.swift").contains("PaperPageTopBar(title: title, titleImage: image, trailing: trailing)"))
    }

    @Test func pageOwnedBarKeepsBothNativeBackSwipeRecognizers() throws {
        let navigation = RootNavigationController(rootViewController: UIViewController())
        navigation.loadViewIfNeeded()
        let edge = try #require(navigation.interactivePopGestureRecognizer)
        let page = try #require(navigation.interactiveContentPopGestureRecognizer)
        navigation.setNavigationBarHidden(true, animated: false)
        let destination = UIViewController()
        destination.view.addSubview(PaperPageTopBar(title: "Details", onBack: {}))
        navigation.pushViewController(destination, animated: false)
        #expect(navigation.isNavigationBarHidden)
        #expect(edge.delegate === EdgeSwipeBackDelegate.shared && edge.isEnabled)
        #expect(page.delegate === EdgeSwipeBackDelegate.shared && page.isEnabled)
        #expect(EdgeSwipeBackDelegate.allowsSwipe(in: navigation))
    }

    @Test func theSwipeBeginsOnlyWithAPageToGoBackTo() {
        #expect(!EdgeSwipeBackDelegate.allowsSwipe(in: nil))
        let navigation = UINavigationController(rootViewController: UIViewController())
        #expect(!EdgeSwipeBackDelegate.allowsSwipe(in: navigation))
        navigation.setViewControllers([UIViewController(), UIViewController()], animated: false)
        #expect(EdgeSwipeBackDelegate.allowsSwipe(in: navigation))
    }

    @Test func imageActionUsesACircleAndLeavesRoomForBothNames() throws {
        let title = "TAMARISK and ALE"
        let image = try #require(UIImage(systemName: "person.circle"))
        let bar = PaperPageTopBar(title: title, trailing: .init(title: "Open TAMARISK", image: image, perform: {}), onBack: {})
        layout(bar)
        let button = try #require(bar.subviews.compactMap { $0 as? UIButton }.first { $0.accessibilityLabel == "Open TAMARISK" })
        #expect(button.bounds.size == CGSize(width: 44, height: 44))
        #expect(button.configuration?.cornerStyle == .capsule)
        let raster = try #require(button.configuration?.image)
        #expect(max(raster.size.width, raster.size.height) == 32)
        let label = try #require(bar.subviews.compactMap { $0 as? UILabel }.first { $0.text == title })
        #expect(label.accessibilityLabel == title)
        #expect(abs(label.frame.width - label.sizeThatFits(.init(width: 402, height: 44)).width) <= 1)
    }

    @Test func textActionKeepsItsOriginalWidthAndPeerFallsBackWithoutACreature() throws {
        let action = "An action with a very long label"
        let bar = PaperPageTopBar(title: "Details", trailing: .init(title: action, perform: {}), onBack: {})
        layout(bar)
        let button = try #require(bar.subviews.compactMap { $0 as? UIButton }.first { $0.accessibilityLabel == action })
        #expect(button.frame == CGRect(x: 298, y: 4, width: 88, height: 44))
        let page = try Self.source("Alfonso/Chat/PeerThreadPage.swift")
        #expect(page.contains(#"PaperPageTopBar(title: "\(ownName) ⇄ \(otherName)""#))
        #expect(page.contains("title: otherCreature == nil ? otherName : String(localized: .Chat.threadOpen(name: otherName)), image: otherCreature"))
    }

    private func layout(_ bar: PaperPageTopBar) {
        bar.frame = CGRect(x: 0, y: 0, width: 402, height: PaperPageTopBar.height(category: .large))
        bar.layoutIfNeeded()
    }
}
