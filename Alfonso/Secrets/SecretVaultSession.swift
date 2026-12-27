import Foundation
import Synchronization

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

/// How a signed approval of secret use, by an agent or by a flow being
/// installed, ended at the vault.
enum SecretApproveOutcome: Equatable, Sendable {
    /// The vault answered with one result per item, in envelope order.
    /// `envelope` is the exact bytes it was sent, which the approval card's
    /// answer must carry unchanged.
    case answered(envelope: Data, results: [SecretItemResult])
    /// Face ID was cancelled or refused; nothing was sent.
    case cancelled
    /// The phone couldn't sign; nothing was sent.
    case cannotSign(SecretSigningKeyState)
    /// Nothing was sent: the phone refused to build the approval, or couldn't
    /// get the computer ready for it. Trying again is safe.
    case notSent(SecretCallFailure)
    /// The vault refused the whole envelope. Nothing was granted.
    case refused(SecretRefusal)
    /// The envelope was sent and no readable answer came back, so it may or
    /// may not have landed. Nothing on the phone guesses the answer:
    /// `resolution(of:)` learns it from the transport's record of the call,
    /// and only an envelope that a card's list covers may be sent again
    /// (`approveFlowList`).
    case unconfirmed(SecretUnconfirmedApproval)
}

/// A fleet-mode approval signed on this phone and not yet sent
/// (`SecretVaultSession.signFleetApproval`), or why nothing was signed.
enum SecretFleetSigning: Sendable {
    /// Signed once with the consent key. `dispatchCheck` is asked again just
    /// before the card's answer is written, so an approval whose statements
    /// expired meanwhile is never sent.
    case signed(SecretApproval.Signed, dispatchCheck: SecretApprovalDispatchCheck)
    /// Nothing was signed or sent. Only `cancelled`, `cannotSign` or
    /// `notSent`.
    case notSigned(SecretApproveOutcome)
}

enum SecretFlowConnectionMode: Equatable, Sendable {
    case forwarded, fleet

    func agrees(with statement: SecretFlowStatement) -> Bool {
        statement.isConnectionEntry && statement.isFleetEntry == (self == .fleet)
    }
}

/// A signed approval whose answer was lost.
///
/// The exact envelope is kept: it is what the vault recorded if the approval
/// landed, and the only bytes the card may ever be answered with.
struct SecretUnconfirmedApproval: Equatable, Sendable {
    /// The exact bytes sent to the vault.
    let envelope: Data
    /// The envelope's request ids, in envelope order.
    let requestIDs: [String]
    let duration: SecretModule.Duration
    /// The transport's effect id for the call (`FedEffectID.persistentString`),
    /// or nil when it was given none, in which case the outcome can't be
    /// learned.
    let effect: String?
    /// The signature, when it is over a list that also covers the card's
    /// records: the card is answered with it once the vault's answer is known.
    let listSignature: Data?
    /// The requests the vault said it granted, when its answer did arrive and
    /// only the card's answer is still open.
    let granted: [String]?

    init(envelope: Data, requestIDs: [String], duration: SecretModule.Duration, effect: String?,
         listSignature: Data? = nil, granted: [String]? = nil) {
        self.envelope = envelope
        self.requestIDs = requestIDs
        self.duration = duration
        self.effect = effect
        self.listSignature = listSignature
        self.granted = granted
    }

    /// The approval an envelope this phone signed describes, read back from
    /// its bytes, as when a journal entry is reloaded after a relaunch. Nil
    /// for bytes that aren't an allow envelope.
    init?(envelope: Data, effect: String?, listSignature: Data? = nil, granted: [String]? = nil) {
        guard let object = try? JSONSerialization.jsonObject(with: envelope) as? [String: Any],
              object["v"] as? String == SecretModule.envelopeTag,
              object["decision"] as? String == SecretModule.Decision.allow.rawValue,
              let duration = (object["duration"] as? String).flatMap(SecretModule.Duration.init(rawValue:)),
              let items = object["items"] as? [[String: Any]]
        else { return nil }
        let ids = items.compactMap { $0["request_id"] as? String }
        guard !ids.isEmpty, ids.count == items.count else { return nil }
        self.init(envelope: envelope, requestIDs: ids, duration: duration, effect: effect, listSignature: listSignature,
                  granted: granted)
    }
}

