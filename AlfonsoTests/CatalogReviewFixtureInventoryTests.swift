import CryptoKit
import Foundation
import Testing

enum CatalogReviewFixtureInventory {
    static let fixturesDirectory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures", isDirectory: true)
    static let reviewDirectory = fixturesDirectory.appendingPathComponent("catalog-review-v2", isDirectory: true)
    static let flowViewDirectory = fixturesDirectory.appendingPathComponent("catalog-flow-view-v2", isDirectory: true)

    struct CaseID: Hashable, CustomStringConvertible {
        let file: String
        let name: String

        var description: String { "\(file):\(name)" }
    }

    enum Classification {
        case encoderReproducible
        case desktopApplyParameters
        case serverOnly
        case reviewBody
    }

    enum Owner: String, CaseIterable {
        case requestBuilders = "CatalogReviewWireTests/recordedRequestsMatchProductionBuilders"
        case disallowedOperations = "CatalogReviewWireTests/disallowedRecordedOperationsAreNotExposed"
        case readRefusals = "CatalogReviewReadTests/recordedReadRefusalsAreClassified"
        case disallowedApplies = "CatalogReviewDecisionTests/recordedDisallowedApplyScenariosAreClassified"
        case checkedPhone = "CatalogReviewWireTests/onlyCheckedPhoneAppliesCanCommit"
        case pairedApprovals = "CatalogReviewWireTests/recordedApprovalsBindOnlyTheMarkedReleases"
        case pluginChoices = "CatalogReviewWireTests/recordedPluginDecisionsMatchTheOfferedSections"
        case pluginAccess = "CatalogReviewWireTests/recordedPluginAccessMatchesTheSavedReview"
        case connectorChanges = "CatalogReviewWireTests/addingAConnectorCarriesTheSelectedIDsAndRefusalsStayDistinct"
        case relayedHires = "CatalogReviewWireTests/recordedPersonHireOperationsStayOnTheRelay"
        case keyProviderFrames = "CatalogReviewWireTests/recordedPhoneKeyProviderFramesStayBound"
        case googleSlackReviews = "CatalogGoogleSlackReviewTests/firstInstallShowsAccountPermissionsSeparatelyFromFonsoAccess and updateShowsNewAccountPermissionAndLossOfFonsoAccess"
        case incompleteReviews = "CatalogReviewWireTests/incompleteReviewDecodes"
        case picksNote = "CatalogReviewPageTests/recordedPicksNoteIsMeasuredBeforeChoicesAndDoesNotChangeTheApply"
        case preselectedPicks = "CatalogReviewWireTests/recordedPreselectionsOpenTicked"
        case picksNoteStandIns = "CatalogReviewWireTests/recordedPicksNoteStandInsDecode"
        case gitHubSkills = "CatalogReviewGitHubSkillTests/recordedHiresReadTheSameSkillsOnEachRoute"
        case sharedPicks = "CatalogReviewWireTests/recordedSharedPicksReplayThroughThePhoneClient"
        case updateRemovals = "CatalogReviewWireTests/recordedRemovalUpdatesReplayThroughThePhoneClient"
        case serviceWords = "CatalogReviewWireTests/recordedWordsForNewAccessComeOnlyWhenTheyAreAccepted"
    }

    struct Entry {
        let id: CaseID
        let classification: Classification
        let owner: Owner
    }

