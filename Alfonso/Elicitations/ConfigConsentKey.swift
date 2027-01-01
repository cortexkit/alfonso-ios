import CryptoKit
import Foundation
import LocalAuthentication
import Observation
import Security
import SignedKit

/// Whether this build may make, register or sign with the consent key.
///
/// Decided when the app is compiled. A simulator has no Secure Enclave, and
/// Callosum refuses every registration that doesn't come from a release build
/// on a real iPhone, so a simulator build never makes the key, never
/// registers one, never declares the `config-plan` card feature and never
/// offers Approve on a settings-change card.
enum ConfigConsentBuild {
    static let canSign: Bool = {
        #if targetEnvironment(simulator)
        return false
        #else
        return true
        #endif
    }()
}

/// What Callosum's consent key replies tell this phone about one computer:
/// the computer's static key, this phone's own fingerprint and its current
/// pairing. These are three of the members the phone signs.
struct ConfigConsentComputerFacts: Equatable, Sendable {
    /// The computer's static public key, 64 lowercase hex digits.
    let computer: String
    /// This phone's peer fingerprint, 32 lowercase hex digits.
    let deviceFingerprint: String
    /// The phone's current pairing, `<incarnation>:<ceremony counter>`.
    let pairingID: String
}

/// One reply of `callosum.consent_key_status` or
/// `callosum.consent_key_register`. Everything that the app uses is checked. Other
/// members pass, because a newer computer can send more, and a phone that refused
/// such a reply could no longer approve settings there.
struct ConfigConsentKeyReply: Equatable, Sendable {
    let facts: ConfigConsentComputerFacts
    /// `none`, `registered`, `already_registered` or `replaced`.
    let state: String
    /// The registered key's fingerprint (SHA-256 of its SEC1 bytes, lowercase
    /// hex). Nil exactly when the state is `none`.
    let keyFingerprint: String?

    /// The first check a reply fails, named for the connection log by the
    /// member, never with its value.
    struct Unreadable: Error, Equatable {
        let check: String
    }

    init?(data: Data) {
        do { try self.init(reading: data) } catch { return nil }
    }

    init(reading data: Data) throws(Unreadable) {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw Unreadable(check: "notObject")
        }
        guard let computer = object["computer"] as? String, Self.isHex(computer, length: 64) else {
            throw Unreadable(check: "computer")
        }
        guard let device = object["device_fingerprint"] as? String, Self.isHex(device, length: 32) else {
            throw Unreadable(check: "device_fingerprint")
        }
        guard let pairing = object["pairing_id"] as? String,
              pairing.range(of: #"\A[^\s:]+:(0|[1-9][0-9]*)\z"#, options: .regularExpression) != nil
        else { throw Unreadable(check: "pairing_id") }
        guard let state = object["state"] as? String,
              ["none", "registered", "already_registered", "replaced"].contains(state)
        else { throw Unreadable(check: "state") }
        if state == "none" {
            guard object["fingerprint"] == nil else { throw Unreadable(check: "fingerprint") }
            keyFingerprint = nil
        } else {
            guard let fingerprint = object["fingerprint"] as? String, Self.isHex(fingerprint, length: 64) else {
                throw Unreadable(check: "fingerprint")
            }
            keyFingerprint = fingerprint
        }
        self.state = state
        facts = ConfigConsentComputerFacts(computer: computer, deviceFingerprint: device, pairingID: pairing)
    }

    private static func isHex(_ text: String, length: Int) -> Bool {
        text.utf8.count == length && text.utf8.allSatisfy { (0x30...0x39).contains($0) || (0x61...0x66).contains($0) }
    }
}

/// The keychain that holds the consent key: the device keychain, in an
/// access group only the main app is entitled to.
///
/// The app's default group is shared with the share extension, so an item
/// there could be replaced by code running in that extension with a key it
/// made itself, and the app would then register that key. This group is
/// listed in the app's entitlements alone (`project.yml`), after the
/// default group so the default doesn't change, and every query names it.
/// It is `AppPrivateKeychain.group`, which also holds the other items the
/// extensions must never read. The consent key has always lived here, so it
/// has no default-group copy to move and is never read from there.
struct ConfigConsentKeychain: SecretKeychain {
    static let accessGroup = AppPrivateKeychain.group
    var calls: any KeychainCalls = AppStores.current.keychain.calls

