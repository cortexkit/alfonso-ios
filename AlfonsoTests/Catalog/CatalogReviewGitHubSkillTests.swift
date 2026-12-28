import Foundation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Reviews with skills that are pinned to a commit of a GitHub repository.
///
/// The recordings are two hires, and in both every skill is new. The reviews of
/// an update below are derived from them: the form of a changed skill's two
/// sides and of a package that leaves follows the computer's code.
@MainActor struct CatalogReviewGitHubSkillTests {
    private typealias Body = [String: Any]

    private struct Recording: Decodable {
        let name: String
        let request: String
        let reply: String

        private enum CodingKeys: String, CodingKey { case name = "case", request = "request_bytes", reply = "reply_bytes" }

        func method() throws -> String { try #require(CatalogReviewGitHubSkillTests.object(request)["method"] as? String) }

        func body() throws -> Body {
            let data = try CatalogReviewFixtureBody.decode(Data(reply.utf8), method: method())
            return try CatalogReviewGitHubSkillTests.object(String(decoding: data, as: UTF8.self))
        }
    }

    private static let persona = "@example/persona-software-head"
    private static let boardUsage = "github:cortexkit/skills#board-usage"
    private static let commits = ["0123456789abcdef0123456789abcdef01234567", "fedcba9876543210fedcba9876543210fedcba98"]
    private static let checksums = [String(repeating: "abcdefff", count: 8), String(repeating: "12345678", count: 8)]
    private static let ownDigest = "cb5b7353a076e03e911a867180a733a6981baab5cd134d1e64a72339500b0fdb"

    nonisolated private static func object(_ text: String) throws -> Body {
        try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? Body)
    }

    private static func recording(_ name: String, in file: String = "hire-github-skills.json") throws -> Recording {
        let data = try Data(contentsOf: CatalogReviewFixtureInventory.reviewDirectory.appendingPathComponent(file))
        return try #require(try JSONDecoder().decode([Recording].self, from: data).first { $0.name == name })
    }

    private static func data(_ body: Body) throws -> Data { try JSONSerialization.data(withJSONObject: body) }
    private static func decode(_ body: Body) throws -> CatalogReview { try CatalogReview.decode(data(body)) }

    private static func editing(_ body: Body, _ list: String, _ index: Int, _ edit: (inout Body) -> Void) throws -> Body {
        var body = body
        var rows = try #require(body[list] as? [Body])
        edit(&rows[index])
        body[list] = rows
        return body
    }

    /// A person's own hire leaves the persona's version open, which only a
    /// Fonso's proposal may do in a review that this app reads. With the version
    /// filled in, it is the review of installing the same persona from the Catalog.
    private static func install() throws -> Body {
        var body = try recording("person-hire-review-get").body()
        body["change"] = ["add": ["name": persona, "version": "1.0.0"]]
        return body
    }

