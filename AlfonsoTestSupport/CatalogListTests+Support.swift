import Foundation
import Testing
@testable import Alfonso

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
