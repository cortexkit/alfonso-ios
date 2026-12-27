import Foundation
import SubcFed

/// The seven agent-secrets phone operations, over the raw management seam.
///
/// Every call is routed to the computer's vault module (`SecretModule.moduleID`)
/// and its body goes out exactly as `SecretRequest` built it: claustrum matches
/// keys as a set and reads the phone from the attested route, so an identity
/// field would get the call refused and could carry nothing anyway
/// (`FedManagementClient.identityFreeOperations`).
///
/// A refusal arrives two ways and both are handled here, never by reading text:
/// `invalid_params` is a transport error frame with no class, and every other
/// refusal is a `{error: {code, class}}` result body. An unknown code stays a
/// string and is never retried (`SecretRefusal`).
extension ManagementClient {
    /// The sentence for a reply this build couldn't read, named by its fault and
    /// never by the reply's content.
    static func replySentence(_ error: any Error) -> String {
        (error as? SecretReplyFault)?.sentence ?? "The computer's reply couldn't be read."
    }

    /// `secret.phone_keys_register {deposit_pub, approval_pub}`. Answers
    /// `stored` or `already_stored`; `phone_key_conflict` means the vault holds
    /// different keys for this pairing and the phone must be re-paired.
    func registerSecretPhoneKeys(
        depositPublicKey: Data, approvalPublicKey: Data
    ) async throws(SecretCallFailure) -> SecretRegistrationAnswer {
        let body = SecretRequest.phoneKeysRegister(
            depositPublicKey: depositPublicKey, approvalPublicKey: approvalPublicKey)
        let data = try await secretCall(FedOperation.secretPhoneKeysRegister, body)
        do {
            return try SecretReply.registrationAnswer(from: data)
        } catch {
            throw .unreadable(Self.replySentence(error))
        }
    }

    /// `secret.deposit_keys {}`: the computer's self member id and its current
    /// deposit key. Needs no pairing lookup at the vault, so it is the one read
    /// that answers before this phone is registered.
    func secretDepositKeys() async throws(SecretCallFailure) -> SecretReply.DepositKeys {
        let data = try await secretCall(FedOperation.secretDepositKeys, SecretRequest.depositKeys)
        do {
            return try SecretReply.depositKeys(from: data)
        } catch {
            throw .unreadable(Self.replySentence(error))
        }
    }

    /// A sealed `secret.deposit`. `stored` names the new incarnation;
    /// `already_stored` means the vault already holds this exact deposit.
    func depositSecret(
        _ body: [String: String], extendedScope: SecretExtendedScope? = nil, localScope: SecretLocalProgramScope? = nil
    ) async throws(SecretCallFailure) -> SecretReply.DepositStatus {
        let data: Data
        if let localScope {
            var params = body.mapValues { $0 as any Sendable }
            params.merge(localScope.params) { _, scope in scope }
            data = try await secretCall(FedOperation.secretDeposit, params)
        } else if let extendedScope {
            data = try await secretCall(FedOperation.secretDeposit, SecretExtendedDepositRequest(fields: body, scope: extendedScope).params)
        } else {
            data = try await secretCall(FedOperation.secretDeposit, body)
        }
        do {
            return try SecretReply.depositStatus(from: data)
        } catch {
            throw .unreadable(Self.replySentence(error))
        }
    }

    /// `secret.approve {envelope_b64url, signature_b64url, card_ref?}`: the
    /// signed approval of a use request. Answers one result per envelope item,
    /// in envelope order.
    ///
    /// Sent as a tracked call, so that when its answer is lost the failure
    /// carries the transport's effect id, and the vault's recorded answer can
    /// be read later (`settledSecretApproval`) without sending it again.
    func approveSecretUse(
        envelope: Data, signature: Data, cardRef: String?, dispatchAllowed: (@Sendable () -> Bool)? = nil
    ) async throws(SecretTrackedFailure) -> [SecretItemResult] {
        try await approveSecretUse(SecretRequest.approve(envelope: envelope, signature: signature, cardRef: cardRef),
                                   dispatchAllowed: dispatchAllowed)
    }