    /// Persona 1.1.0 takes board-usage from another commit and no longer brings
    /// release-notes, nor a package from a publisher.
    private static func update() throws -> Body {
        var body = try install()
        let version = ["name": persona, "version": "1.1.0"]
        body["change"] = ["update": version]
        var subject = try #require(body["subject"] as? Body)
        subject["version"] = "1.1.0"
        body["subject"] = subject
        body = try editing(body, "packages", 0) {
            $0["status"] = "updated"
            $0["from_version"] = "1.0.0"
            $0["version"] = "1.1.0"
        }
        body = try editing(body, "packages", 1) {
            $0["status"] = "updated"
            $0["from_version"] = commits[0]
            $0["version"] = commits[1]
            $0["content_sha256"] = checksums[1]
        }
        body = try editing(body, "packages", 2) {
            $0["status"] = "removed"
            $0["parents"] = [String]()
        }
        var packages = try #require(body["packages"] as? [Body])
        let removal = try #require(try recording("prepare-remove-last-root", in: "removal.json").body()["packages"] as? [Body])
        packages.append(try #require(removal.first { $0["name"] as? String == "@example/hello-skill" }))
        body["packages"] = packages
        body = try editing(body, "sections", 0) {
            $0["packages"] = [["package": persona, "version": "1.1.0"], ["package": boardUsage, "version": commits[1]]]
        }
        body["update"] = [
            "package": persona, "truncated": false, "used_by": [Body](), "used_by_total": 0,
            "rows": [
                ["package": persona, "from": ["version": "1.0.0", "archive_sha256": String(repeating: "a", count: 64)],
                 "to": ["version": "1.1.0", "archive_sha256": String(repeating: "b", count: 64)]],
                ["package": boardUsage, "from": ["version": commits[0], "content_sha256": checksums[0]],
                 "to": ["version": commits[1], "content_sha256": checksums[1]]],
            ],
        ] as Body
        return body
    }

    @Test func recordedHiresReadTheSameSkillsOnEachRoute() throws {
        let owned = CatalogReviewFixtureInventory.entries.filter { $0.owner == .gitHubSkills }
        #expect(Set(owned.map(\.id.name)) == ["fonso-hire-prepare", "fonso-hire-review-get", "person-hire-prepare", "person-hire-review-get"])
        for hire in ["fonso-hire", "person-hire"] {
            let prepare = try Self.recording("\(hire)-prepare")
            // Only Agent Coordination prepares a hire. The phone can read the review it made.
            #expect(try prepare.method() == "catalog.hire_prepare")
            #expect(try FedOperation(rawValue: prepare.method()) == nil)
            var prepared = try #require(try Self.object(prepare.reply)["result"] as? Body)
            #expect((prepared.removeValue(forKey: "agent_id") as? String)?.hasPrefix("agent_") == true)
            let get = try Self.recording("\(hire)-review-get")
            #expect(try get.method() == FedOperation.catalogReviewGet.rawValue)
            #expect(try NSDictionary(dictionary: prepared) == NSDictionary(dictionary: get.body()))
        }

        let proposed = try Self.decode(Self.recording("fonso-hire-review-get").body())
        #expect(proposed.origin == .proposal(requestedBy: "agent_5f00000000000009"))
        #expect(throws: CatalogReview.ShapeError.invalid("change.add.version")) {
            try Self.decode(Self.recording("person-hire-review-get").body())
        }
        for review in try [proposed, Self.decode(Self.install())] {
            #expect(review.complete && review.packages.map(\.status) == [.added, .added, .added])
            #expect(review.packages.map(\.publisher?.scope) == ["@example", nil, nil])
            let skills = review.packages.compactMap(\.gitHubSkill)
            #expect(skills.map(\.name.repository) == ["cortexkit/skills", "cortexkit/skills"])
            #expect(skills.map(\.name.skill) == ["board-usage", "release-notes"])
            #expect(skills.map(\.checksum) == Self.checksums)
            #expect(review.packages.dropFirst().map(\.package.version) == Self.commits)
        }
    }

