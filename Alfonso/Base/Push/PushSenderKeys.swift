import CryptoKit
import Foundation
import Synchronization

/// The secret that a computer's vault and this phone share for one sender key.
/// It never leaves the Keychain: only its id is ever sent or logged.
package struct PushSecret: Codable, Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    package static let byteCount = 32

    package let bytes: Data

    package init?(bytes: Data) {
        guard bytes.count == Self.byteCount else { return nil }
        self.bytes = bytes
    }

    package init(from decoder: any Decoder) throws {
        let values = try decoder.singleValueContainer()
        guard let secret = PushSecret(bytes: try values.decode(Data.self)) else {
            throw DecodingError.dataCorruptedError(in: values, debugDescription: "not \(Self.byteCount) bytes")
        }
        self = secret
    }

    package func encode(to encoder: any Encoder) throws {
        var value = encoder.singleValueContainer()
        try value.encode(bytes)
    }

    /// Names the secret to the computer, which has to have derived the same one.
    package var id: Data { Data(SHA256.hash(data: Data("ck-push-psk-id-v1".utf8) + bytes).prefix(8)) }
    package var idHex: String { HexEncoding.encode(id) }

    // So that printing a record that holds one doesn't print it.
    package var description: String { "PushSecret(\(idHex))" }
    package var customMirror: Mirror { Mirror(self, children: ["id": idHex]) }
}

/// One key a paired computer's prefrontal may seal pushes with, as that computer
/// listed it over its own pinned session.
///
/// A signed push names its sender by `keyID`, and the phone verifies the
/// seal with `publicKey`. The key id is only a selector: the HPKE tag over the
/// full public key is what proves the computer sealed the push.
package struct PushSenderKey: Codable, Equatable, Sendable {
    /// Where the key is in the computer's rotation. Every listed key opens a
    /// push; the state is kept so the phone can say which key it holds when
    /// it acknowledges them.
    ///
    /// A string-backed value rather than a closed enum: prefrontal may name a state
    /// this build doesn't know. Such a key is still stored, its state is kept
    /// unchanged in the Keychain record, and pushes it sealed still open; an
    /// unknown state must never make the whole listing undecodable.
    package struct State: RawRepresentable, Codable, Hashable, Sendable {
        package let rawValue: String

        package init(rawValue: String) {
            self.rawValue = rawValue
        }

        package static let current = State(rawValue: "current")
        package static let next = State(rawValue: "next")
        package static let retiring = State(rawValue: "retiring")
    }

    /// The first 8 bytes of SHA-256 over `publicKey`, exactly as the envelope
    /// carries it (`SealedPushPayload.keyID(for:)`).
    package let keyID: Data
    /// The sender's raw 32-byte X25519 public key.
    package let publicKey: Data
    package let state: State
    /// The secret for version 3 pushes sealed with this key. The listing doesn't
    /// have it: the computer's vault gives it to the phone apart from that.
    package var secret: PushSecret? = nil

    /// The key id as lowercase hex, the spelling prefrontal and the vault use.
    package var keyIDHex: String { HexEncoding.encode(keyID) }

    package init(keyID: Data, publicKey: Data, state: State, secret: PushSecret? = nil) {
        self.keyID = keyID
        self.publicKey = publicKey
        self.state = state
        self.secret = secret
    }
}

/// A sender key its computer no longer lists. An alert sealed with it can still
/// be on its way, so it opens alerts for a while longer. It is never
/// acknowledged.
package struct RetiredPushSenderKey: Codable, Equatable, Sendable {
    package let key: PushSenderKey
    /// When a listing first came without the key, in milliseconds since 1970.
    package let missingSince: UInt64

    package func opensAlerts(at now: Date) -> Bool {
        // A time far ahead comes from a clock that was wrong and has been set
        // right since. Waiting for it would trust a withdrawn key that long.
        missingSince <= LateAlerts.milliseconds(now) + LateAlerts.longestWay
            && LateAlerts.age(of: missingSince, at: now) <= LateAlerts.longestWay
    }

    package init(key: PushSenderKey, missingSince: UInt64) {
        self.key = key
        self.missingSince = missingSince
    }
}

/// The public sealing key a computer took from the phone, and when.
package struct TakenSealKey: Codable, Equatable, Sendable {
    /// Lowercase hex.
    package let publicKeyHex: String
    /// When the computer first took this key, in milliseconds since 1970. Until
    /// then it sealed to an earlier one, and such an alert can still be on its way.
    package let since: UInt64

    package init(publicKeyHex: String, since: UInt64) {
        self.publicKeyHex = publicKeyHex
        self.since = since
    }
}

