import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

struct CatalogProjectChoiceTests {
    @Test func recordedInstalledProfilesAndPackUseTheExactHeldVersion() async throws {
        let installedRecord = try #require(CatalogComputerSamples.records("catalog-installed-v1.11", "memory-profiles")
            .first { $0["audience"] as? String == "phone" })
        let packRecord = try #require(CatalogComputerSamples.records("memory-pack-v1.6", "cutover")
            .first { $0["op"] as? String == FedOperation.projectGetPack.rawValue })
        let reader = CatalogComputerReader(management: ChoiceReadProbe(replies: [
            .catalogInstalled: try recordedReply(installedRecord), .projectGetPack: try recordedReply(packRecord),
        ]))
        let current = try await reader.projectPack("pj-legacy-memory")
        #expect(current.local == false)
        let choices = CatalogProjectChoices(current: current, domain: "@example/software", kinds: [],
                                           sameComputerInstalled: .init(answer: try await reader.installed(), freshness: .current))
        let checked = try explicit(choices)
        #expect(checked.name == "@example/project-memory")
        #expect(checked.version == "1.0.0")
        #expect(checked.displayTitle == "@example/project-memory")
        #expect(!checked.isCertified)
        #expect(choices.selectable.map(\.name) == ["@example/memory"])
        #expect(choices.selectable.map(\.version) == ["1.0.0"])
        #expect(choices.selectable.map(\.isCertified) == [false])
    }

    @Test func recordedDefaultMakesANamedChoiceWithoutResolvingFollowDefault() async throws {
        let reader = CatalogComputerReader(management: ChoiceReadProbe(replies: [
            .projectKinds: try CatalogComputerSamples.projectReply("with-display-text", method: .projectKinds),
            .projectGetDomain: try CatalogComputerSamples.projectReply("show-set", method: .projectGetDomain),
        ]))
        let domain = try await reader.projectDomain("served-project")
        let kinds = try await reader.projectKinds()
        #expect(kinds.map(\.title) == [nil, "Software engineering"])
        #expect(kinds.map(\.defaultPackName) == ["@cortexkit/memory-research", "@cortexkit/memory-swe"])
        let rows = [row("@example/memory-swe", serves: [], title: "Software engineering"),
                    row("@cortexkit/MEMORY-SWE", serves: []), row("@cortexkit/memory-swe-extra", serves: []),
                    row("@cortexkit/memory-research", serves: []), row("@cortexkit/memory-swe", serves: [], title: "Installed title")]
        let choices = CatalogProjectChoices(current: try unset(), domain: domain, kinds: kinds,
                                           sameComputerInstalled: try installed(rows))
        #expect(followsDefault(choices))
        #expect(choices.selectable.map(\.name) == ["@cortexkit/memory-swe"])
        #expect(choices.selectable.map(\.displayTitle) == ["Installed title"])

        let unavailable = CatalogProjectChoices(current: try unset(), domain: domain, kinds: kinds,
                                               sameComputerInstalled: try installed([]))
        #expect(followsDefault(unavailable))
        #expect(unavailable.selectable.isEmpty)
    }

    @Test func onlyOneExactReadableKindEntryCanNameAnInstalledDefault() throws {
        let domain = "@example/café"
        let name = "@example/mémory"
        let exact: [String: Any] = ["domain": domain, "defaultPack": ["name": name, "future": true]]
        let malformed: [String: Any] = ["domain": domain, "title": "Still readable", "defaultPack": ["name": 42]]
        let malformedKinds = try kinds([malformed])
        #expect(malformedKinds.map(\.title) == ["Still readable"])
        let current = try unset()
        let snapshot = try installed([row(name, serves: []), row("@example/serves", serves: [domain])])
        for entries in [[], [exact, exact], [exact, malformed], [malformed],
                        [["domain": "@example/cafe\u{301}", "defaultPack": ["name": name]]]] {
            let choices = CatalogProjectChoices(current: current, domain: domain, kinds: try kinds(entries),
                                               sameComputerInstalled: snapshot)
            #expect(choices.selectable.map(\.name) == ["@example/serves"])
        }

        let entries = try kinds([exact])
        let invalidProfiles: [[String: Any]?] = [nil, ["role": "agent"], ["role": "base"], ["role": "Project"],
                                                 ["serves": [domain]], ["role": "project", "serves": [domain, false]],
                                                 ["role": "project", "serves": [""]]]
        for profile in invalidProfiles {
            var candidate = row(name)
            candidate["memoryProfile"] = profile
            let choices = CatalogProjectChoices(current: current, domain: domain, kinds: entries,
                                               sameComputerInstalled: try installed([candidate]))
            #expect(choices.selectable.isEmpty)
        }
        let noServes = CatalogProjectChoices(current: current, domain: domain, kinds: entries,
                                            sameComputerInstalled: try installed([row(name), row("@example/me\u{301}mory")]))
        #expect(noServes.selectable.map(\.name) == [name])
    }

    @Test func matchingUsesExactDomainAndPackageBytesInStableOrder() throws {
        let domain = "@example/café"
        let current = try pack(["state": "set", "pack": ["name": "@example/café", "version": "1"]])
        let rows = [row("@example/suffix", serves: [domain + "-swe"]), row("@example/slug", serves: ["café"]),
                    row("@example/folded", serves: ["@example/Café"]), row("@example/normalized", serves: ["@example/cafe\u{301}"]),
                    row("@example/café", version: "2", serves: [domain]), row("@example/Z", serves: [domain], title: "zzz"),
                    row("@example/cafe\u{301}", version: "3", serves: [domain], title: "aaa")]
        for order in [rows, Array(rows.reversed())] {
            let choices = CatalogProjectChoices(current: current, domain: domain, kinds: [],
                                               sameComputerInstalled: try installed(order))
            #expect(choices.selectable.map { Data($0.name.utf8) } == [Data("@example/Z".utf8), Data("@example/cafe\u{301}".utf8)])
            #expect(choices.selectable.map(\.version) == ["1", "3"])
            #expect(choices.selectable.map(\.displayTitle) == ["zzz · @example", "aaa · @example"])
        }
    }

    @Test func onlyTheSoleExplicitPinCanSupplyEligibilityAndSeal() throws {
        let domain = "@example/software"
        let rows = [row("@example/good", serves: [domain]), row("@example/good", version: "2", pin: false, serves: [domain], certified: true),
                    row("@example/no-pin", pin: false, serves: [domain]),
                    row("@example/unknown", serves: [domain]), row("@example/unknown", version: "2", pin: 1),
                    row("@example/conflict", serves: [domain]), row("@example/conflict", version: "2"),
                    row("@example/wrong-version"), row("@example/wrong-version", version: "2", pin: false, serves: [domain]),
                    row("@example/wrong-kind", kind: "persona", serves: [domain])]
        let choices = CatalogProjectChoices(current: try unset(), domain: domain, kinds: [], sameComputerInstalled: try installed(rows))
        #expect(choices.selectable.map(\.name) == ["@example/good"])
        #expect(choices.selectable.map(\.version) == ["1"])
        #expect(choices.selectable.map(\.isCertified) == [false])
    }

    @Test func aBlockedOrIncompatibleAssignmentStaysCheckedWithOnlyItsOwnDecoration() throws {
        let domain = "@example/software"
        let name = "@example/assigned"
        let current = try pack(["state": "set", "pack": ["name": name, "version": "1"], "local": true,
                                "status": ["state": "revoked", "blocked": true]])
        #expect(current.status?.blocked == true)
        let rows = [row(name, version: "2", serves: [domain], title: "Different version", certified: true),
                    row(name, kind: "persona", title: "Different kind", certified: true),
                    row("@example/alternative", serves: [domain])]
        for hasExact in [false, true] {
            let snapshot = try installed(rows + (hasExact ? [row(name, pin: false, serves: [], title: "Own title", certified: true)] : []))
            let choices = CatalogProjectChoices(current: current, domain: domain, kinds: [], sameComputerInstalled: snapshot)
            let checked = try explicit(choices)
            #expect(checked.name == name)
            #expect(checked.version == "1")
            #expect(checked.displayTitle == (hasExact ? "Own title · @example" : name))
            #expect(checked.isCertified == hasExact)
            #expect(choices.selectable.map(\.name) == ["@example/alternative"])
        }
    }

    @Test func missingDomainOrIncompleteOrStaleInventoryLeavesOnlyTheAssignment() throws {
        let domain = "@example/software"
        let current = try pack(["state": "set", "pack": ["name": "@example/assigned", "version": "1"]])
        let good = row("@example/good", serves: [domain])
        let unrelated = row("@example/unrelated", kind: "persona")
        let fresh = try installed([good])
        let stale = CatalogInstalledSnapshot(answer: fresh.answer, freshness: .stale)
        let partial = try installed([good, ["kind": "persona", "name": "@example/incomplete"]])
        let duplicated = try installed([good, unrelated, unrelated])
        let unidentified = try installed([good, ["version": "2"]])
        let reads: [(String?, CatalogInstalledSnapshot?)] = [(nil, fresh), (" ", fresh), (domain, nil), (domain, stale),
                                                              (domain, partial), (domain, duplicated), (domain, unidentified)]
        for (readDomain, snapshot) in reads {
            let choices = CatalogProjectChoices(current: current, domain: readDomain, kinds: [], sameComputerInstalled: snapshot)
            let checked = try explicit(choices)
            #expect(checked.name == "@example/assigned")
            #expect(checked.version == "1")
            #expect(choices.selectable.isEmpty)
        }
    }

    @Test func anUnreadableAssignmentDoesNotBecomeFollowDefaultOrEnablePicks() throws {
        let domain = "@example/software"
        let nameOnly = try pack(["state": "set", "pack": ["name": "@example/assigned"]])
        let contradictory = try pack(["state": "unset", "pack": ["name": "@example/assigned", "version": "1"]])
        let snapshot = try installed([row("@example/good", serves: [domain])])
        for current in [nil, contradictory, nameOnly] {
            let choices = CatalogProjectChoices(current: current, domain: domain, kinds: [], sameComputerInstalled: snapshot)
            #expect(!followsDefault(choices))
            #expect(choices.selectable.isEmpty)
        }
        let named = CatalogProjectChoices(current: nameOnly, domain: domain, kinds: [], sameComputerInstalled: snapshot)
        let checked = try explicit(named)
        #expect(checked.name == "@example/assigned")
        #expect(checked.version == nil)
    }

    private func explicit(_ choices: CatalogProjectChoices) throws -> CatalogProjectChoices.Explicit {
        guard case .explicit(let row) = try #require(choices.checked) else { throw ChoiceFailure.notExplicit }
        return row
    }

    private func followsDefault(_ choices: CatalogProjectChoices) -> Bool {
        if case .followsDefault? = choices.checked { return true }
        return false
    }

    private func recordedReply(_ record: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: try #require(record["reply"]))
    }

    private func pack(_ fields: [String: Any]) throws -> ConfigurationWire.ProjectPack {
        try ConfigurationClient.decode(JSONSerialization.data(withJSONObject: fields))
    }

    private func unset() throws -> ConfigurationWire.ProjectPack { try pack(["state": "unset"]) }

    private func kinds(_ rows: [[String: Any]]) throws -> [CatalogComputerWire.ProjectKinds.Kind] {
        try JSONDecoder().decode(CatalogComputerWire.ProjectKinds.self, from: JSONSerialization.data(withJSONObject: ["kinds": rows])).kinds
    }

    private func installed(_ rows: [[String: Any]]) throws -> CatalogInstalledSnapshot {
        let answer = try CatalogInstalledAnswer.decode(JSONSerialization.data(withJSONObject: ["packages": rows]))
        return .init(answer: answer, freshness: .current)
    }

    private func row(_ name: String, version: String = "1", pin: Any = true, kind: String = "memory-profile",
                     serves: [String]? = nil, title: String? = nil, certified: Bool = false) -> [String: Any] {
        var profile: [String: Any] = ["role": "project", "future": true]
        profile["serves"] = serves
        var row: [String: Any] = ["name": name, "version": version, "kind": kind, "pinned": pin, "memoryProfile": profile,
                                  "publisher": ["scope": "@example", "firstParty": certified]]
        row["title"] = title
        return row
    }
}

private struct ChoiceReadProbe: ManagementClient {
    let replies: [FedOperation: Data]

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        let operation = try #require(FedOperation(rawValue: method))
        let reply = try #require(replies[operation])
        return try FedManagementClient.decodeReply(body: reply, method: method)
    }
}

private enum ChoiceFailure: Error { case notExplicit }