    @Test func aSkillWhoseOriginCannotBeEstablishedStopsTheReview() throws {
        let recorded = try Self.recording("fonso-hire-review-get").body()
        let publisher = try #require((recorded["packages"] as? [Body])?.first?["publisher"])
        let long = String(repeating: "a", count: 149)
        let names = [
            "board-usage", "GitHub:cortexkit/skills#board-usage", "github:cortexkit/skills",
            "github:cortexkit#board-usage", "github:cortexkit/skills#", "github:cortexkit/skills#board#usage",
            "github:cortexkit/skills/more#board-usage", "github:/skills#board-usage", "github:cortexkit/#board-usage",
            "github:-cortexkit/skills#board-usage", "github:cortexkit-/skills#board-usage", "github:cortex--kit/skills#board-usage",
            "github:cortex.kit/skills#board-usage", "github:cortexkit/.#board-usage", "github:cortexkit/..#board-usage",
            "github:\(String(repeating: "a", count: 40))/skills#board-usage",
            "github:cortexkit/\(String(repeating: "a", count: 101))#board-usage",
            "github:cortexkit/skills#..", "github:cortexkit/skills#board usage", "github:cortexkit/skills#\(long)",
            "github:cortexkit/skills#board-usage\n", "github:cortexkit/skílls#board-usage",
        ]
        var changes: [(member: String, edit: (inout Body) -> Void)] = names.map { name in ("name", { $0["name"] = name }) }
        changes += ["1.0.0", "main", String(Self.commits[0].dropLast()), Self.commits[0] + "0", Self.commits[0].uppercased()].map { version in
            ("version", { $0["version"] = version })
        }
        changes += [Self.checksums[0].uppercased(), String(Self.checksums[0].dropLast()), Self.commits[0], NSNull(), 5].map { (checksum: Any) in
            ("content_sha256", { $0["content_sha256"] = checksum })
        }
        changes += ["gitlab", "GitHub", "", NSNull(), true].map { (source: Any) in ("source", { $0["source"] = source }) }
        changes += ["persona", "plugin", "flow", "ability"].map { kind in ("kind", { $0["kind"] = kind }) }
        changes += [
            ("content_sha256", { $0["content_sha256"] = nil }),
            ("content_sha256", { $0["source"] = nil }),
            ("source", { $0["source"] = nil; $0["content_sha256"] = nil }),
            ("source", { $0["source"] = nil; $0["content_sha256"] = nil; $0["publisher"] = publisher }),
            ("publisher", { $0["publisher"] = publisher }),
            ("publisher", { $0["publisher"] = NSNull() }),
            ("name", { $0["name"] = "@example/board-usage"; $0["version"] = "1.0.0" }),
            ("status", { $0["status"] = "kept" }),
            ("bundled_skills", { $0["bundled_skills"] = [["name": "guide", "path": "skills/guide/SKILL.md"]] }),
        ]
        for (member, edit) in changes {
            let body = try Self.editing(recorded, "packages", 1, edit)
            let row = (body["packages"] as? [Body])?[1] ?? [:]
            #expect(throws: CatalogReview.ShapeError.invalid("packages.\(member)"), "\(row)") { try Self.decode(body) }
        }
        #expect(throws: CatalogReview.ShapeError.unknownMember("packages.repository")) {
            try Self.decode(Self.editing(recorded, "packages", 1) { $0["repository"] = "cortexkit/skills" })
        }

