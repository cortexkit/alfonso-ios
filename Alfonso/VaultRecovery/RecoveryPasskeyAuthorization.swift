import AuthenticationServices
import CryptoKit
import Security
import UIKit

@MainActor
protocol RecoveryPasskeyAuthorizing {
    func output(credentialID: Data, input: Data, anchor: UIWindow) async throws -> SymmetricKey?
}

@MainActor
struct SystemRecoveryPasskeyAuthorizer: RecoveryPasskeyAuthorizing {
    func output(credentialID: Data, input: Data, anchor: UIWindow) async throws -> SymmetricKey? {
        var challenge = Data(count: 32)
        let status = challenge.withUnsafeMutableBytes { bytes in
            SecRandomCopyBytes(kSecRandomDefault, bytes.count, bytes.baseAddress!)
        }
        guard status == errSecSuccess else { throw RecoveryFileFailure.invalidInput }
        let request = Self.request(credentialID: credentialID, input: input, challenge: challenge)
        return try await Assertion(request: request, anchor: anchor).perform()
    }

    /// The passkey's output opens the whole recovery key, so the person must
    /// prove who they are, not only that they are there. An authenticator also
    /// answers with a different output without that proof, which would not
    /// open the file.
    static func request(credentialID: Data, input: Data,
                        challenge: Data) -> ASAuthorizationPlatformPublicKeyCredentialAssertionRequest {
        let provider = ASAuthorizationPlatformPublicKeyCredentialProvider(relyingPartyIdentifier: "recovery.cortexkit.io")
        let request = provider.createCredentialAssertionRequest(challenge: challenge)
        request.allowedCredentials = [ASAuthorizationPlatformPublicKeyCredentialDescriptor(credentialID: credentialID)]
        request.prf = .inputValues(.saltInput1(input))
        request.userVerificationPreference = .required
        return request
    }

    private final class Assertion: NSObject, ASAuthorizationControllerDelegate,
        ASAuthorizationControllerPresentationContextProviding {
        private let controller: ASAuthorizationController
        private let anchor: UIWindow
        private var continuation: CheckedContinuation<SymmetricKey?, any Error>?

        init(request: ASAuthorizationRequest, anchor: UIWindow) {
            controller = ASAuthorizationController(authorizationRequests: [request])
            self.anchor = anchor
            super.init()
            controller.delegate = self
            controller.presentationContextProvider = self
        }

        func perform() async throws -> SymmetricKey? {
            try await withTaskCancellationHandler {
                try Task.checkCancellation()
                return try await withCheckedThrowingContinuation { continuation in
                    self.continuation = continuation
                    controller.performRequests()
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
            let credential = authorization.credential as? ASAuthorizationPlatformPublicKeyCredentialAssertion
            finish(.success(credential?.prf?.first))
        }

        func authorizationController(controller: ASAuthorizationController, didCompleteWithError error: any Error) {
            if (error as? ASAuthorizationError)?.code == .canceled {
                finish(.failure(CancellationError()))
            } else {
                finish(.failure(RecoveryFileFailure.invalidInput))
            }
        }

        private func finish(_ result: Result<SymmetricKey?, any Error>) {
            let waiting = continuation
            continuation = nil
            waiting?.resume(with: result)
        }
    }
}
