import Foundation
import SignedKit

// "Confirm…" and "Allow again…" for the rows of all computers. A computer whose Approvals can't prepare a signature has
// neither, and its rows stay as they are without them.

extension PermissionsFleetViewModel {
    /// The button of a row that needs a signature, or nil if it has none now. A record is signed as a whole, so every row of it has to be
    /// one that can be signed, read from its module just now.
    func signingAction(for row: LocatedPermissionGrant) -> PreparedRecords.Action? {
        guard signingKeys?.canSign == true, let list = list(of: row), list.offersSigning, list.isLive,
              sentLine(for: row) == nil else { return nil }
        return [.confirm, .lift].first {
            row.grant.canBeSigned($0) && PressedRecords.read($0, [row.grant.key], in: list.modules ?? []) != nil
        }
    }

    /// Several rows of the same page that wait on one computer.
    struct Waiting: Equatable {
        let rows: [LocatedPermissionGrant]
        /// What one press names.
        let taken: [LocatedPermissionGrant]
        /// How many rows that confirms. A record is never cut in the middle, so it can be more than `taken`.
        let covered: Int
        var computerName: String { rows[0].computerName }

        init(_ rows: [LocatedPermissionGrant]) {
            self.rows = rows
            taken = Array(rows.prefix(PermissionsPrepare.maximumRows))
            let digests = Set(taken.compactMap { $0.grant.shared?.record?.digest })
            covered = rows.count { digests.contains($0.grant.shared?.record?.digest ?? "") }
        }
    }

    func waiting(among rows: [LocatedPermissionGrant]) -> [Waiting] {
        let waiting = rows.filter { signingAction(for: $0) == .confirm }
        return computers.compactMap { computer in
            let own = waiting.filter { $0.computerID == computer.id }
            return own.count > 1 ? Waiting(own) : nil
        }
    }

    /// A press on these rows of one computer. A press whose records are signed and may not have arrived goes on.
    /// `waiting` are all rows that could have been taken with it.
    func signing(_ action: PreparedRecords.Action, _ rows: [LocatedPermissionGrant],
                 among waiting: [LocatedPermissionGrant] = []) -> PermissionSigning? {
        // A lift is always signed by itself, so it's one refusal at a time.
        guard let first = rows.first, let keys = signingKeys, action == .confirm || rows.count == 1,
              rows.allSatisfy({ $0.computerID == first.computerID && signingAction(for: $0) == action }),
              let list = list(of: first), let computer = computers.first(where: { $0.id == first.computerID }) else { return nil }
        if let open = signings.first(where: { open in
            open.isOpen && open.computer.id == computer.id && open.action == action && rows.contains { open.isAbout($0.grant) }
        }) { return open }
        signings.removeAll { !$0.isOpen }
        let signing = PermissionSigning(action, rows: rows, among: waiting, on: computer, list: list, keys: keys,
            reloadPage: { [weak self] in await self?.reload() },
            wasTaken: { [weak self] digests in self?.remember(digests, action, on: computer.id, at: list.currentDate()) })
        signings.append(signing)
        return signing
    }

