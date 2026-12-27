import Foundation
import Testing
@testable import Alfonso

struct CatalogListTests {
    @Test func unionKeepsPublicLatestSeparateAndDoesNotCountAPersonTwice() throws {
        let name = "@example/flow-Literal"
        var shared = catalogRow(kind: "flow", name: name)
        shared["latest_version"] = "3"
        let browse = try catalogBrowseResult([shared, catalogRow(kind: "plugin", name: "@example/public-only")])
        let first = try catalogInstalledSnapshot([
            catalogLocalRow(kind: "flow", name: name, version: "1", projects: ["p1"], pinned: false, here: "active"),
            catalogLocalRow(kind: "flow", name: name, version: "2", projects: ["p1"], pinned: true, here: "waiting"),
            catalogLocalRow(kind: "ability", name: "@local/computer-only", version: "4"),
        ])
        let second = try catalogInstalledSnapshot([
            catalogLocalRow(kind: "flow", name: name, version: "1", projects: ["p1"], pinned: true, here: "active"),
        ])
        let content = CatalogListContent(browse: browse, snapshots: ["one": first, "two": second], computerKeys: ["one", "two"])
        #expect(content.packages.map(\.id.name) == [name, "@example/public-only", "@local/computer-only"])
        let row = try #require(content.packages.first)
        #expect(row.listing?.latestVersion == "3")
        #expect(row.installations.map { $0.versions.map(\.version) } == [["1", "2"], ["1"]])
        #expect(row.useLine(names: .init()) == "Used by 1 project")
        #expect(row.installations.map { $0.versions.filter { $0.pinned == true }.map(\.version) } == [["2"], ["1"]])
    }

    @Test func exactKindAndExactWireSpellingFormSeparateRows() throws {
        let composed = "@x/skill-\u{E9}", decomposed = "@x/skill-e\u{301}"
        let browse = try catalogBrowseResult([
            catalogRow(kind: "skill", name: composed), catalogRow(kind: "flow", name: composed),
        ])
        let local = try catalogInstalledSnapshot([
            catalogLocalRow(kind: "skill", name: composed, version: "1"),
            catalogLocalRow(kind: "skill", name: decomposed, version: "1"),
        ])
        let content = CatalogListContent(browse: browse, snapshots: ["one": local], computerKeys: ["one"])
        #expect(content.packages.map(\.id.kind) == ["skill", "flow", "skill"])
        #expect(content.packages.map { Data($0.id.name.utf8) } == [Data(composed.utf8), Data(composed.utf8), Data(decomposed.utf8)])
        #expect(content.packages.map { $0.versions.count } == [1, 0, 1])
    }

    @Test func computerOnlyRowsRemainSearchableWithEmptyFailedOrPartialBrowse() throws {
        let local = try catalogInstalledSnapshot([catalogLocalRow(kind: "ability", name: "@local/ability-Mail%_!", version: "1")])
        let empty = try catalogBrowseResult([])
        let failed = try catalogBrowseResult([], state: .failed)
        let stale = try catalogBrowseResult([], state: .failed, stale: true)
        let partial = try catalogBrowseResult([], state: .incomplete)
        let contents = [empty, failed, stale, partial].map {
            CatalogListContent(browse: $0, snapshots: ["one": local], computerKeys: ["one"])
        }
        #expect(contents.map(\.browseStatus) == [.complete, .failed, .stale, .partial])
        #expect(contents.map(\.canShowEmpty) == [true, false, false, false])
        for content in contents {
            let rows = content.visiblePackages(filter: .abilities, query: "MAIL%_!")
            #expect(rows.map(\.displayTitle) == ["@local/ability-Mail%_!"])
            #expect(rows.first?.listing == nil)
        }
    }

    @Test func browseAndInstalledNamesFindTheSamePackageWithoutRenamingOldVersions() throws {
        let name = "@example/flow-Literal"
        let browse = try catalogBrowseResult([catalogRow(kind: "flow", name: name, title: "Today")])
        var old = catalogLocalRow(kind: "flow", name: name, version: "1")
        old["title"] = "Yesterday"
        let first = try catalogInstalledSnapshot([old])
        let second = try catalogInstalledSnapshot([catalogLocalRow(kind: "flow", name: name, version: "2")])
        let both = ["one": first, "two": second]
        let content = CatalogListContent(browse: browse, snapshots: both, computerKeys: ["one", "two"])
        #expect(content.packages.map(\.displayTitle) == ["Today · @example"])
        for query in ["TODAY", "Yesterday", name] {
            let rows = content.visiblePackages(filter: .flows, query: query)
            #expect(rows.map(\.id.name) == [name])
            #expect(rows.first?.versions.map(\.displayTitle) == ["Yesterday · @example", name])
        }
        let installed = CatalogListContent(browse: nil, snapshots: both, computerKeys: ["one"])
        #expect(installed.packages.map(\.displayTitle) == ["Yesterday · @example"])
        let mixed = CatalogListContent(browse: nil, snapshots: both, computerKeys: ["one", "two"])
        #expect(mixed.packages.map(\.displayTitle) == [name])
    }

