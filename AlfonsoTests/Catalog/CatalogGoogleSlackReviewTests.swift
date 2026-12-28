import Foundation
import SubcFed
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor struct CatalogGoogleSlackReviewTests {
    enum Plugin: String, CaseIterable, Sendable {
        case calendar = "google-calendar", chat = "google-chat", docs = "google-docs", drive = "google-drive"
        case gmail = "google-gmail", sheets = "google-sheets", slides = "google-slides", tasks = "google-tasks", slack

        var title: String {
            switch self {
            case .calendar: "Google Calendar"
            case .chat: "Google Chat"
            case .docs: "Google Docs"
            case .drive: "Google Drive"
            case .gmail: "Gmail"
            case .sheets: "Google Sheets"
            case .slides: "Google Slides"
            case .tasks: "Google Tasks"
            case .slack: "Slack"
            }
        }

        var firstInstallPermissions: [String] {
            switch self {
            case .calendar: ["See your list of calendars", "See and edit your calendar events"]
            case .chat: [
                "See who is in your chats and groups",
                "Read your chat messages and see reactions",
                "See your chats and groups",
                "See and change where you left off reading your chats",
                "See and change your chat group settings",
            ]
            case .docs: ["Create, see, edit, and delete your documents"]
            case .drive: ["Create, see, edit, and delete files you use with this app", "See and download all your stored files"]
            case .gmail: ["Read and change your email, and send email", "See and change your email settings and filters"]
            case .sheets: ["Create, see, edit, and delete your spreadsheets"]
            case .slides: ["Create, see, edit, and delete your presentations"]
            case .tasks: ["Create, edit, organize, and delete your tasks", "See your tasks"]
            case .slack: [
                "Read canvases you can access",
                "Create, edit, and delete canvases as you",
                "Read messages in your public channels",
                "See public channel details",
                "Create and manage your public channels",
                "Send messages as you",
                "See custom emoji in your workspace",
                "Read files shared in your Slack conversations",
                "Upload, edit, and delete files as you",
                "Read messages in your private channels",
                "See details of your private channels",
                "Create and manage your private channels",
                "Read your direct messages",
                "See details of your direct conversations",
                "Start direct conversations as you",
                "See lists you can access",
                "Create, edit, and delete lists as you",
                "Read your group direct messages",
                "See details of your group direct conversations",
                "Start group direct conversations as you",
                "See pinned items in your conversations",
                "Pin and unpin messages and files as you",
                "See emoji reactions in your conversations",
                "Add and change your emoji reactions",
                "Search files in your workspace",
                "Search your direct messages",
                "Search your group direct messages",
                "Search your private channels",
                "Search public channels you can access",
                "Search for people in your workspace",
                "See your to-dos",
                "Create and update your to-dos",
                "See people in your workspace",
                "See email addresses of people in your workspace",
            ]
            }
        }
    }

    private struct Recording: Decodable {
        let name: String
        let outcome: String
        let reply: String

        private enum CodingKeys: String, CodingKey {
            case name = "case", outcome, reply = "reply_bytes"
        }

        func reviewBody() throws -> Data {
            try #require(outcome == "response")
            let body = try CatalogReviewFixtureBody.decode(Data(reply.utf8), method: FedOperation.catalogReviewPrepare.rawValue)
            return try CatalogReviewFixtureBody.restoringDigest(in: body)
        }
    }

    private func phoneBody(_ plugin: Plugin, scenario: String) throws -> Data {
        let name = "\(plugin.rawValue)-\(scenario)"
        let file = CatalogReviewFixtureInventory.reviewDirectory
            .appendingPathComponent("google-slack-\(name).json")
        let rows = try JSONDecoder().decode([Recording].self, from: Data(contentsOf: file))
        try #require(rows.map(\.name).sorted() == ["app-\(name)", "phone-\(name)"])
        let desktop = try #require(rows.first { $0.name == "app-\(name)" })
        _ = try CatalogReview.decode(desktop.reviewBody())
        let phone = try #require(rows.first { $0.name == "phone-\(name)" })
        return try phone.reviewBody()
    }

    private func descendants(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(descendants) }

    private func labels(_ views: [UIView]) -> [String] { views.compactMap { ($0 as? UILabel)?.text } }

    private func pageRows(_ review: CatalogReview) -> [[UIView]] {
        let content = CatalogReviewContent(layout: .init(width: 350, category: .large, scale: 2), names: .init())
        return content.rows(review, signIns: nil).map { descendants($0.make()) }
    }

    private func section(_ heading: String, in rows: [[UIView]]) throws -> [UIView] {
        try #require(rows.first { labels($0).first == heading }, "Missing section: \(heading)")
    }

    private func checkProviderAndFonsoPick(_ review: CatalogReview, plugin: Plugin, updating: Bool,
                                           rows: [[UIView]]) throws {
        let package = review.subject.package
        #expect(package.name == "@cortexkit/plugin-\(plugin.rawValue)")
        #expect(package.version == (updating ? "1.0.1" : "1.0.0"))

        let provider = plugin == .slack ? "slack" : "google-workspace"
        let providerName = plugin == .slack ? "Slack" : "Google Workspace"
        try #require(review.connections.count == 1)
        let connection = review.connections[0]
        #expect(connection.need.provider == provider)
        #expect(connection.need.resource == nil)
        #expect(connection.consumer == "plexus")
        #expect(connection.ref == "<connect-ref-1>")
        #expect(connection.package == package)
        let service = labels(try section("Service connection", in: rows))
        #expect(Array(service.suffix(2)) == [providerName, "Checking sign-in…"])
        let page = labels(rows.flatMap { $0 })
        #expect(!page.contains(provider))
        #expect(!page.contains("Provider ID: \(provider)"))

        try #require(review.picks.count == 1)
        let pick = review.picks[0]
        #expect(pick.key == "alfonsos")
        #expect(pick.kind == .alfonso)
        #expect(pick.packages == [package])
        #expect(pick.options.map(\.label) == ["Ada"])
        let heading = updating
            ? "Which Fonsos may use \(plugin.title) after this update? Access ends for anyone not picked."
            : "Which Fonsos may use \(plugin.title)?"
        let fonsos = labels(try section(heading, in: rows))
        #expect(fonsos == [heading, "\(package.name) · \(package.version) · Choose 0 to 1", "Ada"])
    }

    @Test(arguments: Plugin.allCases)
    func firstInstallShowsAccountPermissionsSeparatelyFromFonsoAccess(_ plugin: Plugin) async throws {
        let body = try phoneBody(plugin, scenario: "first-install")
        let review = try CatalogReview.decode(body)
        let rows = pageRows(review)
        try checkProviderAndFonsoPick(review, plugin: plugin, updating: false, rows: rows)

        let heading = "Requested sign-in access"
        let permissions = labels(try section(heading, in: rows))
        #expect(permissions == [heading] + plugin.firstInstallPermissions)
        #expect(labels(rows.flatMap { $0 }).contains("These are the permissions the plugin requests. Installing it doesn’t grant them."))
        try await CatalogReviewPageTestsHelpers.checkDecisionControl(for: body, title: "Install, then verify it’s you")
    }

    @Test(arguments: [Plugin.gmail, .slack])
    func updateShowsNewAccountPermissionAndLossOfFonsoAccess(_ plugin: Plugin) async throws {
        let body = try phoneBody(plugin, scenario: "scope-update")
        let review = try CatalogReview.decode(body)
        let rows = pageRows(review)
        try checkProviderAndFonsoPick(review, plugin: plugin, updating: true, rows: rows)

        let package = review.subject.package
        let fact = try #require(review.sections.compactMap { section -> CatalogReview.PluginFact? in
            guard case .plugins(let facts) = section.content else { return nil }
            return facts.first { $0.package == package }
        }.first)
        let update = try #require(fact.update)
        #expect(update.fromVersion == "1.0.0")
        #expect(!update.keepsAccess)
        let page = labels(rows.flatMap { $0 })
        #expect(page.contains { $0.contains("Version 1.0.0 → 1.0.1") })
        #expect(page.contains("Fonsos will need permission to use this plugin again after the update."))
        #expect(page.contains("Updating the plugin doesn’t grant it the new permission."))

        let slack = plugin == .slack
        let scope = slack ? "bookmarks:read" : "https://www.googleapis.com/auth/gmail.compose"
        let label = slack ? nil : "Manage your drafts and send email"
        #expect(update.added.map(\.scope) == [scope])
        #expect(update.added.map(\.label) == [label])

        // Without a display label, the exact scope name tells the person what
        // permission the provider is asking them to grant.
        let title = label ?? scope
        let permissions = try section("Changes to sign-in access", in: rows)
        let kept = plugin.firstInstallPermissions.flatMap { ["Kept", $0] }
        #expect(labels(permissions) == ["Changes to sign-in access", "New", title] + kept)
        #expect(permissions.contains { $0.isAccessibilityElement && $0.accessibilityLabel == "New: \(title)" })
        if !slack { #expect(!page.contains(scope)) }
        try await CatalogReviewPageTestsHelpers.checkDecisionControl(for: body, title: "Update, then verify it’s you", installedVersion: "1.0.0")
    }
}