    /// The same call with a body already built (`SecretRequest.approve`).
    func approveSecretUse(
        _ body: [String: any Sendable], dispatchAllowed: (@Sendable () -> Bool)?
    ) async throws(SecretTrackedFailure) -> [SecretItemResult] {
        let reply: ManagementTrackedReply
        do {
            reply = try await callTracked(method: FedOperation.secretApprove.rawValue, params: body, dispatchAllowed: dispatchAllowed)
        } catch {
            let tracked = error as? ManagementTrackedCallError
            let underlying = tracked?.underlying ?? error
            throw SecretTrackedFailure(
                failure: .reading(underlying), effect: tracked?.effect, provedNotSent: underlying.provedNotSent)
        }
        if let refusal = SecretRefusal(reply: reply.body) {
            throw SecretTrackedFailure(failure: .refused(refusal), effect: reply.effect, provedNotSent: false)
        }
        do {
            return try SecretReply.results(from: reply.body)
        } catch {
            throw SecretTrackedFailure(
                failure: .unreadable(Self.replySentence(error)), effect: reply.effect, provedNotSent: false)
        }
    }

    /// What the vault recorded for a `secret.approve` whose answer was lost,
    /// read from this phone's transport store by the call's effect id. Sends
    /// nothing to the vault.
    func settledSecretApproval(effect: String, timeout: Duration) async -> SecretSettledApproval {
        let data: Data
        do {
            data = try await settledOutcome(
                ofEffect: effect, method: FedOperation.secretApprove.rawValue, timeout: timeout)
        } catch {
            return SecretSettledApproval(failure: error)
        }
        if let refusal = SecretRefusal(reply: data) { return .refused(refusal) }
        guard let results = try? SecretReply.results(from: data) else { return .unknown }
        return .results(results)
    }

    /// The signed `secret.delete {envelope_b64url, signature_b64url}`: the
    /// approval of a delete statement. Answers one result per item.
    func deleteSecret(
        envelope: Data, signature: Data
    ) async throws(SecretCallFailure) -> [SecretItemResult] {
        let data = try await secretCall(
            FedOperation.secretDelete, SecretRequest.deleteCommit(envelope: envelope, signature: signature))
        do {
            return try SecretReply.results(from: data)
        } catch {
            throw .unreadable(Self.replySentence(error))
        }
    }

    /// The first `secret.delete`: asks the computer to draw up a delete
    /// statement for this target, which the person then approves with Face ID
    /// and sends back as the signed delete.
    func requestSecretDelete(_ target: SecretDeleteTarget) async throws(SecretCallFailure) -> SecretReply.DeleteRequest {
        let body: [String: any Sendable] = switch target {
        case let .own(entry): SecretRequest.deleteRequest(name: entry.name)
        case let .elsewhere(password): SecretRequest.deleteRequest(password)
        }
        let data = try await secretCall(FedOperation.secretDelete, body)
        do {
            return try SecretReply.deleteRequest(from: data)
        } catch {
            throw .unreadable(Self.replySentence(error))
        }
    }

    /// `secret.list {}`: every secret the vault holds, with its live grants and
    /// no material.
    func listSecrets() async throws(SecretCallFailure) -> [SecretListEntry] {
        let data = try await secretCall(FedOperation.secretList, SecretRequest.list)
        do {
            return try SecretReply.list(from: data)
        } catch {
            throw .unreadable(Self.replySentence(error))
        }
    }

    func secretInventory() async throws(SecretCallFailure) -> SecretInventory {
        let data = try await secretCall(FedOperation.secretList, SecretRequest.list)
        do { return try SecretReply.inventory(from: data) }
        catch { throw .unreadable(Self.replySentence(error)) }
    }

    /// `secret.home {}`: whether this computer keeps the account's agent
    /// secrets, or which computer does. To find the home, the phone asks paired
    /// computers whose live operation list offers it, even if they keep none.
    /// It needs no registered phone keys: the phone asks it before it knows
    /// which vault to register with.
    func secretHome(allowNullMode: Bool = true) async throws(SecretCallFailure) -> SecretHomeAnswer {
        let data = try await secretCall(FedOperation.secretHome, SecretRequest.home)
        do {
            return try SecretReply.home(from: data, allowNullMode: allowNullMode)
        } catch {
            throw .unreadable(Self.replySentence(error))
        }
    }

