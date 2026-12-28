import CryptoKit
import Foundation

/// The app's store container, as the files of the push keys see it: the
/// notification extension compiles them too and has no container.
package protocol PushKeyStores {
    var pushSealingKey: PushSealingKey { get }
    var pushTapKey: PushTapKeyStore { get }
    var pushSenderKeys: PushSenderKeyStore { get }
}

extension StoresInUse {
    package static var otherPushKeys: (any PushKeyStores)? { other as? any PushKeyStores }
}

/// How long an alert can still be on its way after the key it was sealed with
/// or to was replaced. Apple keeps an alert for a phone that's off.
///
/// Times are kept in milliseconds since 1970. A clock that was set back makes
/// a key look newer, so it only stays longer.
package enum LateAlerts {
    package static let longestWay: UInt64 = 7 * 24 * 60 * 60 * 1000

    package static func milliseconds(_ date: Date) -> UInt64 {
        UInt64(max(0, (date.timeIntervalSince1970 * 1000).rounded()))
    }

    /// The milliseconds from `time` to `now`, 0 when `time` is still to come.
    package static func age(of time: UInt64, at now: Date) -> UInt64 {
        let now = milliseconds(now)
        return now > time ? now - time : 0
    }
}

/// The device's sealing keypair: notifications are sealed to its public half so
/// only this device can read them.
///
/// Two slots hold the published key and, while it is being replaced, the
/// candidate. A replaced key isn't deleted: it moves to an item of its own and
/// goes on opening alerts, because a computer that was off keeps sealing to the
/// key it last took from this phone (see `forgetEarlierKeys`).
///
/// Deliberately NOT the transport identity that dials the computer. Sealing to that
/// key would be cross-protocol reuse — one static key doing Diffie-Hellman in
/// two unrelated protocols — and would tie this key's rotation to the device's
/// identity. They are adjacent hex strings on one registry row, so the
/// substitution is a field lookup away, which is why the service string below is
/// a literal rather than "not the transport one".
package struct PushSealingKey {
    /// Distinct from the transport key's service on purpose. The keychain judges
    /// duplicates on `{class, service, account}` and IGNORES the access group,
    /// so sharing a service with a key that must stay app-private would let one
    /// write silently decide the other's sharing.
    package static let service = "io.cortexkit.alfonso.push-seal"
    package static let account = "hpke-recipient-x25519"

    /// Shared with the notification extension, which is a separate process with
    /// its own identity. Named at every keychain call: an item written without a
    /// group is private to whoever wrote it, and the extension is the party that
    /// has to read both keys during rotation.
    package static let accessGroup = "5R5846NBPW.io.cortexkit.alfonso.shared"

    /// The app's own store.
    package static var shared: PushSealingKey { StoresInUse.otherPushKeys?.pushSealingKey ?? installed }

    /// The store that code naming none uses: `shared`, unless a test has bound
    /// its own. Saving the paired list can delete earlier keys, and that save is
    /// reached from places a test can't pass a store to.
    @TaskLocal package static var injected: PushSealingKey?
    package static var current: PushSealingKey { injected ?? shared }

    /// The one of an installed phone, using the real service and shared group.
    package static let installed = PushSealingKey(
        service: service, account: account, accessGroup: accessGroup)

    /// The same items in another keychain.
    package func using(_ calls: any KeychainCalls) -> PushSealingKey {
        PushSealingKey(service: service, account: account, accessGroup: accessGroup, calls: calls, now: now)
    }

    private let service: String
    private let account: String
    private let calls: any KeychainCalls
    private let now: @Sendable () -> Date
    /// Nil writes without an access group.
    ///
    /// Tests pass nil because the test bundle is a different binary with a
    /// different identity: it holds neither the app's entitlement nor its
    /// default group, so a test naming the production group would exercise a
    /// path the app never takes. What tests can prove is the LOGIC — create
    /// once, reuse after, repair a mismatch — and the group's effect is a
    /// device-only fact regardless, since the simulator does not enforce access
    /// group entitlements at all.
    private let accessGroup: String?

    /// The service this store reads and writes under. Exposed so a test can
    /// clean up after itself without duplicating the string.
    package var serviceForTesting: String { service }

    package init(service: String, account: String, accessGroup: String?, calls: any KeychainCalls = SystemKeychainCalls(),
         now: @escaping @Sendable () -> Date = { Date() }) {
        self.service = service
        self.account = account
        self.accessGroup = accessGroup
        self.calls = calls
        self.now = now
    }

    package enum Failure: Error, Equatable {
        /// The keychain refused the operation. Carries the OSStatus, because the
        /// codes distinguish causes that need different fixes — a missing
        /// entitlement is a build problem, an interaction-not-allowed is a
        /// locked device.
        case keychain(OSStatus)
        /// Stored bytes are not a valid key. Kept separate from a keychain
        /// failure: this means the item was found and is unusable, which is a
        /// different repair from not finding it.
        case corruptStoredKey
        /// Two slots claim the same generation, so neither can safely be called
        /// the committed key and deleting either would be guesswork.
        case ambiguousRotationState
        /// The slots changed after a rotation was prepared. Refusing the delete
        /// keeps both candidates instead of removing a key a different attempt
        /// may still need.
        case rotationStateChanged
        /// Another key is already kept as the earlier key of this generation.
        /// The replaced key stays in its slot, so neither is lost.
        case earlierKeyConflict
    }

    /// Identifies the two keychain items without assigning one a permanent role.
    ///
    /// After each completed rotation only one slot remains. The empty slot then
    /// takes the next candidate, so the published key never has to move.
    fileprivate enum Slot: Int, CaseIterable {
        case first
        case second
    }

    fileprivate struct StoredKey {
        let slot: Slot
        let generation: UInt64
        let privateKey: Curve25519.KeyAgreement.PrivateKey
    }

    /// A key that was replaced. It only opens alerts and is never published.
    private struct EarlierKey {
        let generation: UInt64
        let privateKey: Curve25519.KeyAgreement.PrivateKey
        /// Milliseconds since 1970.
        let replacedAt: UInt64
    }

    /// The two keys retained while enrollment and route registration are in
    /// flight. `newPublicKeyHex` is the value those two network steps must use;
    /// `completeRotation` accepts this exact value before moving anything.
    package struct Rotation {
        fileprivate let old: StoredKey
        fileprivate let new: StoredKey

        package var newPublicKeyHex: String {
            Self.hex(new.privateKey.publicKey.rawRepresentation)
        }

        package var oldPrivateKey: Curve25519.KeyAgreement.PrivateKey { old.privateKey }
        package var newPrivateKey: Curve25519.KeyAgreement.PrivateKey { new.privateKey }

        private static func hex(_ data: Data) -> String {
            data.map { String(format: "%02x", $0) }.joined()
        }
    }

    /// The private half of the key to publish: the one the account plane last
    /// accepted in an enrollment.
    ///
    /// Chosen by the recorded enrollment, not by slot age. A rotation that stops
    /// after enrollment leaves both keys stored while the account record already
    /// holds the NEW one; publishing the older one from then on made every route
    /// registration fail with a key mismatch, and a later ordinary enrollment
    /// moved the account back to the old key. With no enrollment recorded (a
    /// device that has not enrolled since this was recorded, or never enrolled)
    /// the oldest stored key is used, which is the only key a device that never
    /// rotated has.
    ///
    /// Payload opening uses `privateKeys()` instead, because a payload may have
    /// been sealed to either key while the account plane was changing over.
    package func privateKey() throws -> Curve25519.KeyAgreement.PrivateKey {
        try publishedKey().privateKey
    }

    /// Every private half that may open an alert: the slots, committed first,
    /// then the earlier keys, newest first.
    ///
    /// The notification extension is a separate process and cannot observe the
    /// in-memory ceremony. Reading both keychain slots is what lets it open a
    /// payload delivered on either side of the account-plane update.
    ///
    /// An earlier key that can't be read is left out, so it never stops the
    /// others. A key that is both in a slot and among the earlier keys, because
    /// the app stopped while moving it, is returned once.
    ///
    /// Two slots claiming the same generation do NOT stop this. Publishing and
    /// rotation refuse that state, because they must pick one key; decryption
    /// need not pick, so it tries both. Refusing here would silence every
    /// notification until someone repaired the keychain by hand.
    package func privateKeys() throws -> [Curve25519.KeyAgreement.PrivateKey] {
        let readable = try readableKeys()
        let current = readable.isEmpty ? try ensureStoredKeys() : readable
        var seen: Set<Data> = []
        return (current.map(\.privateKey) + earlierKeys().map(\.privateKey))
            .filter { seen.insert($0.rawRepresentation).inserted }
    }

    /// The public halves of the keys in the two slots, oldest first. Earlier
    /// keys aren't among them, because none of them may be published again.
    package func storedPublicKeyHexes() throws -> [String] {
        try storedKeys().map(Self.publicHex)
    }

    /// The newest key in the two slots as the keychain returns it now, or nil
    /// when both are empty. This is the key the phone names to its computers.
    ///
    /// It can be a candidate the account hasn't accepted yet: the notification
    /// extension already opens alerts with it, and a candidate is never dropped
    /// before a newer key exists. A generation tie doesn't stop this, because
    /// both keys stay in their slots.
    package func newestPublicKeyHex() throws -> String? {
        try readableKeys().last.map(Self.publicHex)
    }

    /// Deletes the earlier keys that no paired computer seals to any more.
    ///
    /// `pairedComputers` are all computers on the paired list, and `keyTaken`
    /// gives the public key a computer last took from this phone. An earlier key
    /// goes a week (`LateAlerts`) after it was replaced and after the last of them
    /// took a newer key: until then that computer sealed to the earlier one. A
    /// computer that has taken none, or one that this phone no longer has, keeps
    /// them all.
    ///
    /// The caller must have read the paired list: one that can't be read yet
    /// looks empty, and an empty one leaves only the week to wait for.
    package func forgetEarlierKeys(pairedComputers: Set<String>, keyTaken: (String) throws -> TakenSealKey?) throws {
        let earlier = earlierKeys()
        guard !earlier.isEmpty else { return }
        var generations: [String: UInt64] = [:]
        for key in earlier { generations[Self.publicHex(key.privateKey)] = key.generation }
        for key in try readableKeys() { generations[Self.publicHex(key)] = key.generation }
        let now = now()
        var oldestTaken = UInt64.max
        for computer in pairedComputers {
            guard let taken = try keyTaken(computer), let generation = generations[taken.publicKeyHex],
                  LateAlerts.age(of: taken.since, at: now) >= LateAlerts.longestWay else { return }
            oldestTaken = min(oldestTaken, generation)
        }
        for key in earlier where pairedComputers.isEmpty || key.generation < oldestTaken {
            guard LateAlerts.age(of: key.replacedAt, at: now) >= LateAlerts.longestWay else { continue }
            let status = calls.delete(earlierQuery(generation: key.generation))
            guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure.keychain(status) }
        }
    }

    /// Once the account is gone neither slot can be reused for a new enrollment,
    /// and nothing sealed to an earlier key is for this phone's next account.
    package func forgetDeletedAccount() throws {
        // Without the access group and by their names alone, so that no item is
        // left because of its group or its content.
        var all = earlierQuery(generation: 0)
        all.removeValue(forKey: kSecAttrAccount as String)
        all.removeValue(forKey: kSecAttrAccessGroup as String)
        for account in try accounts(matching: all) where account.hasPrefix(earlierPrefix) {
            all[kSecAttrAccount as String] = account
            let status = calls.delete(all)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure.keychain(status) }
        }
        for slot in Slot.allCases { try deleteAnyGroup(slot) }
        var query = enrolledRecordQuery
        query.removeValue(forKey: kSecAttrAccessGroup as String)
        let status = calls.delete(query)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure.keychain(status) }
    }

    /// The public half of the key to publish. See `privateKey()`.
    package func publicKeyHex() throws -> String {
        Self.publicHex(try publishedKey())
    }

    /// Records that the account plane accepted this public key in an enrollment,
    /// so it is the key published from now on.
    ///
    /// Called only after an enrollment call SUCCEEDED with this key. Recording
    /// the generation rather than the key itself keeps a single source for the
    /// key material: the record can only ever point at a stored slot, never hold
    /// a second copy that could drift from it.
    package func recordEnrolled(publicKeyHex: String) throws {
        guard let key = try storedKeys().first(where: { Self.publicHex($0) == publicKeyHex }) else {
            throw Failure.rotationStateChanged
        }
        try writeEnrolledGeneration(key.generation)
    }

    /// Finishes an interrupted rotation once a route registration with the
    /// newer key has been accepted.
    ///
    /// The older key leaves its slot only when all three agree: two keys are stored,
    /// the newer one is the key the account service last accepted in an
    /// enrollment, and the route just registered used that same newer key. Then
    /// the older key can no longer be the account's key. It is kept as an
    /// earlier key, because a computer that was off may still seal to it. In
    /// any other state both keys stay in their slots.
    ///
    /// Returns whether this finished a rotation.
    @discardableResult
    package func routeRegistered(publicKeyHex: String) throws -> Bool {
        let keys = try storedKeys()
        guard keys.count == 2,
              let enrolled = try readEnrolledGeneration(),
              keys[1].generation == enrolled,
              Self.publicHex(keys[1]) == publicKeyHex
        else { return false }
        try moveToEarlierKeys(keys[0])
        return true
    }

    /// The stored key the account plane last accepted, or the oldest when no
    /// enrollment is recorded or the recorded generation is no longer stored.
    private func publishedKey() throws -> StoredKey {
        let keys = try ensureStoredKeys()
        if let enrolled = try readEnrolledGeneration(),
           let match = keys.first(where: { $0.generation == enrolled }) {
            return match
        }
        return keys[0]
    }

    private static func publicHex(_ key: StoredKey) -> String { publicHex(key.privateKey) }

    private static func publicHex(_ key: Curve25519.KeyAgreement.PrivateKey) -> String {
        key.publicKey.rawRepresentation.map { String(format: "%02x", $0) }.joined()
    }

    /// Creates a rotation candidate beside the committed key, or resumes the
    /// candidate left by an interrupted attempt.
    ///
    /// Resuming matters after enrollment has accepted the candidate: replacing
    /// it before publishing another key could leave the account pointing to a
    /// public key whose private half is no longer stored on the device.
    ///
    /// RESUMING IS SAFE ONLY BECAUSE THE ACCOUNT PLANE'S ENROLLMENT WRITE IS
    /// LAST-WRITE-WINS. A resumed attempt republishes a key the account may
    /// already hold, and that repeat is only harmless where the remote side
    /// cannot distinguish it from the first attempt. Were enrollment ever to
    /// compare the submitted key against the stored one and refuse a change,
    /// every interrupted rotation would become unrecoverable here — and nothing
    /// in this repository would look any different, because the property being
    /// relied on lives in someone else's endpoint. It is written down here
    /// because this is the only place a reader could learn the dependency exists.
    package func beginRotation() throws -> Rotation {
        var keys = try ensureStoredKeys()
        if keys.count == 1 {
            guard keys[0].generation < UInt64.max else {
                throw Failure.ambiguousRotationState
            }
            let emptySlot = try emptySlot(beside: keys[0].slot)
            _ = try createStoredKey(in: emptySlot, generation: keys[0].generation + 1)
            keys = try storedKeys()
        }

        guard keys.count == 2, keys[0].generation != keys[1].generation else {
            throw Failure.ambiguousRotationState
        }
        return Rotation(old: keys[0], new: keys[1])
    }

    /// Moves the old key out of its slot, only after the caller has confirmed
    /// route registration with `rotation.newPublicKeyHex`. It stays as an
    /// earlier key.
    ///
    /// Matching both slots again makes a delayed completion harmless: if another
    /// attempt changed either item, retaining both is safer than emptying a slot
    /// by a stale name.
    package func completeRotation(_ rotation: Rotation) throws {
        let keys = try storedKeys()
        if keys.count == 1, matches(keys[0], rotation.new) {
            return
        }
        guard keys.count == 2,
              matches(keys[0], rotation.old),
              matches(keys[1], rotation.new)
        else {
            throw Failure.rotationStateChanged
        }
        try moveToEarlierKeys(keys[0])
    }

    /// Stores the key as an earlier key first and empties its slot second. An
    /// app that stops in between has it in both places, and the next accepted
    /// route finishes the move.
    private func moveToEarlierKeys(_ key: StoredKey) throws {
        var item = earlierQuery(generation: key.generation)
        item[kSecValueData as String] = encode(EarlierKey(
            generation: key.generation, privateKey: key.privateKey, replacedAt: LateAlerts.milliseconds(now())))
        // As readable, and as tied to this phone, as the slots themselves.
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = calls.add(item)
        switch status {
        case errSecSuccess:
            break
        case errSecDuplicateItem:
            guard let held = try readEarlierKey(generation: key.generation) else { throw Failure.keychain(status) }
            guard held.privateKey.rawRepresentation == key.privateKey.rawRepresentation else {
                throw Failure.earlierKeyConflict
            }
        default:
            throw Failure.keychain(status)
        }
        try delete(key.slot)
    }

    private func ensureStoredKeys() throws -> [StoredKey] {
        let keys = try storedKeys()
        if !keys.isEmpty { return keys }
        // Above every earlier key, including one that can't be read: the
        // generation says which of two keys is the newer one.
        let newestEarlier = try earlierGenerations().first
        guard newestEarlier != UInt64.max else { throw Failure.ambiguousRotationState }
        _ = try createStoredKey(in: .first, generation: newestEarlier.map { $0 + 1 } ?? 0)
        return try storedKeys()
    }

    /// Every earlier key that can be read, newest first.
    private func earlierKeys() -> [EarlierKey] {
        ((try? earlierGenerations()) ?? []).compactMap { try? readEarlierKey(generation: $0) }
    }

    /// The generations of all earlier keys, newest first. They stand in the
    /// items' names, so they are known without reading a key. The slots and the
    /// enrolled record share the service and are told apart by their names.
    private func earlierGenerations() throws -> [UInt64] {
        var query = earlierQuery(generation: 0)
        query.removeValue(forKey: kSecAttrAccount as String)
        return try accounts(matching: query).compactMap { account in
            guard account.hasPrefix(earlierPrefix), let generation = UInt64(account.dropFirst(earlierPrefix.count)),
                  account == earlierAccount(generation) else { return nil }
            return generation
        }.sorted(by: >)
    }

    private func accounts(matching query: [String: Any]) throws -> [String] {
        let (status, accounts) = calls.copyAccounts(query)
        switch status {
        case errSecSuccess: return accounts
        case errSecItemNotFound: return []
        default: throw Failure.keychain(status)
        }
    }

    private func readEarlierKey(generation: UInt64) throws -> EarlierKey? {
        let (status, data) = calls.copyDataPreservingStatus(earlierQuery(generation: generation))
        switch status {
        case errSecSuccess:
            guard let data, let key = decodeEarlier(data), key.generation == generation else {
                throw Failure.corruptStoredKey
            }
            return key
        case errSecItemNotFound:
            return nil
        default:
            throw Failure.keychain(status)
        }
    }

    /// `PSKE`, the generation, the private key and the time it was replaced.
    private func encode(_ key: EarlierKey) -> Data {
        Self.earlierMarker + Self.bytes(key.generation) + key.privateKey.rawRepresentation + Self.bytes(key.replacedAt)
    }

    private func decodeEarlier(_ data: Data) -> EarlierKey? {
        let data = Data(data), marker = Self.earlierMarker
        guard data.count == marker.count + 8 + 32 + 8, data.starts(with: marker),
              let key = try? Curve25519.KeyAgreement.PrivateKey(rawRepresentation: data.dropFirst(marker.count + 8).prefix(32))
        else { return nil }
        return EarlierKey(generation: Self.number(data.dropFirst(marker.count).prefix(8)), privateKey: key,
                          replacedAt: Self.number(data.suffix(8)))
    }

    private static let earlierMarker = Data("PSKE".utf8)

    private static func bytes(_ number: UInt64) -> Data {
        withUnsafeBytes(of: number.bigEndian) { Data($0) }
    }

    private static func number(_ bytes: Data) -> UInt64 {
        bytes.reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
    }

    private var earlierPrefix: String { "\(account).earlier." }

    private func earlierAccount(_ generation: UInt64) -> String { earlierPrefix + String(generation) }

    /// One item for each earlier key, so that adding or deleting one can't
    /// lose another.
    private func earlierQuery(generation: UInt64) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: earlierAccount(generation),
            kSecUseDataProtectionKeychain as String: true,
        ]
        if let accessGroup { query[kSecAttrAccessGroup as String] = accessGroup }
        return query
    }

    /// The keys in the two slots, oldest first, without judging a generation tie.
    private func readableKeys() throws -> [StoredKey] {
        try Slot.allCases.compactMap { try readStoredKey(in: $0) }
            .sorted {
                if $0.generation == $1.generation { return $0.slot.rawValue < $1.slot.rawValue }
                return $0.generation < $1.generation
            }
    }

    private func storedKeys() throws -> [StoredKey] {
        let keys = try readableKeys()
        if keys.count == 2, keys[0].generation == keys[1].generation {
            throw Failure.ambiguousRotationState
        }
        return keys
    }

    private func readStoredKey(in slot: Slot) throws -> StoredKey? {
        let (status, data) = calls.copyDataPreservingStatus(baseQuery(for: slot))
        switch status {
        case errSecSuccess:
            guard let data else { throw Failure.corruptStoredKey }
            return try decode(data, in: slot)
        case errSecItemNotFound:
            return nil
        default:
            throw Failure.keychain(status)
        }
    }

    private func createStoredKey(in slot: Slot, generation: UInt64) throws -> StoredKey {
        let generated = Curve25519.KeyAgreement.PrivateKey()
        let stored = StoredKey(slot: slot, generation: generation, privateKey: generated)
        let status = calls.add(addQuery(encode(stored), for: slot))

        switch status {
        case errSecSuccess:
            return stored
        case errSecDuplicateItem:
            // A same-group duplicate can be a concurrent creator; keep it. If
            // the group-scoped read still misses, the item belongs to a different
            // group and must be replaced so the extension can reach it.
            if let existing = try readStoredKey(in: slot) { return existing }
            try deleteAnyGroup(slot)
            let retry = calls.add(addQuery(encode(stored), for: slot))
            guard retry == errSecSuccess else { throw Failure.keychain(retry) }
            return stored
        default:
            throw Failure.keychain(status)
        }
    }

    private func emptySlot(beside occupied: Slot) throws -> Slot {
        guard let slot = Slot.allCases.first(where: { $0 != occupied }) else {
            throw Failure.ambiguousRotationState
        }
        return slot
    }

    private func matches(_ lhs: StoredKey, _ rhs: StoredKey) -> Bool {
        lhs.slot == rhs.slot
            && lhs.generation == rhs.generation
            && lhs.privateKey.rawRepresentation == rhs.privateKey.rawRepresentation
    }

    /// The marker and generation let an interrupted rotation distinguish its
    /// slots after restart without a third pointer that could be updated out of
    /// step with the keys.
    private func decode(_ data: Data, in slot: Slot) throws -> StoredKey {
        let marker = Data("PSK1".utf8)
        guard data.count == marker.count + 8 + 32, data.starts(with: marker) else {
            throw Failure.corruptStoredKey
        }
        let generationBytes = data.dropFirst(marker.count).prefix(8)
        let generation = generationBytes.reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        let rawKey = data.suffix(32)
        guard let key = try? Curve25519.KeyAgreement.PrivateKey(rawRepresentation: rawKey) else {
            throw Failure.corruptStoredKey
        }
        return StoredKey(slot: slot, generation: generation, privateKey: key)
    }

    private func encode(_ key: StoredKey) -> Data {
        var data = Data("PSK1".utf8)
        var generation = key.generation.bigEndian
        withUnsafeBytes(of: &generation) { data.append(contentsOf: $0) }
        data.append(key.privateKey.rawRepresentation)
        return data
    }

    /// Deletes an item WITHOUT naming an access group, so it reaches one stored
    /// under a different group than the one used today.
    private func deleteAnyGroup(_ slot: Slot) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account(for: slot),
            kSecUseDataProtectionKeychain as String: true,
        ]
        let status = calls.delete(query)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw Failure.keychain(status)
        }
    }

    private func delete(_ slot: Slot) throws {
        let status = calls.delete(baseQuery(for: slot))
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw Failure.keychain(status)
        }
    }

    /// Where the generation of the last enrolled key is recorded: a third keychain
    /// item beside the two key slots, under the same service, so a store and its
    /// record can never be separated.
    private var enrolledRecordQuery: [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: "\(account).enrolled",
            kSecUseDataProtectionKeychain as String: true,
        ]
        if let accessGroup { query[kSecAttrAccessGroup as String] = accessGroup }
        return query
    }

    private func readEnrolledGeneration() throws -> UInt64? {
        let (status, data) = calls.copyDataPreservingStatus(enrolledRecordQuery)
        switch status {
        case errSecSuccess:
            // An unreadable record is treated as no record: the fallback is the
            // oldest key, which is what was published before anything was recorded.
            guard let data, data.count == 8 else { return nil }
            return data.reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        case errSecItemNotFound:
            return nil
        default:
            throw Failure.keychain(status)
        }
    }

    private func writeEnrolledGeneration(_ generation: UInt64) throws {
        var bigEndian = generation.bigEndian
        let data = withUnsafeBytes(of: &bigEndian) { Data($0) }
        let query = enrolledRecordQuery
        try Self.upsert(
            update: {
                calls.update(query, [kSecValueData as String: data])
            },
            add: {
                var add = query
                add[kSecValueData as String] = data
                add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
                return calls.add(add)
            })
    }

    /// Writes an item that may or may not exist yet: update it, and add it only
    /// when there is nothing to update.
    ///
    /// A duplicate from the add means another writer created the item between
    /// the two calls, so the update is retried rather than reported. Reporting it
    /// lost the enrolled-key record, and without that record the device publishes
    /// a key the account no longer holds.
    package static func upsert(update: () -> OSStatus, add: () -> OSStatus) throws {
        let updated = update()
        if updated == errSecSuccess { return }
        guard updated == errSecItemNotFound else { throw Failure.keychain(updated) }
        let added = add()
        if added == errSecSuccess { return }
        if added == errSecDuplicateItem {
            let retried = update()
            guard retried == errSecSuccess else { throw Failure.keychain(retried) }
            return
        }
        throw Failure.keychain(added)
    }

    private func account(for slot: Slot) -> String {
        switch slot {
        case .first: account
        case .second: "\(account).rotation"
        }
    }

    private func baseQuery(for slot: Slot) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account(for: slot),
            kSecUseDataProtectionKeychain as String: true,
        ]
        if let accessGroup { query[kSecAttrAccessGroup as String] = accessGroup }
        return query
    }

    private func addQuery(_ data: Data, for slot: Slot) -> [String: Any] {
        var query = baseQuery(for: slot)
        query[kSecValueData as String] = data
        // A push can arrive while the phone is locked, and the extension has to
        // open it then. This is the least available class that still permits
        // that, and ThisDeviceOnly keeps the key out of any backup.
        query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return query
    }
}
