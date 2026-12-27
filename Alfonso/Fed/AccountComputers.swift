import Foundation
import Observation
import SubcFed

/// A computer on this phone's account that the phone hasn't paired, as the
/// rendezvous registry lists it.
///
/// The registry is signed with the account key, and the phone checks that
/// signature, but a row is still the server's word. Choosing a row starts
/// remote pairing; only a pairing grant lets the phone pin the key.
struct AccountComputer: Hashable, Identifiable, Sendable {
    /// Hex of the computer's 32-byte X25519 static public key, lowercased.
    let key: String
    /// The name the computer enrolled with: its `--device-name`, or its
    /// hostname when none was given.
    let name: String
    /// Whether the computer is connected to the rendezvous service now.
    let online: Bool
    /// The name with a mark, where another computer has the same one.
    var markedName: String?

    var id: String { key }
    /// What a list calls it.
    var listName: String { VisibleCodes.display(markedName ?? name) }
}

/// The account's devices as Settings last read them, for the offer to add a
/// computer.
@MainActor
@Observable
final class AddComputerModel {
    enum ReadState: Equatable { case notRead, read, failed }

    /// The rows of the last read that worked. A failed read keeps them, so
    /// one failed check doesn't hide a computer already offered.
    private(set) var rows: [RdvRegistryRow] = []
    private(set) var readState: ReadState = .notRead
    @ObservationIgnored private let load: @Sendable () async throws -> [RdvRegistryRow]

    /// `load` reads the account's devices, as
    /// `FedManagementClient.accountDevices()` does.
    init(load: @escaping @Sendable () async throws -> [RdvRegistryRow]) {
        self.load = load
    }

    func refresh() async {
        // Pages read again and again, and draw anew for every change they observe.
        do {
            let read = try await load()
            if rows != read { rows = read }
            if readState != .read { readState = .read }
        } catch {
            if !Task.isCancelled, readState != .failed { readState = .failed }
        }
    }

    /// Whether the account has another computer that could confirm a pairing with this one.
    func hasConfirmer(for computer: AccountComputer, phoneKeyHex: String?) -> Bool {
        AccountComputers.unpaired(rows: rows, paired: [], phoneKeyHex: phoneKeyHex).contains { $0.key != computer.key }
    }

    /// The computers to offer, given what the phone has paired and its own key.
    /// Two of them can have one name, for example one that was set up anew
    /// beside its old entry, or rented servers.
    func offered(paired: [PairedComputer], phoneKeyHex: String?) -> [AccountComputer] {
        let computers = AccountComputers.unpaired(rows: rows, paired: paired, phoneKeyHex: phoneKeyHex)
        let names = (paired.map { ($0.id, $0.name) } + computers.map { ($0.key, $0.name) })
        let marked = ComputerDisplayNames(names: Dictionary(names) { first, _ in first }, machineIDs: [:])
        return computers.map { computer in
            var computer = computer
            computer.markedName = marked.label(for: computer.key)
            return computer
        }
    }

    func remoteTarget(for computer: AccountComputer) -> RemotePairingTarget? {
        rows.first {
            $0.servesFed && $0.x25519PubkeyHex.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == computer.key
        }.map { RemotePairingTarget(computer: computer, registryRow: $0) }
    }
}

/// Which of the account's devices the phone offers to add.
enum AccountComputers {
    /// Whether the account's signed device list has a computer that serves
    /// phones (`fed-serve`) with this key. A pairing code whose key fails this
    /// is refused before the phone dials: the code could be a stranger's,
    /// shown where the person expected their own computer's.
    static func listsComputer(keyHex: String, rows: [RdvRegistryRow]) -> Bool {
        let key = keyHex.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return rows.contains { row in
            row.servesFed
                && row.x25519PubkeyHex.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == key
        }
    }

    /// The registry rows that accept phone sessions (`fed-serve`) and that
    /// aren't this phone or a computer it has paired, by name. A row without
    /// the token is another phone, a device that doesn't serve, or one
    /// enrolled before the token existed, and is never offered. Keys are
    /// compared trimmed and lowercased, as `PairedComputer.id` stores them.
    static func unpaired(
        rows: [RdvRegistryRow], paired: [PairedComputer], phoneKeyHex: String?
    ) -> [AccountComputer] {
        let pairedKeys = Set(paired.map(\.id))
        let phoneKey = phoneKeyHex.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        var seen = Set<String>()
        return rows.compactMap { row -> AccountComputer? in
            let key = row.x25519PubkeyHex.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard row.servesFed, key != phoneKey, !pairedKeys.contains(key),
                  seen.insert(key).inserted
            else { return nil }
            let name = row.name.trimmingCharacters(in: .whitespacesAndNewlines)
            return AccountComputer(key: key, name: name.isEmpty ? HiringWords.unnamedComputer : name, online: row.online)
        }
        .sorted {
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.key < $1.key : order == .orderedAscending
        }
    }

    /// The paired computers, each named as the account's signed device list
    /// names its key now, or nil when no name changed. A computer renames
    /// itself in that list; until the phone reads it again, the phone shows
    /// the name the computer had when it was paired. A listed name that
    /// `isShowableName` refuses leaves the old one.
    static func renamed(paired: [PairedComputer], rows: [RdvRegistryRow]) -> [PairedComputer]? {
        var names: [String: String] = [:]
        for row in rows where isShowableName(row.name) {
            names[row.x25519PubkeyHex.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()] = row.name
        }
        var changed = false
        let updated = paired.map { computer -> PairedComputer in
            guard let name = names[computer.id], name != computer.name else { return computer }
            changed = true
            var renamed = computer
            renamed.name = name
            return renamed
        }
        return changed ? updated : nil
    }

    /// Whether a name from the device list may label a paired computer: the
    /// account's name rules (1 to 64 UTF-8 bytes, no control characters, no
    /// `|`), something to read once spaces are trimmed, and none of the
    /// characters that break a line or reorder the text around them. The
    /// name sits next to what a person approves.
    static func isShowableName(_ name: String) -> Bool {
        guard (1...64).contains(name.utf8.count), !name.contains("|"),
              !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        return !name.unicodeScalars.contains { scalar in
            scalar.properties.generalCategory == .control
                || [0x061C, 0x200E, 0x200F, 0x2028, 0x2029].contains(scalar.value)
                || (0x202A...0x202E).contains(scalar.value) || (0x2066...0x2069).contains(scalar.value)
        }
    }
}