    func connectionStatus(_ request: CatalogSignIns.Request) async throws(SecretCallFailure) -> Data {
        try await secretCall(.connectDescribe, request.params)
    }

    /// `secret.revoke_grant {grant_id}`: unsigned, and answered `revoked` or
    /// `not_found` (an expired or already revoked grant, which is the state the
    /// caller wanted).
    func revokeSecretGrant(grantID: String) async throws(SecretCallFailure) -> Bool {
        let data = try await secretCall(
            FedOperation.secretRevokeGrant, SecretRequest.revokeGrant(grantID: grantID))
        do {
            return try SecretReply.revokeOutcome(from: data)
        } catch {
            throw .unreadable(Self.replySentence(error))
        }
    }

    /// Sends one phone operation to the vault and returns the result body,
    /// turning both refusal shapes into `SecretCallFailure.refused`.
    private func secretCall(
        _ operation: FedOperation, _ body: [String: any Sendable]
    ) async throws(SecretCallFailure) -> Data {
        let data: Data
        do {
            data = try await call(method: operation.rawValue, params: body)
        } catch {
            throw SecretCallFailure.reading(error)
        }
        // A refusal body is `{error: {code, class}}`; anything else is the
        // operation's own result.
        if let refusal = SecretRefusal(reply: data) { throw .refused(refusal) }
        return data
    }
}

/// A `secret.approve` that failed.
struct SecretTrackedFailure: Error, Sendable {
    let failure: SecretCallFailure
    /// The transport's effect id for the call, when it was given one: the key
    /// to the vault's recorded answer after a lost reply.
    let effect: String?
    /// The call provably never reached the computer, so nothing landed.
    let provedNotSent: Bool
}

/// What the vault recorded for a `secret.approve` whose answer was lost.
enum SecretSettledApproval: Equatable, Sendable {
    /// The vault's answer: one result per envelope item.
    case results([SecretItemResult])
    /// The vault refused the whole envelope.
    case refused(SecretRefusal)
    /// The call never reached the vault, so nothing was granted.
    case notSent
    /// Not known: the call may have arrived, or the lookup failed.
    case unknown

    /// Sorts the error a settled-outcome lookup threw. A recorded refusal is
    /// read by its code, as a direct refusal is. Only reconciliation's proof
    /// that the call never reached the computer means nothing landed; every
    /// other answer, `indeterminateMutation` included, leaves it unknown.
    init(failure error: any Error) {
        if let lookup = error as? FedSettledOutcomeError {
            // A failed lookup decides nothing about the call itself, and nor
            // would a lookup failure a later SubcFed adds.
            switch lookup {
            case .unknownEffect, .resultNotRetained, .storeClosed, .timedOut: self = .unknown
            @unknown default: self = .unknown
            }
            return
        }
        if case .mutationNotSent? = error.unwrappingUndispatched as? FedFailure {
            self = .notSent
        } else if let code = error.managementCode {
            self = .refused(SecretRefusal(code: code))
        } else {
            self = .unknown
        }
    }
}

extension SecretCallFailure {
    /// The sentence for a call that got no answer. Fixed, because a transport
    /// error's own wording can carry text from the network or the computer.
    static let noAnswerSentence = "The computer didn't answer."

    /// Sorts a failed `call` into a refusal (a known or unknown code) or a
    /// transport failure, by the error's type and code — never its wording.
    static func reading(_ error: any Error) -> SecretCallFailure {
        if let code = error.managementCode {
            // `invalid_params` and `permissions_operator_required` arrive as
            // transport frames without a class; a result-body refusal carries
            // its class in the body, which `SecretRefusal(reply:)` read.
            return .refused(SecretRefusal(code: code))
        }
        return .transport(noAnswerSentence)
    }
}