    // Two scenarios can have identical request bytes but different classes. Use
    // the recorded case name and file to distinguish them.
    static let entries: [Entry] = [
        encoder("phone-checked.json", [
            "phone-install", "phone-install-apply", "phone-update", "phone-update-apply",
            "phone-approve-here", "phone-approve-here-apply", "phone-approve-here-status", "phone-purged-review-status",
        ], owner: .checkedPhone),
        serverOnly("phone-checked.json", .checkedPhone, [
            "phone-install-legacy-apply-refused", "phone-update-legacy-apply-refused", "phone-approve-here-legacy-apply-refused",
            "phone-prepare-remove", "phone-apply-remove-refused", "phone-checked-refuses-remove", "phone-approve-here-replay",
            "phone-legacy-replay-refused", "phone-legacy-purged-review", "phone-checked-purged-review",
        ]),
        serverOnly("approve-here.json", .pairedApprovals, [
            "unpaired-prepare", "unpaired-apply", "phone-legacy-apply-refused", "apply-retry", "already-approved", "first-party", "not-selected",
        ]),
        encoder("approve-here.json", [
            "phone-prepare", "prepare-second-approved-root", "phone-apply", "remote-desktop-prepare", "remote-desktop-apply",
            "prepare-before-selection-change", "selection-changed-during-prompt", "phone-prepare-before-release-change",
            "phone-apply-after-release-change", "prepare-dependency-only", "apply-dependency-only",
            "other-computer-already-approved", "target-computer-still-needs-approval", "phone-prepare-on-target",
            "target-apply-reply-lost", "phone-check-lost-apply", "target-computer-now-approved",
        ], owner: .pairedApprovals),
        encoder("approve-here.json", ["second-root-after-shared-approval", "inventory-after-dependency-only-approval"]),
        encoder("agent-plugin-present-dependency.json", ["agent-plugin-present-dependency-prepare", "agent-plugin-present-dependency-get"]),
        encoder("agent-plugin-server.json", ["agent-plugin-server-prepare", "agent-plugin-server-get"]),
        encoder("agent-plugin-skills-only.json", ["agent-plugin-skills-only-prepare", "agent-plugin-skills-only-get"]),
        encoder("agent-plugin-third-party-dependency.json", ["agent-plugin-third-party-dependency-prepare", "agent-plugin-third-party-dependency-get"]),
        encoder("agent-plugin-third-party.json", ["agent-plugin-third-party-prepare", "agent-plugin-third-party-get"]),
        encoder("dependency-flow-update.json", ["prepare-flow-patch", "apply-flow-patch"]),
        encoder("compare.json", ["prepare-update", "compare"]),
        serverOnly("compare.json", .readRefusals, ["compare-not-in-review"]),
        encoder("cto-pair.json", [
            "prepare-cto", "get", "source-first-chunk", "source-last-chunk", "apply", "status", "installed-on-desktop",
        ]),
        serverOnly("cto-pair.json", .readRefusals, ["source-unknown"]),
        encoder("hire.json", ["app-reads-proposal-review"]),
        serverOnly("hire.json", .disallowedOperations, [
            "hire-prepare", "create-wrong-requester", "create-with-review",
            "hire-prepare-workspace", "create-workspace-head-with-review",
        ]),
        serverOnly("hire.json", .disallowedApplies, ["apply-proposal-review"]),
        serverOnly("hire-person.json", .relayedHires, [
            "prepare-person", "prepare-proposed", "omit-requester", "add-requester", "create-person",
            "prepare-person-with-picks", "decline-person-with-picks", "create-person-with-picks",
        ]),
        serverOnly("hire-person-workspace.json", .relayedHires, ["prepare-person-workspace", "create-person-workspace"]),
        // Agent Coordination prepares a hire. The phone can only read the review that makes.
        serverOnly("hire-github-skills.json", .gitHubSkills, ["fonso-hire-prepare", "person-hire-prepare"]),
        encoder("hire-github-skills.json", ["fonso-hire-review-get", "person-hire-review-get"], owner: .gitHubSkills),
        encoder("in-use.json", [
            "app-prepare-two-users", "phone-prepare-two-users",
            "app-prepare-clipped-users", "app-compare-clipped-users",
            "phone-prepare-clipped-users", "phone-compare-clipped-users",
        ]),
        serverOnly("old-client.json", .disallowedOperations, ["old-client-after-cutover"]),
        reviewBodies("incomplete.json", .incompleteReviews, [
            "prepare-capability-missing", "prepare-consumer-unavailable", "prepare-catalog-unavailable",
        ]),
        serverOnly("incomplete.json", .incompleteReviews, ["apply-capability-missing"]),
        encoder("outside-publisher.json", ["prepare"]),
        encoder("phone.json", [
            "phone-prepare-cto", "phone-get", "phone-source-first-chunk", "phone-source-last-chunk",
            "phone-apply-cto", "phone-status-by-key", "phone-installed",
            "phone-prepare-board-tidy-update", "phone-compare-board-tidy-update",
        ]),
        encoder("phone-key-provider.json", [
            "phone-prepare-plugin-api-key", "phone-get-plugin-api-key", "phone-prepare-flow-watch", "phone-get-flow-watch",
            "phone-prepare-persona-keyed-flows", "phone-get-persona-keyed-flows",
        ], owner: .keyProviderFrames),
        encoder("plain-skill.json", [
            "phone-prepare-skill", "phone-apply", "phone-status-by-review", "phone-status-unknown",
        ]),
        serverOnly("plain-skill.json", .disallowedApplies, ["phone-apply-again"]),
        encoder("plugin-connectorless.json", ["phone-connectorless-prepare", "phone-connectorless-apply"], owner: .pluginChoices),
        encoder("plugin-update-connector-added.json", [
            "phone-plugin-update-connector-added-prepare", "phone-plugin-update-connector-added-apply",
        ], owner: .connectorChanges),
        serverOnly("plugin-update-connector-added.json", .connectorChanges, ["phone-plugin-update-connector-added-plexus-card-status"]),
        encoder("plugin-update-replaces-mismatch.json", ["phone-plugin-update-replaces-mismatch-prepare"], owner: .connectorChanges),
        encoder("plugin-update-replaced-unreadable.json", ["phone-plugin-update-replaced-unreadable-prepare"], owner: .connectorChanges),
        serverOnly("plugin-connectorless.json", .pluginChoices, [
            "phone-connectorless-apply-empty-selections", "phone-connectorless-plexus-card-status",
        ]),
        encoder("plugin-picks-empty.json", ["phone-picks-empty-prepare", "phone-picks-empty-apply"], owner: .pluginChoices),
        serverOnly("plugin-picks-empty.json", .pluginChoices, [
            "phone-picks-empty-apply-empty-object", "phone-picks-empty-apply-omitted", "phone-picks-empty-plexus-card-status",
        ]),
        encoder("plugin-picks-packages.json", ["phone-three-new", "phone-two-updates", "phone-shared-and-single", "phone-three-new-split"].flatMap {
            ["\($0)-prepare", "\($0)-get", "\($0)-apply"]
        }, owner: .sharedPicks),
        encoder("plugin-picks-packages.json", ["phone-three-new", "phone-two-updates", "phone-shared-and-single"].map {
            "\($0)-get-without-accepts"
        }, owner: .sharedPicks),
        encoder("flow-growth-text.json", ["prepare-with-growth-text", "get-without-growth-text"], owner: .serviceWords),
        encoder("update-removed-and-github.json", ["phone-update-removes-package", "phone-update-removes-github-skill"], owner: .updateRemovals),
        reviewBodies("update-removed-and-github.json", .updateRemovals, ["phone-update-moves-github-skill"]),
        encoder("plugin-picks.json", [
            "published-linear-with-picks-prepare", "published-linear-with-picks-apply", "linear-with-picks-prepare", "linear-with-picks-apply",
        ], owner: .pluginChoices),
        serverOnly("plugin-picks.json", .pluginChoices, [
            "published-linear-with-picks-apply-invalid", "published-linear-with-picks-plexus-card-status",
            "linear-with-picks-plexus-card-status",
        ]),
        pluginAccess("install-scopes-google", status: true),
        pluginAccess("install-slack", status: true),
        pluginAccess("update-action-rows"),
        pluginAccess("update-action-rows-keeps-access"),
        pluginAccess("update-connector-dropped"),
        pluginAccess("update-keeps-access"),
        encoder("plugin-update-picks-note.json", [
            "phone-plugin-update-picks-note-prepare", "phone-plugin-update-picks-note-apply",
        ], owner: .picksNote),
        serverOnly("plugin-update-picks-note.json", .picksNoteStandIns, ["phone-plugin-update-picks-note-plexus-card-status"]),
        encoder("plugin-update-picks-preselected.json", ["one_of_three", "all_three", "not_accepted"].flatMap {
            ["phone-plugin-update-picks-preselected-\($0)-prepare", "phone-plugin-update-picks-preselected-\($0)-get"]
        }, owner: .preselectedPicks),
        serverOnly("plugin-update-picks-note-consumer.json", .picksNoteStandIns, ["phone-plugin-update-picks-note-plexus-check"]),
        pluginAccess("update-sign-in-added"),
        pluginAccess("update-sign-in-changed"),
        pluginAccess("update-tools-changed"),
        pluginAccess("update-url"),
        encoder("refusals.json", [
            "prepare-flow", "apply-changed", "status-changed", "apply-replaced",
            "prepare-wrong-script", "prepare-too-large", "prepare-old-flow-consumer",
            "prepare-first", "prepare-replacement", "prepare-replace-race", "prepare-replace-mismatch",
            "apply-replaced-first", "apply-expired",
        ]),
        serverOnly("refusals.json", .disallowedApplies, ["apply-changed-again", "request-key-conflict"]),
        serverOnly("refusals.json", .readRefusals, ["source-mismatch"]),
        // The local desktop records interlocked roots that update only together.
        // The phone can send each single update, which the server refuses, but
        // never the multi-package review or the desktop's plain apply for it.
        encoder("multi-update-direct.json", ["single-base", "single-chat", "single-code", "single-web"]),
        serverOnly("multi-update-direct.json", .disallowedOperations, ["prepare", "apply", "apply-replay"]),
        // The phone's request can read this review back, but it can't show one
        // decision about several packages, whoever prepared it.
        serverOnly("multi-update-flows.json", .disallowedOperations, ["prepare"]),
        encoder("multi-update-flows.json", ["get"], owner: .disallowedOperations),
        serverOnly("removal.json", .disallowedOperations, [
            "prepare-remove-retained-root", "apply-remove-retained-root",
            "prepare-remove-last-root", "apply-remove-last-root",
        ]),
        encoder("sections.json", [
            "app-plugin-reviewed-zero", "app-plugin-from-server", "app-plugin-update-url", "app-ability",
            "app-memory-pack", "app-install-with-picks", "app-apply-with-selections", "app-update-with-picks",
            "phone-plugin-reviewed-zero", "phone-plugin-from-server", "phone-plugin-update-url", "phone-ability",
            "phone-memory-pack", "phone-install-with-picks", "phone-apply-with-selections", "phone-update-with-picks",
        ]),
        encoder("states.json", [
            "phone-prepare", "replace-while-applying", "pending-apply-commits",
            "prepare-update", "replace-update", "compare-replaced", "compare-expired",
            "prepare-lost-reply", "apply-reply-lost", "status-after-lost-reply",
        ]),
        serverOnly("states.json", .readRefusals, ["source-replaced", "source-expired"]),
        serverOnly("states.json", .disallowedApplies, ["apply-incomplete", "retry-after-lost-reply"]),
        reviewBodies("states.json", .incompleteReviews, ["prepare-without-flow-consumer"]),
        encoder("subject-titles.json", ["titled", "untitled", "third-party-titled"]),
        googleSlackReviews(),
    ].flatMap { $0 }

