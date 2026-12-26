import CryptoKit
import Foundation
import Synchronization

enum PhoneLogin {
    enum Failure: Error, Equatable {
        case invalidProof
        case malformedReply
        case invalidReturn
        case alreadyRedeemed
        case invalid
        case expired
        case tooManyAttempts
        case refused
    }

    enum EmailStart {
        case sent(AccountClient.LoginStart)
        case rateLimited(AccountClient.LoginStart)
    }

    enum EmailVerification {
        case complete(AccountClient.VerifiedLogin)
        case invalid
        case tooManyAttempts
        case expired
    }

    struct AppleProof: Sendable {
        let identityToken: String
        let authorizationCode: String
    }

    struct GoogleProof: Sendable {
        let idToken: String
    }

    struct NonceStart<Proof>: Sendable {
        let loginHandle: String
        let nonce: String
        let expiresIn: Int?
        fileprivate let binding: Binding
    }

    final class GitHubStart: Sendable {
        let loginHandle: String
        let authorizeURL: URL
        let expiresIn: Int?
        fileprivate let binding: Binding
        private let verifier: String
        private let redeemed = Mutex(false)

        fileprivate init(_ reply: GitHubReply, binding: Binding, verifier: String) {
            self.loginHandle = reply.loginHandle
            self.authorizeURL = reply.authorizeUrl
            self.expiresIn = reply.expiresIn
            self.binding = binding
            self.verifier = verifier
        }

        fileprivate func redemption(for returnURL: URL, checkAttempt: () throws -> Void) throws -> LoginVerification {
            guard let origin = URLComponents(url: binding.accountURL, resolvingAgainstBaseURL: false),
                  origin.scheme == "https", let host = origin.host,
                  let url = URLComponents(url: returnURL, resolvingAgainstBaseURL: false),
                  url.scheme == "https", url.host == host, url.port == origin.port,
                  url.user == nil, url.password == nil, url.fragment == nil,
                  url.percentEncodedPath == "/v1/login/app-return",
                  let items = url.queryItems, items.count == 2,
                  items.first(where: { $0.name == "login_handle" })?.value == loginHandle else {
                throw Failure.invalidReturn
            }
            if let error = items.first(where: { $0.name == "error" })?.value {
                switch error {
                case "cancelled": throw CancellationError()
                case "expired": throw Failure.expired
                case "refused": throw Failure.refused
                default: throw Failure.invalidReturn
                }
            }
            guard let code = items.first(where: { $0.name == "code" })?.value,
                  code.utf8.count == 43, PhoneLogin.isBase64URL(code) else {
                throw Failure.invalidReturn
            }
            try checkAttempt()
            // Spend the code before sending. Even a failed or cancelled POST
            // might already have reached the service and consumed the code.
            let claimed = redeemed.withLock { spent in
                guard !spent else { return false }
                spent = true
                return true
            }
            guard claimed else { throw Failure.alreadyRedeemed }
            return LoginVerification(loginHandle: loginHandle, code: code, codeVerifier: verifier)
        }
    }

    struct PasskeyOptions: Decodable, Sendable {
        let rpId: String
        let challenge: String
        let timeout: Int
        let userVerification: String
    }

    struct PasskeyStart: Sendable {
        let loginHandle: String
        let options: PasskeyOptions
        fileprivate let binding: Binding
    }

    struct PasskeyAssertion: Sendable {
        let credentialID: Data
        let clientDataJSON: Data
        let authenticatorData: Data
        let signature: Data
    }

    struct PasskeyCode: Sendable {
        let loginHandle: String
        let code: String
        fileprivate let binding: Binding
    }

    fileprivate struct Binding: Sendable {
        let generation: UUID
        let accountURL: URL
        /// What the sign-in was started for. The call that finishes it accepts
        /// only that kind of reply.
        let intent: AccountClient.LoginIntent?
    }

