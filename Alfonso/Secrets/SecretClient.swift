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

    /// The vault's raw answer. The removal rules own both the request body and the interpretation of the reply.
    func secretCopies(_ operation: SecretCopiesRead, arguments: String) async throws(SecretCallFailure) -> Data {
        guard let params = try? JSONDecoder().decode([String: String].self, from: Data(arguments.utf8)) else {
            throw .unreadable(SecretCallFailure.noAnswerSentence)
        }
        do { return try await call(method: operation.fed.rawValue, params: params) }
        catch { throw SecretCallFailure.reading(error) }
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

    /// The same for a permission that another computer reports. Here
    /// `not_found` says that nothing was started.
    func revokeSecretGrant(_ reported: SecretReportedGrant.Reference) async throws(SecretCallFailure) -> Bool {
        let data = try await secretCall(FedOperation.secretRevokeGrant, reported.revokeRequest)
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
extension SecretCallFailure {
    /// Sorts a failed `call` into a refusal (a known or unknown code) or a
    /// transport failure, by the error's type and code — never its wording.
    static func reading(_ error: any Error) -> SecretCallFailure {
        if let code = error.managementCode {
            // `invalid_params` and `permissions_operator_required` arrive as
            // transport frames without a class; a result-body refusal carries
            // its class in the body, which `SecretRefusal(reply:)` read.
            var refusal = SecretRefusal(code: code, causes: Trouble.Causes(refusal: error))
            // Codes with this prefix are the computer's own. What this phone may not ask for never ran; about the others see `CallEnd`.
            refusal.mayHaveStarted = code.hasPrefix("fed_") && code != "fed_not_exposed"
            return .refused(refusal)
        }
        return .transport(noAnswerSentence, mayHaveRun: !error.provedNotSent)
    }
}