    private func remember(_ digests: Set<String>, _ action: PreparedRecords.Action, on computerID: String, at now: Date) {
        for digest in digests { sentRecords[.init(computerID: computerID, digest: digest)] = SentRecord(action: action, at: now) }
        // The services take a moment to apply it, and then their lists say so.
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard let self, sections.contains(where: { $0.grants.contains { self.sentLine(for: $0) != nil } }) else { return }
            await reload()
        }
    }

    /// Records that a computer has taken in, by what they confirm or take back. What one computer has says nothing about another one.
    struct SentRecord: Equatable {
        struct Key: Hashable {
            let computerID: String
            let digest: String
        }

        let action: PreparedRecords.Action
        let at: Date
    }

    /// What stands in place of the button while the list still has the row as it was. After five minutes the button is back.
    func sentLine(for row: LocatedPermissionGrant) -> String? {
        guard let digest = row.grant.shared?.record?.digest, let sent = sentRecords[.init(computerID: row.computerID, digest: digest)], row.grant.canBeSigned(sent.action),
              let now = list(of: row)?.currentDate(), now.timeIntervalSince(sent.at) < 300 else { return nil }
        return PermissionSigningWords.sent(sent.action, computer: row.computerName)
    }

    // MARK: What a row says

    /// The refusal that stops this row, if it's in the same list.
    func stoppingRow(of row: LocatedPermissionGrant) -> LocatedPermissionGrant? {
        guard case let .stopped(id) = row.grant.hold else { return nil }
        let same = list(of: row)?.modules?.filter { $0.module == row.grant.module }.flatMap(\.grants).filter { $0.id == id } ?? []
        guard same.count == 1, let stopping = same.first, stopping.effect == "deny", !stopping.keptRemoval.isKept else { return nil }
        return LocatedPermissionGrant(computerID: row.computerID, computerName: row.computerName, grant: stopping)
    }

    /// Whether a refusal for several computers has no way back only because its record can't be read whole.
    private func unreadableRefusal(_ row: LocatedPermissionGrant) -> Bool {
        guard !row.grant.keptRemoval.isKept, !row.grant.revokePending else { return false }
        if row.grant.shared?.record == nil { return true }
        guard signingKeys?.canSign == true, let list = list(of: row), list.offersSigning, list.isLive, let modules = list.modules,
              !modules.contains(where: { $0.module == row.grant.module && $0.isOff }) else { return false }
        return PressedRecords.read(.lift, [row.grant.key], in: modules) == nil
    }

    /// Why an allowing row doesn't count on its computer, or why a refusal can't be taken back here.
    func holdLine(for row: LocatedPermissionGrant) -> String? {
        if row.grant.isSharedRefusal { return unreadableRefusal(row) ? PermissionSigningWords.unreadable : nil }
        guard row.grant.grantsAccess else { return nil }
        switch row.grant.hold {
        case nil: return nil
        case .needsCheck: return PermissionSigningWords.needsConfirmation(on: row.computerName)
        case .unknown: return PermissionSigningWords.doesntCount(on: row.computerName)
        case .stopped:
            guard let refusal = stoppingRow(of: row) else { return PermissionSigningWords.stopped(on: row.computerName) }
            let stopping = refusal.grant, text = recordText(for: refusal)
            let line = text?.text(at: "line", filed: stopping.line)?.text ?? stopping.line
            let subject = text?.text(at: "subject_label", filed: stopping.subjectLabel)?.text ?? stopping.permissionTitle
            let scope = text?.text(at: "scope_label", filed: stopping.scopeLabel)?.text ?? stopping.scopeLabel
            return PermissionSigningWords.stopped(by: line ?? [subject, scope]
                .filter { !$0.isEmpty }.joined(separator: ", "))
        }
    }

    /// Where a shared row counts, and how it stands everywhere else, each only as that computer has said it. Nil for a row that
    /// says nothing about other computers, or on a computer where nothing can be done about them yet.
    func placeLines(for row: LocatedPermissionGrant) -> (counts: String?, others: [String])? {
        let grant = row.grant
        guard let shared = grant.shared, grant.isSharedRefusal || shared.revokesEverywhere || list(of: row)?.offersSigning == true else { return nil }
        guard !shared.computers.isEmpty else {
            // Nobody could ask the others. The row itself is what this computer says.
            return grant.isSharedRefusal ? (PermissionSigningWords.notAllowed(on: [row.computerName]), []) : nil
        }
        func name(_ computer: PermissionShared.Computer) -> String { placeName(of: computer, in: row) }
        // A computer on which the row is held back doesn't count, whatever it says about the record.
        let told = shared.computers.filter { !($0.isThis && grant.hold != nil) }
        let counts = told.filter { $0.state == .applied }.map(name)
        return (counts.isEmpty ? nil : grant.isSharedRefusal ? PermissionSigningWords.notAllowed(on: counts)
                    : String(localized: .Permissions.connOnComputer(computer: PermissionSigningWords.list(counts))),
                told.filter { $0.state != .applied }.map { "\(name($0)): \(Self.grantStateLabel($0.state))" })
    }
}

extension RecordSigning.Content {
    /// Who all of it is for, by the holders that are signed. For a lift that's whose "no" it takes back. What the list says about the
    /// pressed row isn't asked: it could name one Fonso for a refusal of all. SignedKit has put this phone's own names in, and says where
    /// one needs its id.
    var who: PermissionSigningWords.Who {
        let holders = parts.flatMap(\.sentences).map(\.holder)
        guard !holders.isEmpty, !holders.contains(nil) else { return .everybody }
        func called(_ name: SignedCard.Named) -> String { name.needsIDBesideName ? "\(name.shown) ‹\(name.id)›" : name.shown }
        var fonsos: [String: String] = [:]
        var others: Set<PermissionSigningWords.Who> = []
        for case let holder? in holders {
            switch holder {
            // A refusal for a Fonso always covers its workers, too, so that isn't said.
            case let .fonso(name, _): fonsos[name.id] = called(name)
            case let .project(name): others.insert(.project(called(name)))
            case let .package(name): others.insert(.package(called(name)))
            case .computer, .automation: others.insert(.whoever)
            }
        }
        if others.isEmpty, fonsos.count > 1 { return .fonsos(fonsos.count) }
        if others.isEmpty, let name = fonsos.values.first { return .fonso(name) }
        if fonsos.isEmpty, others.count == 1, let one = others.first { return one }
        return .several
    }
}