/// What the phone keeps for one paired computer so a version 2 push can be
/// opened and routed using only the sender keys available to the notification
/// extension, without depending on loading the paired list.
package struct PushSenderComputer: Codable, Equatable, Sendable {
    /// The computer's pinned static key as lowercase hex (`PairedComputer.id`).
    /// A version 2 push routes to the computer whose key verified it, so the
    /// record is keyed by the identity the pairing pinned, never by machine ID.
    package let computerID: String
    /// The machine ID the computer's Callosum gave in its hello, when known.
    /// A verified push whose sealed `machineId` disagrees with it is refused.
    package var machineID: String?
    /// The keys the computer listed last, which are the ones the phone
    /// acknowledges.
    package var keys: [PushSenderKey]
    /// Keys the computer listed before, kept apart from `keys` so that nothing
    /// but opening an alert takes them for current ones.
    package var retired: [RetiredPushSenderKey] = []
    /// The sealing key this computer last took from the phone. The phone keeps
    /// the sealing keys that are older than it only for other computers. Nil for
    /// a computer that has taken none.
    package var sealKeyTaken: TakenSealKey? = nil
    /// Public keys that a computer which was unpaired held, too: one of the two
    /// was restored from the other's backup. They count while this computer
    /// lists them, but are never retired, because then only the unpaired one
    /// could still seal with them.
    package var heldByUnpaired: [Data] = []

    private enum CodingKeys: String, CodingKey {
        case computerID, machineID, keys, retired, sealKeyTaken, heldByUnpaired
    }

    /// The key an alert naming `keyID` is verified with.
    package func openingKey(_ keyID: Data, at now: Date) -> PushSenderKey? {
        keys.first { $0.keyID == keyID }
            ?? retired.first { $0.key.keyID == keyID && $0.opensAlerts(at: now) }?.key
    }

    package init(computerID: String, machineID: String? = nil, keys: [PushSenderKey], retired: [RetiredPushSenderKey] = [], sealKeyTaken: TakenSealKey? = nil, heldByUnpaired: [Data] = []) {
        self.computerID = computerID
        self.machineID = machineID
        self.keys = keys
        self.retired = retired
        self.sealKeyTaken = sealKeyTaken
        self.heldByUnpaired = heldByUnpaired
    }
}

extension PushSenderComputer {
    /// Earlier versions wrote records with the first three members only.
    package init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            computerID: try values.decode(String.self, forKey: .computerID),
            machineID: try values.decodeIfPresent(String.self, forKey: .machineID),
            keys: try values.decode([PushSenderKey].self, forKey: .keys),
            retired: try values.decodeIfPresent([RetiredPushSenderKey].self, forKey: .retired) ?? [],
            sealKeyTaken: try values.decodeIfPresent(TakenSealKey.self, forKey: .sealKeyTaken),
            heldByUnpaired: try values.decodeIfPresent([Data].self, forKey: .heldByUnpaired) ?? [])
    }
}

/// Keeps a retirement handler registered until it is cancelled or released.
/// A handler that has already begun can still be running when `cancel`
/// returns.
package final class RetirementRegistration: Sendable {
    private let removal: Synchronization.Mutex<(@Sendable () -> Void)?>

    package init(_ remove: @escaping @Sendable () -> Void) {
        removal = Synchronization.Mutex(remove)
    }

    package func cancel() {
        let remove = removal.withLock { removal -> (@Sendable () -> Void)? in
            defer { removal = nil }
            return removal
        }
        remove?()
    }

    deinit { cancel() }
}