    /// The query every read, add and delete starts from.
    static func baseQuery(service: String, account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrAccessGroup as String: accessGroup,
            kSecUseDataProtectionKeychain as String: true,
            kSecAttrSynchronizable as String: false,
        ]
    }

    func read(service: String, account: String) throws(SecretFault) -> Data? {
        let (status, item) = calls.copyDataPreservingStatus(Self.baseQuery(service: service, account: account))
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw .signingKeyUnavailable(.keychain(status)) }
        return item
    }

    func addIfAbsent(_ data: Data, service: String, account: String) -> OSStatus {
        var query = Self.baseQuery(service: service, account: account)
        query[kSecValueData as String] = data
        // Readable only while unlocked, never on another device or in a backup.
        query[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        return calls.add(query)
    }

    func delete(service: String, account: String) -> OSStatus {
        calls.delete(Self.baseQuery(service: service, account: account))
    }
}

/// Where the consent key lives, and the one place that creates it.
///
/// A P-256 key made in the Secure Enclave by SubcFed's
/// `SecureEnclaveP256Signer`, with `.privateKeyUsage` and `.userPresence`,
/// through the same maker as the vault's secret approval key but under its
/// own keychain item in its own access group (`ConfigConsentKeychain`), so a
/// signature made with the forwarded-mode vault's approval key can never be
/// used as a settings approval or the other way round. This key signs every
/// statement a computer's Connected Devices key book checks: settings and
/// permission records, and a fleet-mode vault's `secret.approve` envelopes.
/// Each of those has its own version tag and its own key set, so one can't
/// be read as another. The device-approval key is never used here either.
///
/// The stored item is the 65-byte public key followed by the key's own bytes.
/// Before the key is used, the public key is worked out again from the key's
/// own bytes (`derivePublicKey`) and must equal the stored one, so a stored
/// public half that doesn't belong to the key is never registered.
struct ConfigConsentKeyStore: Sendable {
    static let service = "io.cortexkit.alfonso.config-consent"
    static let account = "config-consent-p256"

    let keychain: any SecretKeychain
    let maker: any SecretApprovalKeyMaker
    /// The 65-byte public key of the key whose bytes are given, or nil when
    /// the bytes don't open a key. Never asks for Face ID.
    let derivePublicKey: @Sendable (Data) -> Data?
    /// Removes the stored item, so a key whose halves don't match can be
    /// made again.
    let deleteStored: @Sendable () -> Void
    /// Removes the tap key (`TapKeyStore`). The consent key signed for it, so
    /// it's worth nothing beside a new consent key.
    let deleteTapKey: @Sendable () -> Void

    /// The app's store: the consent keychain group and the Secure Enclave.
    static var device: ConfigConsentKeyStore {
        let keychain = ConfigConsentKeychain()
        return using(keychain)
    }

    static func using(_ keychain: ConfigConsentKeychain) -> ConfigConsentKeyStore {
        ConfigConsentKeyStore(
            keychain: keychain, maker: EnclaveApprovalKeyMaker(),
            derivePublicKey: enclavePublicKey,
            deleteStored: { _ = keychain.delete(service: service, account: account) },
            deleteTapKey: { _ = keychain.delete(service: TapKeyStore.service, account: TapKeyStore.account) })
    }

    /// The public key of a stored Secure Enclave key. Opening the key object
    /// reads its public half without using the private key, so no Face ID
    /// prompt is shown; the context is never reused.
    static func enclavePublicKey(_ keyData: Data) -> Data? {
        #if targetEnvironment(simulator)
        return nil
        #else
        let context = LAContext()
        context.touchIDAuthenticationAllowableReuseDuration = 0
        defer { context.invalidate() }
        return (try? SecureEnclave.P256.Signing.PrivateKey(
            dataRepresentation: keyData, authenticationContext: context))?.publicKey.x963Representation
        #endif
    }

