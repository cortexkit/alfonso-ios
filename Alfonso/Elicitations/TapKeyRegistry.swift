import Foundation
import Observation
import SubcFed

/// Why no tap key was made. Nothing was stored then, and the key that was
/// started is gone.
enum TapKeyCreationFailure: Error, Equatable {
    /// A simulator build never makes one.
    case notInThisBuild
    /// The key that was to vouch isn't the consent key this phone holds.
    case otherApprovalKey
    /// The task was cancelled, or this phone's keys were deleted meanwhile.
    case interrupted
    /// The consent key's signature doesn't verify.
    case invalidSignature
    case key(SecretFault)
}

/// This phone's tap key: making it, whether each computer holds it for the
/// live session, and its end.
///
/// The key exists only once `make` was called; no launch and no connection
/// makes one. A phone that has one registers it on each computer that offers
/// `callosum.tap_key_register`, after `ConfigConsentKeyRegistry` has confirmed
/// the consent key there, since the computer checks the tap key's statement
/// with that key. A registration counts only as long as the consent key's
/// registration that it followed: when that one ends, this one does.
@MainActor @Observable
final class TapKeyRegistry {
    struct Registration: Equatable, Sendable {
        /// The consent key's facts, which the computer repeated for this key.
        let facts: ConfigConsentComputerFacts
        /// The tap key's fingerprint.
        let keyFingerprint: String
        /// The session (`ConfigConsentSessions`) it was read over.
        let session: UInt64
    }

    private typealias Approval = ConfigConsentKeyRegistry.Registration
    private typealias ApprovalValidity = ConfigConsentKeyRegistry.RegistrationValidity

    private struct Held {
        let registration: Registration
        let approval: Approval
        let validity: ApprovalValidity
    }

    /// One key tried under one registration of the consent key.
    private struct Attempt {
        let validity: ApprovalValidity
        let keyFingerprint: String

        func isSame(as other: Attempt) -> Bool {
            validity === other.validity && keyFingerprint == other.keyFingerprint
        }
    }

    /// A key that isn't tried again over a session.
    private struct Stop: Equatable {
        let session: UInt64
        let keyFingerprint: String
    }

    /// Set by the consent key's registry, which owns this one.
    @ObservationIgnored weak var approvals: ConfigConsentKeyRegistry?
    @ObservationIgnored private let keys: TapKeyStore
    private var held: [String: Held] = [:]
    @ObservationIgnored private var attempts: [String: Attempt] = [:]
    @ObservationIgnored private var stops: [String: Stop] = [:]
    /// The session over which a refusal last made the consent key register
    /// again, by computer.
    @ObservationIgnored private var approvalReruns: [String: UInt64] = [:]
    /// The last line without a call behind it, so that a computer whose
    /// catalog changes often doesn't fill the log with the same one.
    @ObservationIgnored private var quietLines: [String: (validity: ApprovalValidity, step: ConnectionLog.TapKeyStep)] = [:]
    /// A key that the consent key hasn't signed for yet, only in memory until it has.
    @ObservationIgnored private var candidate: (keyData: Data, publicKey: Data)?
    /// Counts the deletions, so a key whose making one overtook isn't stored.
    @ObservationIgnored private var deletions: UInt64 = 0

    init(keys: TapKeyStore) { self.keys = keys }

    /// False on simulator builds, which never make, register or use the key.
    var isEnabled: Bool { approvals?.isEnabled ?? false }

    // MARK: The key

    /// Whether this phone has a tap key that can be used now.
    var hasKey: Bool { isEnabled && (try? keys.load()) != nil }

    /// The tap key's signer, when it is the key that `registration` names.
    /// Never makes a key.
    func signer(for registration: Registration) -> TapKeySigner? {
        guard isEnabled, let key = try? keys.load(), key.fingerprint == registration.keyFingerprint else { return nil }
        return key.signer
    }

