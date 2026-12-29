import Foundation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// What a publisher writes about an update, read from the computer's recorded answers.
struct CatalogReviewChangelogTests {
    private typealias Changelog = CatalogReview.Package.Changelog

    private static func reviews() throws -> [String: CatalogReview] {
        let cases = try CatalogReviewWireTestsHelpers.cases(in: "review-changelog.json")
        return Dictionary(uniqueKeysWithValues: try cases.map { ($0.name, try $0.review()) })
    }

    private static func notes(_ review: CatalogReview?) -> [String: Changelog] {
        Dictionary(uniqueKeysWithValues: (review?.packages ?? []).compactMap { package in package.changelog.map { (package.package.name, $0) } })
    }

    @Test func everyUpdatedPackageHasItsOwnNotesNewestFirst() throws {
        let reviews = try Self.reviews()
        let notes = Self.notes(reviews["prepare-update-with-changelog"])
        #expect(notes["@example/skill-notes"]?.entries.map(\.version) == ["1.0.3", "1.0.2"])
        #expect(notes["@example/skill-notes"]?.entries.map(\.changes) == [["Clarify the meeting summary."], ["Keep headings consistent."]])
        #expect(notes["@example/skill-notes"]?.earlierMissing == true)
        #expect(notes["@example/skill-format"]?.entries.map(\.changes) == [["Preserve list indentation."]])
        #expect(notes["@example/skill-format"]?.earlierMissing == false)
        #expect(Self.notes(reviews["prepare-install-with-changelog"])["@example/skill-fresh"]?.entries.count == 1)
        #expect(Self.notes(reviews["get-with-changelog"]) == notes)
    }

    /// The notes are no part of what is approved: the review is the same one with and without them.
    @Test func theReviewStaysTheSameWithoutTheNotes() throws {
        let reviews = try Self.reviews()
        let with = try #require(reviews["get-with-changelog"]), without = try #require(reviews["get-without-changelog"])
        #expect(Self.notes(without).isEmpty && !Self.notes(with).isEmpty)
        #expect(with.identity == without.identity)
        for name in ["prepare-update-without-changelog", "prepare-update-malformed-changelog-ignored", "prepare-update-legacy-body-ref-ignored"] {
            #expect(try Self.notes(#require(reviews[name])).isEmpty, "\(name)")
        }
    }

    @Test(arguments: [
        #"{"source":"somebody","entries":[{"version":"1.0.1","changes":["A change."]}],"earlier_missing":false}"#,
        #"{"source":"publisher","entries":[],"earlier_missing":false}"#,
        #"{"source":"publisher","entries":[{"version":"1.0.1","changes":[]}],"earlier_missing":false}"#,
        #"{"source":"publisher","entries":[{"version":"1.0.1","changes":[" "]}],"earlier_missing":false}"#,
        #"["A change."]"#,
    ])
    func notesThatCantBeReadAreLeftOut(_ served: String) throws {
        #expect(Changelog(try JSONSerialization.jsonObject(with: Data(served.utf8))) == nil)
    }

    @Test func aMissingFactIsNoPromiseThatNothingIsMissing() throws {
        let served = #"{"source":"publisher","entries":[{"version":"1.0.1","changes":["A change."],"kind":"fix"}],"later":1}"#
        #expect(Changelog(try JSONSerialization.jsonObject(with: Data(served.utf8)))?.earlierMissing == true)
    }

    @MainActor @Test func notesKeepPackageAndVersionOrderWithSeparateSpokenAttribution() throws {
        let review = try #require(Self.reviews()["prepare-update-with-changelog"])
        let content = CatalogReviewPageTestsHelpers.content(category: .accessibilityExtraExtraExtraLarge)
        let notes = content.changelog(review, tab: .changes, offersComparison: true)
        let card = try #require(notes.first?.make())
        let labels = CatalogReviewPageTestsHelpers.descendants(card).filter { $0 is UILabel || $0 is UITextView }
        let texts = labels.compactMap { ($0 as? UILabel)?.text ?? ($0 as? UITextView)?.text }
        #expect(texts.first == "What’s new")
        #expect(labels.first?.accessibilityTraits.contains(.header) == true)
        let first = try #require(texts.firstIndex(of: "Clarify the meeting summary."))
        let second = try #require(texts.firstIndex(of: "Keep headings consistent."))
        let missing = try #require(texts.firstIndex(of: "Earlier changes may be missing."))
        let dependency = try #require(texts.firstIndex(of: "Preserve list indentation."))
        #expect(first < second && second < missing && missing < dependency)
        #expect(texts[first - 1] == "1.0.3" && texts[second - 1] == "1.0.2")
        #expect(labels[first - 1].accessibilityTraits.contains(.header))
        #expect(texts[first - 2] == "Written by @example")
        #expect(texts.contains("@example/skill-format"))
        #expect(texts.filter { $0 == "Earlier changes may be missing." }.count == 1)
        let name = labels[first - 3]
        let byline = labels[first - 2]
        #expect(name.convert(name.bounds, to: card).maxY <= byline.convert(byline.bounds, to: card).minY)
    }