    /// SHA-256 of the 65-byte SEC1 public key, lowercase hex, as Callosum
    /// reports a registered key's fingerprint.
    static func fingerprint(publicKey: Data) -> String {
        Hex.lowercase(Data(SHA256.hash(data: publicKey)))
    }

    enum Stored { case none, valid(any SecretApprovalSigner), mismatched }

    private func stored() throws(SecretFault) -> Stored {
        guard let item = try keychain.read(service: Self.service, account: Self.account) else { return .none }
        let storedPublicKey = Data(item.prefix(65))
        guard let signer = try? SecretPhoneKeyStore.signer(from: item, maker: maker),
              (try? signer.publicKeyX963()) == storedPublicKey else { return .mismatched }
        guard let derived = derivePublicKey(Data(item.dropFirst(65))) else {
            throw .signingKeyUnavailable(.corruptStoredKey)
        }
        return derived == storedPublicKey ? .valid(signer) : .mismatched
    }

    /// The stored key, when its public half belongs to it. Never creates one.
    func load() throws(SecretFault) -> (any SecretApprovalSigner)? {
        if case let .valid(signer) = try stored() { return signer }
        return nil
    }

    /// The stored key, creating it when this phone holds none. A stored item
    /// whose public half doesn't belong to its key is removed and a new key
    /// made; a key that checks out is never replaced.
    func loadOrCreate() throws(SecretFault) -> any SecretApprovalSigner {
        switch try stored() {
        case let .valid(signer): return signer
        case .mismatched: deleteStored()
        case .none: break
        }
        let made = try maker.makeKey()
        switch keychain.addIfAbsent(made.publicKey + made.keyData, service: Self.service, account: Self.account) {
        case errSecSuccess:
            deleteTapKey()
            return maker.signer(keyData: made.keyData, publicKey: made.publicKey)
        case errSecDuplicateItem:
            guard let winner = try load() else { throw .signingKeyUnavailable(.notCreatedYet) }
            return winner
        case let status:
            throw .signingKeyUnavailable(.keychain(status))
        }
    }
}

/// A client that names its current session, so a consent key registration
/// read over one session is never used after that session ends.
protocol ConfigConsentSessions: Sendable {
    var sessionsInstalled: AsyncStream<Void> { get }
    var sessionsEnded: AsyncStream<Void> { get }
    var catalogsChanged: AsyncStream<Void> { get }

    /// A number for the live session, new for each session the client
    /// installs, or nil when no session is live.
    func liveSessionSerial() async -> UInt64?
}

extension ConfigConsentSessions {
    var sessionsInstalled: AsyncStream<Void> { AsyncStream { $0.finish() } }
    var sessionsEnded: AsyncStream<Void> { AsyncStream { $0.finish() } }
    var catalogsChanged: AsyncStream<Void> { AsyncStream { $0.finish() } }
}

/// This phone's consent key registration on each paired computer, held in
/// memory and read fresh on every new session.
///
/// After each new session to a computer that offers
/// `callosum.consent_key_status`, the status is read. When it names no key,
/// or a key that isn't this phone's, this phone's key is registered. The
/// computer facts the reply carries are kept only when they name that
/// computer and this phone, and only once the computer holds this phone's
/// key. Each registration belongs to the session it was read over: it is
/// dropped when that session ends, and Approve signs with it only while that
/// session is still the live one.
@MainActor @Observable
final class ConfigConsentKeyRegistry {
    static var shared: ConfigConsentKeyRegistry { AppStores.current.configConsentKeys }

    struct Registration: Equatable, Sendable {
        let facts: ConfigConsentComputerFacts
        let keyFingerprint: String
        /// The session (`ConfigConsentSessions`) the facts were read over.
        let session: UInt64
    }

    /// One registration's lifetime, readable from the transport's last-write check.
    final class RegistrationValidity: @unchecked Sendable {
        private let lock = NSLock()
        private var valid = true

        var isValid: Bool { lock.withLock { valid } }
        fileprivate func invalidate() { lock.withLock { valid = false } }
    }