/// What is known about an approval whose answer was lost.
enum SecretApprovalResolution: Equatable, Sendable {
    /// The vault's own recorded answer: one result per item, in envelope
    /// order.
    case answered([SecretItemResult])
    /// The vault recorded a refusal of the whole envelope. Nothing was
    /// granted.
    case refused(SecretRefusal)
    /// The call provably never reached the vault. Nothing was granted, and a
    /// new approval, freshly signed, may be sent.
    case notSent
    /// Nothing more is known. The approval stays unconfirmed.
    case unresolved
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
    /// The fixed sentence the Face ID prompt shows for a delete. App text, never
    /// text a computer sent.
    static let deleteReason = "Delete this secret from the computer."

    /// The fixed sentence the Face ID prompt shows when allowing an agent to
    /// use a secret.
    static let approveReason = "Let a Fonso use a secret on the computer."

    /// The fixed sentence the Face ID prompt shows when allowing a flow being
    /// installed to use secrets. App text, never the flow's name or anything
    /// else a computer sent.
    static let flowApproveReason = "Install a flow and let it use secrets on the computer."

    /// How many times a deposit is sent before the screen is told.
    static let depositAttempts = 3

    /// How long one lookup of a lost approval's recorded answer waits for the
    /// transport to settle it.
    static let resolutionTimeout: Duration = .seconds(15)

    private let client: any ManagementClient
    private let pairedComputers: @Sendable () -> [PairedComputer]
    /// Where approvals whose answer was lost are kept until their outcome is
    /// known, or nil when this session approves nothing (the Secrets page).
    nonisolated let journal: SecretApprovalJournal?
    private let keyStore: SecretPhoneKeyStore
    /// This phone's fingerprint, as the computer's pairing names it
    /// (`fed-phone:<fingerprint>`). A delete envelope must carry it, and the
    /// vault refuses one whose fingerprint isn't the route's.
    private let deviceFingerprint: @Sendable () async -> String?
    private let phoneClock: @Sendable () -> Date
    private let servedClock = Mutex<ServedClock?>(nil)
    private let mintID: @Sendable () -> String

    private var keys: SecretPhoneKeys?
    private var isRegistered = false
    /// The member id `secret.deposit_keys` named, kept to check a delete
    /// statement against the computer it came from.
    private var memberID: String?