    /// This phone's tap key, made if there is none.
    ///
    /// `approvalKey` is the consent key's signer
    /// (`ConfigConsentKeyRegistry.signer(for:)`) and `check` the check of the
    /// card that is being signed anyway: the statement is signed under that
    /// one, so the person isn't asked a second time. The key is stored last,
    /// together with its statement and a signature that verified. Of two calls
    /// at once, both get the key that was stored first.
    ///
    /// Registers nothing. Call `sessionReady` for the computers that should
    /// have the key before their next session.
    func make(
        approvalKey: any SecretApprovalSigner, under check: CardOwnerCheck
    ) async throws(TapKeyCreationFailure) -> TapKey {
        guard isEnabled else { throw .notInThisBuild }
        guard !Task.isCancelled else { throw .interrupted }
        let started = deletions
        let publicKey: Data, made: (keyData: Data, publicKey: Data)
        do {
            if let existing = try keys.load() { return existing }
            publicKey = try approvalKey.publicKeyX963()
            guard try keys.approvalPublicKey() == publicKey else { throw TapKeyCreationFailure.otherApprovalKey }
            made = try keys.maker.makeKey()
        } catch { throw Self.failure(error) }
        let statement = TapKeyStatement(
            approvalKeyFingerprint: ConfigConsentKeyStore.fingerprint(publicKey: publicKey), tapPublicKey: made.publicKey)
        guard let bytes = statement.canonicalBytes else { throw .key(.signingKeyUnavailable(.corruptStoredKey)) }
        let signature: Data
        do {
            // The check already carries the sentence the person sees. Without
            // a check the enclave refuses the empty reason, so this can't put
            // up a second prompt.
            signature = try await check.signer(approvalKey).sign(bytes, reason: "")
        } catch {
            throw Task.isCancelled ? .interrupted : .key(error)
        }
        guard !Task.isCancelled, deletions == started else { throw .interrupted }
        guard SecretSignature.isValid(signature, for: bytes, publicKey: publicKey) else { throw .invalidSignature }
        do {
            // The consent key can have been replaced while the person was asked.
            guard try keys.approvalPublicKey() == publicKey else { throw TapKeyCreationFailure.otherApprovalKey }
            return try keys.add(keyData: made.keyData, publicKey: made.publicKey, statement: bytes, signature: signature)
        } catch { throw Self.failure(error) }
    }

    /// The public half of a key that the consent key could introduce with the person's next signature: a new one, while this phone has none
    /// and `client`'s computer would take it.
    func keyToIntroduce(to client: any ManagementClient) async -> Data? {
        guard isEnabled, await client.isOperationAvailable(FedOperation.tapKeyRegister.rawValue) else { return nil }
        do {
            guard try keys.load() == nil else { return nil }
            if candidate == nil { candidate = try keys.maker.makeKey() }
            return candidate?.publicKey
        } catch { return nil }
    }

    /// Stores the key from `keyToIntroduce` with what the consent key has signed for it, and brings it to the computer. False when either
    /// fails: a key that is stored by then goes there with the next session.
    func introduce(_ publicKey: Data, statement: Data, signature: Data, to computerID: String, client: any ManagementClient) async -> Bool {
        guard isEnabled, let candidate, candidate.publicKey == publicKey,
              let approvalKey = try? keys.approvalPublicKey(), let says = TapKeyStatement(bytes: statement), says.tapPublicKey == publicKey,
              says.approvalKeyFingerprint == ConfigConsentKeyStore.fingerprint(publicKey: approvalKey),
              SecretSignature.isValid(signature, for: statement, publicKey: approvalKey),
              let key = try? keys.add(keyData: candidate.keyData, publicKey: publicKey, statement: statement, signature: signature)
        else { return false }
        self.candidate = nil
        guard key.signer.publicKey == publicKey else { return false }
        await sessionReady(computerID: computerID, client: client)
        return await current(computerID: computerID, client: client)?.keyFingerprint == key.fingerprint
    }

    /// The stored key whose public half is `publicKey`.
    func signer(publicKey: Data) -> TapKeySigner? {
        guard isEnabled, let key = try? keys.load(), key.signer.publicKey == publicKey else { return nil }
        return key.signer
    }

    private static func failure(_ error: any Error) -> TapKeyCreationFailure {
        if let failure = error as? TapKeyCreationFailure { return failure }
        return .key(error as? SecretFault ?? .signingKeyUnavailable(.corruptStoredKey))
    }

    /// Deletes the key with its statement and signature, on every build.
    func forget() throws(SecretFault) {
        deletions += 1
        candidate = nil
        held.removeAll()
        attempts.removeAll()
        try keys.delete()
    }

    // MARK: Registrations

    /// The registration kept for `computerID`, for drawing. To sign, use
    /// `current(computerID:client:)`, which also checks the session.
    func registration(computerID: String?) -> Registration? {
        guard let computerID, let held = held[computerID], held.validity.isValid,
              approvals?.registration(computerID: computerID) == held.approval else { return nil }
        return held.registration
    }

    /// The registration to sign with: only while the session it was read over
    /// is still the client's live one.
    func current(computerID: String?, client: any ManagementClient) async -> Registration? {
        guard let computerID, let registration = registration(computerID: computerID),
              await approvals?.current(computerID: computerID, client: client) != nil,
              self.registration(computerID: computerID) == registration else { return nil }
        return registration
    }

    func sessionEnded(computerID: String) {
        held[computerID] = nil
        attempts[computerID] = nil
        stops[computerID] = nil
        approvalReruns[computerID] = nil
        quietLines[computerID] = nil
    }