    fileprivate static func base64URL(_ bytes: Data) -> String {
        bytes.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    fileprivate static func isBase64URL(_ text: String) -> Bool {
        !text.isEmpty && text.utf8.allSatisfy {
            switch $0 {
            case 65...90, 97...122, 48...57, 45, 95: true
            default: false
            }
        }
    }
}

/// Keep proof presence outside the shared decoder: an explicit null
/// attestation is not an ordinary sign-in, even beside a valid context.
struct PhoneLoginReply: Decodable {
    let result: AccountClient.LoginResult
    let containsAttestation: Bool

    private enum CodingKeys: String, CodingKey { case attestation }

    init(from decoder: any Decoder) throws {
        result = try AccountClient.LoginResult(from: decoder)
        containsAttestation = try decoder.container(keyedBy: CodingKeys.self).contains(.attestation)
    }

    func verified(generation: UUID) throws -> AccountClient.VerifiedLogin {
        guard result.status == "complete", let jwt = result.accountJwt else {
            throw EnrollmentError.loginVerificationFailed(status: result.status)
        }
        return AccountClient.VerifiedLogin(accountJWT: jwt, signinContext: result.signinContext,
                                           attestation: result.attestation, generation: generation,
                                           accountIDClaim: result.accountIDClaim, containsAttestation: containsAttestation)
    }

    func ordinary(generation: UUID) throws -> AccountClient.VerifiedLogin {
        let login = try completed(generation: generation)
        _ = try login.ordinaryAccountID()
        return login
    }

    func completed(generation: UUID) throws -> AccountClient.VerifiedLogin {
        switch result.status {
        case "complete":
            guard result.accountJwt != nil else { throw PhoneLogin.Failure.malformedReply }
            return try verified(generation: generation)
        case "invalid": throw PhoneLogin.Failure.invalid
        case "expired": throw PhoneLogin.Failure.expired
        case "too_many_attempts": throw PhoneLogin.Failure.tooManyAttempts
        default: throw PhoneLogin.Failure.malformedReply
        }
    }
}

extension AccountClient {
    func startOrdinaryEmailLogin(email: String) async throws -> PhoneLogin.EmailStart {
        try Task.checkCancellation()
        let start = try await startEmailLogin(email: email)
        try Task.checkCancellation()
        guard !start.loginHandle.isEmpty else { throw PhoneLogin.Failure.malformedReply }
        switch start.status {
        case "sent": return .sent(start)
        case "rate_limited": return .rateLimited(start)
        default: throw PhoneLogin.Failure.malformedReply
        }
    }

    /// `secondAccount` asks the service for a new account although the address
    /// already has one, here and in the calls below that finish a sign-in. Only
    /// a person can ask for that, for this one sign-in.
    func verifyOrdinaryEmailLogin(loginHandle: String, code: String,
                                  secondAccount: Bool = false) async throws -> PhoneLogin.EmailVerification {
        try Task.checkCancellation()
        let (reply, generation) = try await emailVerificationReply(loginHandle: loginHandle, code: code,
                                                                   secondAccount: secondAccount)
        try Task.checkCancellation()
        do {
            return .complete(try reply.ordinary(generation: generation))
        } catch PhoneLogin.Failure.invalid {
            return .invalid
        } catch PhoneLogin.Failure.tooManyAttempts {
            return .tooManyAttempts
        } catch PhoneLogin.Failure.expired {
            return .expired
        }
    }

    func startAppleLogin(intent: LoginIntent? = nil) async throws -> PhoneLogin.NonceStart<PhoneLogin.AppleProof> {
        try await startNonceLogin("v1/login/apple/native/start", intent: intent)
    }

