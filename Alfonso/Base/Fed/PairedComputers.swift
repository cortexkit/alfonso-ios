import Foundation
import Observation
import Synchronization

/// A computer this phone is paired with.
///
/// A computer is its key. The phone pins the computer's static public key,
/// which is the identity its Noise handshake proves, and keys the saved list
/// and every per-computer record on it. The name is only a label: two
/// computers may share one, and a new key is a new computer even when the name
/// stays the same.
package struct PairedComputer: Codable, Equatable, Sendable, Identifiable {
    /// Hex of the computer's 32-byte X25519 static public key.
    package var peerPublicKeyHex: String
    /// The name shown for the computer.
    package var name: String
    /// The computer that confirmed this phone during remote pairing.
    package var confirmedOn: String? = nil

    /// The key, trimmed and lowercased, so two spellings of one key are one
    /// computer.
    package var id: String {
        peerPublicKeyHex.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// Whether the key is a whole 32-byte key. An entry still being typed isn't.
    package var isComplete: Bool { HexEncoding.decode(id)?.count == 32 }

    package init(peerPublicKeyHex: String, name: String, confirmedOn: String? = nil) {
        self.peerPublicKeyHex = peerPublicKeyHex
        self.name = name
        self.confirmedOn = confirmedOn
    }
}

/// The machine ID each paired computer's Callosum gave in its first hello, by
/// the computer's key. A later hello never replaces it, only a new pairing
/// does. Otherwise a computer that somebody has taken over could name another
/// one's ID as its own, and the app would show it under that one's name.
///
/// The ID labels a computer in Settings and, with several computers paired,
/// says which one a notification came from. It doesn't identify the computer:
/// a computer restored from another's backup carries the same ID, and the ID
/// stays when a computer's key changes. Kept apart from the paired list,
/// because Settings rewrites that list from its own copy when it saves.
package enum ComputerMachineIDs {
    package static let defaultsKey = "fed.computer.machine-ids"
    private static let changedKey = "fed.computer.machine-ids.changed"

    // The first hello can replace the pairing-key suffix on an open page
    // without changing the paired computers or their names. Observe the
    // defaults read, but notify only after the sender-key write lock is free.
    private struct Changes: Observable, Sendable {
        private let registrar = ObservationRegistrar()
        func read() { registrar.access(self, keyPath: \.self) }
        func publish() { registrar.withMutation(of: self, keyPath: \.self) {} }
    }
    private static let changes = Changes()

    package static func load(_ defaults: UserDefaults = StoresInUse.settings) -> [String: String] {
        changes.read()
        let stored = defaults.dictionary(forKey: defaultsKey) as? [String: String]
        return stored ?? [:]
    }

    /// The computers whose latest hello named another ID than the one kept.
    /// Nothing ordinary does that. Their alerts don't open here, because the
    /// ID sealed in them isn't the kept one.
    package static func changed(_ defaults: UserDefaults = StoresInUse.settings) -> Set<String> {
        changes.read()
        return Set(defaults.stringArray(forKey: changedKey) ?? [])
    }

    private static func setChanged(_ computers: Set<String>, in defaults: UserDefaults) -> Bool {
        guard computers != changed(defaults) else { return false }
        defaults.set(computers.isEmpty ? nil : computers.sorted(), forKey: changedKey)
        return true
    }

    /// Remembers `machineID` for the computer whose key id is `computerID`,
    /// unless one is remembered already. Returns whether it changed what was
    /// remembered.
    ///
    /// Also records it beside the computer's push sender keys, which the
    /// notification extension reads to refuse a version 2 push whose sealed
    /// machine ID disagrees. Written there even when these defaults already
    /// hold it, so a Keychain write that failed once is repaired on the next
    /// hello. A Keychain failure is not reported: the ID still labels the
    /// computer here, and the extension then decides by the verified key alone.
    @discardableResult
    package static func record(
        _ machineID: String, forComputer computerID: String, defaults: UserDefaults = StoresInUse.settings,
        senderKeys: PushSenderKeyStore = .current, generation: UUID? = nil
    ) -> Bool {
        var isNew = false, noticeChanged = false
        try? senderKeys.recordMachineID(
            machineID, forComputer: computerID, generation: generation, remembered: { load(defaults)[computerID] }
        ) { kept in
            let others = changed(defaults).subtracting([computerID])
            noticeChanged = setChanged(kept == machineID ? others : others.union([computerID]), in: defaults)
            var ids = load(defaults)
            guard ids[computerID] != kept else { return }
            ids[computerID] = kept
            defaults.set(ids, forKey: defaultsKey)
            isNew = true
        }
        if isNew || noticeChanged { changes.publish() }
        return isNew
    }

    /// Forgets the IDs of computers that are no longer paired, and their push
    /// sender keys, so a removed computer's pushes stop opening.
    package static func retain(
        only computerIDs: Set<String>, defaults: UserDefaults = StoresInUse.settings,
        senderKeys: PushSenderKeyStore = .current
    ) {
        var isShorter = false
        try? senderKeys.retain(only: computerIDs) {
            isShorter = setChanged(changed(defaults).intersection(computerIDs), in: defaults)
            let ids = load(defaults)
            let kept = ids.filter { computerIDs.contains($0.key) }
            guard kept.count != ids.count else { return }
            defaults.set(kept, forKey: defaultsKey)
            isShorter = true
        }
        if isShorter { changes.publish() }
    }
}

/// The computers that have ended their pairing with this phone, by the
/// computer's key.
///
/// A computer says it once, when it ends the session. From then on it closes
/// each connection without a word, just as a stranger at its old address does.
/// So that one goodbye is kept, also across a restart of the app, until a
/// session with the computer is up again, or it is removed or paired anew.
///
/// The same goodbye also comes when the account removed this phone, so it
/// counts only once the account has said that the phone is still in it.
package enum EndedPairings {
    package static let defaultsKey = "fed.computer.ended-pairings"
    /// Every computer's client writes here from its own actor, and a write
    /// replaces the whole record.
    private static let writes = Synchronization.Mutex<Void>(())

    /// The computers that are known to have ended the pairing.
    package static func computers(_ defaults: UserDefaults = StoresInUse.settings) -> Set<String> {
        Set(load(defaults).filter(\.value).keys)
    }

    /// Whether the computer said goodbye and the account hasn't answered yet.
    package static func awaitsAccount(_ computerID: String, defaults: UserDefaults = StoresInUse.settings) -> Bool {
        load(defaults)[computerID] == false
    }

    package static func saidGoodbye(_ computerID: String, defaults: UserDefaults = StoresInUse.settings) {
        change(defaults) { if $0[computerID] == nil { $0[computerID] = false } }
    }

    /// The account has said that this phone is still in it. Returns whether
    /// that made the pairing count as ended.
    @discardableResult
    package static func confirm(_ computerID: String, defaults: UserDefaults = StoresInUse.settings) -> Bool {
        change(defaults) { if $0[computerID] != nil { $0[computerID] = true } }
    }

    /// Returns whether anything was known about the computer.
    @discardableResult
    package static func forget(_ computerID: String, defaults: UserDefaults = StoresInUse.settings) -> Bool {
        change(defaults) { $0[computerID] = nil }
    }

    package static func retain(only computerIDs: Set<String>, defaults: UserDefaults = StoresInUse.settings) {
        change(defaults) { ended in ended = ended.filter { computerIDs.contains($0.key) } }
    }

    /// True for a pairing that is known to have ended, false for a goodbye
    /// that the account hasn't been asked about yet.
    private static func load(_ defaults: UserDefaults) -> [String: Bool] {
        defaults.dictionary(forKey: defaultsKey) as? [String: Bool] ?? [:]
    }

    @discardableResult
    private static func change(_ defaults: UserDefaults, _ edit: (inout [String: Bool]) -> Void) -> Bool {
        writes.withLock { _ in
            let before = load(defaults)
            var ended = before
            edit(&ended)
            guard ended != before else { return false }
            defaults.set(ended.isEmpty ? nil : ended, forKey: defaultsKey)
            return true
        }
    }
}

/// The computers that this phone has added and that have never connected, by the computer's key. Somebody still has to press “Continue” on them.
package enum ComputersAwaitingContinue {
    package static let defaultsKey = "fed.computer.awaits-continue"
    /// Every computer's client writes here from its own actor.
    private static let writes = Synchronization.Mutex<Void>(())

    package static func load(_ defaults: UserDefaults = StoresInUse.settings) -> Set<String> { Set(defaults.stringArray(forKey: defaultsKey) ?? []) }

    package static func add(_ computerID: String, defaults: UserDefaults = StoresInUse.settings) { change(defaults) { $0.insert(computerID) } }

    package static func hasConnected(_ computerID: String, defaults: UserDefaults = StoresInUse.settings) { change(defaults) { $0.remove(computerID) } }

    package static func retain(only computerIDs: Set<String>, defaults: UserDefaults = StoresInUse.settings) {
        change(defaults) { $0.formIntersection(computerIDs) }
    }

    private static func change(_ defaults: UserDefaults, _ edit: (inout Set<String>) -> Void) {
        writes.withLock { _ in
            let before = load(defaults)
            var waiting = before
            edit(&waiting)
            guard waiting != before else { return }
            defaults.set(waiting.isEmpty ? nil : waiting.sorted(), forKey: defaultsKey)
        }
    }
}

/// The paired computers that the account has listed, by the computer's key. A computer that was paired by its code can
/// belong to another account, so only one that was listed before can be missed.
package enum AccountListedComputers {
    package static let defaultsKey = "fed.computer.listed-in-account"
    /// Every computer's client writes here from its own actor.
    private static let writes = Synchronization.Mutex<Void>(())

    package static func contains(_ computerID: String, defaults: UserDefaults = StoresInUse.settings) -> Bool {
        load(defaults).contains(computerID)
    }

    package static func add(_ computerID: String, defaults: UserDefaults = StoresInUse.settings) {
        change(defaults) { $0.insert(computerID) }
    }

    package static func retain(only computerIDs: Set<String>, defaults: UserDefaults = StoresInUse.settings) {
        change(defaults) { $0.formIntersection(computerIDs) }
    }

    private static func load(_ defaults: UserDefaults) -> Set<String> {
        Set(defaults.stringArray(forKey: defaultsKey) ?? [])
    }

    private static func change(_ defaults: UserDefaults, _ edit: (inout Set<String>) -> Void) {
        writes.withLock { _ in
            let before = load(defaults)
            var listed = before
            edit(&listed)
            guard listed != before else { return }
            defaults.set(listed.isEmpty ? nil : listed.sorted(), forKey: defaultsKey)
        }
    }
}

/// Under which pairing each computer holds this phone's confirmation key, by the computer's key.
///
/// A phone that adds a new computer signs a statement for its other computers, and each of them finds its own pairing with the phone in it.
/// The computers say the id over every session (`ConfigConsentKeyRegistry`). It's kept so that one that's off can be named, too. Nothing
/// is decided by it here: a computer refuses a statement with an id that is no longer its pairing's.
package enum ConfirmationKeyPairings {
    package struct Known: Codable, Equatable, Sendable {
        package let pairingID: String
        /// Of the confirmation key that the computer holds. The phone may have made another one since.
        package let keyFingerprint: String

        package init(pairingID: String, keyFingerprint: String) {
            self.pairingID = pairingID
            self.keyFingerprint = keyFingerprint
        }
    }

    package static let defaultsKey = "fed.computer.key-pairings"
    private static let writes = Synchronization.Mutex<Void>(())

    package static func load(_ defaults: UserDefaults = StoresInUse.settings) -> [String: Known] {
        defaults.data(forKey: defaultsKey).flatMap { try? JSONDecoder().decode([String: Known].self, from: $0) } ?? [:]
    }

    /// `known` is nil once the computer has said that it doesn't hold the key.
    package static func record(_ known: Known?, forComputer computerID: String, defaults: UserDefaults = StoresInUse.settings) {
        change(defaults) { $0[computerID] = known }
    }

    package static func retain(only computerIDs: Set<String>, defaults: UserDefaults = StoresInUse.settings) {
        change(defaults) { known in known = known.filter { computerIDs.contains($0.key) } }
    }

    private static func change(_ defaults: UserDefaults, _ edit: (inout [String: Known]) -> Void) {
        writes.withLock { _ in
            let before = load(defaults)
            var known = before
            edit(&known)
            guard known != before else { return }
            defaults.set(known.isEmpty ? nil : try? JSONEncoder().encode(known), forKey: defaultsKey)
        }
    }
}

/// The computers this phone is paired with, kept in the App Group's preferences.
///
/// They are added through QR pairing or the account's typed-code flow. A save
/// first copies stored bytes
/// this build can't read to a side key, because a computer's key can't be
/// recovered from anything else on the phone.
package enum PairedComputerList {
    package static let defaultsKey = "fed.paired.computers"
    package static let unreadableBackupKey = "fed.paired.computers.unreadable"

    /// Also drops blobs that could not be decoded and unpaired individually.
    package static func forgetDeletedAccountTrust(preferences: SharedPreferences = .current) {
        for defaults in [preferences.shared, preferences.legacy].compactMap({ $0 }) {
            defaults.removeObject(forKey: defaultsKey)
            defaults.removeObject(forKey: unreadableBackupKey)
        }
    }

    /// The saved computers, in the order they were added. Empty when none are
    /// saved or the saved bytes can't be read.
    package static func load(preferences: SharedPreferences = .current) -> [PairedComputer] {
        decoded(preferences: preferences) ?? []
    }

    private static func decoded(preferences: SharedPreferences) -> [PairedComputer]? {
        guard let data = preferences.store(forKey: defaultsKey).data(forKey: defaultsKey),
              let computers = try? JSONDecoder().decode([PairedComputer].self, from: data)
        else { return nil }
        return computers
    }

    package static func pushSenderRows(preferences: SharedPreferences = .current,
                               senderKeys: PushSenderKeyStore = .shared) throws -> [PushSenderComputer] {
        let active = Set(load(preferences: preferences).filter(\.isComplete).map(\.id))
        return try senderKeys.computers(only: active)
    }

    /// The keys of the paired computers, or nil when the saved list can't be
    /// read. Unlike `load`, it tells that apart from an empty list, for callers
    /// that delete something once no computer needs it.
    package static func savedComputerIDs(preferences: SharedPreferences = .current) -> Set<String>? {
        decoded(preferences: preferences).map { Set($0.filter(\.isComplete).map(\.id)) }
    }

    /// Retry deletions that failed during unpairing. If the saved list is
    /// unavailable, push validation trusts no sender, but cleanup must wait
    /// for a readable list rather than delete every key on a temporary error.
    ///
    /// It runs at launch, so it leaves the phone's earlier sealing keys alone.
    /// Those can't be fetched again, and they are checked after the next
    /// acknowledgement anyway.
    package static func retrySenderKeyPrune(preferences: SharedPreferences = .current,
                                    senderKeys: PushSenderKeyStore = .shared) {
        guard let computers = decoded(preferences: preferences) else { return }
        try? senderKeys.retain(only: Set(computers.filter(\.isComplete).map(\.id)))
    }

    package static func save(_ computers: [PairedComputer], preferences: SharedPreferences = .current) {
        let before = decoded(preferences: preferences) ?? []
        let defaults = preferences.store(forKey: defaultsKey)
        if let existing = defaults.data(forKey: defaultsKey),
           (try? JSONDecoder().decode([PairedComputer].self, from: existing)) == nil {
            defaults.set(existing, forKey: unreadableBackupKey)
        }
        guard let data = try? JSONEncoder().encode(computers) else { return }
        defaults.set(data, forKey: defaultsKey)
        ComputerMachineIDs.retain(only: Set(computers.map(\.id)))
        EndedPairings.retain(only: Set(computers.map(\.id)))
        AccountListedComputers.retain(only: Set(computers.map(\.id)))
        ComputersAwaitingContinue.retain(only: Set(computers.map(\.id)))
        ConfirmationKeyPairings.retain(only: Set(computers.map(\.id)))
        let senderKeys = PushSenderKeyStore.current
        for added in Set(computers.map(\.id)).subtracting(before.map(\.id)) {
            try? senderKeys.forgetEarlierPairing(ofComputer: added)
            EndedPairings.forget(added)
            ConfirmationKeyPairings.record(nil, forComputer: added)
        }
        // The computer that just left may be the last one that sealed to an
        // earlier key of this phone.
        guard !Set(before.map(\.id)).isSubset(of: computers.map(\.id)) else { return }
        try? PushSealingKey.current.forgetEarlierKeys(pairedComputers: Set(computers.filter(\.isComplete).map(\.id))) {
            try senderKeys.computer($0)?.sealKeyTaken
        }
    }

    /// The first complete computer. Its client is the one screens fall back
    /// on where nothing names a computer (`AppEnvironment.managementClient`);
    /// with none, the app has only fixtures to read, and shows the pairing
    /// page instead of the home screen.
    package static func primary(of computers: [PairedComputer]) -> PairedComputer? {
        computers.first(where: \.isComplete)
    }
}
