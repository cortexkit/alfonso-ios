import Foundation
import SignedKit

/// Whether this phone can store and approve secrets on one computer.
enum SecretPhoneReadiness: Equatable, Sendable {
    /// Keys exist and the computer's vault holds them for this pairing.
    case ready
    /// The vault holds different keys for this phone's pairing
    /// (`phone_key_conflict`): keys this phone no longer has. Only pairing
    /// again clears it, and the phone never makes new keys in reply.
    case keyConflict
    /// This phone can't hold the approval key, such as a simulator without a
    /// Secure Enclave, or the stored key can't be read.
    case cannotHoldKeys(SecretSigningKeyState)
    /// Registration didn't finish: no connection, or a refusal other than a
    /// conflict. Worth trying again.
    case notRegistered(SecretCallFailure)
}

/// A deposit sealed and ready to send, kept so a lost reply can be answered by
/// sending the very same bytes again under the same `deposit_id`.
///
/// The seal is randomized, so sealing again would give different bytes, and the
/// vault answers a reused id with different bytes as `deposit_conflict`. Holding
/// the sealed body, never the secret, is what makes a resend safe.
struct SecretPendingDeposit: Equatable, Sendable {
    let depositID: String
    let name: String
    let body: [String: String]
    var extendedScope: SecretExtendedScope? = nil
    var localScope: SecretLocalProgramScope? = nil
}

/// How one deposit ended.
enum SecretDepositOutcome: Equatable, Sendable {
    /// The vault stored it. `alreadyStored` is a resend that found the first
    /// copy had landed.
    case stored(alreadyStored: Bool)
    /// The vault refused it, and sending it again would get the same answer.
    case refused(SecretRefusal)
    /// No answer, or a transient refusal, after every automatic attempt. The
    /// same deposit can be sent again.
    case unanswered(SecretCallFailure, SecretPendingDeposit)
}

/// How a grant revoke ended.
enum SecretRevokeOutcome: Equatable, Sendable {
    case revoked
    /// The grant was already gone: expired or revoked elsewhere.
    case alreadyGone
}

/// What a deletion removes. Both kinds are asked of the vault that listed them.
enum SecretDeleteTarget: Equatable, Sendable {
    /// A secret of the vault's own.
    case own(SecretListEntry)
    /// A password that works only on another computer.
    case elsewhere(SecretPasswordElsewhere)

    /// Tells two targets of one list apart. The vault's own password and
    /// another computer's can both be named `sudo`.
    enum ID: Hashable, Sendable {
        case own(String)
        case elsewhere(memberID: String, name: String)
    }

    var id: ID {
        switch self {
        case let .own(entry): .own(entry.name)
        case let .elsewhere(password): .elsewhere(memberID: password.memberID, name: password.name)
        }
    }

    var name: String {
        switch self {
        case let .own(entry): entry.name
        case let .elsewhere(password): password.name
        }
    }
}

/// A delete the computer drew up and the phone checked, waiting for the
/// person's Face ID.
struct SecretDeleteProposal: Equatable, Sendable {
    enum Subject: Equatable, Sendable {
        /// The statement says whether the delete reaches every computer the
        /// name is synced to.
        case own(SecretListEntry, SecretDeleteStatement)
        /// The statement says exactly what was asked for.
        case elsewhere(SecretPasswordElsewhere)
    }

    let subject: Subject
    let request: SecretUseRequest

    var target: SecretDeleteTarget {
        switch subject {
        case let .own(entry, _): .own(entry)
        case let .elsewhere(password): .elsewhere(password)
        }
    }
}

/// How a signed delete ended. The signed delete is sent once and never again;
/// when its answer is lost, the list says what happened.
enum SecretDeleteOutcome: Equatable, Sendable {
    case deleted
    /// Face ID was cancelled or refused; nothing was sent.
    case cancelled
    /// The phone couldn't sign; nothing was sent.
    case cannotSign(SecretSigningKeyState)
    /// The vault refused the delete; the secret is still there.
    case refused(SecretRefusal)
    /// The answer was lost, and a fresh list still shows the secret.
    case stillThere
    /// The answer was lost, and the list couldn't be read either.
    case unknown
}

