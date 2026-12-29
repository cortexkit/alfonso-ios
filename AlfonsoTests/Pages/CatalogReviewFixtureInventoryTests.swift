import CryptoKit
import Foundation
import Testing
@testable import AlfonsoTestSupport

struct CatalogReviewFixtureInventoryTests {
    private typealias Inventory = CatalogReviewFixtureInventory

    private struct RecordedCase: Decodable {
        let name: String

        enum CodingKeys: String, CodingKey {
            case name = "case"
        }
    }

    @Test func bothFixtureFoldersMatchTheirPublishedSHA256SUMS() throws {
        try checkPublishedFolder(
            Inventory.reviewDirectory,
            manifestDigest: "1302aefa2a3d29ea75f3c7554fb060bb922c87261057b56532685ee1e32fb619",
            listedCount: 63)
        try checkPublishedFolder(
            Inventory.flowViewDirectory,
            manifestDigest: "ab177f403c1c39164cdc0acab1768a0fc44d8e90cb15637a0ee1b05f37a6915f",
            listedCount: 9)
    }

    @Test func everyRecordedReviewCaseHasOneClassificationAndOwner() throws {
        let reviewFiles = try FileManager.default.contentsOfDirectory(
            at: Inventory.reviewDirectory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }
        try #require(reviewFiles.count == 62)

        var recorded: Set<Inventory.CaseID> = []
        for file in reviewFiles {
            let cases = try JSONDecoder().decode([RecordedCase].self, from: Data(contentsOf: file))
            try #require(!cases.isEmpty, "\(file.lastPathComponent) has no recorded cases")
            for entry in cases {
                let id = Inventory.CaseID(file: file.lastPathComponent, name: entry.name)
                let inserted = recorded.insert(id).inserted
                #expect(inserted, "Duplicate recording: \(id)")
            }
        }
        try #require(recorded.count == 295)
        #expect(recorded.filter { $0.file == "in-use.json" }.count == 6)

        let assigned = Dictionary(grouping: Inventory.entries, by: \.id)
        let assignedIDs = Set(assigned.keys)
        try #require(
            assignedIDs == recorded,
            "Unassigned: \(recorded.subtracting(assignedIDs)); not recorded: \(assignedIDs.subtracting(recorded))")
        for (id, entries) in assigned {
            #expect(entries.count == 1, "Expected one owner for \(id)")
        }