/// A client keeps this exact pairing for its entire life. Writer-path checks
/// never need the store lock, which can be held by a Keychain operation.
package final class PushPairingLifetime: Sendable {
    package let generation = UUID()

    private struct State {
        var invalidated = false
        var observers: [UUID: AsyncStream<Void>.Continuation] = [:]
        var retirements: [UUID: @Sendable () -> Void] = [:]
    }

    private let state = Synchronization.Mutex(State())

    package var isCurrent: Bool { state.withLock { !$0.invalidated } }

    package func invalidations() -> AsyncStream<Void> {
        let id = UUID()
        let (stream, continuation) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        continuation.onTermination = { [weak self] _ in
            self?.state.withLock { $0.observers[id] = nil }
        }
        let alreadyInvalidated = state.withLock {
            guard !$0.invalidated else { return true }
            $0.observers[id] = continuation
            return false
        }
        if alreadyInvalidated { Self.signal(continuation) }
        return stream
    }

    /// Runs `handler` once when this pairing is retired, on the thread that
    /// retires it and before that thread does any Keychain work, or at once if
    /// the pairing is already retired. No lock is held while it runs. It is for
    /// stopping something that cannot wait for `invalidations()` to be
    /// delivered, and must return quickly.
    package func onRetirement(_ handler: @escaping @Sendable () -> Void) -> RetirementRegistration {
        let id = UUID()
        let alreadyRetired = state.withLock {
            guard !$0.invalidated else { return true }
            $0.retirements[id] = handler
            return false
        }
        if alreadyRetired { handler() }
        return RetirementRegistration { [weak self] in
            // Handed out of the lock, so whatever the handler holds is
            // released after it.
            _ = self?.state.withLock { $0.retirements.removeValue(forKey: id) }
        }
    }

    /// Marks the pairing retired and runs its handlers. Call it without a lock.
    fileprivate func retire() {
        let handlers = state.withLock {
            $0.invalidated = true
            let handlers = Array($0.retirements.values)
            $0.retirements.removeAll()
            return handlers
        }
        handlers.forEach { $0() }
    }

    fileprivate func invalidate() -> [AsyncStream<Void>.Continuation] {
        state.withLock {
            $0.invalidated = true
            let observers = Array($0.observers.values)
            $0.observers.removeAll()
            return observers
        }
    }

    fileprivate static func signal(_ observer: AsyncStream<Void>.Continuation) {
        observer.yield()
        observer.finish()
    }

    package init() {}
}