    func completeAppleLogin(
        _ start: PhoneLogin.NonceStart<PhoneLogin.AppleProof>, proof: PhoneLogin.AppleProof, secondAccount: Bool = false
    ) async throws -> VerifiedLogin {
        try checkLoginBinding(start.binding)
        guard !proof.identityToken.isEmpty, !proof.authorizationCode.isEmpty else { throw PhoneLogin.Failure.invalidProof }
        return try await completeLogin("v1/login/apple/native/complete", body: AppleCompletion(
            loginHandle: start.loginHandle, identityToken: proof.identityToken, authorizationCode: proof.authorizationCode,
            secondAccount: wish(secondAccount)), binding: start.binding)
    }

    func startGoogleLogin(intent: LoginIntent? = nil) async throws -> PhoneLogin.NonceStart<PhoneLogin.GoogleProof> {
        try await startNonceLogin("v1/login/google/native/start", intent: intent)
    }

    func completeGoogleLogin(
        _ start: PhoneLogin.NonceStart<PhoneLogin.GoogleProof>, proof: PhoneLogin.GoogleProof, secondAccount: Bool = false
    ) async throws -> VerifiedLogin {
        try checkLoginBinding(start.binding)
        guard !proof.idToken.isEmpty else { throw PhoneLogin.Failure.invalidProof }
        return try await completeLogin("v1/login/google/native/complete", body: GoogleCompletion(
            loginHandle: start.loginHandle, idToken: proof.idToken, secondAccount: wish(secondAccount)), binding: start.binding)
    }

    func startGitHubLogin(intent: LoginIntent? = nil) async throws -> PhoneLogin.GitHubStart {
        let binding = try newLoginBinding(intent)
        let verifier = SymmetricKey(size: .bits256).withUnsafeBytes { PhoneLogin.base64URL(Data($0)) }
        let challenge = PhoneLogin.base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
        let reply: GitHubReply = try await postLogin("v1/login/github/app/start",
            body: GitHubStartBody(codeChallenge: challenge, intent: intent?.rawValue), generation: binding.generation)
        guard !reply.loginHandle.isEmpty, reply.expiresIn.map({ $0 > 0 }) ?? true,
              reply.authorizeUrl.scheme == "https", reply.authorizeUrl.host != nil else {
            throw PhoneLogin.Failure.malformedReply
        }
        return PhoneLogin.GitHubStart(reply, binding: binding, verifier: verifier)
    }

    @MainActor
    func completeGitHubLogin(
        _ start: PhoneLogin.GitHubStart, returnURL: URL, secondAccount: Bool = false, checkAttempt: () throws -> Void = {}
    ) async throws -> VerifiedLogin {
        try checkLoginBinding(start.binding)
        var body = try start.redemption(for: returnURL, checkAttempt: checkAttempt)
        body.secondAccount = wish(secondAccount)
        return try await completeLogin("v1/login/verify", body: body, binding: start.binding)
    }

    func startPasskeyLogin(intent: LoginIntent? = nil) async throws -> PhoneLogin.PasskeyStart {
        let binding = try newLoginBinding(intent)
        let reply: PasskeyStartReply = try await postLogin("v1/login/passkey/start", body: LoginStartBody(intent: intent?.rawValue),
                                                           generation: binding.generation)
        guard !reply.loginHandle.isEmpty, reply.mode == "authenticate", reply.options.rpId == "cortexkit.io",
              reply.options.userVerification == "required", reply.options.timeout > 0,
              PhoneLogin.isBase64URL(reply.options.challenge) else {
            throw PhoneLogin.Failure.malformedReply
        }
        return PhoneLogin.PasskeyStart(loginHandle: reply.loginHandle, options: reply.options, binding: binding)
    }

