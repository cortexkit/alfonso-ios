import AuthenticationServices
import CryptoKit
import UIKit

@MainActor
protocol RecoveryPasskeyPhoneAuthorizing {
    func authorize(_ statement: RecoveryPasskeyPhoneStatement, anchor: UIWindow,
                   beforeRegistration: () throws -> Void) async throws -> RecoveryPasskeyPhoneCredential
    func assert(_ statement: RecoveryPasskeyPhoneStatement, credentialID: Data,
                anchor: UIWindow) async throws -> RecoveryPasskeyPhoneCredential
}

struct RecoveryPasskeyPhoneCredential {
    let id: Data
    let output: SymmetricKey?
}

@MainActor
struct SystemRecoveryPasskeyPhoneAuthorizer: RecoveryPasskeyPhoneAuthorizing {
    typealias Perform = @MainActor (ASAuthorizationRequest, UIWindow, ASAuthorizationController.RequestOptions) async throws -> RecoveryPasskeyPhoneCredential
    private let provider = ASAuthorizationPlatformPublicKeyCredentialProvider(
        relyingPartyIdentifier: RecoveryPasskeyPhoneStatement.relyingParty)
    private let perform: Perform

    init(perform: @escaping Perform = { request, anchor, options in
        try await Ceremony(request, anchor: anchor).perform(options: options)
    }) {
        self.perform = perform
    }

    func authorize(_ statement: RecoveryPasskeyPhoneStatement, anchor: UIWindow,
                   beforeRegistration: () throws -> Void) async throws -> RecoveryPasskeyPhoneCredential {
        let input = statement.passkeySalt
        do {
            let request = try assertion(input: input, credentialID: nil)
            return try await perform(request, anchor, .preferImmediatelyAvailableCredentials)
        } catch is CancellationError {
            // iOS uses the same cancellation code for a missing local passkey and
            // a cancelled assertion. The registration sheet asks before creating one.
            try Task.checkCancellation()
        }

        try beforeRegistration()
        let registration = try registration(input: input, recoveryKeyID: statement.recoveryKeyID)
        let created = try await perform(registration, anchor, [])
        try Task.checkCancellation()
        if created.output != nil { return created }
        return try await assert(statement, credentialID: created.id, anchor: anchor)
    }

    func assert(_ statement: RecoveryPasskeyPhoneStatement, credentialID: Data,
                anchor: UIWindow) async throws -> RecoveryPasskeyPhoneCredential {
        let request = try assertion(input: statement.passkeySalt, credentialID: credentialID)
        return try await perform(request, anchor, [])
    }

    func assertion(input: Data, credentialID: Data?) throws -> ASAuthorizationPlatformPublicKeyCredentialAssertionRequest {
        let request = provider.createCredentialAssertionRequest(challenge: try RecoveryPasskeyPhoneSeal.randomBytes(32))
        if let credentialID {
            request.allowedCredentials = [ASAuthorizationPlatformPublicKeyCredentialDescriptor(credentialID: credentialID)]
        }
        request.prf = .inputValues(.saltInput1(input))
        request.userVerificationPreference = .required
        return request
    }

    /// The desktop names its recovery passkeys the same way. The start of the
    /// recovery key's id tells a person with several recovery passkeys in
    /// Passwords which one opens which files.
    static func accountName(recoveryKeyID: String) -> String { "CortexKit recovery \(recoveryKeyID.prefix(8))" }

    func registration(input: Data, recoveryKeyID: String) throws -> ASAuthorizationPlatformPublicKeyCredentialRegistrationRequest {
        // Reusing the user ID would replace an existing passkey. Older recovery
        // files need the passkey that sealed them, so always add a separate one.
        let request = provider.createCredentialRegistrationRequest(
            challenge: try RecoveryPasskeyPhoneSeal.randomBytes(32), name: Self.accountName(recoveryKeyID: recoveryKeyID),
            userID: try RecoveryPasskeyPhoneSeal.randomBytes(32))
        request.prf = .inputValues(.saltInput1(input))
        request.userVerificationPreference = .required
        return request
    }

    private final class Ceremony: NSObject, ASAuthorizationControllerDelegate,
        ASAuthorizationControllerPresentationContextProviding {
        private let controller: ASAuthorizationController
        private let anchor: UIWindow
        private var continuation: CheckedContinuation<RecoveryPasskeyPhoneCredential, any Error>?

        init(_ request: ASAuthorizationRequest, anchor: UIWindow) {
            controller = ASAuthorizationController(authorizationRequests: [request])
            self.anchor = anchor
            super.init()
            controller.delegate = self
            controller.presentationContextProvider = self
        }

        func perform(options: ASAuthorizationController.RequestOptions = []) async throws -> RecoveryPasskeyPhoneCredential {
            try await withTaskCancellationHandler {
                try Task.checkCancellation()
                return try await withCheckedThrowingContinuation { continuation in
                    self.continuation = continuation
                    controller.performRequests(options: options)
                }
            } onCancel: {
                Task { @MainActor in
                    self.finish(.failure(CancellationError()))
                    self.controller.cancel()
                }
            }
        }

        func presentationAnchor(for controller: ASAuthorizationController) -> ASPresentationAnchor { anchor }

        func authorizationController(controller: ASAuthorizationController, didCompleteWithAuthorization authorization: ASAuthorization) {
            switch authorization.credential {
            case let result as ASAuthorizationPlatformPublicKeyCredentialAssertion:
                finish(.success(.init(id: result.credentialID, output: result.prf?.first)))
            case let result as ASAuthorizationPlatformPublicKeyCredentialRegistration:
                finish(.success(.init(id: result.credentialID, output: result.prf?.first)))
            default:
                finish(.failure(Failure.unexpectedCredential))
            }
        }

        func authorizationController(controller: ASAuthorizationController, didCompleteWithError error: any Error) {
            if (error as? ASAuthorizationError)?.code == .canceled {
                finish(.failure(CancellationError()))
            } else {
                finish(.failure(Failure.unexpectedCredential))
            }
        }

        private enum Failure: Error { case unexpectedCredential }

        private func finish(_ result: Result<RecoveryPasskeyPhoneCredential, any Error>) {
            let waiting = continuation
            continuation = nil
            waiting?.resume(with: result)
        }
    }
}