    init(
        client: any ManagementClient,
        keyStore: SecretPhoneKeyStore,
        deviceFingerprint: @escaping @Sendable () async -> String?,
        journal: SecretApprovalJournal? = nil,
        clock: @escaping @Sendable () -> Date = { Date() },
        mintID: @escaping @Sendable () -> String = { CrockfordULID.makeNow() },
        pairedComputers: @escaping @Sendable () -> [PairedComputer] = { PairedComputerList.load() }
    ) {
        self.client = client
        self.pairedComputers = pairedComputers
        self.keyStore = keyStore
        self.deviceFingerprint = deviceFingerprint
        self.journal = journal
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
        guard let hex = try? await DeviceIdentity.staticPublicKeyHex(in: keychain),
              let key = HexEncoding.decode(hex), key.count == 32
        else { return nil }
        return FedManagementClient.localDiscoveryFingerprint(key)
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

    private func loadKeys() throws(SecretFault) -> SecretPhoneKeys {
        if let keys { return keys }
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

    /// `secret.revoke_grant`, unsigned. Sent once; the page reloads after it
    /// whatever the answer.
    func revoke(grantID: String) async throws(SecretCallFailure) -> SecretRevokeOutcome {
        guard SecretRules.isRevocableGrantID(grantID) else { throw .local(.grantIDNotCanonicalULID) }
        let revoked = try await registered { () async throws(SecretCallFailure) -> Bool in
            try await client.revokeSecretGrant(grantID: grantID)
        }
        return revoked ? .revoked : .alreadyGone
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
        var lastFailure = SecretCallFailure.transport("The computer didn't answer.")
        for _ in 0..<Self.depositAttempts {
            do {
                let status = try await registered { () async throws(SecretCallFailure) -> SecretReply.DepositStatus in
                    try await client.depositSecret(pending.body, extendedScope: pending.extendedScope, localScope: pending.localScope)
                }
                return .stored(alreadyStored: !status.stored)
            } catch {
                lastFailure = error
                if case let .refused(refusal) = error, !refusal.isRetryable {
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
    /// A signed delete is never sent again by itself. When its answer is lost,
    /// the list is read instead (`settleFromList`).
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
                return .refused(refusal ?? SecretRefusal(code: code ?? SecretCode.approvalInvalid.rawValue))
            case .unknownOutcome:
                return await settleFromList(proposal)
            }
        } catch {
            if case let .refused(refusal) = error {
                forgetRegistration(after: refusal)
                return .refused(refusal)
            }
            return await settleFromList(proposal)
        }
    }

    /// What a fresh list says about a delete whose answer was lost. A secret
    /// of the vault's own was deleted when it's no longer listed, or listed
    /// with a new incarnation. Another computer's password was deleted when
    /// none of the synced items that the delete named is listed for it.
    private func settleFromList(_ proposal: SecretDeleteProposal) async -> SecretDeleteOutcome {
        switch proposal.target {
        case let .own(entry):
            guard let entries = try? await client.listSecrets() else { return .unknown }
            let stillThere = entries.contains { $0.name == entry.name && $0.incarnation == entry.incarnation }
            return stillThere ? .stillThere : .deleted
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

    // MARK: Approve

    /// Signs an approval of `requests` with Face ID and sends it to the vault
    /// as `secret.approve`, once.
    ///
    /// `cardRef` is the approval card's elicitation id, which the vault keeps
    /// on each grant. `cardComputerKey` is the key of the computer that filed
    /// the card (`PairedComputer.id`): this session's own computer for a
    /// local request, another for a request forwarded to this vault. The
    /// journal keeps it so a lost approval's card can be found after a
    /// relaunch. `reason` is the Face ID prompt's sentence, one of this
    /// type's fixed ones. The signed envelope is never sent again by itself: when
    /// its answer is lost the outcome is `unconfirmed`, and only
    /// `resolution(of:)` may settle it.
    ///
    /// The statements' mode decides whether this path may sign at all
    /// (`SecretApprovalMode`). Statements with no mode are signed with this
    /// phone's approval key, registered with the vault first, under the
    /// phone's transport fingerprint. Fleet statements are never sent to the
    /// vault: their approval is signed with `signFleetApproval` and answers
    /// the card through Cingulate, which the vault reads it from. So neither
    /// fleet statements nor a mix of both modes are signed here, and nothing
    /// is sent for them. An approval asks for one device check.
    func approveUse(
        _ requests: [SecretUseRequest], duration: SecretModule.Duration, cardRef: String,
        cardComputerKey: String?, reason: String = SecretVaultSession.approveReason, round: UInt64 = 0,
        stillCurrent: @escaping @Sendable () -> Bool = { true }, ownerCheck: CardOwnerCheck? = nil
    ) async -> SecretApproveOutcome {
        let dispatchCheck = SecretApprovalDispatchCheck(requests: requests, duration: duration, clock: clock)
        if let fault = dispatchCheck.currentFault { return .notSent(.local(fault)) }
        guard stillCurrent(), SecretApprovalMode(requests) == .forwarded else {
            return .notSent(.local(.envelopeNotUnderstood))
        }
        // Registration first, so a phone the vault doesn't know yet is set up
        // before Face ID rather than refused after it.
        switch await prepare() {
        case .ready:
            break
        case .keyConflict:
            return .refused(SecretRefusal(code: SecretCode.phoneKeyConflict.rawValue))
        case let .cannotHoldKeys(state):
            return .cannotSign(state)
        case let .notRegistered(failure):
            if case let .refused(refusal) = failure { return .refused(refusal) }
            return .notSent(failure)
        }
        if let fault = dispatchCheck.currentFault { return .notSent(.local(fault)) }
        let keys: SecretPhoneKeys
        do {
            keys = try loadKeys()
        } catch {
            if case let .signingKeyUnavailable(state) = error { return .cannotSign(state) }
            return .cannotSign(.corruptStoredKey)
        }
        guard let deviceFingerprint = await self.deviceFingerprint() else {
            return .cannotSign(.fingerprintUnavailable)
        }
        guard stillCurrent() else { return .notSent(.local(.envelopeNotUnderstood)) }
        let signed: SecretApproval.Signed
        do {
            signed = try await SecretApproval(
                signer: ownerCheck?.signer(keys.approval) ?? keys.approval, deviceFingerprint: deviceFingerprint, clock: clock
            ).approve(requests, duration: duration, cardRef: cardRef, reason: reason)
        } catch {
            if case .signingKeyUnavailable(.authenticationRefused) = error { return .cancelled }
            if case let .signingKeyUnavailable(state) = error { return .cannotSign(state) }
            return .notSent(.local(error))
        }
        return await submitUse(signed, requests: requests, duration: duration, cardRef: cardRef,
                               cardComputerKey: cardComputerKey, round: round, dispatchCheck: dispatchCheck,
                               stillCurrent: stillCurrent)
    }

    /// Connection statements do not select a key. Read this vault directly
    /// before each attempt and reject any mode this phone doesn't understand.
    func freshFlowConnectionMode() async -> SecretFlowConnectionMode? {
        guard let home = try? await client.secretHome(allowNullMode: false) else { return nil }
        switch home.mode {
        case nil, "forwarded": return .forwarded
        case SecretHomeAnswer.fleetMode: return .fleet
        default: return nil
        }
    }

    /// Sends one connection entry (new or already bound) straight to the
    /// vault. The caller has just read `mode` from this session's vault.
    func approveFlowConnection(
        _ request: SecretUseRequest, mode: SecretFlowConnectionMode, cardRef: String,
        cardComputerKey: String?, round: UInt64 = 0, stillCurrent: @escaping @Sendable () -> Bool = { true },
        ownerCheck: CardOwnerCheck? = nil, key: @Sendable () async -> SecretFleetApprovalKey?
    ) async -> SecretApproveOutcome {
        guard stillCurrent(), let statement = try? SecretFlowStatement(bytes: request.statement),
              mode.agrees(with: statement) else { return .notSent(.local(.envelopeNotUnderstood)) }
        if mode == .forwarded {
            return await approveUse([request], duration: .version, cardRef: cardRef, cardComputerKey: cardComputerKey,
                                    reason: Self.flowApproveReason, round: round, stillCurrent: stillCurrent,
                                    ownerCheck: ownerCheck)
        }
        let dispatchCheck = SecretApprovalDispatchCheck(requests: [request], duration: .version, clock: clock)
        if let fault = dispatchCheck.currentFault { return .notSent(.local(fault)) }
        guard let key = await key() else { return .cannotSign(.fingerprintUnavailable) }
        if let fault = dispatchCheck.currentFault { return .notSent(.local(fault)) }
        guard stillCurrent() else { return .notSent(.local(.envelopeNotUnderstood)) }
        let signed: SecretApproval.Signed
        do {
            signed = try await SecretApproval(signer: ownerCheck?.signer(key.signer) ?? key.signer,
                                              deviceFingerprint: key.fingerprint, clock: clock)
                .approve([request], duration: .version, cardRef: cardRef, reason: Self.flowApproveReason)
        } catch {
            if case .signingKeyUnavailable(.authenticationRefused) = error { return .cancelled }
            if case let .signingKeyUnavailable(state) = error { return .cannotSign(state) }
            return .notSent(.local(error))
        }
        return await submitUse(signed, requests: [request], duration: .version, cardRef: cardRef,
                               cardComputerKey: cardComputerKey, round: round, dispatchCheck: dispatchCheck,
                               stillCurrent: stillCurrent)
    }

    /// The envelope for all of a card's connections together, issued now, for
    /// the caller to sign in one list with the card's records.
    func flowEnvelope(_ requests: [SecretUseRequest], deviceFingerprint: String) throws(SecretFault) -> Data {
        try SecretApproval.envelope(requests, decision: .allow, duration: .version,
                                    deviceFingerprint: deviceFingerprint, now: clock())
    }

    /// Sends the vault its part of a card approved with one signature: the
    /// envelope for all the card's connections, and the list the signature is
    /// over.
    ///
    /// The vault keeps its reply to an envelope, so the very same bytes are
    /// safe to send again: when the answer is lost they are sent once more
    /// without asking, and later only when the person says so. What is left
    /// unconfirmed is in the journal with its signature, so nobody has to sign
    /// again after a relaunch.
    func approveFlowList(
        _ signed: SecretApproval.Signed, list: SignatureList, requests: [SecretUseRequest], cardID: String,
        cardComputerKey: String?, round: UInt64, stillCurrent: @escaping @Sendable () -> Bool
    ) async -> SecretApproveOutcome {
        let dispatchCheck = SecretApprovalDispatchCheck(requests: requests, duration: .version, clock: clock)
        if let fault = dispatchCheck.currentFault { return .notSent(.local(fault)) }
        func submit() async -> SecretApproveOutcome {
            await submitUse(signed, requests: requests, duration: .version, cardRef: cardID, list: list,
                            cardComputerKey: cardComputerKey, round: round, dispatchCheck: dispatchCheck,
                            stillCurrent: stillCurrent)
        }
        let first = await submit()
        guard case .unconfirmed = first, stillCurrent(), dispatchCheck.currentFault == nil else { return first }
        let second = await submit()
        switch second {
        case let .unconfirmed(again):
            return again.effect == nil ? first : second
        case .cancelled, .cannotSign, .notSent:
            // Only the second call is known not to have left the phone.
            return first
        case .answered, .refused:
            return second
        }
    }

    /// Sends one signed envelope to the vault. With `list`, the signature is
    /// over that list instead of the envelope's own bytes.
    private func submitUse(
        _ signed: SecretApproval.Signed, requests: [SecretUseRequest], duration: SecretModule.Duration,
        cardRef: String, list: SignatureList? = nil, cardComputerKey: String?, round: UInt64,
        dispatchCheck: SecretApprovalDispatchCheck, stillCurrent: @escaping @Sendable () -> Bool
    ) async -> SecretApproveOutcome {
        let body: [String: any Sendable] = if let list {
            SecretRequest.approve(envelope: signed.envelope, signature: signed.signature, list: list)
        } else {
            SecretRequest.approve(envelope: signed.envelope, signature: signed.signature, cardRef: cardRef)
        }
        let listSignature = list == nil ? nil : signed.signature
        do {
            let results = try await client.approveSecretUse(
                body, dispatchAllowed: { stillCurrent() && dispatchCheck.currentFault == nil })
            // One result per item, in envelope order. Any other series is an
            // answer this phone can't line up with what it sent, and the
            // transport's record of it would be the same series.
            guard results.map(\.requestID) == requests.map(\.requestID) else {
                return .unconfirmed(SecretUnconfirmedApproval(
                    envelope: signed.envelope, requestIDs: requests.map(\.requestID), duration: duration,
                    effect: nil, listSignature: listSignature))
            }
            return .answered(envelope: signed.envelope, results: results)
        } catch {
            if case let .refused(refusal) = error.failure {
                forgetRegistration(after: refusal)
                return .refused(refusal)
            }
            // The transport proved the call never reached the computer.
            if error.provedNotSent {
                if let fault = dispatchCheck.currentFault { return .notSent(.local(fault)) }
                return .notSent(error.failure)
            }
            let unconfirmed = SecretUnconfirmedApproval(
                envelope: signed.envelope, requestIDs: requests.map(\.requestID), duration: duration,
                effect: error.effect, listSignature: listSignature)
            // The same bytes may have been sent before. One entry is enough:
            // the vault's reply to this call is its reply to all of them.
            if list != nil, error.effect != nil, let cardComputerKey {
                forgetApprovals(cardID: cardRef, cardComputerKey: cardComputerKey)
            }
            // Kept on disk before the card says it couldn't confirm, so the
            // outcome can still be learned after a relaunch.
            journalize(unconfirmed, cardID: cardRef, cardComputerKey: cardComputerKey, round: round)
            return .unconfirmed(unconfirmed)
        }
    }

    /// Signs an approval of fleet-mode `requests` with this phone's consent
    /// key, and sends nothing.
    ///
    /// A vault in fleet mode files every agent's card with its own computer's
    /// Approvals (Cingulate) and reads the signed answer back from there, so
    /// the caller answers the card with these bytes (`consent.answer`) and
    /// never sends them to the vault as `secret.approve`. Neither the
    /// vault's phone-key registration nor this phone's approval key is used.
    ///
    /// `key` is asked for only once every statement is known to be in fleet
    /// mode; nil signs nothing. Statements with no mode, or a mix of modes,
    /// are never signed here. The envelope names the consent key's 64-hex
    /// fingerprint and is signed once, so an approval asks for one device
    /// check.
    func signFleetApproval(
        _ requests: [SecretUseRequest], duration: SecretModule.Duration, cardRef: String,
        reason: String = SecretVaultSession.approveReason,
        key: @Sendable () async -> SecretFleetApprovalKey?
    ) async -> SecretFleetSigning {
        let dispatchCheck = SecretApprovalDispatchCheck(requests: requests, duration: duration, clock: clock)
        if let fault = dispatchCheck.currentFault { return .notSigned(.notSent(.local(fault))) }
        guard SecretApprovalMode(requests) == .fleet else { return .notSigned(.notSent(.local(.envelopeNotUnderstood))) }
        guard let key = await key() else { return .notSigned(.cannotSign(.fingerprintUnavailable)) }
        if let fault = dispatchCheck.currentFault { return .notSigned(.notSent(.local(fault))) }
        do {
            let signed = try await SecretApproval(
                signer: key.signer, deviceFingerprint: key.fingerprint, clock: clock
            ).approve(requests, duration: duration, cardRef: cardRef, reason: reason)
            return .signed(signed, dispatchCheck: dispatchCheck)
        } catch {
            if case .signingKeyUnavailable(.authenticationRefused) = error { return .notSigned(.cancelled) }
            if case let .signingKeyUnavailable(state) = error { return .notSigned(.cannotSign(state)) }
            return .notSigned(.notSent(.local(error)))
        }
    }

    /// What is known about an approval whose answer was lost: the vault's
    /// answer as the transport recorded it for the call's effect id. Sends
    /// nothing to the vault and never sends the envelope again.
    ///
    /// A recorded refusal or proof that the call never arrived settles the
    /// approval, and its journal entry is deleted. Recorded results are
    /// returned and the entry kept until the card is answered with the
    /// envelope (`forget(_:)`). A call that may have arrived, or a lookup that
    /// failed, stays unresolved. The phone's list of grants is deliberately
    /// not read in its place: an older grant of the same shape would read as
    /// this approval landing, and a grant already used up or revoked would
    /// read as it not landing.
    func resolution(of approval: SecretUnconfirmedApproval) async -> SecretApprovalResolution {
        if let granted = approval.granted {
            return .answered(approval.requestIDs.map {
                SecretItemResult(requestID: $0, outcome: granted.contains($0) ? .granted : .refused(code: nil, refusal: nil))
            })
        }
        guard let effect = approval.effect else { return .unresolved }
        switch await client.settledSecretApproval(effect: effect, timeout: Self.resolutionTimeout) {
        case let .results(results):
            guard results.map(\.requestID) == approval.requestIDs else { return .unresolved }
            return .answered(results)
        case let .refused(refusal):
            forgetRegistration(after: refusal)
            forget(approval)
            return .refused(refusal)
        case .notSent:
            forget(approval)
            return .notSent
        case .unknown:
            return .unresolved
        }
    }

    /// Deletes the journal entry for `approval`, once nothing more needs it.
    nonisolated func forget(_ approval: SecretUnconfirmedApproval) {
        guard let effect = approval.effect else { return }
        journal?.remove(effect: effect)
    }

    /// Deletes every approval of one card that went to this session's
    /// computer, once the card is answered or the vault refused it.
    nonisolated func forgetApprovals(cardID: String, cardComputerKey: String) {
        guard let journal, let computerKey = client.computerID else { return }
        for entry in journal.entries()
            where entry.computerKey == computerKey && entry.cardID == cardID && entry.cardComputer == cardComputerKey {
            journal.remove(effect: entry.effect)
        }
    }

    /// The approval of card `cardID`, filed by the computer whose key is
    /// `cardComputerKey`, that was sent to this session's computer and whose
    /// answer was lost, as the journal kept it, if any.
    nonisolated func journaledApproval(cardID: String, cardComputerKey: String, round: UInt64 = 0) -> SecretUnconfirmedApproval? {
        guard let journal, let computerKey = client.computerID else { return nil }
        let entries = journal.entries().filter {
            $0.computerKey == computerKey && $0.cardID == cardID && $0.cardComputer == cardComputerKey
        }
        for entry in entries where (entry.round ?? 0) < round { journal.remove(effect: entry.effect) }
        guard let entry = entries.first(where: { ($0.round ?? 0) == round }) else { return nil }
        return SecretUnconfirmedApproval(envelope: entry.envelope, effect: entry.effect, listSignature: entry.listSignature,
                                         granted: entry.granted)
    }

    /// Keeps an approval the vault granted until the card is answered with it,
    /// and returns it as `forget(_:)` takes it. Written before that answer is
    /// sent, so that a card opened after a relaunch finishes this approval and
    /// never offers a Decline that would leave the access in place. Nil when
    /// the vault granted nothing.
    nonisolated func keepGranted(
        _ results: [SecretItemResult], envelope: Data, listSignature: Data? = nil, cardID: String,
        cardComputerKey: String?, round: UInt64
    ) -> SecretUnconfirmedApproval? {
        let granted = results.filter(\.isGranted).map(\.requestID)
        guard !granted.isEmpty, let approval = SecretUnconfirmedApproval(
            envelope: envelope, effect: "granted:\(UUID().uuidString)", listSignature: listSignature, granted: granted)
        else { return nil }
        // An earlier call with the same bytes may have lost its answer. This
        // answer settles that one, too.
        if let cardComputerKey { forgetApprovals(cardID: cardID, cardComputerKey: cardComputerKey) }
        journalize(approval, cardID: cardID, cardComputerKey: cardComputerKey, round: round)
        return approval
    }

    /// The cards with an unfinished approval in the journal that was sent to this
    /// session's computer, each with the key of the computer that filed it.
    nonisolated func journaledCards() -> [SecretJournaledCard] {
        guard let journal, let computerKey = client.computerID else { return [] }
        return journal.entries().filter { $0.computerKey == computerKey }.map {
            SecretJournaledCard(cardID: $0.cardID, cardComputerKey: $0.cardComputer)
        }
    }

    /// Saves an unfinished approval in the journal. Only an approval with an effect
    /// id can be resolved later, and only one sent to a named computer can be
    /// found again after a relaunch; any other stays in memory alone. The
    /// card's computer is written only when it isn't this one, so a local
    /// approval's entry reads as it always has.
    private nonisolated func journalize(_ approval: SecretUnconfirmedApproval, cardID: String, cardComputerKey: String?, round: UInt64) {
        guard let journal, let effect = approval.effect, let computerKey = client.computerID else { return }
        // A failed write leaves the approval unconfirmed in memory, as it
        // would be with no journal.
        try? journal.save(SecretApprovalJournal.Entry(
            effect: effect, computerKey: computerKey, cardID: cardID, envelope: approval.envelope,
            cardComputerKey: cardComputerKey == computerKey ? nil : cardComputerKey,
            round: round == 0 ? nil : round, listSignature: approval.listSignature, granted: approval.granted))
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
        return (fingerprint, try keyStore.existingApproval())
    }

    func signVaultAccess(_ statement: VaultAccessStatement, reason: String) async throws -> VaultAccessApproval.Signed {
        switch await prepare() {
        case .ready: break
        case let .cannotHoldKeys(state): throw SecretFault.signingKeyUnavailable(state)
        case .keyConflict: throw VaultAccessOutcome.SigningFailure.keyConflict
        case let .notRegistered(failure): throw VaultAccessOutcome.SigningFailure.registration(failure)
        }
        guard let fingerprint = await deviceFingerprint() else {
            throw SecretFault.signingKeyUnavailable(.fingerprintUnavailable)
        }
        return try await VaultAccessApproval.sign(statement, fingerprint: fingerprint,
            issuedAtMillis: Int64(clock().timeIntervalSince1970 * 1_000), keys: loadKeys(), reason: reason)
    }

    func vaultAccessRefused(_ code: VaultAccessRefusal) {
        if code == .phoneNotRegistered { forgetRegistration(after: SecretRefusal(code: SecretCode.phoneNotRegistered.rawValue)) }
    }
}