    func submitPasskeyAssertion(
        _ start: PhoneLogin.PasskeyStart, assertion: PhoneLogin.PasskeyAssertion
    ) async throws -> PhoneLogin.PasskeyCode {
        try checkLoginBinding(start.binding)
        guard !assertion.credentialID.isEmpty, !assertion.clientDataJSON.isEmpty,
              !assertion.authenticatorData.isEmpty, !assertion.signature.isEmpty else {
            throw PhoneLogin.Failure.invalidProof
        }
        let body = PasskeyCallback(loginHandle: start.loginHandle, response: .init(assertion))
        let reply: PasskeyCallbackReply = try await postLogin("v1/login/passkey/callback", body: body,
                                                              generation: start.binding.generation)
        guard reply.status == "code_ready", reply.loginHandle == start.loginHandle,
              reply.code.utf8.count == 8, reply.code.utf8.allSatisfy({ (48...57).contains($0) }) else {
            throw PhoneLogin.Failure.malformedReply
        }
        return PhoneLogin.PasskeyCode(loginHandle: reply.loginHandle, code: reply.code, binding: start.binding)
    }

    func completePasskeyLogin(_ reply: PhoneLogin.PasskeyCode, secondAccount: Bool = false) async throws -> VerifiedLogin {
        try checkLoginBinding(reply.binding)
        return try await completeLogin("v1/login/verify", body: LoginVerification(
            loginHandle: reply.loginHandle, code: reply.code, secondAccount: wish(secondAccount)), binding: reply.binding)
    }

    /// Signs in with one of the ways that show a window of their own, from the
    /// start to the call that finishes it. `checkAttempt` throws once nobody
    /// waits for the result any more, and is asked again after every step.
    @MainActor
    func signIn(with prompt: LoginProviderPrompt, intent: LoginIntent? = nil, secondAccount: Bool = false,
                now: () -> Date = { Date() }, checkAttempt: () throws -> Void) async throws -> VerifiedLogin {
        func deadline(_ seconds: Int?) -> Date? { seconds.map { now().addingTimeInterval(TimeInterval($0)) } }
        func checkRedemption(_ deadline: Date?) throws {
            try checkAttempt()
            if let deadline, now() >= deadline { throw PhoneLogin.Failure.expired }
        }

        try checkAttempt()
        switch prompt {
        case .apple(let prompt):
            let start = try await startAppleLogin(intent: intent)
            let expiresAt = deadline(start.expiresIn)
            try checkAttempt()
            let proof = try await prompt.run(start)
            try checkRedemption(expiresAt)
            return try await completeAppleLogin(start, proof: proof, secondAccount: secondAccount)
        case .google(let prompt):
            let start = try await startGoogleLogin(intent: intent)
            let expiresAt = deadline(start.expiresIn)
            try checkAttempt()
            let proof = try await prompt.run(start)
            try checkRedemption(expiresAt)
            return try await completeGoogleLogin(start, proof: proof, secondAccount: secondAccount)
        case .github(let prompt):
            let start = try await startGitHubLogin(intent: intent)
            let expiresAt = deadline(start.expiresIn)
            try checkAttempt()
            let url = try await prompt.run(start)
            try checkAttempt()
            return try await completeGitHubLogin(start, returnURL: url, secondAccount: secondAccount,
                                                 checkAttempt: { try checkRedemption(expiresAt) })
        case .passkey(let prompt):
            let start = try await startPasskeyLogin(intent: intent)
            try checkAttempt()
            let assertion = try await prompt.run(start)
            try checkAttempt()
            let reply = try await submitPasskeyAssertion(start, assertion: assertion)
            try checkAttempt()
            return try await completePasskeyLogin(reply, secondAccount: secondAccount)
        }
    }

    private func startNonceLogin<Proof>(_ path: String, intent: LoginIntent?) async throws -> PhoneLogin.NonceStart<Proof> {
        let binding = try newLoginBinding(intent)
        let reply: NonceReply = try await postLogin(path, body: LoginStartBody(intent: intent?.rawValue),
                                                    generation: binding.generation)
        guard !reply.loginHandle.isEmpty, !reply.nonce.isEmpty, reply.expiresIn.map({ $0 > 0 }) ?? true else {
            throw PhoneLogin.Failure.malformedReply
        }
        return PhoneLogin.NonceStart(loginHandle: reply.loginHandle, nonce: reply.nonce,
                                     expiresIn: reply.expiresIn, binding: binding)
    }

