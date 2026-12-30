import Foundation
import SignedKit
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Permissions that end with another one stand below it on its card, and the question before a revoke names them. A run with
/// `TEST_RUNNER_MOCK_RENDER_DIR` keeps the pictures.
@MainActor @Suite(.serialized)
struct PermissionLinkedRowsTests {
    private static let now = Date(timeIntervalSince1970: 1_800_000_000)
    private static let cedar = PermissionRules.HolderKey.fonso(id: "agent-cedar")
    private static let extras = ["Start test runs and releases", "Delete harmful comments from strangers", "Set labels on other people’s issues"]

    /// A bot's access to a repository with three permissions that end with it, its access to another repository, and a key.
    private func input(linked: Bool = true) async throws -> PermissionsDesignFixture.Input {
        func row(_ id: String, _ title: String, allows: String, endsWith parent: String? = nil) -> [String: Any] {
            var row = PretendPermissions.row(id, title, of: "agent-cedar", module: "claustrum", at: Self.now.addingTimeInterval(-3_600))
            row["scope_label"] = allows
            row["service"] = id == "key" ? nil : "github"
            row["ends_with_row"] = parent
            return row
        }
        let access = "Read, change, send, cancel and repeat test runs", website = "Orchard bot in orchard/website"
        let rows = [row("website", website, allows: access)]
            + Self.extras.enumerated().map { row("extra-\($0)", website, allows: $1, endsWith: linked ? "website" : "gone") }
            + [row("workshop", "Orchard bot in orchard/workshop", allows: access),
               row("key", "Use “openai-key” for api.openai.com", allows: "Use “openai-key” for api.openai.com")]
        guard case let .answer(body) = try PretendPermissions.list(rows, module: "claustrum") else { throw CancellationError() }
        return await PermissionsDesignFixture.recorded(body, now: Self.now)
    }

    private func page(_ input: PermissionsDesignFixture.Input) -> PermissionsScreen {
        PermissionsScreen(driver: input.driver, fleet: input.fleet, route: .holder(Self.cedar), sceneState: .foregroundInactive,
                          clock: .init(now: { Self.now }, sleep: { _ in try await Task.sleep(for: .seconds(600)) }))
    }

    /// What the labels of the page say, from its top to its end.
    private func labels(_ input: PermissionsDesignFixture.Input) throws -> [String] {
        let page = page(input), host = try ConnectionsPageHost(page)
        defer { host.close() }
        _ = host.texts()
        func all(_ view: UIView) -> [UILabel] { ((view as? UILabel).map { [$0] } ?? []) + view.subviews.flatMap(all) }
        return all(page.view).map { ($0, $0.convert($0.bounds, to: page.view).minY) }.sorted { $0.1 < $1.1 }.compactMap(\.0.text)
    }

    @Test func whatEndsWithAPermissionStandsBelowItOnOneCard() async throws {
        let texts = try await labels(input()), first = try #require(texts.firstIndex(of: "Orchard bot in orchard/website"))
        #expect(texts.filter { $0 == "Orchard bot in orchard/website" }.count == 1, "the extras repeat their bot's name")
        #expect(texts.filter { $0 == "Read, change, send, cancel and repeat test runs" }.count == 2)
        let heading = try #require(texts.firstIndex(of: "These end with the bot’s access to the repository."))
        let places = try Self.extras.map { try #require(texts.firstIndex(of: $0)) }
        #expect(first < heading && heading < places.min() ?? 0)
        #expect(places.max() ?? .max < texts.firstIndex(of: "Orchard bot in orchard/workshop") ?? 0)
        #expect(texts.filter { $0 == "Revoke" }.count == 6, "each of them can still be revoked by itself")
    }

    /// The other row isn't in the list. Nothing may be left out, and nothing is said about what it ends with.
    @Test func aPermissionWhoseOtherRowIsNotThereHasItsOwnCard() async throws {
        let texts = try await labels(input(linked: false))
        #expect(texts.filter { $0 == "Orchard bot in orchard/website" }.count == 4)
        #expect(!texts.contains("These end with the bot’s access to the repository."))
        #expect(Self.extras.allSatisfy(texts.contains))
    }

    @Test func theQuestionNamesWhatElseEnds() async throws {
        let input = try await input(), rows = try #require(input.driver.holder(Self.cedar)?.rows)
        let extra = try #require(rows.first { $0.parent != nil }), website = try #require(rows.first { $0.key == extra.parent })
        func ends(_ row: PermissionRules.Row) async throws -> PermissionRules.AlsoEnds? {
            input.driver.tell(.press(row: row.key))
            try await readTestProgress { if case let .question(question)? = input.driver.asking() { question.row == row.key } else { false } }
            guard case let .question(question)? = input.driver.asking() else { throw CancellationError() }
            defer { input.driver.tell(.close) }
            return try #require(question.choices.first).alsoEnds
        }
        let says = PermissionSays(now: Self.now), named = try #require(try await ends(website))
        #expect(says(named.heading).text == "This also ends:")
        #expect(Set(named.ends.map { says.whole($0.words).text }) == Set(Self.extras))
        #expect(try await ends(extra) == nil)
    }

    @Test func picturesOfTheGroupAndItsQuestion() async throws {
        guard let folder = try TestRenders.folder("linked-permissions") else { return }
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        for (style, category) in [(UIUserInterfaceStyle.light, UIContentSizeCategory.large), (.dark, .large), (.light, .accessibilityLarge)] {
            for asks in [false, true] {
                let input = try await input(), page = page(input), previous = scene.keyWindow, window = UIWindow(windowScene: scene)
                window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
                window.overrideUserInterfaceStyle = style
                window.traitOverrides.preferredContentSizeCategory = category
                defer { window.isHidden = true; previous?.makeKey() }
                window.rootViewController = UINavigationController(rootViewController: page)
                window.makeKeyAndVisible()
                window.layoutIfNeeded()
                if asks {
                    page.pressesTheFirstRow = true
                    if page.presentedViewController == nil, let row = input.driver.holder(Self.cedar)?.rows.first { input.driver.tell(.press(row: row.key)) }
                    try await readTestProgress { page.presentedViewController?.viewIfLoaded?.window != nil }
                }
                try await Task.sleep(for: .milliseconds(700))
                let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) }
                let name = "\(asks ? "question" : "page")-\(style == .dark ? "dark" : "light")\(category == .large ? "" : "-large")"
                try image.pngData()?.write(to: folder.appendingPathComponent("\(name).png"))
            }
        }
    }
}