        let countsByOwner = Dictionary(grouping: Inventory.entries, by: \.owner).mapValues(\.count)
        #expect(countsByOwner == [
            .requestBuilders: 90, .disallowedOperations: 15, .readRefusals: 5, .disallowedApplies: 6,
            .pairedApprovals: 24, .checkedPhone: 18, .pluginChoices: 16, .pluginAccess: 32, .relayedHires: 10, .keyProviderFrames: 6,
            .connectorChanges: 5, .googleSlackReviews: 22, .incompleteReviews: 5, .picksNote: 2, .picksNoteStandIns: 2, .preselectedPicks: 6,
            .gitHubSkills: 4, .sharedPicks: 15, .updateRemovals: 3, .serviceWords: 2, .changelogs: 7,
        ])
        let serverOnlyIDs = Set(Inventory.entries.filter { $0.classification == .serverOnly }.map(\.id))
        let expected = Self.expectedServerOnlyIDs
        #expect(serverOnlyIDs.count == 76)
        #expect(
            serverOnlyIDs == expected,
            "Missing server-only cases: \(expected.subtracting(serverOnlyIDs)); unexpected: \(serverOnlyIDs.subtracting(expected))")
    }

    // This list checks the table independently. A reassignment to a different
    // owner must not change which scenarios the phone never emits.
    private static let expectedServerOnlyIDs: Set<Inventory.CaseID> = {
        let namesByFile: [String: [String]] = [
            "phone-checked.json": [
                "phone-install-legacy-apply-refused", "phone-update-legacy-apply-refused", "phone-approve-here-legacy-apply-refused",
                "phone-prepare-remove", "phone-apply-remove-refused", "phone-checked-refuses-remove", "phone-approve-here-replay",
                "phone-legacy-replay-refused", "phone-legacy-purged-review", "phone-checked-purged-review",
            ],
            "approve-here.json": [
                "unpaired-prepare", "unpaired-apply", "phone-legacy-apply-refused", "apply-retry", "already-approved", "first-party", "not-selected",
            ],
            "plugin-connectorless.json": ["phone-connectorless-apply-empty-selections", "phone-connectorless-plexus-card-status"],
            "plugin-install-scopes-google.json": ["phone-plugin-install-scopes-google-plexus-card-status"],
            "plugin-install-slack.json": ["phone-plugin-install-slack-plexus-card-status"],
            "plugin-update-action-rows.json": ["phone-plugin-update-action-rows-plexus-card-status"],
            "plugin-update-action-rows-keeps-access.json": ["phone-plugin-update-action-rows-keeps-access-plexus-card-status"],
            "plugin-update-connector-dropped.json": ["phone-plugin-update-connector-dropped-plexus-card-status"],
            "plugin-update-connector-added.json": ["phone-plugin-update-connector-added-plexus-card-status"],
            "plugin-update-keeps-access.json": ["phone-plugin-update-keeps-access-plexus-card-status"],
            "plugin-update-picks-note.json": ["phone-plugin-update-picks-note-plexus-card-status"],
            "plugin-update-picks-note-consumer.json": ["phone-plugin-update-picks-note-plexus-check"],
            "plugin-update-sign-in-added.json": ["phone-plugin-update-sign-in-added-plexus-card-status"],
            "plugin-update-sign-in-changed.json": ["phone-plugin-update-sign-in-changed-plexus-card-status"],
            "plugin-update-tools-changed.json": ["phone-plugin-update-tools-changed-plexus-card-status"],
            "plugin-update-url.json": ["phone-plugin-update-url-plexus-card-status"],
            "plugin-picks-empty.json": [
                "phone-picks-empty-apply-empty-object", "phone-picks-empty-apply-omitted", "phone-picks-empty-plexus-card-status",
            ],
            "plugin-picks.json": [
                "published-linear-with-picks-apply-invalid", "published-linear-with-picks-plexus-card-status",
                "linear-with-picks-plexus-card-status",
            ],
            "compare.json": ["compare-not-in-review"],
            "cto-pair.json": ["source-unknown"],
            "hire.json": [
                "hire-prepare", "apply-proposal-review", "create-wrong-requester", "create-with-review",
                "hire-prepare-workspace", "create-workspace-head-with-review",
            ],
            "hire-person.json": [
                "prepare-person", "prepare-proposed", "omit-requester", "add-requester", "create-person",
                "prepare-person-with-picks", "decline-person-with-picks", "create-person-with-picks",
            ],
            "hire-person-workspace.json": ["prepare-person-workspace", "create-person-workspace"],
            "hire-github-skills.json": ["fonso-hire-prepare", "person-hire-prepare"],
            "incomplete.json": ["apply-capability-missing"],
            "multi-update-direct.json": ["prepare", "apply", "apply-replay"],
            "multi-update-flows.json": ["prepare"],
            "old-client.json": ["old-client-after-cutover"],
            "plain-skill.json": ["phone-apply-again"],
            "refusals.json": ["apply-changed-again", "request-key-conflict", "source-mismatch"],
            "removal.json": [
                "prepare-remove-retained-root", "apply-remove-retained-root",
                "prepare-remove-last-root", "apply-remove-last-root",
            ],
            "states.json": ["retry-after-lost-reply", "source-replaced", "source-expired", "apply-incomplete"],
        ]
        return Set(namesByFile.flatMap { file, names in
            names.map { Inventory.CaseID(file: file, name: $0) }
        })
    }()

    private func checkPublishedFolder(_ folder: URL, manifestDigest: String, listedCount: Int) throws {
        let manifest = try Data(contentsOf: folder.appendingPathComponent("SHA256SUMS"))
        #expect(
            sha256(manifest) == manifestDigest,
            "\(folder.lastPathComponent)/SHA256SUMS differs from the published manifest")

        let rows = String(decoding: manifest, as: UTF8.self).split(separator: "\n")
        try #require(rows.count == listedCount)
        var listed: Set<String> = []
        for row in rows {
            let fields = row.split(separator: " ")
            try #require(fields.count == 2, "Unreadable SHA256SUMS row: \(row)")
            let name = String(fields[1])
            let inserted = listed.insert(name).inserted
            #expect(inserted, "Duplicate SHA256SUMS entry: \(name)")
            let contents = try Data(contentsOf: folder.appendingPathComponent(name))
            #expect(sha256(contents) == String(fields[0]), "\(folder.lastPathComponent)/\(name) differs from SHA256SUMS")
        }

        let held = Set(try FileManager.default.contentsOfDirectory(atPath: folder.path))
        #expect(held == listed.union(["SHA256SUMS"]), "\(folder.lastPathComponent) and its manifest list different files")
    }

    private func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