    @Test func sevenFiltersIncludeAllMemoryRolesAndOnlyAllGoodOrUnknownKinds() throws {
        let roles = ["base", "agent", "project", nil]
        var rows = ["flow", "persona", "skill", "ability", "plugin", "role", "future"].map { catalogRow(kind: $0, name: "@x/\($0)") }
        for (index, role) in roles.enumerated() {
            var row = catalogRow(kind: "memory-profile", name: "@x/memory-\(index)")
            if let role { row["memory"] = ["role": role] }
            rows.append(row)
        }
        let content = CatalogListContent(browse: try catalogBrowseResult(rows), snapshots: [:], computerKeys: [])
        #expect(CatalogFilter.allCases.map(\.title) == ["All", "Plugins", "Skills", "Automations", "Personas", "Memory packs", "Abilities"])
        #expect(CatalogFilter.allCases.map { content.visiblePackages(filter: $0, query: "").map(\.id.kind) } == [
            ["flow", "persona", "skill", "ability", "plugin", "role", "future"] + Array(repeating: "memory-profile", count: 4),
            ["plugin"], ["skill"], ["flow"], ["persona"], Array(repeating: "memory-profile", count: 4), ["ability"],
        ])
        #expect(content.visiblePackages(filter: .memoryPacks, query: "").map { $0.listing?.memory?.role } == roles)
    }

    @Test func incompleteEvidenceDoesNotClaimAbsenceButKeepsKnownUses() throws {
        let snapshot = try catalogInstalledSnapshot([
            catalogLocalRow(kind: "flow", name: "@x/unused", version: "1"),
            catalogLocalRow(kind: "persona", name: "@x/used", version: "1", agents: ["a", "b"], projects: ["p"]),
        ])
        let browse = try catalogBrowseResult([])
        let current = CatalogListContent(browse: browse, snapshots: ["one": snapshot], computerKeys: ["one"])
        let partial = CatalogListContent(browse: browse, snapshots: ["one": snapshot], computerKeys: ["one", "unreachable"])
        let earlier = CatalogInstalledSnapshot(answer: snapshot.answer, freshness: .stale)
        let stale = CatalogListContent(browse: browse, snapshots: ["one": earlier], computerKeys: ["one"])
        #expect(!current.computerResultsPartial && current.canShowEmpty)
        #expect(partial.computerResultsPartial && !partial.canShowEmpty)
        #expect(stale.computerResultsStale && !stale.canShowEmpty)
        #expect(current.packages.first?.useLine(names: .init()) == "Installed · Not in use")
        #expect(partial.packages.first?.useLine(names: .init()) == "Use unknown")
        #expect(stale.packages.first?.useLine(names: .init()) == "Use unknown")
        #expect(stale.packages.last?.useLine(names: .init()) == "Used by 2 Fonsos and 1 project")
    }
}

func catalogBrowseResult(_ rows: [[String: Any]], state: CatalogBrowseWalkState = .complete,
                         stale: Bool = false) throws -> CatalogBrowseResult {
    let packages = try CatalogBrowseDecoder.decode(catalogPage(rows: rows)).packages
    return .init(packages: packages, state: state, isStale: stale)
}

func catalogInstalledSnapshot(_ rows: [[String: Any]]) throws -> CatalogInstalledSnapshot {
    .init(answer: try CatalogInstalledAnswer.decode(catalogData(["packages": rows])), freshness: .current)
}

func catalogLocalRow(kind: String, name: String, version: String, agents: [String] = [], projects: [String] = [],
                     computers: [String] = [], pinned: Bool? = nil, here: String? = nil) -> [String: Any] {
    var row: [String: Any] = ["kind": kind, "name": name, "version": version,
                              "usedBy": ["agents": agents, "projects": projects, "computer": computers]]
    if let pinned { row["pinned"] = pinned }
    if let here { row["here"] = here }
    return row
}