    /// The value of a request's `second_account`. Nil leaves it out of the request, which is how every ordinary sign-in goes.
    func wish(_ secondAccount: Bool) -> Bool? { secondAccount ? true : nil }

    private func completeLogin(_ path: String, body: some Encodable, binding: PhoneLogin.Binding) async throws -> VerifiedLogin {
        let reply: PhoneLoginReply = try await postLogin(path, body: body, generation: binding.generation)
        return switch binding.intent {
        case nil: try reply.ordinary(generation: binding.generation)
        case .accountDelete: try reply.completed(generation: binding.generation)
        }
    }

    private func newLoginBinding(_ intent: LoginIntent?) throws -> PhoneLogin.Binding {
        try Task.checkCancellation()
        return PhoneLogin.Binding(generation: try deletionGate.activeGeneration(), accountURL: accountBaseURL, intent: intent)
    }

    private func checkLoginBinding(_ binding: PhoneLogin.Binding) throws {
        try Task.checkCancellation()
        try deletionGate.check(binding.generation)
        guard accountBaseURL == binding.accountURL else { throw PhoneLogin.Failure.invalidProof }
    }
}

private struct LoginStartBody: Encodable {
    let intent: String?
}

private struct NonceReply: Decodable {
    let loginHandle: String
    let nonce: String
    let expiresIn: Int?
}

private struct AppleCompletion: Encodable {
    let loginHandle: String
    let identityToken: String
    let authorizationCode: String
    let secondAccount: Bool?

    private enum CodingKeys: String, CodingKey {
        case loginHandle = "login_handle", identityToken = "identity_token", authorizationCode = "authorization_code"
        case secondAccount = "second_account"
    }
}

private struct GoogleCompletion: Encodable {
    let loginHandle: String
    let idToken: String
    let secondAccount: Bool?

    private enum CodingKeys: String, CodingKey {
        case loginHandle = "login_handle", idToken = "id_token", secondAccount = "second_account"
    }
}

private struct GitHubStartBody: Encodable {
    let codeChallenge: String
    let intent: String?

    private enum CodingKeys: String, CodingKey { case codeChallenge = "code_challenge", intent }
}

private struct GitHubReply: Decodable {
    let loginHandle: String
    let authorizeUrl: URL
    let expiresIn: Int?
}

struct LoginVerification: Encodable {
    let loginHandle: String
    let code: String
    var codeVerifier: String? = nil
    var secondAccount: Bool? = nil

    private enum CodingKeys: String, CodingKey {
        case loginHandle = "login_handle", code, codeVerifier = "code_verifier", secondAccount = "second_account"
    }
}

private struct PasskeyStartReply: Decodable {
    let loginHandle: String
    let mode: String
    let options: PhoneLogin.PasskeyOptions
}

private struct PasskeyCallbackReply: Decodable {
    let status: String
    let loginHandle: String
    let code: String
}

private struct PasskeyCallback: Encodable {
    let loginHandle: String
    let response: Assertion

    private enum CodingKeys: String, CodingKey { case loginHandle = "login_handle", response }

    struct Assertion: Encodable {
        let id: String
        let rawId: String
        let type = "public-key"
        let clientExtensionResults: [String: String] = [:]
        let response: AuthenticatorResponse

        init(_ assertion: PhoneLogin.PasskeyAssertion) {
            id = PhoneLogin.base64URL(assertion.credentialID)
            rawId = id
            response = AuthenticatorResponse(clientDataJSON: PhoneLogin.base64URL(assertion.clientDataJSON),
                                             authenticatorData: PhoneLogin.base64URL(assertion.authenticatorData),
                                             signature: PhoneLogin.base64URL(assertion.signature))
        }
    }

    struct AuthenticatorResponse: Encodable {
        let clientDataJSON: String
        let authenticatorData: String
        let signature: String
    }
}

final class NoLoginRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}