    /// Registers the tap key on `computerID` if it isn't there yet. Called
    /// after each read of the consent key's registration, and does nothing
    /// without a confirmed one. A key is tried once under each such
    /// registration, so another call during or after an attempt sends nothing.
    ///
    /// As for the consent key, every stop goes to the connection log except
    /// that of an attempt whose session ended or was read again meanwhile.
    func sessionReady(computerID: String, client: any ManagementClient) async {
        guard isEnabled, !Task.isCancelled, let approvals,
              let approval = await approvals.current(computerID: computerID, client: client),
              let validity = approvals.validity(for: approval, computerID: computerID) else { return }
        let key: TapKey
        do {
            guard let stored = try keys.load() else { return noteOnce(.noKey, computerID: computerID, validity: validity) }
            key = stored
        } catch {
            return noteOnce(.keyUnavailable, computerID: computerID, validity: validity,
                            reason: ConfigConsentKeyRegistry.keyFailure(error))
        }
        guard await client.isOperationAvailable(FedOperation.tapKeyRegister.rawValue) else {
            return noteOnce(.notOffered, computerID: computerID, validity: validity)
        }
        let attempt = Attempt(validity: validity, keyFingerprint: key.fingerprint)
        let stop = Stop(session: approval.session, keyFingerprint: key.fingerprint)
        guard validity.isValid, stops[computerID] != stop,
              attempts[computerID]?.isSame(as: attempt) != true else { return }
        attempts[computerID] = attempt
        let outcome = await register(key, after: approval, validity: validity, client: client)
        // The key can have been deleted and the session can have ended.
        guard attempts[computerID]?.isSame(as: attempt) == true,
              await approvals.current(computerID: computerID, client: client) == approval, validity.isValid,
              attempts[computerID]?.isSame(as: attempt) == true else { return }
        switch outcome {
        case let .registered(alreadyThere):
            held[computerID] = Held(
                registration: Registration(facts: approval.facts, keyFingerprint: key.fingerprint, session: approval.session),
                approval: approval, validity: validity)
            approvals.note(tapKey: alreadyThere ? .held : .registered, computerID: computerID, reason: nil)
        case let .stopped(step, reason):
            stops[computerID] = stop
            approvals.note(tapKey: step, computerID: computerID, reason: reason)
        case let .approvalKeyMissing(reason):
            approvals.note(tapKey: .refused, computerID: computerID, reason: reason)
            // The computer just said that it doesn't have the consent key this
            // phone took for confirmed. Reading and registering that key once
            // more can repair it. A computer that then says the same again
            // contradicts itself, and asking further would never end.
            guard approvalReruns[computerID] != approval.session else {
                stops[computerID] = stop
                return
            }
            approvalReruns[computerID] = approval.session
            await approvals.sessionReady(computerID: computerID, client: client)
            await sessionReady(computerID: computerID, client: client)
        }
    }

    private func noteOnce(_ step: ConnectionLog.TapKeyStep, computerID: String, validity: ApprovalValidity,
                          reason: String? = nil) {
        if let last = quietLines[computerID], last.validity === validity, last.step == step { return }
        quietLines[computerID] = (validity, step)
        approvals?.note(tapKey: step, computerID: computerID, reason: reason)
    }

    private enum Outcome {
        case registered(alreadyThere: Bool)
        /// The computer doesn't have the consent key that signed for this one.
        case approvalKeyMissing(reason: String)
        /// Nothing more is tried over this session.
        case stopped(ConnectionLog.TapKeyStep, reason: String?)
    }

    /// Reads the status and registers the key when the computer holds none or
    /// another. Sent tracked. A reply lost on the way back is settled from the
    /// transport's record, else by reading the status again, and the
    /// registration is never sent again blind.
    private func register(
        _ key: TapKey, after approval: Approval, validity: ApprovalValidity, client: any ManagementClient
    ) async -> Outcome {
        switch await Self.readStatus(client, key: key, approval: approval) {
        case .elsewhere: break
        case let .settled(outcome): return outcome
        }
        let method = FedOperation.tapKeyRegister.rawValue
        // The key's own signature over the same bytes shows the computer that this phone has the private half, too.
        let ownSignature: Data
        do { ownSignature = try await key.signer.signWithoutCheck(key.statement) } catch {
            return .stopped(.keyUnavailable, reason: ConfigConsentKeyRegistry.keyFailure(error))
        }
        do {
            // No `chain`: a computer refuses an iPhone that sends one.
            let reply = try await client.callTracked(
                method: method,
                params: ["statement": Base64URL.encode(key.statement), "signature": Base64URL.encode(key.signature),
                         "tap_key_signature": Base64URL.encode(ownSignature)],
                dispatchAllowed: { validity.isValid })
            return Self.outcome(ofReceipt: reply.body, key: key, approval: approval)
        } catch let error as ManagementTrackedCallError {
            if error.underlying.managementCode != nil { return Self.outcome(ofRefusal: error.underlying, step: .refused) }
            if let effect = error.lostReplyEffect {
                switch await client.settledMutation(effect: effect, method: method) {
                case let .reply(body): return Self.outcome(ofReceipt: body, key: key, approval: approval)
                case let .refused(refusal): return Self.outcome(ofRefusal: refusal, step: .refused)
                case .notSent, .indeterminate, .unknown: break
                }
            }
        } catch {}
        guard validity.isValid, case .settled(.registered) = await Self.readStatus(client, key: key, approval: approval) else {
            return .stopped(.unconfirmed, reason: nil)
        }
        return .registered(alreadyThere: false)
    }

