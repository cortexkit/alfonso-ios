import AuthenticationServices
import Foundation
import UIKit

@MainActor
final class PasskeyLoginPrompt: PhoneLoginPrompt {
    typealias Perform = @MainActor (ASAuthorizationPlatformPublicKeyCredentialAssertionRequest, UIWindow, Duration)
        async throws -> PhoneLogin.PasskeyAssertion

    private weak var anchor: UIWindow?
    private let perform: Perform

    init(anchor: UIWindow, perform: @escaping Perform = { request, anchor, timeout in
        try await NativeLoginSession(request, anchor: anchor, readProof: PasskeyLoginPrompt.proof(from:)).run(timeout: timeout)
    }) {
        self.anchor = anchor
        self.perform = perform
    }

    func run(_ start: PhoneLogin.PasskeyStart) async throws -> PhoneLogin.PasskeyAssertion {
        try Task.checkCancellation()
        guard let anchor else { throw PhoneLogin.Failure.refused }
        let request = try Self.assertionRequest(start.options)
        let proof = try await perform(request, anchor, .milliseconds(start.options.timeout))
        try Task.checkCancellation()
        return proof
    }

    static func assertionRequest(_ options: PhoneLogin.PasskeyOptions) throws -> ASAuthorizationPlatformPublicKeyCredentialAssertionRequest {
        // The account client only issues a PasskeyStart for authenticate mode.
        guard options.rpId == "cortexkit.io", options.userVerification == "required", options.timeout > 0 else {
            throw PhoneLogin.Failure.malformedReply
        }
        let base64 = options.challenge.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        let padding = String(repeating: "=", count: (4 - base64.utf8.count % 4) % 4)
        guard let challenge = Data(base64Encoded: base64 + padding), !challenge.isEmpty else {
            throw PhoneLogin.Failure.malformedReply
        }
        let provider = ASAuthorizationPlatformPublicKeyCredentialProvider(relyingPartyIdentifier: options.rpId)
        let request = provider.createCredentialAssertionRequest(challenge: challenge)
        request.userVerificationPreference = .required
        return request
    }

    static func proof(from credential: any ASAuthorizationCredential) throws -> PhoneLogin.PasskeyAssertion {
        guard let passkey = credential as? ASAuthorizationPlatformPublicKeyCredentialAssertion else {
            throw PhoneLogin.Failure.invalidProof
        }
        return try proof(credentialID: passkey.credentialID, clientDataJSON: passkey.rawClientDataJSON,
                         authenticatorData: passkey.rawAuthenticatorData, signature: passkey.signature)
    }

    static func proof(credentialID: Data, clientDataJSON: Data, authenticatorData: Data,
                      signature: Data) throws -> PhoneLogin.PasskeyAssertion {
        guard !credentialID.isEmpty, !clientDataJSON.isEmpty, !authenticatorData.isEmpty, !signature.isEmpty else {
            throw PhoneLogin.Failure.invalidProof
        }
        return PhoneLogin.PasskeyAssertion(credentialID: credentialID, clientDataJSON: clientDataJSON,
                                           authenticatorData: authenticatorData, signature: signature)
    }
}
