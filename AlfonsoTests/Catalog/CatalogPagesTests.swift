import Foundation
import SignedKit
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor @Suite(.serialized) struct CatalogPagesTests {
    private let count = 450

    @Test func aLetterInTheSearchMeasuresNoRowAgain() async throws {
        let pages = stride(from: 0, to: count, by: 50).enumerated().map { index, start in
            let rows = (start..<min(start + 50, count)).map { row in
                let name = String(format: "%03d", row)
                return catalogRow(kind: "plugin", name: "@cortexkit/plugin-service-\(name)",
                    summary: "Read and write the projects, tasks and comments of Service \(name), and search them. It asks before it changes anything.",
                    firstParty: true, title: "Service \(name)")
            }
            return catalogPage(rows: rows, cursor: start + 50 < count ? String(index + 1) : nil)
        }
        let hands = try PretendCatalog(fetch: { fetch in
            let query = URLComponents(string: fetch.path)?.queryItems
            let cursor = query?.first { $0.name == "cursor" }?.value
            let index = cursor.flatMap { Int($0) } ?? 0
            return pages.indices.contains(index) ? .answer(status: 200, body: pages[index]) : .noAnswer
        }, read: { _, _ in .noAnswer })
        let driver = hands.driver(computers: [])
        defer { driver.stop() }
        driver.appears()
        try await readTestProgress("The Catalog did not load every registry page") { driver.list?.rows.count == count }
        #expect(hands.did.fetches.count == pages.count)
        let profile = UserProfileStore(computers: { [] }, permitsWrites: false)
        let directory = CatalogDirectoryModel(reader: .init(client: CatalogURLStub.client()), profile: profile)
        let page = CatalogListPage(driver: driver, directory: directory, onBack: {})
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        try await AppearanceProbe.withWindow(in: scene, make: { page }) { window, _ in
            window.layoutIfNeeded()
            var measured = 0
            MenuBox.didMeasureText = { measured += 1 }
            defer { MenuBox.didMeasureText = nil }
            let clock = ContinuousClock()
            var slowest = (rules: Duration.zero, page: Duration.zero)
            for query in ["s", "se", "ser", "service 3", "service 39", "service 399", "service 39", "service 3", ""] {
                slowest.rules = max(slowest.rules, clock.measure {
                    driver.look(search: query)
                    _ = driver.list
                })
                slowest.page = max(slowest.page, clock.measure {
                    page.refresh()
                    window.layoutIfNeeded()
                })
            }
            // How long it takes depends on the machine, so this only says it.
            print("a letter with \(count) plugins: the rules took at most \(slowest.rules), the page \(slowest.page)")
            #expect(measured < count / 10, "\(measured) lines were measured again")

            let scroll = page.scroll
            let bottom = scroll.contentSize.height + scroll.adjustedContentInset.bottom - scroll.bounds.height
            scroll.setContentOffset(.init(x: 0, y: bottom), animated: false)
            window.layoutIfNeeded()
            let scrolled = WindowAccessibilityTree.elements(in: window).compactMap(\.accessibilityLabel)
            #expect(scrolled.contains { $0.hasPrefix("Service 449,") })
            #expect(!scrolled.contains { $0.hasPrefix("Service 000,") })
            driver.look(search: "service 399")
            page.refresh()
            window.layoutIfNeeded()
            let matches = WindowAccessibilityTree.elements(in: window).compactMap(\.accessibilityLabel)
            #expect(matches.filter { $0.hasPrefix("Service ") }.map { $0.prefix(11) } == ["Service 399"])
            try checkAndCapture(window, "search")
        }
    }

    @Test(arguments: ["light", "dark", "large-tr"])
    func shelvesPackageAndDirectoryKeepTheirOwnWordsWithoutCuts(_ appearance: String) async throws {
        try await withCatalogNetwork { @MainActor in
            let snapshot = try CatalogFixtures.body(CatalogFixtures.object("connectors-directory-vectors-v1.1", "replies.json"), key: "snapshot")
            CatalogURLStub.install([.init(url: "https://catalog.cortexkit.io/v1/connectors/snapshot", body: snapshot)])
            let profileBody = catalogData(["token": "catalog-pages", "unchanged": false, "user": ["computerSavviness": 2], "expertise": []])
            let source = ProfileComputer(read: profileBody, operations: [.userGet])
            let profile = UserProfileStore(computers: { [.init(id: "studio", client: source)] }, permitsWrites: false)
            let directory = CatalogDirectoryModel(reader: .init(client: CatalogURLStub.client()), profile: profile)
            profile.refresh()
            try await readTestProgress { directory.canOffer }
            directory.turn(true)
            try await readTestProgress { directory.entry(0) != nil }

            let listing = catalogPage(rows: [
                catalogRow(kind: "plugin", name: "@vendor/plugin-tools", summary: "A **literal** summary.", firstParty: false, title: "Tool cart")
                    .merging(["category": "code"]) { $1 },
                catalogRow(kind: "plugin", name: "@vendor/plugin-appointments", title: "Appointments")
                    .merging(["category": "calendar"]) { $1 },
            ])
            let installed = try PretendCatalog.installed(4)
            let hands = try PretendCatalog(fetch: { _ in .answer(status: 200, body: listing) }, read: { ask, _ in
                ask.operation == .installed ? .answer(body: installed) : .noAnswer
            })
            let first = PretendCatalog.Computer(), second = PretendCatalog.Computer("attic")
            let driver = hands.driver(computers: [PretendCatalog.place(first), PretendCatalog.place(second, name: "Attic")],
                                      language: appearance == "large-tr" ? "tr" : "en")
            defer { driver.stop() }
            driver.appears()
            driver.look(filter: .plugins)
            try await readTestProgress { driver.list?.shelves().count == 2 }
            let list = CatalogListPage(driver: driver, directory: directory, onBack: {})
            try await hosted(list, name: "list-\(appearance)", appearance: appearance) { _ in
                #expect(Set(driver.list?.shelves().map(\.code) ?? []) == ["code", "calendar"])
            }

            let shelf = CatalogListPage(driver: driver, directory: directory, shelf: "code", onBack: {})
            try await hosted(shelf, name: "shelf-\(appearance)", appearance: appearance) { _ in
                #expect(CatalogKeyUIKitFixture.text(in: shelf).contains("Tool cart"))
                #expect(!CatalogKeyUIKitFixture.text(in: shelf).contains("Appointments"))
            }

            let key = CatalogRules.PackageKey(kind: "flow", name: "@cortexkit/flow")
            driver.opens(key)
            try await readTestProgress("Both computers did not appear on the package") {
                guard case let .page(page) = driver.package(key) else { return false }
                return page.computers.count == 2
            }
            let package = CatalogPackagePage(driver: driver, key: key, onBack: {})
            try await hosted(package, name: "package-\(appearance)", appearance: appearance) { _ in
                let words = CatalogKeyUIKitFixture.text(in: package)
                #expect(words.contains { $0.contains("Studio") })
                #expect(words.contains { $0.contains("Attic") })
            }

            let entry = CatalogDirectoryPage(directory: directory, index: 0, onBack: {})
            try await hosted(entry, name: "directory-\(appearance)", appearance: appearance) { _ in
                let words = CatalogKeyUIKitFixture.text(in: entry)
                #expect(words.contains("Synthetic Paper"))
                #expect(words.contains(CatalogDirectoryEntry.reviewWarning))
                #expect(!words.contains("Tool cart"))
            }
            #expect(hands.did.fetches.count == 1)
            #expect(CatalogURLStub.sent().count == 1)
        }
    }

    private func hosted(_ page: UIViewController, name: String, appearance: String, check: (UIWindow) throws -> Void) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        try await AppearanceProbe.withWindow(in: scene, style: appearance == "dark" ? .dark : .light,
            category: appearance == "large-tr" ? .accessibilityExtraExtraExtraLarge : .large, make: { page }) { window, _ in
            try check(window)
            try checkAndCapture(window, name)
        }
    }

    private func checkAndCapture(_ window: UIWindow, _ name: String) throws {
        let cuts = UIKitComparison.truncations(in: window)
        #expect(cuts.isEmpty, "\(name): \(cuts.map(\.description))")
        if let folder = try TestRenders.folder("catalog-576") {
            try UIKitComparison.capture(window).png.write(to: folder.appendingPathComponent(name + ".png"))
        }
    }
}