    @ObservationIgnored private let keys: ConfigConsentKeyStore
    @ObservationIgnored private let phoneFingerprint: @Sendable () async -> String?
    /// Where each registration attempt's outcome is written, and the paired
    /// computer's name it is written under.
    @ObservationIgnored private let log: ConnectionLog
    @ObservationIgnored private let computerName: @Sendable (String) -> String
    @ObservationIgnored private let settings: UserDefaults
    /// This phone's tap key and its registrations. Each is made over the
    /// session that confirmed the consent key.
    @ObservationIgnored let tapKeys: TapKeyRegistry?
    @ObservationIgnored let approvalStandings = ApprovalStandings()
    /// False on simulator builds, which never make, register or sign.
    let isEnabled: Bool
    private(set) var registrations: [String: Registration] = [:]
    /// The computers for which the newest try ended without a registration. For any other one without it, the try is still under way or
    /// waits for a session.
    private(set) var stopped = Set<String>()
    @ObservationIgnored private var registrationValidities: [String: RegistrationValidity] = [:]
    /// Counts the reads started, and the sessions ended, for each computer,
    /// so a read that a newer read or an ended session overtook can't store
    /// facts.
    @ObservationIgnored private var reads: [String: UInt64] = [:]
    private struct RegistrationLane: Hashable { let computer: String; let session: UInt64 }
    @ObservationIgnored private var registrationWaiters: [RegistrationLane: [CheckedContinuation<Void, Never>]] = [:]

    init(keys: ConfigConsentKeyStore, enabled: Bool, phoneFingerprint: @escaping @Sendable () async -> String?,
         log: ConnectionLog = .app,
         computerName: @escaping @Sendable (String) -> String = { id in
             PairedComputerList.load().first { $0.id == id }?.name ?? "unknown"
         }, tapKeys: TapKeyRegistry? = nil, settings: UserDefaults = StoresInUse.settings) {
        self.keys = keys
        self.settings = settings
        isEnabled = enabled
        self.phoneFingerprint = phoneFingerprint
        self.log = log
        self.computerName = computerName
        self.tapKeys = tapKeys
        tapKeys?.approvals = self
    }

    /// The facts kept for `computerID`, for drawing the card. Approve uses
    /// `current(computerID:client:)`, which also checks the session.
    func registration(computerID: String?) -> Registration? {
        guard isEnabled, let computerID else { return nil }
        return registrations[computerID]
    }

    func validity(for registration: Registration, computerID: String) -> RegistrationValidity? {
        guard registrations[computerID] == registration else { return nil }
        return registrationValidities[computerID]
    }

    private func replaceRegistration(_ registration: Registration?, computerID: String) {
        registrationValidities[computerID]?.invalidate()
        registrations[computerID] = registration
        registrationValidities[computerID] = registration.map { _ in RegistrationValidity() }
    }

    /// The facts to sign with for `computerID`: only while the session they
    /// were read over is still the client's live session.
    func current(computerID: String?, client: any ManagementClient) async -> Registration? {
        guard let registration = registration(computerID: computerID),
              let sessions = client as? any ConfigConsentSessions,
              await sessions.liveSessionSerial() == registration.session,
              registrations[computerID ?? ""] == registration else { return nil }
        return registration
    }

    /// Declining a presence request still checks which phone and pairing it
    /// names. Status carries those facts even when there is no approval key.
    func currentFacts(computerID: String, client: any ManagementClient, session: UInt64) async -> ConfigConsentComputerFacts? {
        if let registration = await current(computerID: computerID, client: client), registration.session == session {
            return registration.facts
        }
        guard let sessions = client as? any ConfigConsentSessions,
              await sessions.liveSessionSerial() == session,
              !Task.isCancelled,
              case let .reply(status) = await Self.readStatus(client), let phone = await phoneFingerprint(),
              Self.otherParty(in: status, computerID: computerID, phone: phone) == nil,
              await sessions.liveSessionSerial() == session, !Task.isCancelled else { return nil }
        return status.facts
    }

    /// This phone's key, when it is the one `registration` names. Never
    /// creates a key.
    func signer(for registration: Registration) -> (any SecretApprovalSigner)? {
        guard isEnabled, let signer = try? keys.load(),
              let publicKey = try? signer.publicKeyX963(),
              ConfigConsentKeyStore.fingerprint(publicKey: publicKey) == registration.keyFingerprint
        else { return nil }
        return signer
    }