    @MainActor @Test func firstInstallNotesArePlainTextAndWrapLongWords() throws {
        let cases = try CatalogReviewWireTestsHelpers.cases(in: "review-changelog.json")
        let fixture = try #require(cases.first { $0.name == "prepare-install-with-changelog" })
        var object = try CatalogReviewWireTestsHelpers.object(fixture.reviewBody())
        var packages = try #require(object["packages"] as? [[String: Any]])
        let version = try #require(packages.first?["version"] as? String)
        let line = "**plain** [example](https://example.com/\(String(repeating: "unbroken", count: 160)))"
        packages[0]["changelog"] = ["source": "publisher", "entries": [["version": version, "changes": [line]]], "earlier_missing": false]
        object["packages"] = packages
        let review = try CatalogReview.decode(JSONSerialization.data(withJSONObject: object))
        let content = CatalogReviewPageTestsHelpers.content(width: 280, category: .accessibilityExtraExtraExtraLarge)
        let notes = content.changelog(review, tab: .overview, offersComparison: false)
        let views = CatalogReviewPageTestsHelpers.views(notes)
        let labels = views.compactMap { $0 as? UILabel }
        let textViews = views.compactMap { $0 as? UITextView }
        #expect(labels.first?.text == "New in \(version)")
        #expect(labels.contains { $0.text == "Written by @example" })
        #expect(!labels.contains { $0.text == version } && !textViews.contains { $0.text == version })
        #expect(CatalogReviewPageTestsHelpers.buttons(notes).isEmpty)
        let text = try #require(textViews.first { $0.text == line })
        let font = try #require(text.font)
        #expect(!text.isEditable && !text.isSelectable && text.dataDetectorTypes.isEmpty)
        #expect(text.bounds.height > 8 * font.lineHeight)
        #expect(text.bounds.height >= text.sizeThatFits(CGSize(width: text.bounds.width, height: .greatestFiniteMagnitude)).height)
    }

    @MainActor @Test func missingNotesOnlyPointToCompareFilesWhenItIsOffered() throws {
        let reviews = try Self.reviews()
        let update = try #require(reviews["prepare-update-without-changelog"])
        let content = CatalogReviewPageTestsHelpers.content()
        func first(_ compare: Bool) -> [String] {
            let pages = content.pages(update, firstTab: .changes, canCompare: compare, open: { _ in })
            let details = CatalogReviewPageTestsHelpers.buttons(pages.details).compactMap(\.accessibilityLabel)
            #expect(details.contains("Compare files") == compare)
            return CatalogReviewPageTestsHelpers.views(pages.firstEnd).compactMap { ($0 as? UILabel)?.text }
        }
        #expect(first(true).contains("No release notes are available. See Details to compare files."))
        #expect(first(false).contains("No release notes are available."))
        #expect(!first(false).contains { $0.contains("See Details") })
        let records = try CatalogReviewWireTestsHelpers.cases(in: "review-changelog.json")
        var body = try CatalogReviewWireTestsHelpers.object(#require(records.first { $0.name == "prepare-install-with-changelog" }).reviewBody())
        var packages = try #require(body["packages"] as? [[String: Any]])
        packages[0]["changelog"] = nil
        body["packages"] = packages
        let install = try CatalogReview.decode(JSONSerialization.data(withJSONObject: body))
        #expect(content.changelog(install, tab: .overview, offersComparison: false).isEmpty)
    }
}
