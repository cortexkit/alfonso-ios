import Foundation
import SignedKit

/// What a computer's list says of the records behind the rows that the person has pressed on. It's made when they press, and
/// again right before the signature goes out. If the two differ, nothing goes out.
///
/// Records count here, not rows. A record with several rows is confirmed or taken back as a whole, whichever row was pressed.
struct PressedRecords: Equatable {
    let action: PreparedRecords.Action
    /// The pressed rows, in their order.
    let rows: [PermissionGrantKey]
    /// One entry for each record, for SignedKit.
    let records: [PreparedRecords.Pressed]
    let targets: [PermissionsPrepare.Target]
    /// Every row of these records, as the list had it.
    private let terms: [PermissionGrant]

    /// The rows that the list has under this name, read from their module just now. Rows from before it went off don't count.
    static func rows(_ key: PermissionGrantKey, in modules: [PermissionModuleReading]) -> [PermissionGrant] {
        live(key.module, in: modules).filter { $0.id == key.id }
    }

    private static func live(_ module: String, in modules: [PermissionModuleReading]) -> [PermissionGrant] {
        modules.filter { $0.module == module && $0.lastReadAt == nil }.flatMap(\.grants)
    }

    /// Nil unless the list still has each of these rows, once, with a record of which every row can be signed for this.
    static func read(_ action: PreparedRecords.Action, _ rows: [PermissionGrantKey], in modules: [PermissionModuleReading]) -> Self? {
        guard !rows.isEmpty, rows.count <= PermissionsPrepare.maximumRows, Set(rows).count == rows.count else { return nil }
        var records: [PreparedRecords.Pressed] = []
        var targets: [PermissionsPrepare.Target] = []
        var terms: [PermissionGrant] = []
        for key in rows {
            let listed = live(key.module, in: modules)
            let same = listed.filter { $0.id == key.id }
            guard same.count == 1, let row = same.first, row.canBeSigned(action), let record = row.shared?.record else { return nil }
            targets.append(.init(row: key, recordDigest: record.digest))
            guard !records.contains(where: { $0.digest == record.digest }) else { continue }
            // Also a row of it that can't be read whole, which then keeps the others from being signed.
            let whole = listed.filter { ($0.shared?.record?.digest ?? $0.fleetIdentity?.recordDigest) == record.digest }.sorted { $0.id < $1.id }
            // All rows of one record say the same about it.
            guard whole.allSatisfy({
                $0.canBeSigned(action) && $0.expiresAtMs == row.expiresAtMs && $0.shared?.record?.id == record.id
                    && $0.shared?.record?.computers == record.computers
            }) else { return nil }
            records.append(.init(id: record.id, digest: record.digest, issuer: key.module,
                                 rowKeys: whole.compactMap { $0.shared?.record?.rowKey }.sorted(),
                                 computers: record.computers, endsAtMs: row.expiresAtMs))
            terms += whole.map(\.terms)
        }
        return Self(action: action, rows: rows, records: records, targets: targets, terms: terms)
    }

    /// The records, by digest, that the computer has taken in as this list shows. `ids` are those of the new records, in the order of
    /// `records`, and for a lift the lift's own.
    ///
    /// Only the new record's id proves a confirmation, and only a refusal that is gone proves a lift. For both, all rows of that module
    /// have to be there, read just now. Anything else can have another reason.
    func proven(by modules: [PermissionModuleReading], ids: [String]) -> Set<String> {
        Set(records.enumerated().filter { index, record in
            let readings = modules.filter { $0.module == record.issuer }
            guard readings.count == 1, case let .listed(listed, unreadableRows: 0) = readings[0].state, !readings[0].mayMissRows,
                  Set(listed.map(\.id)).count == listed.count else { return false }
            switch action {
            case .confirm: return ids.indices.contains(index) && listed.contains { $0.shared?.record?.id == ids[index] }
            case .lift:
                let own = Set(terms.filter { $0.shared?.record?.digest == record.digest }.map(\.id))
                return !listed.contains { own.contains($0.id) || $0.shared?.record?.id == record.id }
            }
        }.map(\.element.digest))
    }

    var digests: Set<String> { Set(records.map(\.digest)) }
    var rowCount: Int { rows.count }

    private init(action: PreparedRecords.Action, rows: [PermissionGrantKey], records: [PreparedRecords.Pressed],
                 targets: [PermissionsPrepare.Target], terms: [PermissionGrant]) {
        (self.action, self.rows, self.records, self.targets, self.terms) = (action, rows, records, targets, terms)
    }
}

extension PermissionGrant {
    /// Whether the row has a record that this phone could sign for "Confirm…" or for "Allow again…".
    func canBeSigned(_ action: PreparedRecords.Action) -> Bool {
        guard !keptRemoval.isKept, !revokePending, shared?.record != nil else { return false }
        return switch action {
        case .confirm: needsCheck
        case .lift: isSharedRefusal
        }
    }
}

extension PermissionModuleReading {
    /// Its service doesn't answer now, whether rows from before are here or not.
    var isOff: Bool { lastReadAt != nil || state == .unreadable(.unreachable) }
}