/// One computer's vault, as this phone uses it: registers the phone's keys,
/// lists secrets, stores, revokes and deletes.
///
/// Every request goes to the client of the computer the page was opened for,
/// and each body is exactly the operation's own fields (`SecretRequest`).
actor SecretVaultSession {
    /// How many times a deposit is sent before the screen is told.
    static let depositAttempts = 3

    private let client: any ManagementClient
    private let pairedComputers: @Sendable () -> [PairedComputer]
    private let keyStore: SecretPhoneKeyStore?
    /// This phone's fingerprint, as the computer's pairing names it
    /// (`fed-phone:<fingerprint>`). A delete envelope must carry it, and the
    /// vault refuses one whose fingerprint isn't the route's.
    private let deviceFingerprint: @Sendable () async -> String?
    private let phoneClock: @Sendable () -> Date
    private let servedClock = LockedValue<ServedClock?>(nil)
    private let mintID: @Sendable () -> String

    private var keys: SecretPhoneKeys?
    private var isRegistered = false
    /// The member id `secret.deposit_keys` named, kept to check a delete
    /// statement against the computer it came from.
    private var memberID: String?

    init(
        client: any ManagementClient,
        keyStore: SecretPhoneKeyStore?,
        deviceFingerprint: @escaping @Sendable () async -> String?,
        clock: @escaping @Sendable () -> Date = { Date() },
        mintID: @escaping @Sendable () -> String = { CrockfordULID.makeNow() },
        pairedComputers: @escaping @Sendable () -> [PairedComputer] = { PairedComputerList.load() }
    ) {
        self.client = client
        self.pairedComputers = pairedComputers
        self.keyStore = keyStore
        self.deviceFingerprint = deviceFingerprint
        phoneClock = clock
        self.mintID = mintID
    }

    /// Takes the time from `served` once this computer has sent its own.
    nonisolated func useTime(of served: ServedClock) {
        servedClock.withLock { $0 = served }
    }

    /// The time on this computer. Its vault wrote the deadlines in a statement
    /// by that clock and checks the time in an approval against it. The
    /// phone's own clock stands in while the computer hasn't sent its time.
    private nonisolated var clock: @Sendable () -> Date {
        let served = servedClock.withLock { $0 }
        return { [phoneClock] in
            served?.nowMillis().map { Date(timeIntervalSince1970: Double($0) / 1_000) } ?? phoneClock()
        }
    }

    nonisolated func remotePairingHold(for refusal: SecretRefusal) -> RemotePairingVaultHold? {
        guard refusal.code == "fed_not_exposed", let id = client.computerID else { return nil }
        let computer = pairedComputers().first { $0.id == id }
        return RemotePairingVaultHold(refusal: refusal, computer: computer)
    }

    /// Whether this computer's catalog offers `secret.home`, the one query
    /// every vault answers and the page asks to find the home. Only a
    /// definite absence answers false (`isOperationAvailable`).
    static func offersHome(by client: any ManagementClient) async -> Bool {
        await client.isOperationAvailable(FedOperation.secretHome.rawValue)
    }

    /// This phone's fingerprint: the first sixteen bytes of the SHA-256 of
    /// its 32-byte X25519 transport public key, in lowercase hex. Callosum
    /// names a paired device by the same rule (`fed-phone:<fingerprint>`), and
    /// the vault refuses an envelope naming any other. Nil when the key can't
    /// be read.
    static func thisPhoneFingerprint(in keychain: AppKeychain = AppStores.current.keychain) async -> String? {
        guard let hex = try? await DeviceIdentity.staticPublicKeyHex(in: keychain) else { return nil }
        return pairingFingerprint(publicKeyHex: hex)
    }

    static func pairingFingerprint(publicKeyHex: String) -> String? {
        guard let key = HexEncoding.decode(publicKeyHex), key.count == 32 else { return nil }
        return ComputerFingerprint.of(key)
    }

    // MARK: Keys and registration

    /// Makes sure this phone's keys exist and that the computer holds them.
    ///
    /// Keys are made on first need. Registration is sent once per session and
    /// again whenever the vault says the phone isn't registered (a new
    /// pairing); `already_stored` is success.
    func prepare() async -> SecretPhoneReadiness {
        let keys: SecretPhoneKeys
        do {
            keys = try loadKeys()
        } catch {
            if case let .signingKeyUnavailable(state) = error { return .cannotHoldKeys(state) }
            return .cannotHoldKeys(.corruptStoredKey)
        }
        if isRegistered { return .ready }
        do {
            _ = try await client.registerSecretPhoneKeys(
                depositPublicKey: keys.depositPublicKey,
                approvalPublicKey: try approvalPublicKey(keys))
            isRegistered = true
            return .ready
        } catch {
            if case let .refused(refusal) = error, refusal.known == .phoneKeyConflict {
                return .keyConflict
            }
            if case let .local(.signingKeyUnavailable(state)) = error { return .cannotHoldKeys(state) }
            return .notRegistered(error)
        }
    }

    /// This phone's approval key for this vault and the fingerprint by which the pairing names this phone, for a page that offers a yes. Nil
    /// while either can't be read. Whether the vault takes the key is for ``prepare()`` to say.
    func approvalIdentity() async -> (key: Data, pairing: String)? {
        guard let pairing = await deviceFingerprint(), let key = try? loadKeys().approvalPublicKey() else { return nil }
        return (key, pairing)
    }

    /// Signs with that key. The device asks for the person.
    func signApproval(_ bytes: Data, reason: String) async throws(SecretFault) -> Data {
        try await loadKeys().approval.sign(bytes, reason: reason)
    }

    /// Gives the vault this phone's key once more, because the vault has said that it doesn't know it.
    func registerAgain() async {
        isRegistered = false
        _ = await prepare()
    }

    private func loadKeys() throws(SecretFault) -> SecretPhoneKeys {
        if let keys { return keys }
        guard let keyStore else { throw .signingKeyUnavailable(.sealedStorageUnavailable) }
        let loaded = try keyStore.loadOrCreate()
        keys = loaded
        return loaded
    }

    private func approvalPublicKey(_ keys: SecretPhoneKeys) throws(SecretCallFailure) -> Data {
        do {
            return try keys.approvalPublicKey()
        } catch {
            throw .local(error)
        }
    }

    /// Runs `operation`, registering again and running it once more when the
    /// vault answers that this phone isn't registered: after a new pairing the
    /// vault has no keys for it until the phone sends them.
    private func registered<T: Sendable>(
        _ operation: () async throws(SecretCallFailure) -> T
    ) async throws(SecretCallFailure) -> T {
        do {
            return try await operation()
        } catch {
            guard case let .refused(refusal) = error, refusal.known == .phoneNotRegistered else {
                throw error
            }
            isRegistered = false
            switch await prepare() {
            case .ready:
                return try await operation()
            case .keyConflict:
                throw .refused(SecretRefusal(code: SecretCode.phoneKeyConflict.rawValue))
            case let .cannotHoldKeys(state):
                throw .local(.signingKeyUnavailable(state))
            case let .notRegistered(failure):
                throw failure
            }
        }
    }

    // MARK: Reads

    /// `secret.list`: every secret this computer holds, with its grants.
    func list() async throws(SecretCallFailure) -> [SecretListEntry] {
        try await registered { () async throws(SecretCallFailure) -> [SecretListEntry] in
            try await client.listSecrets()
        }
    }

    /// Whether this vault can delete a password saved on another computer.
    /// False until the vault has said so: an older one doesn't know the request.
    func deletesPasswordsElsewhere() async -> Bool {
        guard await client.moduleProvides(SecretModule.deleteElsewhere, module: SecretModule.moduleID) else { return false }
        return await client.isOperationAvailable(FedOperation.secretDelete.rawValue)
    }

    // MARK: Revoke

    func inventory() async throws(SecretCallFailure) -> SecretInventory {
        try await registered { () async throws(SecretCallFailure) -> SecretInventory in
            try await client.secretInventory()
        }
    }

    // MARK: Editing a saved key

    nonisolated var keyEditConnection: (any PairedComputerClient)? { client as? any PairedComputerClient }

    func keyEditChanges() async -> KeyEditRules.Changes {
        guard await client.moduleProvides(SecretModule.editSavedKey, module: SecretModule.moduleID) else { return .unsupported }
        async let websites = client.listsOperation(FedOperation.manageSecretEdit.rawValue)
        async let replacement = client.listsOperation(FedOperation.secretDeposit.rawValue)
        let offered = await (websites, replacement)
        return offered.0 == true && offered.1 == true ? .allowed : .unsupported
    }

    struct KeyEditSeal: Sendable {
        let target: SecretDepositTarget
        let sender: SecretDepositKey
    }

    func keyEditSeal(memberID: String) async -> KeyEditSeal? {
        guard let keys = try? loadKeys(),
              let reply = try? await registered({ () async throws(SecretCallFailure) -> SecretReply.DepositKeys in
                  try await client.secretDepositKeys()
              }), reply.memberID == memberID, let target = try? SecretDepositTarget(reply) else { return nil }
        return KeyEditSeal(target: target, sender: keys.deposit)
    }

    /// Keeps the result body intact so the rules can use a row in a refusal.
    func sendKeyEdit(
        _ operation: FedOperation, body: [String: any Sendable],
        mayDispatch: @MainActor @Sendable () -> Bool, transportAllowed: @escaping @Sendable () -> Bool
    ) async -> KeyEditRules.Answer {
        guard case .ready = await prepare() else { return .notPrepared }
        let first = await keyEditCall(operation, body: body, mayDispatch: mayDispatch, transportAllowed: transportAllowed)
        guard first.unregistered, await mayDispatch() else { return first.answer }
        isRegistered = false
        guard case .ready = await prepare() else { return first.answer }
        return await keyEditCall(operation, body: body, mayDispatch: mayDispatch, transportAllowed: transportAllowed).answer
    }

    private func keyEditCall(
        _ operation: FedOperation, body: [String: any Sendable],
        mayDispatch: @MainActor @Sendable () -> Bool, transportAllowed: @escaping @Sendable () -> Bool
    ) async -> (answer: KeyEditRules.Answer, unregistered: Bool) {
        guard await mayDispatch() else { return (.notSent, false) }
        do {
            let reply = try await client.callTracked(method: operation.rawValue, params: body, dispatchAllowed: transportAllowed)
            return keyEditAnswer(reply.body)
        } catch {
            let cause = (error as? ManagementTrackedCallError)?.underlying ?? error
            if cause.provedNotSent { return (.notSent, false) }
            switch CallEnd(error) {
            case .didNotRun: return (.notSent, false)
            case let .answered(body): return keyEditAnswer(body)
            case let .refused(code, _, _): return (.lost, code == SecretCode.phoneNotRegistered.rawValue)
            case .unknown, .leftOut: return (.lost, false)
            }
        }
    }

    private func keyEditAnswer(_ body: Data) -> (answer: KeyEditRules.Answer, unregistered: Bool) {
        // The same reply can come from the live call or its recorded result. In either case keep the whole body.
        let refusal = SecretRefusal(reply: body)
        return refusal?.mayHaveStarted == true ? (.lost, false) : (.answered(body: body), refusal?.known == .phoneNotRegistered)
    }

    /// `secret.revoke_grant`, unsigned. Sent once; the page reloads after it
    /// whatever the answer.
    func revoke(grantID: String) async throws(SecretCallFailure) -> SecretRevokeOutcome {
        guard SecretRules.isRevocableGrantID(grantID) else { throw .local(.grantIDNotCanonicalULID) }
        let revoked = try await registered { () async throws(SecretCallFailure) -> Bool in
            try await client.revokeSecretGrant(grantID: grantID)
        }
        return revoked ? .revoked : .alreadyGone
    }

    /// Asks for the end of a permission that another computer reports. False
    /// when the vault didn't start it.
    func revoke(_ reported: SecretReportedGrant.Reference) async throws(SecretCallFailure) -> Bool {
        try await registered { () async throws(SecretCallFailure) -> Bool in
            try await client.revokeSecretGrant(reported)
        }
    }

    // MARK: Deposit

    /// Seals a new secret to this computer's current deposit key.
    ///
    /// The caller's copy of the secret is the caller's to wipe; the framed
    /// plaintext made here is zeroed as soon as it is sealed.
    func seal(_ draft: SecretDraft) async throws(SecretCallFailure) -> SecretPendingDeposit {
        let keys: SecretPhoneKeys
        do {
            keys = try loadKeys()
        } catch {
            throw .local(error)
        }
        let reply = try await registered { () async throws(SecretCallFailure) -> SecretReply.DepositKeys in
            try await client.secretDepositKeys()
        }
        let target: SecretDepositTarget
        do {
            target = try SecretDepositTarget(reply)
        } catch {
            throw .local(error)
        }
        memberID = target.memberID
        let depositID = mintID()
        do throws(SecretFault) {
            let prepared: SecretDeposit.Prepared
            if let scope = draft.scope.extended {
                prepared = try SecretDeposit.prepare(
                    depositID: depositID, target: target, name: draft.name, scope: scope,
                    material: draft.material, sender: keys.deposit)
            } else {
                switch draft.material {
                case let .sudoPassword(password):
                    guard case let .localProgram(scope) = draft.scope else { throw SecretFault.locationNotUnderstood }
                    prepared = try SecretDeposit.prepareSudo(
                        depositID: depositID, target: target, name: draft.name, scope: scope, password: password,
                        sender: keys.deposit)
                case let .apiKey(key):
                    guard case let .apiKey(host, pathPrefix, location) = draft.scope else {
                        throw SecretFault.locationNotUnderstood
                    }
                    prepared = try SecretDeposit.prepare(
                        depositID: depositID, target: target, name: draft.name, host: host,
                        pathPrefix: pathPrefix, location: location, key: key, sender: keys.deposit)
                case let .siteLogin(username, password, otpauth):
                    guard case let .siteLogin(origin) = draft.scope else {
                        throw SecretFault.originNotUnderstood
                    }
                    prepared = try SecretDeposit.prepare(
                        depositID: depositID, target: target, name: draft.name, origin: origin,
                        username: username, password: password, otpauth: otpauth, sender: keys.deposit)
                }
            }
            return SecretPendingDeposit(depositID: depositID, name: draft.name, body: prepared.request,
                                        extendedScope: prepared.extendedScope, localScope: prepared.localScope)
        } catch {
            throw .local(error)
        }
    }

    /// Sends a sealed deposit, and sends the same bytes again under the same
    /// id when the answer is lost or the vault asks for another try. A resend
    /// whose first copy landed answers `already_stored`, which is success.
    func send(_ pending: SecretPendingDeposit) async -> SecretDepositOutcome {
        var lastFailure = SecretCallFailure.transport(SecretCallFailure.noAnswerSentence)
        for _ in 0..<Self.depositAttempts {
            do {
                let status = try await registered { () async throws(SecretCallFailure) -> SecretReply.DepositStatus in
                    try await client.depositSecret(pending.body, extendedScope: pending.extendedScope, localScope: pending.localScope)
                }
                return .stored(alreadyStored: !status.stored)
            } catch {
                lastFailure = error
                if case let .refused(refusal) = error, !refusal.isRetryable, !refusal.provesNothing {
                    return .refused(refusal)
                }
                if case .local = error {
                    break
                }
            }
        }
        return .unanswered(lastFailure, pending)
    }

    // MARK: Delete

    /// Step one: asks the computer to draw up the delete statement for
    /// `target`, and checks that this computer's vault drew it up for that very
    /// target before anything is signed. Safe to repeat: the vault answers a
    /// repeat with the same request.
    func proposeDelete(of target: SecretDeleteTarget) async throws(SecretCallFailure) -> SecretDeleteProposal {
        if memberID == nil {
            let reply = try await registered { () async throws(SecretCallFailure) -> SecretReply.DepositKeys in
                try await client.secretDepositKeys()
            }
            memberID = reply.memberID
        }
        let reply = try await registered { () async throws(SecretCallFailure) -> SecretReply.DeleteRequest in
            try await client.requestSecretDelete(target)
        }
        let requestID: String
        let expiresAtMillis: Int64
        let servingMemberID: String
        let namesTarget: Bool
        let subject: SecretDeleteProposal.Subject
        do throws(SecretReplyFault) {
            switch target {
            case let .own(entry):
                let statement = try SecretDeleteStatement(bytes: reply.statement)
                requestID = statement.requestID
                expiresAtMillis = statement.requestExpiresAtMillis
                servingMemberID = statement.memberID
                namesTarget = statement.secret == SecretStatementSecret(
                    name: entry.name, kind: entry.kind, incarnation: entry.incarnation)
                subject = .own(entry, statement)
            case let .elsewhere(password):
                let statement = try SecretElsewhereDeleteStatement(bytes: reply.statement)
                requestID = statement.requestID
                expiresAtMillis = statement.requestExpiresAtMillis
                servingMemberID = statement.memberID
                // Also the order of the items: both sides list them by id.
                namesTarget = statement.password == password
                subject = .elsewhere(password)
            }
        } catch {
            // The vault answered, but its statement couldn't be read.
            throw .unreadable(error.sentence)
        }
        guard requestID == reply.requestID, expiresAtMillis == reply.expiresAtMillis,
              servingMemberID == memberID, namesTarget
        else { throw .local(.deleteStatementMismatch) }
        return SecretDeleteProposal(
            subject: subject,
            request: SecretUseRequest(
                requestID: reply.requestID, statement: reply.statement,
                expiresAtMillis: reply.expiresAtMillis))
    }

    /// Step two: signs the delete with Face ID and sends it, once.
    ///
    /// A signed delete is never sent again by itself. When its answer is lost
    /// or proves nothing, the list is read instead (`settleFromList`).
    func confirmDelete(_ proposal: SecretDeleteProposal) async -> SecretDeleteOutcome {
        let keys: SecretPhoneKeys
        do {
            keys = try loadKeys()
        } catch {
            if case let .signingKeyUnavailable(state) = error { return .cannotSign(state) }
            return .cannotSign(.corruptStoredKey)
        }
        guard let deviceFingerprint = await deviceFingerprint() else {
            return .cannotSign(.fingerprintUnavailable)
        }
        let signed: SecretApproval.Signed
        do {
            signed = try await SecretApproval(
                signer: keys.approval, deviceFingerprint: deviceFingerprint, clock: clock
            ).delete([proposal.request], reason: Self.deleteReason)
        } catch {
            if case .signingKeyUnavailable(.authenticationRefused) = error { return .cancelled }
            if case let .signingKeyUnavailable(state) = error { return .cannotSign(state) }
            return .refused(SecretRefusal(code: SecretCode.approvalInvalid.rawValue))
        }
        do {
            let results = try await client.deleteSecret(envelope: signed.envelope, signature: signed.signature)
            guard let result = results.first(where: { $0.requestID == proposal.request.requestID }) else {
                return await settleFromList(proposal)
            }
            switch result.outcome {
            case .granted:
                return .deleted
            case let .refused(code, refusal):
                let refusal = refusal ?? SecretRefusal(code: code ?? SecretCode.approvalInvalid.rawValue)
                return refusal.provesNothing ? await settleFromList(proposal) : .refused(refusal)
            case .unknownOutcome:
                return await settleFromList(proposal)
            }
        } catch {
            if case let .refused(refusal) = error {
                forgetRegistration(after: refusal)
                if !refusal.provesNothing { return .refused(refusal) }
            }
            return await settleFromList(proposal)
        }
    }

    /// What a fresh list says about a delete whose answer was lost. A secret
    /// of the vault's own was deleted when it's no longer listed. A row with
    /// its name and another incarnation (the vault gives each stored secret a
    /// new one) can also come from another computer that has replaced it, so
    /// then nobody knows. Another computer's password was deleted when
    /// none of the synced items that the delete named is listed for it.
    private func settleFromList(_ proposal: SecretDeleteProposal) async -> SecretDeleteOutcome {
        switch proposal.target {
        case let .own(entry):
            guard let entries = try? await client.listSecrets() else { return .unknown }
            let named = entries.filter { $0.name == entry.name }
            if named.contains(where: { $0.incarnation == entry.incarnation }) { return .stillThere }
            return named.isEmpty ? .deleted : .unknown
        case let .elsewhere(password):
            guard let inventory = try? await client.secretInventory() else { return .unknown }
            let deleted = Set(password.items.map(\.itemID))
            for program in inventory.programsElsewhere where program.memberID == password.memberID && program.name == password.name {
                // One of its items may be a named one, but none can be read.
                guard let items = program.items else { return .unknown }
                if items.contains(where: { deleted.contains($0.itemID) }) { return .stillThere }
            }
            return .deleted
        }
    }

    /// Marks this phone as needing to register again when the vault said it
    /// doesn't hold this phone's keys, as it does after a new pairing. The
    /// person's next action then registers first and signs afresh; the
    /// refused signature itself is never sent again.
    private func forgetRegistration(after refusal: SecretRefusal) {
        if refusal.known == .phoneNotRegistered { isRegistered = false }
    }
}