        // A published package gains nothing from the members of a GitHub skill.
        let published: [(member: String, edit: (inout Body) -> Void)] = [
            ("publisher", { $0["publisher"] = nil }),
            ("content_sha256", { $0["content_sha256"] = Self.checksums[0] }),
            ("publisher", { $0["source"] = "github"; $0["content_sha256"] = Self.checksums[0] }),
            ("name", { $0["publisher"] = nil; $0["source"] = "github"; $0["content_sha256"] = Self.checksums[0] }),
            ("version", { $0["version"] = Self.commits[0] }),
        ]
        for (member, edit) in published {
            #expect(throws: CatalogReview.ShapeError.invalid("packages.\(member)")) {
                try Self.decode(Self.editing(recorded, "packages", 0, edit))
            }
        }

        let accepted = CatalogGitHubSkillName("github:A1-b/.github_v2.x#\(long.dropLast())")
        #expect(accepted?.repository == "A1-b/.github_v2.x")
        #expect(accepted?.skill.utf8.count == 148)
    }

    @Test func changedAndRemovedSkillsAreBoundToTheirCommitAndChecksum() throws {
        let body = try Self.update()
        let review = try Self.decode(body)
        #expect(review.packages.map(\.status) == [.updated, .updated, .removed, .removed])
        #expect(review.packages.map(\.fromVersion) == ["1.0.0", Self.commits[0], nil, nil])
        #expect(review.update?.rows.map(\.to.version) == ["1.1.0", Self.commits[1]])
        #expect(review.update?.rows.last?.from.sha256 == Self.checksums[0])

        func rejects(_ error: CatalogReview.ShapeError, _ body: Body) {
            #expect(throws: error) { try Self.decode(body) }
        }
        func side(_ name: String, _ value: Body) throws -> Body {
            var body = body
            let update = try #require(body["update"] as? Body)
            body["update"] = try Self.editing(update, "rows", 1) { $0[name] = value }
            return body
        }
        rejects(.unknownMember("update.rows.to.archive_sha256"), try side("to", ["version": Self.commits[1], "archive_sha256": Self.checksums[1]]))
        rejects(.invalid("update.rows.to.version"), try side("to", ["version": "1.1.0", "content_sha256": Self.checksums[1]]))
        rejects(.invalid("update.rows.from.content_sha256"), try side("from", ["version": Self.commits[0]]))
        rejects(.invalid("update.rows"), try side("to", ["version": Self.commits[1], "content_sha256": Self.checksums[0]]))
        rejects(.invalid("update.rows"), try side("from", ["version": Self.commits[1], "content_sha256": Self.checksums[0]]))
        rejects(.invalid("packages.from_version"), try Self.editing(body, "packages", 1) { $0["from_version"] = Self.commits[1] })
        rejects(.invalid("packages.from_version"), try Self.editing(body, "packages", 1) { $0["from_version"] = "1.0.0" })

        // The third package comes from GitHub and the fourth from a publisher.
        for index in [2, 3] {
            rejects(.invalid("packages.from_version"), try Self.editing(body, "packages", index) { $0["from_version"] = Self.commits[0] })
            rejects(.invalid("packages.status"), try Self.editing(body, "packages", index) { $0["parents"] = [Self.persona] })
            rejects(.invalid("packages.status"), try Self.editing(body, "packages", index) { $0["approval_here"] = "needed" })
            let package = review.packages[index].package
            rejects(.invalid("sections.packages"), try Self.editing(body, "sections", 0) {
                $0["packages"] = ($0["packages"] as? [Body] ?? []) + [["package": package.name, "version": package.version]]
            })
        }
        rejects(.wrongBinding, try Self.editing(Self.install(), "packages", 0) { $0["status"] = "removed" })
    }

    @Test(arguments: [UIContentSizeCategory.large, .accessibilityExtraExtraExtraLarge])
    func eachSkillNamesItsRepositoryAndNeverAPublisher(_ category: UIContentSizeCategory) throws {
        let content = CatalogReviewContent(layout: .init(width: 350, category: category, scale: 2), names: .init())
        func groups(_ review: CatalogReview) -> [String] {
            let boxes = content.rows(review, canReadSource: true, canCompare: true, open: { _ in })
            Self.expectWholeText(boxes)
            return Self.texts(boxes)
        }
        func group(_ title: String, in texts: [String], count: Int) throws -> [String] {
            let start = try #require(texts.firstIndex(of: title))
            return Array(texts.dropFirst(start + 1).prefix(count))
        }

        let unsigned = "Not published by CortexKit. It comes from cortexkit/skills on GitHub."
        #expect(CatalogPackageLabel.title(nil, for: Self.boardUsage) == "board-usage · cortexkit/skills")
        for body in try [Self.recording("fonso-hire-review-get").body(), Self.install()] {
            let added = groups(try Self.decode(body))
            #expect(try group("Will install", in: added, count: 10) == [
                "board-usage", "From GitHub: cortexkit/skills · Version 0123456", "Parent: \(Self.persona)", unsigned, "Details",
                "release-notes", "From GitHub: cortexkit/skills · Version fedcba9", "Parent: \(Self.persona)", unsigned, "Details",
            ])
            #expect(added.contains("cortexkit/skills#board-usage · 0123456"))
            #expect(!added.contains("Source code") && !added.contains("Compare files"))
            #expect(!added.contains { ($0.contains("CortexKit") && $0 != unsigned) || $0.contains(Self.commits[0]) })
        }

        let changed = groups(try Self.decode(Self.update()))
        #expect(try group("Will update", in: changed, count: 5) == [
            "board-usage", "From GitHub: cortexkit/skills · Version 0123456 → fedcba9", "Parent: \(Self.persona)", unsigned, "Details",
        ])
        #expect(try group("Will remove", in: changed, count: 3) == [
            "release-notes", "From GitHub: cortexkit/skills · Version fedcba9", "Details",
        ])
        #expect(changed.contains("@example · Version 1.0.0"))
        // Only the persona has archives that the computer can compare.
        #expect(changed.filter { $0 == "Compare files" }.count == 1)
    }

    @Test func recordedUpdatesNameWhatLeavesAndShowBothGitHubCommits() throws {
        let file = "update-removed-and-github.json"
        let content = CatalogReviewContent(layout: .init(width: 350, category: .large, scale: 2), names: .init())
        for (name, title, version) in [
            ("phone-update-removes-package", "@example/flow-remind-at", "@example · Version 1.0.0"),
            ("phone-update-removes-github-skill", "release-notes", "From GitHub: cortexkit/skills · Version fedcba9"),
        ] {
            let recording = try Self.recording(name, in: file)
            let review = try CatalogReview.decode(CatalogReviewFixtureBody.restoringDigest(in: Self.data(recording.body())))
            let labels = Self.texts(content.rows(review, open: { _ in }))
            let removal = try #require(labels.firstIndex(of: "Will remove"))
            #expect(Array(labels.dropFirst(removal + 1).prefix(2)) == [title, version])
        }

        let recording = try Self.recording("phone-update-moves-github-skill", in: file)
        var body = try Self.object(String(decoding: CatalogReviewFixtureBody.restoringDigest(in: Self.data(recording.body())), as: UTF8.self))
        let review = try Self.decode(body)
        let labels = Self.texts(content.rows(review, canReadSource: true, canCompare: true, open: { _ in }))
        #expect(labels.first == "board-usage")
        #expect(labels.contains("From GitHub: cortexkit/skills · Version 0123456 → 89abcde"))
        #expect(!labels.contains("Compare files"))

        var update = try #require((body["change"] as? [String: Body])?["update"])
        update["content_sha256"] = Self.checksums[0]
        body["change"] = ["update": update]
        #expect(throws: CatalogReview.ShapeError.wrongBinding) { try Self.decode(body) }
    }

    @Test(arguments: [UIContentSizeCategory.large, .accessibilityExtraExtraExtraLarge])
    func detailsShowTheWholeCommitAndChecksumToCopy(_ category: UIContentSizeCategory) throws {
        let review = try Self.decode(Self.update())
        let versions = ["\(Self.commits[0]) → \(Self.commits[1])", Self.commits[1]]
        let checksums = [Self.checksums[1], Self.checksums[1]]
        for (index, row) in review.packages[1...2].enumerated() {
            let page = CatalogReviewChildPage(route: .skill(row), review: review, binding: nil, displayed: UUID(),
                                              names: { .init() }, creature: { _ in nil }, canUse: { true })
            let boxes = page.render(width: 350, category: category)
            Self.expectWholeText(boxes)
            #expect(Self.texts(boxes) == [index == 0 ? "board-usage" : "release-notes", "Repository", "cortexkit/skills",
                                          "Version", versions[index], "Checksum", checksums[index]])
            let values = Self.views(boxes).compactMap { $0 as? UITextView }
            #expect(values.map(\.text) == [versions[index], checksums[index]])
            #expect(values.allSatisfy { $0.isSelectable && !$0.isEditable })
            #expect(values.allSatisfy { $0.font == PaperText.font(.caption1, category: category, design: .monospaced) })
        }
        // While a decision is being saved no page can open, so the same values stand on the review itself.
        let content = CatalogReviewContent(layout: .init(width: 350, category: category, scale: 2), names: .init())
        let saving = Self.texts(content.rows(review))
        #expect(!saving.contains("Details") && saving.contains(versions[0]) && saving.contains(checksums[0]))
    }

    @Test func aNewReviewAndAnUncheckedSkillUseTheSameName() throws {
        let before = try Self.install()
        let after = try Self.editing(Self.editing(before, "packages", 1) {
            $0["version"] = Self.commits[1]
            $0["content_sha256"] = Self.checksums[1]
        }, "sections", 0) {
            $0["packages"] = [["package": Self.persona, "version": "1.0.0"], ["package": Self.boardUsage, "version": Self.commits[1]],
                              ["package": "github:cortexkit/skills#release-notes", "version": Self.commits[1]]]
        }
        let content = CatalogReviewContent(layout: .init(width: 350, category: .large, scale: 2), names: .init())
        let texts = Self.texts(content.changes(from: try Self.decode(before), to: try Self.decode(after)))
        let start = try #require(texts.firstIndex(of: "cortexkit/skills#board-usage"))
        #expect(Array(texts[start...]) == [
            "cortexkit/skills#board-usage", "Version", "Before", "0123456", "After", "fedcba9",
            "Checksum", "Before", Self.checksums[0], "After", Self.checksums[1],
        ])

        var unchecked = before
        unchecked["complete"] = false
        unchecked["incomplete"] = [["package": Self.boardUsage, "version": Self.commits[0], "code": "no_consumer"]]
        let review = try Self.decode(unchecked)
        #expect(CatalogReviewIncompleteWarning.lines(review.incomplete, subject: review.subject, computer: "Studio")
                == ["No module on Studio can run cortexkit/skills#board-usage 0123456."])
    }

    @Test func approvingCarriesTheRecordedDigestUnchanged() async throws {
        let body = try Self.install()
        let review = try Self.decode(body)
        let target = CatalogReview.DirectTarget(change: .add(name: Self.persona, version: "1.0.0"), kind: .persona, installedVersion: nil)
        let apply = try review.decision(for: target, selections: [:], nowMilliseconds: 100).applyRequest { "key" }
        #expect(apply.method == FedOperation.catalogReviewApplyChecked.rawValue)
        #expect(apply.params as? [String: String] == ["review_id": "<review-2>", "review_digest": Self.ownDigest, "request_key": "key"])
        try await CatalogReviewPageTestsHelpers.checkDecisionControl(for: Self.data(body), title: "Install, then verify it’s you")

        // A Fonso's proposal is answered where it was made, whatever it would bring.
        let proposed = try Self.decode(Self.recording("fonso-hire-review-get").body())
        #expect(throws: CatalogReview.ShapeError.proposalBound) {
            try proposed.decision(for: target, selections: [:], nowMilliseconds: 100)
        }
        // Packages that leave need no answer of their own.
        try await CatalogReviewPageTestsHelpers.checkDecisionControl(for: Self.data(Self.update()), title: "Update, then verify it’s you",
                                                              installedVersion: "1.0.0")
    }

    private static func views(_ boxes: [MenuBox]) -> [UIView] {
        func descendants(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(descendants) }
        return boxes.flatMap { box -> [UIView] in
            let view = box.make()
            view.frame = CGRect(origin: .zero, size: box.size)
            view.layoutIfNeeded()
            return descendants(view)
        }
    }

    private static func texts(_ boxes: [MenuBox]) -> [String] {
        views(boxes).compactMap { ($0 as? UILabel)?.text ?? ($0 as? UITextView)?.text }
    }

    private static func expectWholeText(_ boxes: [MenuBox]) {
        for view in views(boxes) where view is UILabel || view is UITextView {
            let text = (view as? UILabel)?.text ?? (view as? UITextView)?.text ?? ""
            let needed = view.sizeThatFits(CGSize(width: view.bounds.width, height: .greatestFiniteMagnitude))
            #expect(needed.height <= view.bounds.height + 1, "Clipped: \(text)")
        }
        #expect(boxes.allSatisfy { $0.size.width <= 350 })
    }
}
