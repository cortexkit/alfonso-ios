import Foundation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor @Suite(.serialized) struct CatalogPluginReviewV32Tests {
    private typealias Action = CatalogReview.PluginFact.ActionChange

    private static let accepted = [
        "email-send-added",
        "email-send-and-input-limits-added",
        "blocked-state-changed",
        "inputs-changed",
        "scopes-widened",
        "same-provider-sign-in-changed",
        "email-tools-update",
        "skills-only-update",
        "reader-only-both-blocked-members",
    ]
    private static let refused = [
        "reader-only-refuse-equal-sides-without-reason",
        "reader-only-refuse-unknown-reason",
    ]

    private enum Unexpected: Error { case fixture }

    private static func body(_ example: String) throws -> [String: Any] {
        try CatalogReviewWireTestsHelpers.providerReview(example, fixtureSet: "plugin-review-v3.2")
    }

    private static func review(_ example: String) throws -> CatalogReview {
        try CatalogReview.decode(JSONSerialization.data(withJSONObject: body(example)))
    }

    private static func plugin(_ review: CatalogReview) throws -> CatalogReview.PluginFact {
        guard case .plugins(let facts) = try #require(review.sections.first).content else { throw Unexpected.fixture }
        try #require(facts.count == 1)
        return facts[0]
    }

    private static func action(_ example: String, index: Int = 0) throws -> Action {
        let actions = try #require(plugin(review(example)).update?.actions)
        try #require(actions.indices.contains(index))
        return actions[index]
    }

    private static func descendants(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(descendants) }

    private static func labels(for review: CatalogReview) -> [String] {
        let content = CatalogReviewContent(layout: .init(width: 350, category: .large, scale: 2), names: .init())
        return content.rows(review).flatMap { descendants($0.make()) }.compactMap { ($0 as? UILabel)?.text }
    }

    @Test func everyPinnedCaseDecodesAndDrawsOrRefusesAtTheRecordedMember() throws {
        let directory = CatalogReviewFixtureInventory.fixturesDirectory.appendingPathComponent("plugin-review-v3.2")
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }
            .map { $0.deletingPathExtension().lastPathComponent }
            .sorted()
        #expect(files == (Self.accepted + Self.refused).sorted())
        #expect(Self.accepted.count == 9 && Self.refused.count == 2)

        var actions: [Action] = []
        for example in Self.accepted {
            let review = try Self.review(example)
            actions += try #require(Self.plugin(review).update?.actions)
            #expect(!Self.labels(for: review).isEmpty, "\(example)")
        }
        #expect(actions.count == 8)
        #expect(actions.allSatisfy { $0.change == .changed })
        #expect(actions.flatMap(\.alsoChanged) == [.inputs])
        let values = actions.flatMap { [$0.before, $0.after].compactMap { $0 } }
        #expect(values.filter(\.sendsEmail).count == 5)
        #expect(values.filter(\.unavailable).count == 4)
        #expect(values.filter(\.returnsCredentials).count == 2)
        #expect(values.filter(\.limitedInputs).count == 7)

        for example in Self.refused {
            let data = try JSONSerialization.data(withJSONObject: Self.body(example))
            #expect(throws: CatalogReview.ShapeError.invalid("plexus.update.rows.also_changed"), "\(example)") {
                try CatalogReview.decode(data)
            }
        }
    }

    private static func expectPresentation(_ example: String, index: Int = 0,
                                           labels expectedLabels: [String], lines expectedLines: [[String]]) throws {
        let sides = CatalogReviewContent.actionLines(try action(example, index: index))
        let location = "\(example) action \(index)"
        #expect(sides.map(\.label) == expectedLabels, "\(location)")
        #expect(sides.map(\.lines) == expectedLines, "\(location)")
        let drawn = Self.labels(for: try review(example))
        for label in expectedLabels where !label.isEmpty {
            #expect(drawn.contains(label), "\(location) did not draw \(label)")
        }
        for line in expectedLines.joined() {
            #expect(drawn.contains(line), "\(location) did not draw \(line)")
        }
    }

    @Test func changedToolRowsDrawBothSidesAndEveryDisclosure() throws {
        let change = "Change"
        let asks = "Change · Asks first"
        let blocked = "Change · Asks first · Blocked"
        let email = "Sends email. Requires Send once or a matching email rule."
        let unavailable = "Not available in this version."
        let credentials = "Blocked because it can return credentials."
        let inputs = "The plugin sets or limits some inputs."

        try Self.expectPresentation("email-send-added", labels: ["Before", "After"],
                                    lines: [[asks, inputs], [change, email, inputs]])
        try Self.expectPresentation("email-send-and-input-limits-added", labels: ["Before", "After"],
                                    lines: [[asks], [change, email, inputs]])
        try Self.expectPresentation("blocked-state-changed", labels: ["Before", "After"],
                                    lines: [[blocked, unavailable], [blocked, credentials]])
        try Self.expectPresentation("reader-only-both-blocked-members", labels: ["Before", "After"],
                                    lines: [[blocked, unavailable], [blocked, unavailable, credentials]])
        try Self.expectPresentation("email-tools-update", index: 0, labels: ["Before", "After"],
                                    lines: [[asks], [blocked, unavailable]])
        try Self.expectPresentation("email-tools-update", index: 1, labels: ["Before", "After"],
                                    lines: [[asks], [asks, inputs]])
        try Self.expectPresentation("email-tools-update", index: 2, labels: ["Before", "After"],
                                    lines: [[asks], [change, email, inputs]])
        try Self.expectPresentation("inputs-changed", labels: ["", ""],
                                    lines: [[change, email, inputs], ["Input requirements changed."]])
    }

    @Test func accessAndConnectionCasesKeepTheirExistingPresentation() throws {
        let scopeReview = try Self.review("scopes-widened")
        let scopeLabels = Self.labels(for: scopeReview)
        let start = try #require(scopeLabels.firstIndex(of: "Changes to sign-in access")) + 1
        #expect(Array(scopeLabels[start...].prefix(6)) == [
            "New", "Manage your drafts and send email", "Kept", "Read your email", "Kept", "mail.example/metadata",
        ])
        #expect(!scopeLabels.contains("Changes to plugin actions"))

        let signInReview = try Self.review("same-provider-sign-in-changed")
        let connection = try #require(Self.plugin(signInReview).update?.connectionChanges.first)
        guard case .signIn(.changed, let before, let after) = connection else { throw Unexpected.fixture }
        #expect(before == after)
        let signInLabels = Self.labels(for: signInReview)
        #expect(signInLabels.filter { $0 == CatalogReviewContent.signInMethodChanged }.count == 1)

        let skillsReview = try Self.review("skills-only-update")
        let skills = try Self.plugin(skillsReview)
        #expect(skills.connector == nil && skills.update?.keepsAccess == true)
        let skillLabels = Self.labels(for: skillsReview)
        #expect(skillLabels.contains(CatalogReviewContent.noConnection))
        #expect(!skillLabels.contains("Keeps access"))
        #expect(!skillLabels.contains("Changes to plugin actions"))
    }
}
