import Foundation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The plugins of the Catalog by category.
@MainActor struct CatalogCategoryTests {
    private static let sorted: [(title: String, word: String?)] = [
        ("Todoist", "tasks"), ("Asana", "tasks"), ("asana Goals", "tasks"), ("Stripe", "finance"), ("Hugging Face", "ai_models"),
        ("Replicate", "ai_models"), ("Something new", "a_word_from_next_year"), ("Unsorted", nil),
    ]

    private static func row(_ title: String, _ word: String?, tools: Bool = true) -> [String: Any] {
        var row = catalogRow(kind: "plugin", name: "@cortexkit/plugin-\(title.lowercased().replacingOccurrences(of: " ", with: "-"))",
                             summary: "Work with \(title).", firstParty: true, title: title)
        row["category"] = word
        if tools { row["plugin"] = ["tools": "from_server"] }
        return row
    }

    private static func used(_ title: String, by agents: [String]) throws -> CatalogInstalledSnapshot {
        try catalogInstalledSnapshot([catalogLocalRow(
            kind: "plugin", name: "@cortexkit/plugin-\(title.lowercased())", version: "1.0.0", agents: agents)])
    }

    @Test func theRecordedWordsAreRead() throws {
        let fixture = try CatalogFixtures.object("catalog-browse-category-v1", "browse-category.json")
        let page = try CatalogBrowseDecoder.decode(CatalogFixtures.body(fixture, key: "complete"))
        #expect(page.packages.map(\.category) == ["finance", nil])
        #expect(page.packages.map { CatalogCategory(word: $0.category) } == [.finance, .other])
    }

    @Test func everyCategoryHasItsOwnNameAndSymbol() {
        #expect(Set(CatalogCategory.allCases.map(\.title)).count == 18)
        #expect(CatalogCategory.allCases.allSatisfy { UIImage(systemName: $0.symbol) != nil })
    }

    @Test func eachPluginStandsInOneCategoryAndOnesInUseComeFirst() throws {
        let browse = try catalogBrowseResult(Self.sorted.map { Self.row($0.title, $0.word) }
                                             + [catalogRow(kind: "skill", name: "@cortexkit/skill-tasks", title: "A skill")])
        let content = CatalogListContent(browse: browse, snapshots: ["one": try Self.used("Todoist", by: ["a", "b"])], computerKeys: ["one"])
        let plugins = CatalogPluginShelves(content.packages)
        #expect(plugins.inUse.map(\.displayTitle) == ["Todoist"])
        #expect(plugins.shelves.map(\.category) == [.aiModels, .finance, .tasks, .other])
        #expect(plugins.shelves.map { $0.plugins.map(\.displayTitle) } == [
            ["Hugging Face", "Replicate"], ["Stripe"], ["Asana", "asana Goals", "Todoist"], ["Something new", "Unsorted"],
        ])
        #expect(plugins.shelves.map(\.examples) == ["Hugging Face, Replicate", "Stripe", "Asana, asana Goals", "Something new, Unsorted"])
    }

    private func onPage(category: CatalogCategory? = nil, look: UIUserInterfaceStyle = .light, letters: UIContentSizeCategory = .large,
                        cursor: String? = nil,
                        _ body: (CatalogSessionModel, CatalogListPage, UIWindow) async throws -> Void) async throws {
        try await withCatalogNetwork { @MainActor in
            CatalogURLStub.install([.init(url: CatalogURLStub.browseURL(cursor: nil),
                                          body: catalogPage(rows: Self.sorted.map { Self.row($0.title, $0.word) }, cursor: cursor))])
            let model = CatalogSessionModel(accountID: "test", profileStore: UserProfileStore(computers: { [] }, permitsWrites: false),
                                            readers: .init(publicClient: CatalogURLStub.client()))
            model.start()
            defer { model.stop() }
            try #require(await WatchTestSupport.eventually { model.browse != nil && !model.refreshingBrowse })
            model.setFilter(.plugins)
            let page = CatalogListPage(model: model, category: category, onBack: {})
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let window = UIWindow(windowScene: scene)
            window.overrideUserInterfaceStyle = look
            window.traitOverrides.preferredContentSizeCategory = letters
            window.rootViewController = UINavigationController(rootViewController: page)
            window.isHidden = false
            defer { window.isHidden = true; window.rootViewController = nil }
            window.layoutIfNeeded()
            try await body(model, page, window)
        }
    }

    private func labels(_ window: UIWindow) -> [String] { WindowAccessibilityTree.elements(in: window).compactMap(\.accessibilityLabel) }

    @Test func aCategoryOpensItsPageAndASearchStillLooksThroughAll() async throws {
        try await onPage { model, page, window in
            var opened: [CatalogListPage.Target] = []
            page.onOpen = { target, _ in opened.append(target) }
            let tasks = try #require(WindowAccessibilityTree.elements(in: window).first {
                $0.accessibilityLabel == "Tasks and projects, 3, Asana, asana Goals"
            } as? UIButton)
            tasks.sendActions(for: .touchUpInside)
            #expect(opened == [.category(.tasks)])
            #expect(!labels(window).contains { $0.hasPrefix("Stripe,") }, "a plugin stands beside the categories")
            model.query = "stripe"
            page.refresh()
            window.layoutIfNeeded()
            #expect(labels(window).contains { $0.hasPrefix("Stripe,") && $0.hasSuffix("Plugin · Money") })
            #expect(!labels(window).contains { $0.hasPrefix("Tasks and projects") })
        }
    }

    @Test func aCategorysPageHasItsNameAndItsPluginsFromAToZ() async throws {
        try await onPage(category: .tasks) { _, _, window in
            let labels = labels(window)
            #expect(labels.contains("Tasks and projects"))
            let rows = labels.filter { $0.contains("Work with") }
            #expect(rows.map { String($0.prefix { $0 != "," }) } == ["Asana", "asana Goals", "Todoist"])
            #expect(rows.allSatisfy { $0.hasSuffix("Plugin · Tools come from its server") })
        }
    }

    /// The second page of the Catalog can't be read, so nobody knows how many there are.
    @Test func aCatalogThatIsntWholeGivesNoCounts() async throws {
        try await onPage(cursor: "more") { model, _, window in
            #expect(model.content.browseStatus == .partial)
            #expect(labels(window).contains("Tasks and projects, Asana, asana Goals"))
        }
    }

    @Test func pictures() async throws {
        guard let folder = try TestRenders.folder("catalog-categories") else { return }
        for (name, category, look, letters) in [
            ("plugins-light", nil, UIUserInterfaceStyle.light, UIContentSizeCategory.large), ("plugins-dark", nil, .dark, .large),
            ("plugins-letters", nil, .light, .accessibilityExtraLarge),
            ("tasks-light", CatalogCategory.tasks, .light, .large), ("tasks-dark", .tasks, .dark, .large),
        ] {
            try await onPage(category: category, look: look, letters: letters) { _, _, window in
                let picture = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                    window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
                }
                try #require(picture.pngData()).write(to: folder.appendingPathComponent("\(name).png"))
            }
        }
    }
}