    /// Drops what was read for `computerID`: its session ended (a disconnect,
    /// a network change, a new credential, new settings or unpairing).
    func sessionEnded(computerID: String) {
        reads[computerID, default: 0] += 1
        stopped.remove(computerID)
        replaceRegistration(nil, computerID: computerID)
        tapKeys?.sessionEnded(computerID: computerID)
        approvalStandings.owners[computerID]?.sessionIs(nil)
    }

    /// Drops what was read for every computer.
    func forgetAll() {
        for computerID in Set(reads.keys).union(registrations.keys).union(approvalStandings.owners.keys) {
            sessionEnded(computerID: computerID)
        }
    }

    func needsRegistration(computerID: String) -> Bool {
        isEnabled && registrations[computerID] == nil
    }

    /// Follows one computer's session events until its transport listener ends.
    /// Child tasks keep slow key reads and installation work from blocking events.
    func followSessions(
        computerID: String, client: any ManagementClient & ConfigConsentSessions,
        onInstall: @escaping @Sendable () async -> Void = {}
    ) async {
        await withDiscardingTaskGroup { group in
            group.addTask {
                guard await self.isEnabled else { return }
                for await _ in client.catalogsChanged {
                    guard !Task.isCancelled else { break }
                    await self.refreshStanding(computerID, client: client)
                    if await !self.needsRegistration(computerID: computerID),
                       await self.current(computerID: computerID, client: client) != nil {
                        await self.tapKeys?.sessionReady(computerID: computerID, client: client)
                        continue
                    }
                    await self.sessionReady(computerID: computerID, client: client)
                    await self.tapKeys?.sessionReady(computerID: computerID, client: client)
                }
            }
            group.addTask {
                for await _ in client.sessionsEnded {
                    guard !Task.isCancelled else { break }
                    await self.clearEndedSession(computerID: computerID, client: client)
                    await self.refreshStanding(computerID, client: client)
                }
            }
            for await _ in client.sessionsInstalled {
                guard !Task.isCancelled else { break }
                group.addTask { await onInstall() }
                group.addTask {
                    await self.refreshStanding(computerID, client: client)
                    await self.sessionReady(computerID: computerID, client: client)
                    await self.tapKeys?.sessionReady(computerID: computerID, client: client)
                }
            }
        }
    }

    /// End and installation events travel on separate streams. An old end
    /// must not erase a replacement registration or cancel its read.
    private func clearEndedSession(computerID: String, client: any ConfigConsentSessions) async {
        let read = reads[computerID]
        guard await client.liveSessionSerial() == nil, !Task.isCancelled, reads[computerID] == read else { return }
        sessionEnded(computerID: computerID)
    }

    /// Called for every new session to `computerID`, and again when a card
    /// needs the facts but none are kept for the live session (the keychain
    /// was locked when the session started, say). The previous facts are
    /// dropped first: a re-pair changes `pairing_id`, so nothing read before
    /// may be signed.
    ///
    /// Every stop that isn't a newer read or an ended session overtaking this
    /// one goes to the connection log, so a phone that never registers can be
    /// told apart from one that does.
    func sessionReady(computerID: String, client: any ManagementClient) async {
        guard isEnabled, let sessions = client as? any ConfigConsentSessions,
              let session = await sessions.liveSessionSerial(), !Task.isCancelled else { return }
        let lane = RegistrationLane(computer: computerID, session: session)
        await enterRegistration(lane)
        defer { leaveRegistration(lane) }
        guard await sessions.liveSessionSerial() == session, !Task.isCancelled else { return }
        await readRegistration(computerID: computerID, client: client, sessions: sessions, session: session)
        await refreshStanding(computerID, client: sessions)
    }

