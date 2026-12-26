import Foundation

enum OperatorPresenceSigning {
    static func sign(_ statement: Data, with signer: any SecretApprovalSigner) async throws(SecretFault) -> Data {
        try await signer.sign(statement, reason: VerificationWords.title)
    }

    static func parameters(requestID: String, statement: Data, signature: Data) -> [String: String] {
        ["request_id": requestID, "statement": String(decoding: statement, as: UTF8.self),
         "signature": signature.base64EncodedString()]
    }
}

extension OperatorPresenceReviewRequest {
    func statement(for decision: Decision, at time: OperatorPresenceMoment = .now) -> Data? {
        guard deadline.isOpen(at: time) else { return nil }
        return SecretCanonicalJSON.encode([
            "answer": decision.rawValue, "computer": facts.computer, "device_fingerprint": facts.deviceFingerprint,
            "expires_at_ms": String(expiresAtMs), "pairing_id": facts.pairingID, "request_id": id,
            "review_digest": digest, "scope": scope.rawValue, "v": "cortexkit-operator-presence-review-v1",
        ] as [String: Any])
    }

    func unsignedDeclineParameters(matching currentFacts: ConfigConsentComputerFacts?,
                                   at time: OperatorPresenceMoment = .now) -> [String: String]? {
        guard currentFacts == facts, deadline.isOpen(at: time) else { return nil }
        return ["request_id": id, "answer": "decline"]
    }

    /// The caller must have shown the full review and received a fresh Approve press.
    /// Keep checking that presentation and session after each suspension, since the
    /// request may end while the consent key is waiting for the owner's check.
    @MainActor
    func approve(on computer: OperatorPresenceService.Computer, session: UInt64,
                 approvals: OperatorPresenceService.Approvals, context: ApprovalAuthenticationContext, isCurrent: () -> Bool,
                 now: () -> OperatorPresenceMoment = { .now }) async throws -> [String: String]? {
        func canApprove() -> Bool {
            !Task.isCancelled && isCurrent() && computer.id == facts.computer
                && computer.liveSession() == session && deadline.isOpen(at: now())
        }
        return try await withTaskCancellationHandler {
            guard canApprove(), let registration = await approvals.current(computer),
                  canApprove(), registration.session == session, registration.facts == facts,
                  let signer = approvals.signer(registration) as? any ContextualApprovalSigner,
                  let key = try? signer.publicKeyX963(),
                  canApprove(), let statement = statement(for: .approve, at: now()) else { return nil }
            let signature = try await signer.sign(statement, context: context)
            guard canApprove(), SecretSignature.isValid(signature, for: statement, publicKey: key),
                  await approvals.current(computer) == registration, canApprove() else { return nil }
            return OperatorPresenceSigning.parameters(requestID: id, statement: statement, signature: signature)
        } onCancel: {
            context.invalidate()
        }
    }
}
