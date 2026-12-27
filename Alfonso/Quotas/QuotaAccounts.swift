import Foundation

/// Treats reports from paired computers as one account only when the vault IDs match byte for byte.
/// A stored key without an account is the same on two computers only when both say so (`sameKey`), and a Codex
/// workspace without a person can stand for several people, so those rows stay local otherwise. Hidden rows never compete with real readings. The first sighting
/// fixes the order; the freshest whole reading wins unless a nearly as recent healthy one is available.
enum QuotaAccounts {
    struct ComputerReading {
        let id: String
        let entries: [QuotaEntry]
    }

    enum ID: Hashable {
        case shared(QuotaEntry.Identity)
        case local(QuotaEntry.Identity, computerID: String, occurrence: Int)

        var isShared: Bool {
            if case .shared = self { return true }
            return false
        }
    }

    struct Account: Equatable, Identifiable {
        let id: ID
        /// Pairing order, regardless of which reading wins.
        let computerIDs: [String]
        let readingComputerID: String
        let entry: QuotaEntry
    }

    struct Provider: Equatable {
        let name: String
        let accounts: [Account]

        var group: QuotasPresentation.ProviderGroup {
            .init(provider: name, entries: accounts.map(\.entry))
        }
    }

    static func join(_ readings: [ComputerReading]) -> [Provider] {
        var accountOrder: [ID] = []
        var candidates: [ID: [Candidate]] = [:]
        for reading in readings {
            var occurrences: [QuotaEntry.Identity: Int] = [:]
            for entry in reading.entries where QuotasPresentation.shows(entry) {
                let identity = entry.identity
                let id: ID
                let occurrence = occurrences[identity, default: 0]
                occurrences[identity] = occurrence + 1
                // One key can be stored twice on a computer, and each has a row of its own.
                if !entry.canShareAcrossComputers || (entry.account == nil && occurrence > 0) {
                    id = .local(identity, computerID: reading.id, occurrence: occurrence)
                } else {
                    id = .shared(identity)
                }
                if candidates[id] == nil { accountOrder.append(id) }
                candidates[id, default: []].append(.init(computerID: reading.id, entry: entry))
            }
        }

        var providerOrder: [(bytes: Data, name: String)] = []
        var providers: [Data: [Account]] = [:]
        for id in accountOrder {
            guard let reports = candidates[id], let winner = preferred(in: reports) else { continue }
            var entry = winner.entry
            // The computers can call one key differently. A row that changes its name with each reading would look like another key.
            entry.label = reports.first?.entry.label
            var seen: Set<String> = []
            let computerIDs = reports.map(\.computerID).filter { seen.insert($0).inserted }
            let provider = winner.entry.provider
            let bytes = Data(provider.utf8)
            if providers[bytes] == nil { providerOrder.append((bytes, provider)) }
            providers[bytes, default: []].append(.init(id: id, computerIDs: computerIDs,
                readingComputerID: winner.computerID, entry: entry))
        }
        return providerOrder.map { Provider(name: $0.name, accounts: providers[$0.bytes] ?? []) }
    }

    private struct Candidate {
        let computerID: String
        let entry: QuotaEntry
        var healthy: Bool { entry.errorClass == nil && entry.stale == nil }
    }

    private static func preferred(in reports: [Candidate]) -> Candidate? {
        let ordered = reports.sorted {
            switch ($0.entry.fetchedAt, $1.entry.fetchedAt) {
            case let (left?, right?): left > right
            case (_?, nil): true
            default: false
            }
        }
        guard let newest = ordered.first, !newest.healthy, let date = newest.entry.fetchedAt else {
            return ordered.first
        }
        return ordered.first {
            guard $0.healthy, let earlier = $0.entry.fetchedAt else { return false }
            return date.timeIntervalSince(earlier) <= 15 * 60
        } ?? newest
    }
}