    private func readRegistration(computerID: String, client: any ManagementClient,
                                  sessions: any ConfigConsentSessions, session: UInt64) async {
        guard isEnabled, !Task.isCancelled else { return }
        let read = reads[computerID, default: 0] + 1
        reads[computerID] = read
        stopped.remove(computerID)
        replaceRegistration(nil, computerID: computerID)
        guard await client.isOperationAvailable(FedOperation.consentKeyStatus.rawValue) else {
            return note(.notOffered, computerID: computerID)
        }
        let status: ConfigConsentKeyReply
        switch await Self.readStatus(client) {
        case let .reply(reply): status = reply
        case let .unreadable(check): return note(.statusUnreadable, computerID: computerID, reason: check)
        }
        guard let phone = await phoneFingerprint() else { return note(.phoneUnknown, computerID: computerID) }
        guard reads[computerID] == read, !Task.isCancelled else { return }
        if let other = Self.otherParty(in: status, computerID: computerID, phone: phone) {
            return note(other, computerID: computerID)
        }
        let publicKey: Data
        do {
            publicKey = try keys.loadOrCreate().publicKeyX963()
        } catch {
            return note(.keyUnavailable, computerID: computerID, reason: Self.keyFailure(error))
        }
        let mine = ConfigConsentKeyStore.fingerprint(publicKey: publicKey)
        let held = status.keyFingerprint == mine
        let reply: ConfigConsentKeyReply
        if held {
            reply = status
        } else {
            switch await register(publicKey, mine: mine, client: client) {
            case let .reply(registered): reply = registered
            case let .refused(code):
                if reads[computerID] == read { ConfirmationKeyPairings.record(nil, forComputer: computerID, defaults: settings) }
                return note(.refused, computerID: computerID, reason: code)
            case .unconfirmed: return note(.unconfirmed, computerID: computerID)
            }
        }
        guard reads[computerID] == read else { return }
        guard reply.keyFingerprint == mine else { return note(.unconfirmed, computerID: computerID) }
        if let other = Self.otherParty(in: reply, computerID: computerID, phone: phone) {
            return note(other, computerID: computerID)
        }
        guard await sessions.liveSessionSerial() == session, reads[computerID] == read else { return }
        replaceRegistration(Registration(facts: reply.facts, keyFingerprint: mine, session: session), computerID: computerID)
        ConfirmationKeyPairings.record(.init(pairingID: reply.facts.pairingID, keyFingerprint: mine), forComputer: computerID, defaults: settings)
        note(held ? .held : .registered, computerID: computerID)
    }

    private func refreshStanding(_ computer: String, client: any ConfigConsentSessions) async {
        await approvalStandings.refresh(computer, client: client) {
            self.approvalPublicKey().map(ConfigConsentKeyStore.fingerprint(publicKey:))
        }
    }

    private func approvalPublicKey() -> Data? {
        guard isEnabled else { return nil }
        return try? keys.load()?.publicKeyX963()
    }

    // Both paths use the same lane. Otherwise the automatic read could see the old key while a tap is putting it back.
    private func enterRegistration(_ lane: RegistrationLane) async {
        if registrationWaiters[lane] != nil {
            await withCheckedContinuation { registrationWaiters[lane, default: []].append($0) }
        } else { registrationWaiters[lane] = [] }
    }

    private func leaveRegistration(_ lane: RegistrationLane) {
        if registrationWaiters[lane]?.isEmpty == false { registrationWaiters[lane]?.removeFirst().resume() }
        else { registrationWaiters[lane] = nil }
    }

    func askAgain(computerID: String, client: FedManagementClient, session: UInt64, key: String,
                  mayLeave: @escaping @Sendable () -> Bool) async -> ApprovalStanding.End {
        let lane = RegistrationLane(computer: computerID, session: session)
        await enterRegistration(lane)
        defer { leaveRegistration(lane) }
        guard client.presenceSessionSerial() == session, let publicKey = approvalPublicKey(),
              ConfigConsentKeyStore.fingerprint(publicKey: publicKey) == key, mayLeave(), !Task.isCancelled else { return .refused }
        do {
            let body = try await client.consentSessionCall(.consentKeyRegister,
                params: ["public_key": Base64URL.encode(publicKey)], session: session, mayLeave: mayLeave)
            guard let reply = ConfigConsentKeyReply(data: body), reply.keyFingerprint == key else { return .unknown }
            // This writes the same key. Keep the existing registration and its last-write check so a signature awaiting Face ID can still use them.
            return switch reply.state {
            case "registered", "already_registered": .sent
            case "none": .refused
            default: .unknown
            }
        } catch {
            let underlying = (error as? ManagementTrackedCallError)?.underlying ?? error
            return underlying is UndispatchedCallError || underlying.managementCode != nil ? .refused : .unknown
        }
    }

