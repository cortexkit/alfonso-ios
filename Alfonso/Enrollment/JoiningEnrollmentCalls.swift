import Foundation
import os
import SubcFed

/// The joining phone's calls to the enrollment routes, authenticated with
/// its enrollment token:
///
/// - `GET /v1/device/enrollments/:id`, the request's current view;
/// - `POST /v1/device/enrollments/:id/proof/challenge` with a purpose of
///   `collect`, `refresh` or `withdraw`;
/// - `POST .../collect`, `.../refresh` and `.../cancel` with the challenge
///   signed by this phone's Ed25519 key.
///
/// SubcFed builds every request and decodes every reply closed, including
/// each route's refusals, and signs the challenge's transcript after checking
/// it. This type adds the bearer and reports each outcome in the terms the
/// waiting model acts on.
struct JoiningEnrollmentCalls: Sendable {
    let transport: any DeviceApprovalTransport
    /// Holds the Ed25519 key the request was made with.
    let keyStore: any FedPrivateKeyStore

    /// Why a call didn't give the phone what it asked for.
    enum Failure: Error, Equatable {
        /// No reply arrived.
        case unreachable
        /// The service no longer understands this version of the app.
        case appTooOld
        /// A refusal from the route's closed list, by status and code.
        case refused(status: Int, code: String, retryAfterSeconds: UInt64?)
        /// The collect reply's account signing key isn't the one this phone
        /// recorded at an earlier enrollment.
        case accountKeyMismatch
        /// Nothing shows that the collect reply's account signing key comes
        /// from CortexKit.
        case accountKeyUnproven
        /// The reply broke the route's contract, which includes a refusal
        /// code the route doesn't list. Named by SubcFed's code and field.
        case malformed(String)
        /// SubcFed refused to sign the challenge, for example because it
        /// names another key than this phone's.
        case signing(String)
    }

    struct Status {
        let view: DeviceApprovalEnrollmentView
        let viewJSON: Data
        let retryAfterSeconds: UInt64
    }

    func status(enrollmentID: String, token: String) async throws(Failure) -> Status {
        let request: DeviceApprovalReadRequest
        do {
            request = try DeviceApprovalRequests.enrollmentStatus(enrollmentID: enrollmentID)
        } catch {
            throw .malformed(Self.describe(error))
        }
        let reply = try await exchange(request.method, request.path, request.body, token)
        let decoded: DeviceApprovalReadReply
        do {
            decoded = try request.decodeReply(reply.body, statusCode: reply.status)
        } catch {
            throw .malformed(Self.describe(error))
        }
        switch decoded {
        case let .enrollment(view, retryAfterSeconds):
            guard let viewJSON = PendingEnrollmentJSON.enrollmentObject(in: reply.body) else {
                throw .malformed("enrollment")
            }
            return Status(view: view, viewJSON: viewJSON, retryAfterSeconds: EnrollmentRetryDelay.bounded(retryAfterSeconds))
        case let .refused(refusal):
            throw Self.refused(refusal)
        default:
            throw .malformed("enrollment_status")
        }
    }

    /// Asks for a challenge to prove possession of this phone's key and signs
    /// it. The returned request is ready to post, and can be posted again
    /// until the challenge expires.
    func signedProof(
        for view: DeviceApprovalEnrollmentView, purpose: PossessionChallenge.Purpose, token: String
    ) async throws(Failure) -> SignedProof {
        let request: DeviceApprovalChallengeRequest
        do {
            request = try DeviceApprovalRequests.possessionChallenge(for: view, purpose: purpose)
        } catch {
            throw .malformed(Self.describe(error))
        }
        let reply = try await exchange(request.method, request.path, request.body, token)
        let decoded: DeviceApprovalChallengeReply
        do {
            decoded = try request.decodeReply(reply.body, statusCode: reply.status)
        } catch {
            throw .malformed(Self.describe(error))
        }
        let challenge: PossessionChallenge
        switch decoded {
        case let .possession(possession): challenge = possession
        case let .refused(refusal): throw Self.refused(refusal)
        default: throw .malformed("challenge")
        }
        do {
            // The reason is shown only with an action-key prompt; a possession
            // proof signs with the Ed25519 key, which asks for nothing.
            let signed = try await DeviceApprovalRequests.sign(
                .possession(challenge),
                credentials: DeviceApprovalSigningCredentials(companionKeyStore: keyStore),
                reason: "")
            return SignedProof(challenge: challenge, request: signed)
        } catch {
            throw .signing(Self.describe(error))
        }
    }