/// Paired computers' push sender keys, kept in the Keychain group the
/// notification extension shares with the app.
///
/// One Keychain item per computer, so replacing one computer's keys can never
/// lose another's: two computers' sessions can become ready at the same time,
/// and a single item rewritten by both would keep only the last writer's view.
/// The app writes; the extension and the app's push handlers only read.
package struct PushSenderKeyStore: Sendable {
    /// Its own service, apart from the sealing key's: the Keychain judges
    /// duplicates on class, service and account, never the access group, so
    /// sharing the sealing key's service would let one item collide with it.
    package static let service = "io.cortexkit.alfonso.push-sender-keys"

    /// The app's own store.
    package static var shared: PushSenderKeyStore { StoresInUse.otherPushKeys?.pushSenderKeys ?? installed }

    /// The one of an installed phone, in the group the extension reads.
    package static let installed = PushSenderKeyStore(
        service: service, accessGroup: PushSealingKey.accessGroup)

    /// The store that code naming none writes to: `shared`, unless a test has
    /// bound one of its own for the duration of a test. Saving the paired list
    /// prunes this store, and that save is reached from deep inside settings
    /// loads a test can't pass a store to, so binding is what keeps every test
    /// off the shared Keychain item. Task-local, so tests running at the same
    /// time each see only their own binding.
    @TaskLocal package static var injected: PushSenderKeyStore?
    package static var current: PushSenderKeyStore { injected ?? shared }

    private let service: String
    private let calls: any KeychainCalls
    /// Tells this store's pairings from another store's in `lifetimes`. The
    /// service, except for a store in another keychain: there the service is
    /// the same and the pairings aren't.
    private let pairings: String
    /// Nil writes without an access group, which is what tests use: the test
    /// bundle doesn't hold the app's entitlement (see `PushSealingKey`).
    private let accessGroup: String?
    private let now: @Sendable () -> Date

    package init(service: String, accessGroup: String?, now: @escaping @Sendable () -> Date = { Date() }) {
        self.init(service: service, accessGroup: accessGroup, calls: SystemKeychainCalls(), pairings: service, now: now)
    }

    private init(service: String, accessGroup: String?, calls: any KeychainCalls, pairings: String,
                 now: @escaping @Sendable () -> Date) {
        self.service = service
        self.accessGroup = accessGroup
        self.calls = calls
        self.pairings = pairings
        self.now = now
    }

    /// The same items in another keychain, named so that its pairings are kept
    /// apart from this store's.
    package func using(_ calls: any KeychainCalls, named name: String) -> PushSenderKeyStore {
        PushSenderKeyStore(service: service, accessGroup: accessGroup, calls: calls, pairings: "\(service) \(name)",
                           now: now)
    }

    /// The service this store reads and writes under, so a test can tell its
    /// own store from `shared`.
    package var serviceForTesting: String { service }

    package enum Failure: Error, Equatable {
        /// The Keychain refused the operation, with its status code.
        case keychain(OSStatus)
        /// A key's id is not the first 8 bytes of SHA-256 over its public key.
        /// Such a key could never verify the pushes that name it, and storing it
        /// would let one computer's listing claim another key's id.
        case keyIDMismatch
        /// A public key that is not a 32-byte X25519 key.
        case invalidPublicKey
        /// A stored record that can't be decoded.
        case corruptRecord
        /// The writer belongs to a pairing that was removed.
        case pairingChanged
    }

    /// Serializes this process's read-modify-write of one computer's record, so
    /// recording a machine ID and replacing the keys at the same moment can't
    /// drop either. Only the app writes, so a lock inside one process suffices.
    ///
    /// It is also held while a pairing's lifetime is created and while a
    /// removal cleans up, so neither can happen in the middle of the other.
    private static let writes = Synchronization.Mutex<Void>(())
    /// Every pairing's lifetime, by store (`pairings`) and computer. Changed only while
    /// `writes` is held, in that order, but read without it: this lock is held
    /// only for the map, never during Keychain work or a handler. An entry can
    /// already be retired, when its removal has yet to reach the store.
    private static let lifetimes = Synchronization.Mutex<[String: [String: PushPairingLifetime]]>([:])

    /// A client holds this from construction, so work from an old client
    /// cannot claim the identity of a later pairing of the same computer.
    package func pairingGeneration(forComputer computerID: String) -> UUID {
        pairingLifetime(forComputer: computerID).generation
    }

    package func pairingLifetime(forComputer computerID: String) -> PushPairingLifetime {
        let id = Self.normalized(computerID)
        return Self.writes.withLock { _ in
            Self.lifetimes.withLock { lifetimes in
                // One that is retired but not yet removed is returned as it is.
                // The caller came before the removal, whose pairing is over.
                if let lifetime = lifetimes[pairings]?[id] { return lifetime }
                let lifetime = PushPairingLifetime()
                lifetimes[pairings, default: [:]][id] = lifetime
                return lifetime
            }
        }
    }

    package func isCurrentPairingGeneration(_ generation: UUID, forComputer computerID: String) -> Bool {
        isCurrent(generation, normalizedID: Self.normalized(computerID))
    }

    /// False from the moment the pairing is retired, even while its entry and
    /// its Keychain row are still waiting to be removed.
    private func isCurrent(_ generation: UUID, normalizedID id: String) -> Bool {
        guard let lifetime = Self.lifetimes.withLock({ $0[pairings]?[id] }) else { return false }
        return lifetime.generation == generation && lifetime.isCurrent
    }

    /// The lifetimes of computers that are not in `kept`.
    private func lifetimes(except kept: Set<String>) -> [PushPairingLifetime] {
        Self.lifetimes.withLock { ($0[pairings] ?? [:]).filter { !kept.contains($0.key) }.map(\.value) }
    }

    /// Replaces the computer's whole key set with `keys`, keeping its machine ID
    /// and the sealing key it took.
    ///
    /// A key keeps the secret that is stored with it, because a listing never
    /// has one.
    ///
    /// Stored keys that `keys` no longer has go on opening alerts for a week
    /// (`RetiredPushSenderKey`), except those an unpaired computer held, too.
    /// One that is listed again is an ordinary key.
    ///
    /// Refuses the whole set, storing nothing, when any key is malformed or its
    /// id isn't the digest of its public key: a partial set would leave the
    /// phone holding keys it never checked.
    package func replaceKeys(_ keys: [PushSenderKey], forComputer computerID: String, generation: UUID? = nil) throws {
        for key in keys {
            guard key.publicKey.count == 32,
                  let publicKey = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: key.publicKey)
            else { throw Failure.invalidPublicKey }
            guard SealedPushPayload.keyID(for: publicKey) == key.keyID else {
                throw Failure.keyIDMismatch
            }
        }
        let id = Self.normalized(computerID)
        try Self.writes.withLock { _ in
            if let generation, !isCurrent(generation, normalizedID: id) { throw Failure.pairingChanged }
            var record = try read(id) ?? PushSenderComputer(computerID: id, machineID: nil, keys: [])
            let now = now(), time = LateAlerts.milliseconds(now)
            var seen = Set(keys.map(\.publicKey))
            let secrets = Dictionary((record.keys + record.retired.map(\.key)).compactMap { key in
                key.secret.map { (key.publicKey, $0) }
            }, uniquingKeysWith: { first, _ in first })
            let unlisted = record.keys.filter { !record.heldByUnpaired.contains($0.publicKey) }
            // The ones already retired come first and keep their time.
            record.retired = (record.retired + unlisted.map { RetiredPushSenderKey(key: $0, missingSince: time) })
                .filter { $0.opensAlerts(at: now) && seen.insert($0.key.publicKey).inserted }
            record.keys = keys.map { key in
                var key = key
                key.secret = key.secret ?? secrets[key.publicKey]
                return key
            }
            try write(record)
        }
    }

    /// Stores the secrets the computer's vault gave the phone, by the id of the
    /// sender key each belongs to. One for a key that isn't listed is left out.
    package func recordSecrets(_ secrets: [Data: PushSecret], forComputer computerID: String, generation: UUID) throws {
        let id = Self.normalized(computerID)
        try Self.writes.withLock { _ in
            guard isCurrent(generation, normalizedID: id) else { throw Failure.pairingChanged }
            guard let before = try read(id) else { return }
            var record = before
            for index in record.keys.indices {
                record.keys[index].secret = secrets[record.keys[index].keyID] ?? record.keys[index].secret
            }
            if record != before { try write(record) }
        }
    }

    /// Records the computer's machine ID beside its keys, unless the pairing
    /// has one already: what the app remembers (`remembered`) comes first, then
    /// what stands here. `persistLabel` gets the ID that counts.
    package func recordMachineID(_ machineID: String, forComputer computerID: String, generation: UUID? = nil,
                         remembered: () -> String? = { nil }, persistLabel: (String) -> Void = { _ in }) throws {
        let id = Self.normalized(computerID)
        try Self.writes.withLock { _ in
            if let generation, !isCurrent(generation, normalizedID: id) { throw Failure.pairingChanged }
            var kept = remembered() ?? machineID
            // Even a Keychain failure can leave the label available to Settings.
            defer { persistLabel(kept) }
            var record = try read(id) ?? PushSenderComputer(computerID: id, machineID: nil, keys: [])
            kept = remembered() ?? record.machineID ?? machineID
            guard record.machineID != kept else { return }
            record.machineID = kept
            try write(record)
        }
    }

    /// Records the public sealing key the computer has just taken from the
    /// phone. Refused once the pairing that sent it is over, so a later pairing
    /// of the same computer starts without one.
    package func recordSealKeyTaken(_ publicKeyHex: String, forComputer computerID: String, generation: UUID) throws {
        let id = Self.normalized(computerID)
        try Self.writes.withLock { _ in
            guard isCurrent(generation, normalizedID: id) else { throw Failure.pairingChanged }
            var record = try read(id) ?? PushSenderComputer(computerID: id, machineID: nil, keys: [])
            guard record.sealKeyTaken?.publicKeyHex != publicKeyHex else { return }
            record.sealKeyTaken = TakenSealKey(publicKeyHex: publicKeyHex, since: LateAlerts.milliseconds(now()))
            try write(record)
        }
    }

    /// The stored record for one computer, or nil when there is none.
    package func computer(_ computerID: String) throws -> PushSenderComputer? {
        try read(Self.normalized(computerID))
    }

    /// Every stored computer, in no particular order.
    package func computers() throws -> [PushSenderComputer] {
        try storedComputerIDs().compactMap { try read($0) }
    }

    /// Read only rows whose computer is still paired. A leftover Keychain
    /// row is not a trust grant, and should not block reads of current rows.
    package func computers(only computerIDs: Set<String>) throws -> [PushSenderComputer] {
        try computerIDs.sorted().compactMap { try read($0) }
    }

    /// Forgets every computer whose id is not in `computerIDs`.
    ///
    /// Each pairing ends at one instant, when its lifetime is marked retired.
    /// From then on no generation check passes and no writer holding that
    /// generation can store anything. The first step does this for every
    /// removed pairing without waiting for a writer.
    ///
    /// The removal itself takes effect while `writes` is held: the entries
    /// leave the map and their Keychain rows are deleted in one turn, so a
    /// later pairing of the same computer finds neither. A lifetime can still
    /// be created between the first step and that turn. The turn begins its
    /// cleanup only if every removed lifetime is retired; otherwise it gives
    /// `writes` up, retires those, and tries again, because their handlers must
    /// not run under a lock. Creating one needs `writes`, so none can appear
    /// once the cleanup has begun.
    package func retain(only computerIDs: Set<String>, persistLabels: () -> Void = {}) throws {
        let kept = Set(computerIDs.map(Self.normalized))
        var observers: [AsyncStream<Void>.Continuation] = []
        defer { observers.forEach(PushPairingLifetime.signal) }
        var unretired = lifetimes(except: kept)
        repeat {
            unretired.forEach { $0.retire() }
            unretired = try Self.writes.withLock { _ in
                let removed = lifetimes(except: kept)
                let late = removed.filter(\.isCurrent)
                guard late.isEmpty else { return late }
                for lifetime in removed { observers += lifetime.invalidate() }
                Self.lifetimes.withLock {
                    let left = ($0[pairings] ?? [:]).filter { kept.contains($0.key) }
                    $0[pairings] = left.isEmpty ? nil : left
                }
                defer { persistLabels() }
                let stored = try storedComputerIDs()
                let gone = stored.filter { !kept.contains($0) }
                // First, so that a failure leaves the row for the next try.
                try stopRetiring(keysOf: gone, in: stored.filter(kept.contains))
                for id in gone {
                    let status = calls.delete(query(for: id))
                    guard status == errSecSuccess || status == errSecItemNotFound else {
                        throw Failure.keychain(status)
                    }
                }
                return []
            }
        } while !unretired.isEmpty
    }

    /// Drops the row that an earlier pairing of `computerID` can have left
    /// behind, when the Keychain refused to delete it. Its keys and what it noted
    /// must not count for the pairing that begins now.
    package func forgetEarlierPairing(ofComputer computerID: String) throws {
        let id = Self.normalized(computerID)
        try Self.writes.withLock { _ in
            let status = calls.delete(query(for: id))
            guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure.keychain(status) }
        }
    }

    /// A computer restored from another's backup holds the same keys. Once one
    /// of the two is unpaired, a key that the other stops listing can come only
    /// from the unpaired one. Call it while `writes` is held.
    private func stopRetiring(keysOf gone: [String], in kept: [String]) throws {
        let keys = Set(gone.flatMap { id -> [Data] in
            guard let row = try? read(id) else { return [] }
            return row.keys.map(\.publicKey) + row.retired.map(\.key.publicKey)
        })
        guard !keys.isEmpty else { return }
        for id in kept {
            guard let before = try? read(id) else { continue }
            var row = before
            row.retired.removeAll { keys.contains($0.key.publicKey) }
            row.heldByUnpaired += row.keys.map(\.publicKey).filter {
                keys.contains($0) && !before.heldByUnpaired.contains($0)
            }
            if row != before { try write(row) }
        }
    }

    /// Computer ids are pinned keys in hex, so two spellings of one key are one
    /// computer, as `PairedComputer.id` treats them.
    private static func normalized(_ computerID: String) -> String {
        computerID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// The accounts of every item under this service. Listed through their
    /// attributes and then read one at a time, because a single query asking
    /// for every item's data is not supported by every Keychain implementation.
    private func storedComputerIDs() throws -> [String] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecUseDataProtectionKeychain as String: true,
        ]
        if let accessGroup { query[kSecAttrAccessGroup as String] = accessGroup }
        let (status, accounts) = calls.copyAccounts(query)
        switch status {
        case errSecSuccess:
            return accounts
        case errSecItemNotFound:
            return []
        default:
            throw Failure.keychain(status)
        }
    }

    private func read(_ computerID: String) throws -> PushSenderComputer? {
        let (status, data) = calls.copyDataPreservingStatus(query(for: computerID))
        switch status {
        case errSecSuccess:
            guard let data,
                  let record = try? JSONDecoder().decode(PushSenderComputer.self, from: data),
                  record.computerID == computerID
            else { throw Failure.corruptRecord }
            return record
        case errSecItemNotFound:
            return nil
        default:
            throw Failure.keychain(status)
        }
    }

    private func write(_ record: PushSenderComputer) throws {
        let data = try JSONEncoder().encode(record)
        let query = query(for: record.computerID)
        try PushSealingKey.upsert(
            update: {
                calls.update(query, [kSecValueData as String: data])
            },
            add: {
                var add = query
                add[kSecValueData as String] = data
                // Readable by the extension while the phone is locked, once it
                // has been unlocked since boot, which is when the sealing key
                // itself becomes readable. Kept off backups: a restored phone
                // reads every computer's keys again on its next connection.
                add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
                return calls.add(add)
            })
    }

    private func query(for computerID: String) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: computerID,
            kSecUseDataProtectionKeychain as String: true,
        ]
        if let accessGroup { query[kSecAttrAccessGroup as String] = accessGroup }
        return query
    }
}
