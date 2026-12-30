import Foundation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The Catalog with hundreds of plugins, none of them with a logo.
@MainActor struct CatalogLongListTests {
    private static let count = 400

    private static func plugin(_ index: Int) -> [String: Any] {
        catalogRow(kind: "plugin", name: "@cortexkit/plugin-service-\(index)",
                   summary: "Read and write the projects, tasks and comments of Service \(index), and search them. It asks before it changes anything.",
                   firstParty: true, title: "Service \(index)")
    }

    /// The service gives at most 50 entries at a time.
    private static func installPages() {
        let pages = stride(from: 0, to: count, by: 50).map { start in (start..<min(start + 50, count)).map(plugin) }
        CatalogURLStub.install(pages.enumerated().map { index, rows in
            .init(url: CatalogURLStub.browseURL(cursor: index == 0 ? nil : "page-\(index)"),
                  body: catalogPage(rows: rows, cursor: index + 1 < pages.count ? "page-\(index + 1)" : nil))
        })
    }

    private func onPage(_ look: UIUserInterfaceStyle = .light, _ body: (CatalogSessionModel, CatalogListPage, UIWindow) async throws -> Void) async throws {
        try await withCatalogNetwork { @MainActor in
            Self.installPages()
            let profile = UserProfileStore(computers: { [] }, permitsWrites: false)
            let model = CatalogSessionModel(accountID: "test", profileStore: profile, readers: .init(publicClient: CatalogURLStub.client()))
            model.start()
            defer { model.stop() }
            try #require(await WatchTestSupport.eventually { model.browse?.state == .complete })
            let page = CatalogListPage(model: model, onBack: {})
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let window = UIWindow(windowScene: scene)
            window.overrideUserInterfaceStyle = look
            window.rootViewController = UINavigationController(rootViewController: page)
            window.isHidden = false
            defer { window.isHidden = true; window.rootViewController = nil }
            window.layoutIfNeeded()
            try await body(model, page, window)
        }
    }

    @Test func everyPluginIsThereAndOnlyTheOnesInSightAreDrawn() async throws {
        try await onPage { model, page, window in
            #expect(model.content.packages.count == Self.count)
            let bottom = page.scroll.contentSize.height + page.scroll.adjustedContentInset.bottom - page.scroll.bounds.height
            page.scroll.setContentOffset(.init(x: 0, y: bottom), animated: false)
            window.layoutIfNeeded()
            let names = WindowAccessibilityTree.elements(in: window).compactMap(\.accessibilityLabel)
            #expect(names.contains { $0.hasPrefix("Service \(Self.count - 1),") })
            #expect(!names.contains { $0.hasPrefix("Service 0,") })
        }
    }

    /// Each letter draws the list again. The lines that stay the same must not be measured again.
    @Test func aLetterInTheSearchMeasuresNoLineTwice() async throws {
        try await onPage { model, page, window in
            var measured = 0
            defer { MenuBox.didMeasureText = nil }
            MenuBox.didMeasureText = { measured += 1 }
            let clock = ContinuousClock()
            var slowest = Duration.zero
            for query in ["s", "se", "ser", "service 3", "service 39", "service 399", "service 39", "service 3", ""] {
                slowest = max(slowest, clock.measure {
                    model.query = query
                    page.refresh()
                    window.layoutIfNeeded()
                })
            }
            print("a letter with \(Self.count) plugins took at most \(slowest)")
            #expect(measured < Self.count / 10, "\(measured) lines were measured again")
            model.query = "service 399"
            page.refresh()
            window.layoutIfNeeded()
            let names = WindowAccessibilityTree.elements(in: window).compactMap(\.accessibilityLabel)
            #expect(names.filter { $0.hasPrefix("Service ") }.map { $0.prefix(11) } == ["Service 399"])
        }
    }

    @Test func pictures() async throws {
        guard let folder = try TestRenders.folder("catalog-long") else { return }
        for (name, look) in [("light", UIUserInterfaceStyle.light), ("dark", .dark)] {
            try await onPage(look) { _, page, window in
                page.scroll.setContentOffset(.init(x: 0, y: 160), animated: false)
                window.layoutIfNeeded()
                let picture = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) }
                try #require(picture.pngData()).write(to: folder.appendingPathComponent("\(name).png"))
            }
        }
    }
}
