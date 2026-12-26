import Foundation

enum CatalogBrowseWalkState: String, Equatable, Sendable {
    case complete
    case incomplete
    case failed
}

struct CatalogBrowseResult: Equatable, Sendable {
    let packages: [CatalogPublicPackage]
    let state: CatalogBrowseWalkState
    let isStale: Bool

    var isPartial: Bool { state == .incomplete }
}

actor CatalogPublicReader {
    static let pageLimit = 40
    private struct PackageKey: Hashable {
        let kind: Data
        let name: Data
    }

    private let client: CatalogPublicClient
    private var refreshGeneration = 0
    private var latestResult = CatalogBrowseResult(packages: [], state: .failed, isStale: false)
    private var hasValidatedResult = false

    init(client: CatalogPublicClient) {
        self.client = client
    }

    /// Fetches every page afresh. A failure before this walk's first valid page
    /// retains earlier validated rows as stale; a later failure keeps the new
    /// rows and marks the walk partial instead. Only the newest uncancelled
    /// walk can replace the result.
    func refresh() async -> CatalogBrowseResult {
        guard !Task.isCancelled else { return latestResult }
        refreshGeneration += 1
        let generation = refreshGeneration
        var packages: [CatalogPublicPackage] = []
        var indices: [PackageKey: Int] = [:]
        var seenCursors: Set<Data> = []
        var cursor: String?
        var sawValidPage = false
        var droppedRow = false
        // The decoder caps each page at 50 wire rows, so this also bounds the walk to 2,000 rows.
        for _ in 0..<Self.pageLimit {
            guard !Task.isCancelled else { return latestResult }
            let page: CatalogBrowsePage
            do {
                let data = try await client.browsePage(cursor: cursor)
                guard isCurrent(generation) else { return latestResult }
                page = try CatalogBrowseDecoder.decode(data)
            } catch {
                guard isCurrent(generation) else { return latestResult }
                if sawValidPage {
                    return retain(packages, state: .incomplete)
                }
                latestResult = CatalogBrowseResult(
                    packages: latestResult.packages,
                    state: .failed,
                    isStale: hasValidatedResult)
                return latestResult
            }

            sawValidPage = true
            droppedRow = droppedRow || page.droppedRow
            for package in page.packages {
                // Swift String equality folds canonically equivalent spellings; wire identity does not.
                let key = PackageKey(kind: Data(package.kind.utf8), name: Data(package.name.utf8))
                if let index = indices[key] {
                    // An identical repeat is discarded. A changed repeat takes
                    // the earlier row's position but none of its decoded state.
                    if packages[index] != package { packages[index] = package }
                } else {
                    indices[key] = packages.count
                    packages.append(package)
                }
            }

            guard let nextCursor = page.cursor else {
                return retain(packages, state: droppedRow ? .incomplete : .complete)
            }
            guard seenCursors.insert(Data(nextCursor.utf8)).inserted else {
                return retain(packages, state: .incomplete)
            }
            cursor = nextCursor
        }

        // A terminal fortieth page returned above as complete. Reaching this
        // point means another cursor was offered beyond the bounded walk.
        return retain(packages, state: .incomplete)
    }

    private func isCurrent(_ generation: Int) -> Bool {
        refreshGeneration == generation && !Task.isCancelled
    }

    private func retain(
        _ packages: [CatalogPublicPackage],
        state: CatalogBrowseWalkState
    ) -> CatalogBrowseResult {
        guard !Task.isCancelled else { return latestResult }
        hasValidatedResult = true
        latestResult = CatalogBrowseResult(packages: packages, state: state, isStale: false)
        return latestResult
    }
}

enum CatalogFilter: String, CaseIterable, Equatable, Sendable {
    case all
    case plugins
    case skills
    case flows
    case personas
    case memoryPacks
    case abilities

    var wireKind: String? {
        switch self {
        case .all: nil
        case .plugins: "plugin"
        case .skills: "skill"
        case .flows: "flow"
        case .personas: "persona"
        case .memoryPacks: "memory-profile"
        case .abilities: "ability"
        }
    }
}

enum CatalogPublicSearch {
    private static let locale = Locale(identifier: "en_US_POSIX")

    /// Search is literal and local. It neither interprets SQL-style wildcard
    /// characters nor turns a query into another public request.
    static func packages(
        in result: CatalogBrowseResult,
        filter: CatalogFilter = .all,
        query: String = ""
    ) -> [CatalogPublicPackage] {
        let needle = folded(query)
        return result.packages.filter { package in
            guard filter.wireKind == nil || package.kind == filter.wireKind else { return false }
            guard !query.isEmpty else { return true }
            return folded(package.name).range(of: needle, options: .literal) != nil
                || package.title.map { folded($0).range(of: needle, options: .literal) != nil } == true
                || package.summary.map { folded($0).range(of: needle, options: .literal) != nil } == true
        }
    }

    static func matches(_ text: String, query: String) -> Bool {
        query.isEmpty || folded(text).range(of: folded(query), options: .literal) != nil
    }

    private static func folded(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: locale)
    }
}
