import Foundation

typealias CatalogPackageID = CatalogInstalledVersion.PackageID

extension CatalogFilter {
    var title: String {
        switch self {
        case .all: "All"
        case .plugins: "Plugins"
        case .skills: "Skills"
        case .flows: "Flows"
        case .personas: "Personas"
        case .memoryPacks: "Memory packs"
        case .abilities: "Abilities"
        }
    }
}

extension CatalogPackageID {
    var scope: String? {
        guard name.hasPrefix("@"), let slash = name.firstIndex(of: "/"), slash > name.startIndex else { return nil }
        return String(name[..<slash])
    }

    var kindLabel: String {
        switch kind {
        case "plugin": "Plugin"
        case "skill": "Skill"
        case "flow": "Flow"
        case "persona": "Persona"
        case "memory-profile": "Memory pack"
        case "ability": "Ability"
        default: "Package"
        }
    }

    var symbol: String {
        switch kind {
        case "plugin": "puzzlepiece.extension"
        case "skill": "book"
        case "flow": "flowchart"
        case "persona": "person"
        case "memory-profile": "brain"
        case "ability": "cursorarrow.rays"
        default: "shippingbox"
        }
    }
}

struct CatalogPackageRow: Identifiable {
    struct Installation {
        let computerKey: String
        let snapshot: CatalogInstalledSnapshot
        let versions: [CatalogInstalledVersion]
    }

    let id: CatalogPackageID
    var listing: CatalogPublicPackage?
    var installations: [Installation] = []
    var computerEvidenceComplete = true

    var versions: [CatalogInstalledVersion] { installations.flatMap(\.versions) }
    var logoHash: CatalogLogoHash? { listing?.logoHash }
    var displayTitle: String {
        if let listing { return listing.displayTitle }
        // Different computers can have releases with different titles. In that case
        // keep the common label exact and show each title with its own version.
        let names = Set(versions.map(\.displayTitle))
        return names.count == 1 ? names.first ?? id.name : id.name
    }
    var uses: CatalogUses { CatalogUses(versions: versions) }
    var listPublisher: String? {
        if listing != nil { return id.scope }
        let scopes = Set(versions.compactMap(\.publisherScope))
        return scopes.count == 1 ? scopes.first : nil
    }

    func useLine(names: CatalogUseNames) -> String? {
        let uses = uses
        if let counts = uses.countLine { return counts }
        let personal = uses.people(names: names).filter { $0.kind == .computer }
        if !personal.isEmpty { return personal.map(\.label).joined(separator: " · ") }
        if !computerEvidenceComplete || !uses.isComplete { return "Use unknown" }
        return versions.isEmpty ? nil : "Installed · Not in use"
    }
}

struct CatalogListContent {
    enum BrowseStatus: Equatable {
        case loading, complete, partial, stale, failed

        var line: String? {
            switch self {
            case .loading: "Reading the catalog…"
            case .complete: nil
            case .partial: "Catalog results are partial."
            case .stale: "The catalog couldn't be refreshed. Showing earlier results."
            case .failed: "The catalog can't be reached right now."
            }
        }

        var canRetry: Bool { self == .partial || self == .stale || self == .failed }
    }

    let packages: [CatalogPackageRow]
    let browseStatus: BrowseStatus
    let computerResultsPartial: Bool
    let computerResultsStale: Bool

    init(browse: CatalogBrowseResult?, snapshots: [String: CatalogInstalledSnapshot], computerKeys: [String]) {
        browseStatus = switch browse?.state {
        case .none: .loading
        case .complete: .complete
        case .incomplete: .partial
        case .failed: browse?.isStale == true ? .stale : .failed
        }
        let ordered = computerKeys.map { ($0, snapshots[$0]) }
        computerResultsPartial = ordered.contains {
            $0.1?.freshness != .current || $0.1?.answer?.isComplete != true
        }
        computerResultsStale = ordered.contains { $0.1?.freshness == .stale && $0.1?.answer != nil }

        var ids: [CatalogPackageID] = []
        var rows: [CatalogPackageID: CatalogPackageRow] = [:]
        for listing in browse?.packages ?? [] {
            let id = CatalogPackageID(kind: listing.kind, name: listing.name)
            if rows[id] == nil { ids.append(id) }
            rows[id] = .init(id: id, listing: listing)
        }
        for (key, snapshot) in ordered {
            guard let snapshot else { continue }
            let groups = Dictionary(grouping: snapshot.versions, by: { $0.id.package })
            var seen: Set<CatalogPackageID> = []
            for version in snapshot.versions where seen.insert(version.id.package).inserted {
                let id = version.id.package
                if rows[id] == nil {
                    ids.append(id)
                    rows[id] = .init(id: id)
                }
                rows[id]?.installations.append(.init(computerKey: key, snapshot: snapshot, versions: groups[id] ?? []))
            }
        }
        packages = ids.compactMap { id in
            guard var row = rows[id] else { return nil }
            row.computerEvidenceComplete = ordered.allSatisfy {
                $0.1?.freshness == .current && $0.1?.answer?.isComplete(for: id) == true
            }
            return row
        }
    }

    func visiblePackages(filter: CatalogFilter, query: String) -> [CatalogPackageRow] {
        packages.filter { row in
            (filter.wireKind == nil || row.id.kind == filter.wireKind)
                && (CatalogPublicSearch.matches(row.id.name, query: query)
                    || CatalogPublicSearch.matches(row.displayTitle, query: query)
                    || row.versions.contains { CatalogPublicSearch.matches($0.displayTitle, query: query) }
                    || row.listing?.summary.map { CatalogPublicSearch.matches($0, query: query) } == true)
        }
    }

    var logoHashes: [CatalogPackageID: CatalogLogoHash] {
        Dictionary(packages.compactMap { row in row.logoHash.map { (row.id, $0) } }, uniquingKeysWith: { first, _ in first })
    }

    var canShowEmpty: Bool { browseStatus == .complete && !computerResultsPartial }
}