    struct SignedProof: Sendable {
        let challenge: PossessionChallenge
        let request: DeviceApprovalDecisionRequest

        var expiresAt: Date {
            Date(timeIntervalSince1970: TimeInterval(UInt64(challenge.expiresAtMS.rawValue) ?? 0) / 1_000)
        }
    }

    /// Posts a signed collect proof. Returns the reply's bytes once SubcFed's
    /// closed collect decoder has accepted them under `trust`, which checks
    /// the account signing key and the registry snapshot's signature.
    /// `account` is the one that the person signed in to.
    func collect(_ proof: SignedProof, token: String, account: String, trust: AccountKeyTrust)
        async throws(Failure) -> Data
    {
        let request = proof.request
        var asksForCertificate = false
        if case .proof = trust { asksForCertificate = true }
        let reply = try await exchange(request.method, request.path, request.body, token, provesAccountKey: asksForCertificate)
        let decoded: DeviceApprovalDecisionReply
        do {
            decoded = switch trust {
            case let .recorded(pin):
                try request.decodeCollectReply(reply.body, statusCode: reply.status, trust: .pinned(pin))
            case let .proof(keys):
                try await keys.judged(for: account) {
                    try request.decodeCollectReply(reply.body, statusCode: reply.status, trust: .proven($0))
                }
            }
        } catch let error as DeviceApprovalError where error.code == .accountKeyMismatch {
            throw .accountKeyMismatch
        } catch let error as DeviceApprovalError where [.accountKeyUnproven, .accountKeyIssuerUnknown].contains(error.code) {
            PendingEnrollmentStorage.log.error("collect refused: \(error.code.rawValue, privacy: .public)")
            throw .accountKeyUnproven
        } catch {
            throw .malformed(Self.describe(error))
        }
        switch decoded {
        case .success(.collection(_)): return reply.body
        case let .refused(refusal): throw Self.refused(refusal)
        default: throw .malformed("collect")
        }
    }

    /// Posts a signed refresh proof and returns the new token.
    func refresh(_ proof: SignedProof, token: String) async throws(Failure) -> DeviceApprovalRefresh {
        switch try await decide(proof, token: token) {
        case let .refresh(refresh): return refresh
        default: throw .malformed("refresh")
        }
    }

    /// Posts a signed withdraw proof (`/cancel`) and returns the cancelled view.
    func withdraw(_ proof: SignedProof, token: String) async throws(Failure) -> DeviceApprovalEnrollmentView {
        switch try await decide(proof, token: token) {
        case let .enrollment(view): return view
        default: throw .malformed("withdraw")
        }
    }

    private func decide(_ proof: SignedProof, token: String) async throws(Failure) -> DeviceApprovalSuccess {
        let request = proof.request
        let reply = try await exchange(request.method, request.path, request.body, token)
        let decoded: DeviceApprovalDecisionReply
        do {
            decoded = try request.decodeReply(reply.body, statusCode: reply.status)
        } catch {
            throw .malformed(Self.describe(error))
        }
        switch decoded {
        case let .success(success): return success
        case let .refused(refusal): throw Self.refused(refusal)
        }
    }

    private func exchange(_ method: String, _ path: String, _ body: Data?, _ token: String, provesAccountKey: Bool = false)
        async throws(Failure) -> (body: Data, status: Int)
    {
        do {
            return try await transport.exchange(method: method, path: path, body: body, bearer: token, provesAccountKey: provesAccountKey)
        } catch is AppTooOldError {
            throw .appTooOld
        } catch {
            throw .unreachable
        }
    }

    private static func refused(_ refusal: DeviceApprovalServerRefusal) -> Failure {
        .refused(status: refusal.statusCode, code: refusal.code.rawValue,
                 retryAfterSeconds: refusal.retryAfterSeconds.map { EnrollmentRetryDelay.bounded($0) })
    }

    private static func describe(_ error: Error) -> String {
        if let error = error as? DeviceApprovalError { return "\(error.code.rawValue):\(error.field)" }
        return String(describing: type(of: error))
    }
}
