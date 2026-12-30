import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

struct CatalogPackagePageTests {
    @Test func eligibilityAndManualReasonsAreNotPromisesToInstall() {
        typealias Policy = CatalogInstalledVersion.UpdatePolicy
        #expect(Policy.unclassified.explanation == nil)
        #expect(Policy.eligible.explanation == "Eligible for automatic updates")
        let reasons = ["major": "Major version change", "publisher": "Publisher approval required",
                       "asks": "Review access", "picks": "Choices required", "needs": "New connection required",
                       "removes": "Removes a package", "tried": "Already tried", "review_incomplete": "Review incomplete",
                       "future": "Needs a person", "too_new": "Needs a person"]
        for (code, line) in reasons {
            #expect(Policy.manual(reason: code, afterMs: nil).explanation == line)
        }
        for invalid in [0, -1, Int.max] {
            #expect(Policy.manual(reason: "too_new", afterMs: invalid).explanation == "Needs a person")
        }
        let date = Date(timeIntervalSince1970: 1_792_054_800)
        #expect(Policy.manual(reason: "too_new", afterMs: 1_792_054_800_000).explanation ==
                "Can update automatically after \(date.formatted(date: .abbreviated, time: .shortened))")
    }

    @Test func anAutomaticUpdateIsNotApprovalOnThisComputer() throws {
        let name = "@example/helper"
        var selected = catalogLocalRow(kind: "plugin", name: name, version: "1.1.0", pinned: true, here: "waiting")
        selected["approvalHere"] = "needed"
        selected["updatedAutomatically"] = ["atMs": 1_792_886_400_000, "computer": String(repeating: "a", count: 32), "version": "1.1.0"]
        var previous = catalogLocalRow(kind: "plugin", name: name, version: "1.0.0", pinned: false, here: "active")
        previous["update"] = ["version": "1.1.0", "manualReason": "asks"]
        let payload: [String: Any] = ["packages": [previous, selected], "updates": ["checkedAtMs": 30, "complete": true]]
        let answer = try CatalogInstalledAnswer.decode(JSONSerialization.data(withJSONObject: payload))
        let snapshot = CatalogInstalledSnapshot(answer: answer, freshness: .current)
        let installation = CatalogPackageRow.Installation(computerKey: "studio", snapshot: snapshot, versions: answer.versions)
        try #require(answer.versions.count == 2)
        let details = answer.versions.map { CatalogVersionContent(version: $0, installation: installation, names: .init()) }
        #expect(details[0].automaticHistory == nil)
        #expect(details[0].updateLine == nil)
        #expect(details[1].readiness == .needsApproval)
        #expect(details[1].approvalID == answer.versions[1].id)
        let date = Date(timeIntervalSince1970: 1_792_886_400)
        #expect(details[1].automaticHistory == "Updated automatically on \(date.formatted(date: .abbreviated, time: .omitted))")
        #expect(installation.offeredVersion == nil)
    }

    @Test func staleOffersAreNotCurrentAndUnclassifiedOffersHaveNoInventedReason() throws {
        var row = catalogLocalRow(kind: "plugin", name: "@example/helper", version: "1.0.0", pinned: true, here: "active")
        row["update"] = ["version": "1.1.0"]
        let payload: [String: Any] = ["packages": [row], "updates": ["checkedAtMs": 30, "complete": false]]
        let answer = try CatalogInstalledAnswer.decode(JSONSerialization.data(withJSONObject: payload))
        let version = try #require(answer.versions.first)
        for freshness in [CatalogInstalledSnapshot.Freshness.current, .stale, .awaitingRead] {
            let snapshot = CatalogInstalledSnapshot(answer: answer, freshness: freshness)
            let installation = CatalogPackageRow.Installation(computerKey: "studio", snapshot: snapshot, versions: answer.versions)
            let details = CatalogVersionContent(version: version, installation: installation, names: .init())
            #expect(details.updateLine == (freshness == .current ? "Update available · 1.1.0" : nil))
            #expect(details.updateReason == nil)
        }
    }

    @Test func abilityMetadataAndTheOutsidePublisherWarningFollowThePublicListing() throws {
        let fixture = try CatalogFixtures.object("catalog-browse-category-v1", "browse-ability.json")
        let rows = try CatalogBrowseDecoder.decode(CatalogFixtures.body(fixture, key: "filtered")).packages
        try #require(rows.count == 2)
        let versions = rows.map {
            CatalogPublishedContent(listing: $0, id: .init(kind: $0.kind, name: $0.name))
        }
        #expect(versions[0].facts.contains(.init("Works on", "macOS, Linux, Windows")))
        #expect(versions[0].facts.contains { $0.label == "Latest version" && $0.value.contains(", published ") && $0.value.contains("8") && !$0.value.contains("T09") })
        #expect(versions[0].toolFacts == [.init("Read tools", "2"), .init("Action tools", "1")])
        #expect(versions[0].publisherWarning == nil)
        #expect(rows[1].ability?.namespace == nil)
        #expect(versions[1].facts.contains(.init("Works on", "macOS")))
        #expect(versions[1].toolFacts == [.init("Read tools", "0"), .init("Action tools", "0")])
        #expect(versions[1].publisherWarning == "Not from CortexKit. @example-lab published this package and wrote what it says about itself. CortexKit hasn't reviewed it.")
        #expect(CatalogFact.platforms(["linux", "future-os", "windows"]) == "Linux, Other, Windows")
    }

    @Test func pluginToolsShowCountsServerNoteOrNoSection() throws {
        let fixture = try CatalogFixtures.object("catalog-browse-category-v1", "browse-plugin-tools.json")
        let rows = try CatalogBrowseDecoder.decode(CatalogFixtures.body(fixture, key: "filtered")).packages
        let versions = rows.map { CatalogPublishedContent(listing: $0, id: .init(kind: $0.kind, name: $0.name)) }
        #expect(versions.map(\.toolFacts) == [[.init("Reads", "2"), .init("Changes", "0")], [], []])
        #expect(versions.map(\.toolNote) == [nil, "Actions are listed when you connect.", nil])
    }

    @Test func frozenNamesakesRemainDistinctAndCertificationStaysWithOneInstalledVersionAndComputer() throws {
        let mixed = try recordedSnapshot("mixed")
        let certified = try recordedSnapshot("r4")
        let newer = try catalogInstalledSnapshot([catalogLocalRow(kind: "flow", name: "@cortexkit/flow", version: "2.0.0")])
        let browse = try catalogBrowseResult([catalogRow(kind: "flow", name: "@cortexkit/flow", firstParty: true)])
        let allComputers = CatalogListContent(browse: browse, snapshots: ["mixed": mixed, "certified": certified, "newer": newer],
                                              computerKeys: ["mixed", "certified", "newer"])
        let flow = try #require(allComputers.packages.first { $0.id.kind == "flow" })
        let fleet = ["agent_0000000000000002", "agent_0000000000000003"].map { id in
            AgentFleetRow(identity: .init(agentId: id, displayName: "Same name", tag: "tag", labels: [], role: "agent",
                                          avatar: nil, project: nil, workspace: nil), core: nil)
        }
        let names = CatalogUseNames(fleet: fleet, computers: [:], machineIDs: [:])
        #expect(flow.useLine(names: names) == "Used by 2 Fonsos")
        #expect(flow.uses.people(names: names).map(\.label) == ["Same name", "Same name"])
        #expect(flow.uses.people(names: names).map(\.id) == fleet.map(\.agentId))
        for (installation, seal) in zip(flow.installations, [false, true, false]) {
            let version = try #require(installation.versions.first)
            let detail = CatalogVersionContent(version: version, installation: installation, names: names)
            #expect(detail.version.isCertified == seal)
            #expect(detail.readiness == .unknown)
            #expect(detail.selectionLine == "Selection not reported")
            #expect(detail.readiness.removalLabel == nil)
        }
        #expect(flow.installations.filter { $0.versions.contains(where: \.isCertified) }.map(\.computerKey) == ["certified"])
        #expect(flow.installations.flatMap(\.versions).filter(\.isCertified).map(\.version) == ["1.0.0"])
        #expect(mixed.versions.first?.publisherScope == "@cortexkit")
        #expect(mixed.versions.first?.isCertified == false)
        #expect(certified.versions.filter(\.isCertified).map(\.kind) == ["flow"])
    }

    @Test func waitingVersionKeepsItsOwnUseWithoutLookingReady() throws {
        let name = "@x/flow"
        var waiting = catalogLocalRow(kind: "flow", name: name, version: "2", projects: ["p2"], pinned: true, here: "waiting")
        waiting["waitingFor"] = ["automations", "basal", "future-identifier", "secret-identifier"]
        let snapshot = try catalogInstalledSnapshot([
            catalogLocalRow(kind: "flow", name: name, version: "1", projects: ["p1"], pinned: false, here: "active"), waiting,
        ])
        let row = try #require(CatalogListContent(browse: nil, snapshots: ["one": snapshot], computerKeys: ["one"]).packages.first)
        let installation = try #require(row.installations.first)
        let names = CatalogUseNames(projects: ["p1": "First project"])
        let details = installation.versions.map { CatalogVersionContent(version: $0, installation: installation, names: names) }
        #expect(row.useLine(names: names) == "Used by 2 projects")
        #expect(details.map { $0.people.map(\.label) } == [["First project"], ["A project"]])
        #expect(details.map(\.readiness) == [.ready(removalPending: false), .waiting(services: ["Automations", "another service"])])
        #expect(details.map(\.selectionLine) == ["Selected: 2", "Selected"])
    }

    @Test func personalUseRequiresAUniqueNamedPairedMatch() throws {
        let snapshot = try recordedSnapshot("mixed")
        let base = try #require(CatalogListContent(browse: nil, snapshots: ["one": snapshot], computerKeys: ["one"])
            .packages.first { $0.id.name == "@example/base" })
        let machine = "a0a0a0a0a0a0a0a0a0a0a0a0a0a0a0a0"
        #expect(base.useLine(names: .init(computers: ["one": "Studio"], machineIDs: ["one": machine, "unpaired": machine]))
            == "Personal use on Studio")
        #expect(base.useLine(names: .init(computers: ["one": "Studio", "two": "Spare"], machineIDs: ["one": machine, "two": machine]))
            == "Personal use on a computer")
        #expect(base.useLine(names: .init(computers: ["one": "Studio"])) == "Personal use on a computer")
        #expect(base.useLine(names: .init(computers: ["one": ""], machineIDs: ["one": machine])) == "Personal use on a computer")
        #expect(base.uses.countLine == nil)
    }

    @Test func directoryOnlyPresentsCategoryPlatformsAndSignInFacts() {
        let values = ["oauth", "none", "future", nil].map {
            CatalogDirectoryEntry(id: "hidden", category: "documents", name: "Example", plugin: "never a package claim",
                                  platforms: ["linux"], authMethod: $0)
        }
        #expect(values.map(\.signIn) == ["Browser", "None", "Not reported", "Not reported"])
        #expect(values.first?.facts == [.init("Category", "documents"), .init("Works on", "Linux"), .init("Sign-in", "Browser")])
    }

    private func recordedSnapshot(_ file: String) throws -> CatalogInstalledSnapshot {
        let sample = try #require(CatalogComputerSamples.installed(file).first)
        let body = try FedManagementClient.decodeReply(body: sample, method: FedOperation.catalogInstalled.rawValue)
        return .init(answer: try CatalogInstalledAnswer.decode(body), freshness: .current)
    }
}