    private static func googleSlackReviews() -> [Entry] {
        let scenarios = [
            "google-calendar-first-install", "google-chat-first-install", "google-docs-first-install",
            "google-drive-first-install", "google-gmail-first-install", "google-gmail-scope-update",
            "google-sheets-first-install", "google-slides-first-install", "google-tasks-first-install",
            "slack-first-install", "slack-scope-update",
        ]
        return scenarios.flatMap { scenario in
            ["app", "phone"].map { route in
                Entry(id: CaseID(file: "google-slack-\(scenario).json", name: "\(route)-\(scenario)"),
                      classification: .reviewBody, owner: .googleSlackReviews)
            }
        }
    }

    private static func pluginAccess(_ scenario: String, status: Bool = false) -> [Entry] {
        let file = "plugin-\(scenario).json"
        let prefix = "phone-plugin-\(scenario)-"
        let methods = status ? ["prepare", "apply", "status"] : ["prepare", "apply"]
        return encoder(file, methods.map { prefix + $0 }, owner: .pluginAccess)
            + serverOnly(file, .pluginAccess, [prefix + "plexus-card-status"])
    }

    // Desktop uses a different operation. Compare the shared parameters
    // without adding that operation to the phone's vocabulary.
    private static let desktopApplies: [String: Set<String>] = [
        "approve-here.json": ["remote-desktop-apply", "selection-changed-during-prompt", "apply-dependency-only"],
        "cto-pair.json": ["apply"],
        "dependency-flow-update.json": ["apply-flow-patch"],
        "plugin-picks.json": ["published-linear-with-picks-apply", "linear-with-picks-apply"],
        "refusals.json": ["apply-changed", "apply-replaced", "apply-replaced-first", "apply-expired"],
        "sections.json": ["app-apply-with-selections"],
        "states.json": ["apply-reply-lost"],
    ]