    private enum StatusRead {
        /// The computer holds no tap key for this phone, or another one.
        case elsewhere
        case settled(Outcome)
    }

    private static func readStatus(_ client: any ManagementClient, key: TapKey, approval: Approval) async -> StatusRead {
        let body: Data
        do {
            body = try await client.call(method: FedOperation.tapKeyStatus.rawValue, params: [:])
        } catch {
            guard error.managementCode != nil else { return .settled(.stopped(.statusUnreadable, reason: "unreadableReply")) }
            return .settled(outcome(ofRefusal: error, step: .statusUnreadable))
        }
        switch read(body, states: ["none", "registered"], approval: approval) {
        case let .failure(refused): return .settled(refused.outcome)
        case let .success(reply):
            return reply.keyFingerprint == key.fingerprint ? .settled(.registered(alreadyThere: true)) : .elsewhere
        }
    }

    private static func outcome(ofReceipt body: Data, key: TapKey, approval: Approval) -> Outcome {
        switch read(body, states: ["registered", "already_registered", "replaced"], approval: approval) {
        case let .failure(refused): return refused.outcome
        case let .success(reply):
            return reply.keyFingerprint == key.fingerprint
                ? .registered(alreadyThere: false) : .stopped(.unconfirmed, reason: "fingerprint")
        }
    }

    private struct UnusableReply: Error { let outcome: Outcome }

    /// A reply that has exactly the contract's members and names the computer,
    /// the phone and the pairing of the consent key's registration.
    private static func read(
        _ body: Data, states: Set<String>, approval: Approval
    ) -> Result<ConfigConsentKeyReply, UnusableReply> {
        func unusable(_ step: ConnectionLog.TapKeyStep, _ reason: String? = nil) -> Result<ConfigConsentKeyReply, UnusableReply> {
            .failure(UnusableReply(outcome: .stopped(step, reason: reason)))
        }
        let unreadable: ConnectionLog.TapKeyStep = states.contains("none") ? .statusUnreadable : .unconfirmed
        let reply: ConfigConsentKeyReply
        do { reply = try ConfigConsentKeyReply(reading: body) } catch { return unusable(unreadable, error.check) }
        guard states.contains(reply.state) else { return unusable(unreadable, "state") }
        // The consent key's status can also say whether that key counts for
        // fleet records. The tap key's never does.
        let members = (try? JSONSerialization.jsonObject(with: body) as? [String: Any])?.count
        guard members == (reply.keyFingerprint == nil ? 4 : 5) else { return unusable(unreadable, "members") }
        if reply.facts.computer != approval.facts.computer { return unusable(.otherComputer) }
        if reply.facts.deviceFingerprint != approval.facts.deviceFingerprint { return unusable(.otherPhone) }
        if reply.facts.pairingID != approval.facts.pairingID { return unusable(.otherPairing) }
        return .success(reply)
    }

    /// What a refusal means, by its code and `detail.reason` alone. Any that
    /// this app doesn't know is a refusal like the others. `tap_key_unavailable`
    /// needs no case of its own: every stop lasts until the next session.
    private static func outcome(ofRefusal error: any Error, step: ConnectionLog.TapKeyStep) -> Outcome {
        let code = error.managementCode ?? "unknown"
        // Set apart from the name of a check that a readable reply failed.
        let line = step == .statusUnreadable ? "refused \(code)" : code
        guard code == "tap_key_refused", case let .object(detail)? = error.managementDetail,
              case let .string(reason)? = detail["reason"] else { return .stopped(step, reason: line) }
        switch reason {
        case "no_approval_key", "other_approval_key": return .approvalKeyMissing(reason: "\(line) \(reason)")
        case "signature", "tap_key_signature": return .stopped(step, reason: "\(line) \(reason)")
        default: return .stopped(step, reason: "\(line) other")
        }
    }
}