    private func note(_ step: ConnectionLog.ApprovalKeyStep, computerID: String, reason: String? = nil) {
        if step != .held, step != .registered { stopped.insert(computerID) }
        log.record(.approvalKey(computer: computerName(computerID), step: step, reason: reason))
    }

    func note(tapKey step: ConnectionLog.TapKeyStep, computerID: String, reason: String?) {
        log.record(.tapKey(computer: computerName(computerID), step: step, reason: reason))
    }

    /// The kind of a key failure, for the log: never a value from the key.
    static func keyFailure(_ error: any Error) -> String {
        guard case let .signingKeyUnavailable(state)? = error as? SecretFault else { return "other" }
        switch state {
        case let .keychain(status): return "keychain \(status)"
        case .unavailableOnSimulator: return "simulator"
        case .sealedStorageUnavailable: return "sealedStorage"
        case .notCreatedYet: return "notCreatedYet"
        case .corruptStoredKey: return "corruptStoredKey"
        case .authenticationRefused: return "authenticationRefused"
        case .fingerprintUnavailable: return "fingerprintUnavailable"
        }
    }

    /// The step to log when a reply names a computer other than the one it
    /// came over (`computerID` is that computer's static key, saved when it
    /// was paired) or a phone other than this one, or nil when it names both.
    /// Such a reply is never used.
    private static func otherParty(in reply: ConfigConsentKeyReply, computerID: String,
                                   phone: String) -> ConnectionLog.ApprovalKeyStep? {
        if reply.facts.computer != computerID { return .otherComputer }
        if reply.facts.deviceFingerprint != phone { return .otherPhone }
        return nil
    }

    private enum StatusRead {
        case reply(ConfigConsentKeyReply)
        /// Why the reply can't be used, for the log: a refusal's code, the
        /// check a reply that arrived fails (`ConfigConsentKeyReply.Unreadable`),
        /// or `unreadableReply` when the call ended without a body this app
        /// reads, never a value from it.
        case unreadable(String)
    }

    private static func readStatus(_ client: any ManagementClient) async -> StatusRead {
        let body: Data
        do {
            body = try await client.call(method: FedOperation.consentKeyStatus.rawValue, params: [:])
        } catch {
            return .unreadable(error.managementCode.map { "refused \($0)" } ?? "unreadableReply")
        }
        do {
            return .reply(try ConfigConsentKeyReply(reading: body))
        } catch {
            return .unreadable(error.check)
        }
    }

    private enum Registered {
        case reply(ConfigConsentKeyReply)
        /// The computer refused, with this code: no key is registered.
        case refused(String)
        /// No reply could be read, and the status doesn't show this key.
        case unconfirmed
    }

    /// Registers this phone's key, sent tracked. A reply lost on the way back
    /// is settled from the transport's recorded outcome, and otherwise by
    /// reading the status again; the registration is never sent again blind.
    /// A computer that still holds no key gets one on the next session.
    private func register(_ publicKey: Data, mine: String, client: any ManagementClient) async -> Registered {
        let method = FedOperation.consentKeyRegister.rawValue
        do {
            let reply = try await client.callTracked(
                method: method, params: ["public_key": Base64URL.encode(publicKey)])
            return ConfigConsentKeyReply(data: reply.body).map(Registered.reply) ?? .unconfirmed
        } catch let error as ManagementTrackedCallError {
            if let code = error.underlying.managementCode { return .refused(code) }
            if let effect = error.lostReplyEffect,
               case let .reply(body) = await client.settledMutation(effect: effect, method: method) {
                return ConfigConsentKeyReply(data: body).map(Registered.reply) ?? .unconfirmed
            }
        } catch {}
        guard case let .reply(status) = await Self.readStatus(client), status.keyFingerprint == mine else {
            return .unconfirmed
        }
        return .reply(status)
    }
}