    private static func encoder(_ file: String, _ names: [String], owner: Owner = .requestBuilders) -> [Entry] {
        names.map {
            let desktop = desktopApplies[file]?.contains($0) == true
            return Entry(id: CaseID(file: file, name: $0), classification: desktop ? .desktopApplyParameters : .encoderReproducible, owner: owner)
        }
    }

    private static func serverOnly(_ file: String, _ owner: Owner, _ names: [String]) -> [Entry] {
        names.map { Entry(id: CaseID(file: file, name: $0), classification: .serverOnly, owner: owner) }
    }

    private static func reviewBodies(_ file: String, _ owner: Owner, _ names: [String]) -> [Entry] {
        names.map { Entry(id: CaseID(file: file, name: $0), classification: .reviewBody, owner: owner) }
    }
}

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
            manifestDigest: "9d8a71b1141315895372e4936afb3d4237d9b00814ef7396aac3878965f42c0c",
            listedCount: 62)
        try checkPublishedFolder(
            Inventory.flowViewDirectory,
            manifestDigest: "ab177f403c1c39164cdc0acab1768a0fc44d8e90cb15637a0ee1b05f37a6915f",
            listedCount: 9)
    }

    @Test func everyRecordedReviewCaseHasOneClassificationAndOwner() throws {
        let reviewFiles = try FileManager.default.contentsOfDirectory(
            at: Inventory.reviewDirectory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }
        try #require(reviewFiles.count == 61)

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
        try #require(recorded.count == 288)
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
            .gitHubSkills: 4, .sharedPicks: 15, .updateRemovals: 3, .serviceWords: 2,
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
