import Foundation

/// Joins the two listings without choosing one computer's row, permissions,
/// or service state to represent the others.
struct SignInsProjection: Sendable {
    struct Snapshot: Sendable {
        let computer: SignInsComputer
        let signIns: SignInList?
        let overview: ConnectionsWire.Overview?
    }

    struct SignInSource: Sendable {
        let computer: SignInsComputer
        let row: SignInRow
    }

    struct ServiceSource: Sendable {
        let computer: SignInsComputer
        let connection: ConnectionsWire.Connection
        let listing: ConnectionListing
    }

    struct AttachedService: Sendable {
        enum Link: Sendable {
            case connectionCredential
            case search(ConnectionsWire.SearchLink)
        }

        let source: ServiceSource
        let link: Link
    }

    struct Entry: Sendable {
        fileprivate(set) var sources: [SignInSource]
        fileprivate(set) var services: [AttachedService] = []
    }

    struct StandaloneService: Sendable {
        enum SignIn: Equatable, Sendable { case notNeeded, missing, undetermined }

        let source: ServiceSource
        let signIn: SignIn
    }

    /// Missing and incomplete replies remain distinguishable from empty lists.
    let snapshots: [Snapshot]
    let entries: [Entry]
    let standaloneServices: [StandaloneService]

    init(_ snapshots: [Snapshot]) {
        self.snapshots = snapshots
        let sources = snapshots.flatMap { snapshot in
            (snapshot.signIns?.rows ?? []).map { SignInSource(computer: snapshot.computer, row: $0) }
        }
        let anchors = Self.groupAnchors(for: sources)
        var entries: [Entry] = []
        var groupIndices: [Int: Int] = [:]
        var sourceGroups: [Int] = []
        for (index, source) in sources.enumerated() {
            let anchor = anchors[index] ?? index
            if let group = groupIndices[anchor] {
                entries[group].sources.append(source)
                sourceGroups.append(group)
            } else {
                groupIndices[anchor] = entries.count
                sourceGroups.append(entries.count)
                entries.append(Entry(sources: [source]))
            }
        }

        var standalone: [StandaloneService] = []
        var offset = 0
        for snapshot in snapshots {
            let end = offset + (snapshot.signIns?.rows.count ?? 0)
            Self.joinServices(snapshot, sources: sources[offset..<end], sourceGroups: sourceGroups,
                              entries: &entries, standalone: &standalone)
            offset = end
        }
        self.entries = entries
        standaloneServices = standalone
    }

    private struct SyncVersion: Hashable {
        let itemID: Data
        let version: Int
    }

    // Swift String equality folds canonically equivalent Unicode spellings.
    // Wire identifiers other than the validated ASCII member ID use UTF-8 bytes.
    private enum Identity: Hashable {
        case account(memberID: String, credential: Data)
        case apiKey(credential: Data, versions: Set<SyncVersion>)
    }

    private static func identity(for source: SignInSource) -> Identity? {
        let row = source.row
        guard let credential = identifier(row.id) else { return nil }
        switch row.kindValue {
        case .account:
            guard let memberID = row.homeComputer ?? ComputerFingerprint.vaultMember(computerID: source.computer.key),
                  SecretRules.isMemberID(memberID) else { return nil }
            return .account(memberID: memberID, credential: credential)
        case .apiKey:
            guard row.thisComputerOnly != true, row.conflict == nil, let items = row.sync, !items.isEmpty else { return nil }
            var itemIDs: Set<Data> = []
            var versions: Set<SyncVersion> = []
            for item in items {
                guard let id = identifier(item.itemID), item.version > 0, itemIDs.insert(id).inserted else { return nil }
                versions.insert(SyncVersion(itemID: id, version: item.version))
            }
            return .apiKey(credential: credential, versions: versions)
        case .other:
            return nil
        }
    }

    private static func groupAnchors(for sources: [SignInSource]) -> [Int: Int] {
        var candidates: [Identity: [Int]] = [:]
        for (index, source) in sources.enumerated() {
            if let identity = identity(for: source) { candidates[identity, default: []].append(index) }
        }
        var anchors: [Int: Int] = [:]
        for indices in candidates.values {
            // Duplicate rows from one computer cannot identify which copy on another computer to join.
            let computers = Set(indices.map { Data(sources[$0].computer.key.utf8) })
            guard indices.count > 1, computers.count == indices.count, let first = indices.first else { continue }
            for index in indices { anchors[index] = first }
        }
        return anchors
    }

    private static func joinServices(
        _ snapshot: Snapshot, sources: ArraySlice<SignInSource>, sourceGroups: [Int],
        entries: inout [Entry], standalone: inout [StandaloneService]
    ) {
        guard let overview = snapshot.overview else { return }
        var sourceIndices: [Data: [Int]] = [:]
        for index in sources.indices {
            if let id = identifier(sources[index].row.id) { sourceIndices[id, default: []].append(index) }
        }
        for row in ConnectionListing.rows(computerID: snapshot.computer.key, in: overview) {
            let source = ServiceSource(computer: snapshot.computer, connection: row.connection, listing: row.listing)
            if let credential = row.listing.effectiveCredential,
               let indices = sourceIndices[credential], indices.count == 1, let index = indices.first {
                let proof = row.searchProof.map(AttachedService.Link.search) ?? .connectionCredential
                entries[sourceGroups[index]].services.append(AttachedService(source: source, link: proof))
            } else {
                standalone.append(StandaloneService(source: source, signIn: signInRequirement(row.connection)))
            }
        }
    }

    private static func signInRequirement(_ connection: ConnectionsWire.Connection) -> StandaloneService.SignIn {
        switch (connection.credential, connection.state) {
        case (.null, .active), (.null, .degraded): .notNeeded
        case (.null, .authRequired): .missing
        default: .undetermined
        }
    }

    private static func identifier(_ value: String) -> Data? {
        guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return Data(value.utf8)
    }
}