/// A secret the person typed, before sealing.
struct SecretDraft: Sendable {
    let name: String
    let scope: SecretScope
    let material: SecretMaterial
}

extension SecretVaultSession {
    func prepareRecoveryPasskeyPhone() async throws {
        _ = try await recoveryPasskeyApprovalKey()
    }

    func signRecoveryPasskeyPhone(_ statement: RecoveryPasskeyPhoneStatement, payload: RecoveryPasskeyPhoneSeal.Payload,
                                  issuedAtMillis: Int64, reason: String) async throws -> RecoveryPasskeyPhoneSeal.Request {
        let (fingerprint, signer) = try await recoveryPasskeyApprovalKey()
        return try await RecoveryPasskeyPhoneSeal.sign(statement: statement, payload: payload, fingerprint: fingerprint,
            issuedAtMillis: issuedAtMillis, signer: signer, reason: reason)
    }

    private func recoveryPasskeyApprovalKey() async throws -> (String, any SecretApprovalSigner) {
        // The vault only files this card once it has this phone's approval key.
        // Sealing uses that key; it does not register a new one with the vault.
        guard let fingerprint = await deviceFingerprint() else {
            throw SecretFault.signingKeyUnavailable(.fingerprintUnavailable)
        }
        guard let keyStore else { throw SecretFault.signingKeyUnavailable(.sealedStorageUnavailable) }
        return (fingerprint, try keyStore.existingApproval())
    }
}
