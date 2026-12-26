import CryptoKit
import Foundation
import Network
import SubcFed
import Testing
@testable import Alfonso

@MainActor @Suite
struct PhoneLoginReplyTests {
    @Test func nativeAppleReplaysTheTaggedStartAndCompletion() async throws {
        let rig = try PhoneReplay([.phone("Apple returning start"), .phone("Apple phone sign-in")])
        let start = try await rig.client.startAppleLogin()
        #expect(start.loginHandle == PhoneReplay.handle)
        #expect(start.expiresIn == 600)
        let prompt = ClosurePhoneLoginPrompt<String, PhoneLogin.AppleProof> { nonce in
            #expect(nonce == PhoneReplay.nonce)
            return PhoneReplay.appleProof
        }
        let proof = try await prompt.run(start.nonce)
        let login = try await rig.client.completeAppleLogin(start, proof: proof)
        try expectOrdinary(login)
        try rig.checkRequests()
    }

    @Test func nativeGoogleReplaysTheTaggedStartAndCompletion() async throws {
        let rig = try PhoneReplay([.phone("Google native start"), .phone("Google phone sign-in")])
        let start = try await rig.client.startGoogleLogin()
        #expect(start.loginHandle == PhoneReplay.handle)
        #expect(start.nonce == PhoneReplay.nonce)
        #expect(start.expiresIn == 600)
        let login = try await rig.client.completeGoogleLogin(start, proof: .init(idToken: PhoneReplay.googleToken))
        try expectOrdinary(login)
        try rig.checkRequests()
    }

    @Test func passkeyUsesAuthenticateAndSendsOnlyTheNestedAssertionThenEightDigits() async throws {
        let rig = try PhoneReplay([.phone("Passkey phone start"), .phone("Passkey phone callback"), .phone("Passkey phone sign-in")])
        let start = try await rig.client.startPasskeyLogin()
        #expect(start.loginHandle == PhoneReplay.handle)
        #expect(start.options.rpId == "cortexkit.io")
        #expect(start.options.timeout == 60_000)
        #expect(start.options.userVerification == "required")
        #expect(start.options.challenge == PhoneReplay.base64URL(PhoneReplay.challenge))
        let code = try await rig.client.submitPasskeyAssertion(start, assertion: PhoneReplay.assertion)
        #expect(code.loginHandle == start.loginHandle)
        #expect(code.code == "01234567")
        try expectOrdinary(await rig.client.completePasskeyLogin(code))
        try rig.checkRequests()
    }

    @Test func githubUsesFreshPKCEAndSpendsTheCodeOnceEvenAcrossConcurrentCallbacks() async throws {
        let rig = try PhoneReplay([
            .phone("GitHub phone start"), .phone("GitHub phone sign-in"),
            .phone("GitHub start with expiring return code", handle: PhoneReplay.otherHandle),
            .phone("GitHub expired code", handle: PhoneReplay.otherHandle),
        ])
        let start = try await rig.client.startGitHubLogin()
        #expect(start.loginHandle == PhoneReplay.handle)
        #expect(start.expiresIn == 600)
        #expect(start.authorizeURL.host == "github.com")
        #expect(start.authorizeURL.path == "/login/oauth/authorize")
        let returned = try rig.returnURL(.phone("GitHub success return"))
        let alias = start
        EnrollFlowStub.holdNextReply(rig.host, path: "/v1/login/verify")
        let first = Task { try await rig.client.completeGitHubLogin(start, returnURL: returned) }
        defer { EnrollFlowStub.releaseReply(rig.host); first.cancel() }
        try await rig.waitForHeldReply()
        await #expect(throws: PhoneLogin.Failure.alreadyRedeemed) {
            try await rig.client.completeGitHubLogin(alias, returnURL: returned)
        }
        EnrollFlowStub.releaseReply(rig.host)
        try expectOrdinary(await first.value)

        let next = try await rig.client.startGitHubLogin()
        let expiring = try rig.returnURL(.phone("GitHub expiring code return", handle: PhoneReplay.otherHandle))
        await #expect(throws: PhoneLogin.Failure.expired) {
            try await rig.client.completeGitHubLogin(next, returnURL: expiring)
        }
        await #expect(throws: PhoneLogin.Failure.alreadyRedeemed) {
            try await rig.client.completeGitHubLogin(next, returnURL: expiring)
        }
        let sent = EnrollFlowStub.sent(rig.host)
        try #require(sent.count == 4)
        let verifier1 = try #require(sent[1].bodyObject["code_verifier"] as? String)
        let verifier2 = try #require(sent[3].bodyObject["code_verifier"] as? String)
        #expect(verifier1 != verifier2)
        try rig.checkRequests(gitHubVerifiers: [0: verifier1, 2: verifier2])
    }

    @Test func githubChecksTheReturnAndAttemptBeforeSendingAnything() async throws {
        let rig = try PhoneReplay([.phone("GitHub phone start"), .phone("GitHub phone sign-in")])
        let start = try await rig.client.startGitHubLogin()
        let code = PhoneReplay.gitHubCode
        let handle = PhoneReplay.handle
        let url = "https://\(rig.host)/v1/login/app-return"
        let query = "?login_handle=\(handle)&code=\(code)"
        for invalid in [
            "http://\(rig.host)/v1/login/app-return" + query, "https://elsewhere.invalid/v1/login/app-return" + query,
            "https://\(rig.host):443/v1/login/app-return" + query, "https://name@\(rig.host)/v1/login/app-return" + query,
            "https://\(rig.host)/v1/login/app%2Dreturn" + query, url + query + "#fragment",
            url + query + "&code=\(code)", url + query + "&error=refused", url + query + "&extra=x",
            url + "?login_handle=\(handle)&login_handle=\(handle)", url + "?login_handle=wrong&code=\(code)",
            url + "?login_handle=\(handle)&code=short", url + "?login_handle=\(handle)&code=\(code.dropLast())%2B",
        ] {
            let badURL = try #require(URL(string: invalid))
            await #expect(throws: PhoneLogin.Failure.invalidReturn) {
                try await rig.client.completeGitHubLogin(start, returnURL: badURL)
            }
        }
        let cancelled = try rig.returnURL(.phone("GitHub cancelled return"))
        await #expect(throws: CancellationError.self) {
            try await rig.client.completeGitHubLogin(start, returnURL: cancelled)
        }
        let expired = try rig.returnURL(.phone("GitHub expired handle return"))
        await #expect(throws: PhoneLogin.Failure.expired) {
            try await rig.client.completeGitHubLogin(start, returnURL: expired)
        }
        let refused = try rig.returnURL(.phone("GitHub refused return"))
        await #expect(throws: PhoneLogin.Failure.refused) {
            try await rig.client.completeGitHubLogin(start, returnURL: refused)
        }
        let valid = try rig.returnURL(.phone("GitHub success return"))
        await #expect(throws: CancellationError.self) {
            try await rig.client.completeGitHubLogin(start, returnURL: valid, checkAttempt: { throw CancellationError() })
        }
        #expect(EnrollFlowStub.sent(rig.host).count == 1)
        try expectOrdinary(await rig.client.completeGitHubLogin(start, returnURL: valid))
        let verifier = try #require(EnrollFlowStub.sent(rig.host).last?.bodyObject["code_verifier"] as? String)
        try rig.checkRequests(gitHubVerifiers: [0: verifier])
    }

    @Test func ordinaryEmailPreservesTheWireAndDistinguishesTheRecordedOutcomes() async throws {
        let rig = try PhoneReplay([
            .email("email-start"), .email("email-address-rate-limited"),
            .email("verify-wrong-code"), .email("verify-too-many-attempts"),
            .email("verify-expired-handle"), .email("verify-complete"),
        ])
        let sent = try await rig.client.startOrdinaryEmailLogin(email: PhoneReplay.email)
        guard case let .sent(start) = sent else { Issue.record("Expected code sent"); return }
        #expect(start.loginHandle == PhoneReplay.handle)
        let rateLimited = try await rig.client.startOrdinaryEmailLogin(email: PhoneReplay.email)
        guard case let .rateLimited(limited) = rateLimited else { Issue.record("Expected address limit"); return }
        #expect(limited.loginHandle == PhoneReplay.handle)
        #expect(limited.expiresIn == 600)

        let invalid = try await rig.client.verifyOrdinaryEmailLogin(loginHandle: start.loginHandle, code: PhoneReplay.wrongCode)
        guard case .invalid = invalid else { Issue.record("Expected invalid code"); return }
        let exhausted = try await rig.client.verifyOrdinaryEmailLogin(loginHandle: start.loginHandle, code: PhoneReplay.wrongCode)
        guard case .tooManyAttempts = exhausted else { Issue.record("Expected exhausted attempts"); return }
        let expired = try await rig.client.verifyOrdinaryEmailLogin(loginHandle: start.loginHandle, code: PhoneReplay.emailCode)
        guard case .expired = expired else { Issue.record("Expected expired handle"); return }
        let complete = try await rig.client.verifyOrdinaryEmailLogin(loginHandle: start.loginHandle, code: PhoneReplay.emailCode)
        guard case let .complete(login) = complete else { Issue.record("Expected ordinary sign-in"); return }
        try expectOrdinary(login)
        try rig.checkRequests()
    }

    @Test func ordinaryEmailRefusesTheDeletionReplyThatLegacyVerifyStillAccepts() async throws {
        let deletion = try AccountDeletionVectors.sample("completed-verify", from: "account").http()
        let rig = try PhoneReplay([.email("verify-complete").replying(with: deletion.body),
                                   .email("verify-complete").replying(with: deletion.body)])
        let lowLevel = try await rig.client.verifyEmailLogin(loginHandle: PhoneReplay.handle, code: PhoneReplay.emailCode)
        #expect(lowLevel.attestation?.isEmpty == false)
        #expect(lowLevel.signinContext == nil)
        #expect(throws: EnrollmentError.accountUnverifiable) { try lowLevel.ordinaryAccountID() }
        await #expect(throws: EnrollmentError.accountUnverifiable) {
            try await rig.client.verifyOrdinaryEmailLogin(loginHandle: PhoneReplay.handle, code: PhoneReplay.emailCode)
        }
        try rig.checkRequests()
    }

    @Test(arguments: ["Apple", "Google", "GitHub", "Passkey"])
    func providersRefuseTaggedDeletionCompletions(provider: String) async throws {
        switch provider {
        case "Apple":
            let rig = try PhoneReplay([.phone("Apple returning start"), .phone("Apple deletion sign-in")])
            let start = try await rig.client.startAppleLogin()
            await #expect(throws: EnrollmentError.accountUnverifiable) {
                try await rig.client.completeAppleLogin(start, proof: PhoneReplay.appleProof)
            }
            try rig.checkRequests()
        case "Google":
            let rig = try PhoneReplay([.phone("Google native start"), .phone("Google deletion sign-in")])
            let start = try await rig.client.startGoogleLogin()
            await #expect(throws: EnrollmentError.accountUnverifiable) {
                try await rig.client.completeGoogleLogin(start, proof: .init(idToken: PhoneReplay.googleToken))
            }
            try rig.checkRequests()
        case "GitHub":
            let rig = try PhoneReplay([.phone("GitHub phone start"), .phone("GitHub deletion sign-in")])
            let start = try await rig.client.startGitHubLogin()
            let returned = try rig.returnURL(.phone("GitHub deletion return"))
            await #expect(throws: EnrollmentError.accountUnverifiable) {
                try await rig.client.completeGitHubLogin(start, returnURL: returned)
            }
            let verifier = try #require(EnrollFlowStub.sent(rig.host).last?.bodyObject["code_verifier"] as? String)
            try rig.checkRequests(gitHubVerifiers: [0: verifier])
        case "Passkey":
            let rig = try PhoneReplay([.phone("Passkey phone start"), .phone("Passkey phone callback"), .phone("Passkey deletion sign-in")])
            let start = try await rig.client.startPasskeyLogin()
            let code = try await rig.client.submitPasskeyAssertion(start, assertion: PhoneReplay.assertion)
            await #expect(throws: EnrollmentError.accountUnverifiable) { try await rig.client.completePasskeyLogin(code) }
            try rig.checkRequests()
        default: Issue.record("Unknown provider")
        }
    }

    @Test(arguments: [
        #"{"status":"complete","account_jwt":"<account_jwt>"}"#,
        #"{"status":"complete","account_jwt":"<account_jwt>","signin_context":""}"#,
        #"{"status":"complete","account_jwt":"<account_jwt>","signin_context":"<signin_context>","attestation":null}"#,
        #"{"status":"complete","account_jwt":"<account_jwt>","signin_context":"<signin_context>","account_id":null}"#,
    ])
    func completedReplyWithoutAnOrdinaryProofIsUnverifiable(body: String) async throws {
        let rig = try PhoneReplay([.email("verify-complete").replying(with: Data(PhoneReplay.substitute(body).utf8))])
        await #expect(throws: EnrollmentError.accountUnverifiable) {
            try await rig.client.verifyOrdinaryEmailLogin(loginHandle: PhoneReplay.handle, code: PhoneReplay.emailCode)
        }
        try rig.checkRequests()
    }

    @Test func providerRefusalsAndMalformedRepliesStayAtTheAccountClientBoundary() async throws {
        let rig = try PhoneReplay([
            .phone("off /v1/login/apple/native/start"), .phone("rate limit /v1/login/google/native/start"),
            .phone("Apple expiring start"), .phone("Apple expired handle"),
            .phone("Google native start").replying(with: Data(#"{"login_handle":"known","expires_in":600}"#.utf8)),
        ])
        await #expect(throws: EnrollmentError.refused(code: "not_found", message: "not_found", httpStatus: 404)) {
            try await rig.client.startAppleLogin()
        }
        await #expect(throws: EnrollmentError.refused(code: "rate_limited", message: "rate_limited", httpStatus: 429)) {
            try await rig.client.startGoogleLogin()
        }
        let start = try await rig.client.startAppleLogin()
        await #expect(throws: PhoneLogin.Failure.invalidProof) {
            try await rig.client.completeAppleLogin(start, proof: .init(identityToken: "", authorizationCode: "code"))
        }
        await #expect(throws: EnrollmentError.refused(code: "bad_request", message: "bad_request", httpStatus: 400)) {
            try await rig.client.completeAppleLogin(start, proof: PhoneReplay.appleProof)
        }
        await #expect(throws: PhoneLogin.Failure.malformedReply) { try await rig.client.startGoogleLogin() }
        try rig.checkRequests()
    }

    @Test func passkeyRejectsWrongCeremonyAndMismatchedCodeBeforeVerification() async throws {
        let wrongMode = #"{"mode":"register","login_handle":"<login_handle>","options":{"rpId":"cortexkit.io","challenge":"<webauthn_challenge>","timeout":60000,"userVerification":"required"}}"#
        let wrongHandle = #"{"status":"code_ready","login_handle":"wrong-handle","code":"01234567"}"#
        let rig = try PhoneReplay([
            .phone("Passkey phone start").replying(with: Data(PhoneReplay.substitute(wrongMode).utf8)),
            .phone("Passkey phone start"), .phone("Passkey phone callback").replying(with: Data(wrongHandle.utf8)),
        ])
        await #expect(throws: PhoneLogin.Failure.malformedReply) { try await rig.client.startPasskeyLogin() }
        let start = try await rig.client.startPasskeyLogin()
        await #expect(throws: PhoneLogin.Failure.malformedReply) {
            try await rig.client.submitPasskeyAssertion(start, assertion: PhoneReplay.assertion)
        }
        try rig.checkRequests()
    }

    @Test func deletionFencesStartsAndStopsAnOutstandingReplyOrAnOldHandle() async throws {
        let rig = try PhoneReplay([.phone("Apple returning start"), .phone("Apple phone sign-in")])
        let gate = rig.client.deletionGate
        let generation = try gate.activeGeneration()
        let start = try await rig.client.startAppleLogin()
        EnrollFlowStub.holdNextReply(rig.host, path: "/v1/login/apple/native/complete")
        let completion = Task { try await rig.client.completeAppleLogin(start, proof: PhoneReplay.appleProof) }
        defer { EnrollFlowStub.releaseReply(rig.host); completion.cancel() }
        try await rig.waitForHeldReply()
        gate.reportDeleted(accountID: PhoneReplay.account, generation: generation)
        EnrollFlowStub.releaseReply(rig.host)
        await #expect(throws: FedFailure.accountDeleted) { try await completion.value }
        await #expect(throws: FedFailure.accountDeleted) { try await rig.client.startAppleLogin() }
        gate.finishSigningOut()
        await #expect(throws: FedFailure.accountDeleted) {
            try await rig.client.completeAppleLogin(start, proof: PhoneReplay.appleProof)
        }
        try rig.checkRequests()
    }

    @Test func loginMaterialIsNeverResentToARedirect() async throws {
        let server = try RedirectReplay()
        defer { server.listener.cancel() }
        let origin = try await server.origin()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 5
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let client = AccountClient(accountBaseURL: origin, session: session, deletionGate: try AccountDeletionVectors.gate())
        await #expect(throws: EnrollmentError.server("HTTP 307", httpStatus: 307)) {
            try await client.verifyOrdinaryEmailLogin(loginHandle: PhoneReplay.handle, code: PhoneReplay.emailCode)
        }
        let start = try await client.startAppleLogin()
        await #expect(throws: EnrollmentError.server("HTTP 307", httpStatus: 307)) {
            try await client.completeAppleLogin(start, proof: PhoneReplay.appleProof)
        }
        let loginRequests = ["POST /v1/login/verify HTTP/1.1", "POST /v1/login/apple/native/start HTTP/1.1",
                             "POST /v1/login/apple/native/complete HTTP/1.1"]
        #expect(server.requests == loginRequests)

        // A non-login control proves the listener's redirect would have been followed as a POST.
        var control = URLRequest(url: origin.appendingPathComponent("control"))
        control.httpMethod = "POST"
        control.httpBody = Data("not a login".utf8)
        let (_, reply) = try await session.data(for: control)
        #expect((reply as? HTTPURLResponse)?.statusCode == 200)
        #expect(server.requests == loginRequests + ["POST /control HTTP/1.1", "POST /sink HTTP/1.1"])
    }

    private func expectOrdinary(_ login: AccountClient.VerifiedLogin) throws {
        #expect(login.accountJWT == PhoneReplay.jwt)
        #expect(login.signinContext == PhoneReplay.context)
        #expect(login.attestation == nil)
        #expect(login.generation != nil)
        #expect(try login.ordinaryAccountID() == PhoneReplay.account)
    }
}

private struct PhoneReplay {
    static let account = "01K00000000000000000000E04"
    static let jwt = EnrollFlowSamples.accountJWT(account)
    static let context = "synthetic-signin-context"
    static let handle = String(repeating: "A", count: 43)
    static let otherHandle = String(repeating: "B", count: 43)
    static let nonce = String(repeating: "N", count: 43)
    static let gitHubCode = String(repeating: "X", count: 41) + "-_"
    static let email = "account-login-vectors@example.test"
    static let emailCode = "01234567"
    static let wrongCode = "76543210"
    static let googleToken = "synthetic-google-id-token"
    static let appleProof = PhoneLogin.AppleProof(identityToken: "synthetic-apple-identity-token",
                                                authorizationCode: "apple-fixture-authorization")
    static let challenge = Data(repeating: 0xFE, count: 32)
    static let assertion = PhoneLogin.PasskeyAssertion(credentialID: Data([0xFF, 0xFE]), clientDataJSON: Data([1]),
                                                       authenticatorData: Data([2]), signature: Data([3]))
    private static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/account-login-v3")

    struct Vector: Decodable {
        struct Request: Decodable {
            let method: String
            let path: String
            let body: String?
        }

        let name: String
        let request: Request
        let status: Int
        let headers: [String: String]
        let body: String
    }

    struct Sample {
        let vector: Vector
        let handle: String
        let code: String
        var overrideReply: Data? = nil

        static func phone(_ name: String, handle: String = PhoneReplay.handle) throws -> Self {
            let vector = try fixture(name, file: "phone-replies.json")
            return Self(vector: vector, handle: handle, code: name.hasPrefix("Passkey ") ? emailCode : gitHubCode)
        }

        static func email(_ name: String) throws -> Self {
            try Self(vector: fixture(name, file: "replies.json"), handle: PhoneReplay.handle, code: emailCode)
        }

        private static func fixture(_ name: String, file: String) throws -> Vector {
            let vectors = try JSONDecoder().decode([Vector].self, from: Data(contentsOf: folder.appendingPathComponent(file)))
            return try #require(vectors.first { $0.name == name })
        }

        func replying(with body: Data) -> Self {
            var sample = self
            sample.overrideReply = body
            return sample
        }

        var http: EnrollFlowSamples.Case {
            EnrollFlowSamples.Case(name: vector.name, method: vector.request.method, path: vector.request.path,
                authorization: nil, requestBody: vector.request.body, status: vector.status, headers: vector.headers,
                body: overrideReply ?? Data(substitute(vector.body, handle: handle, code: code).utf8))
        }
    }

    let client: AccountClient
    let host: String
    private let rendezvousHost = EnrollFlowStub.newHost()
    private let samples: [Sample]

    init(_ samples: [Sample]) throws {
        self.samples = samples
        host = EnrollFlowStub.newHost()
        client = AccountClient(accountBaseURL: URL(string: "https://\(host)")!,
                               rendezvousBaseURL: URL(string: "https://\(rendezvousHost)")!,
                               session: EnrollFlowStub.session(), deletionGate: try AccountDeletionVectors.gate())
        EnrollFlowStub.script(host, samples.map(\.http))
    }

    func returnURL(_ sample: Sample) throws -> URL {
        let location = try #require(sample.vector.headers["location"])
        let rendered = Self.substitute(location, handle: sample.handle, code: sample.code)
        var components = try #require(URLComponents(string: rendered))
        #expect(components.host == "account.cortexkit.io")
        #expect(components.path == "/v1/login/app-return")
        // The recorded URL is data, never a browser navigation or network call.
        components.host = host
        return try #require(components.url)
    }

    func waitForHeldReply() async throws {
        for _ in 0..<300 {
            if EnrollFlowStub.hasHeldReply(host) { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(EnrollFlowStub.hasHeldReply(host), "Expected the login request to be in flight")
    }

    func checkRequests(gitHubVerifiers: [Int: String] = [:]) throws {
        let sent = EnrollFlowStub.sent(host)
        try #require(sent.count == samples.count)
        #expect(EnrollFlowStub.unscripted(host).isEmpty)
        #expect(EnrollFlowStub.remaining(host) == 0)
        #expect(EnrollFlowStub.sent(rendezvousHost).isEmpty)
        var verifier = ""
        for (index, sample) in samples.enumerated() {
            let vector = sample.vector
            let request = sent[index]
            #expect(request.method == "POST")
            #expect(request.method == vector.request.method)
            #expect(request.path == vector.request.path)
            #expect(request.authorization == nil)
            #expect(request.stepUp == nil)
            #expect(request.accept == "application/json")
            let expectedBody = try #require(vector.request.body)
            if let attemptVerifier = gitHubVerifiers[index] { verifier = attemptVerifier }
            let bytes = Data(Self.substitute(expectedBody, handle: sample.handle, code: sample.code, verifier: verifier).utf8)
            var expected = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
            if let attemptVerifier = gitHubVerifiers[index] {
                #expect(attemptVerifier.utf8.count == 43)
                let expectedChallenge = Self.base64URL(Data(SHA256.hash(data: Data(attemptVerifier.utf8))))
                #expect(expected["code_challenge"] as? String != expectedChallenge)
                expected["code_challenge"] = expectedChallenge
            }
            let actualBody = try #require(request.body)
            let actual = try #require(JSONSerialization.jsonObject(with: actualBody) as? NSDictionary)
            #expect(actual == NSDictionary(dictionary: expected), "Wire members differ for \(vector.name)")
        }
    }

    static func substitute(_ value: String, handle: String = PhoneReplay.handle, code: String = emailCode, verifier: String = "") -> String {
        let placeholders = [
            "<login_handle>": handle, "<nonce>": nonce, "<account_jwt>": jwt, "<signin_context>": context,
            "<identity_token>": appleProof.identityToken, "<id_token>": googleToken, "<attestation>": "synthetic-deletion-proof",
            "<code>": code, "<email_code>": emailCode, "<wrong_code>": wrongCode, "<code_verifier>": verifier,
            "<webauthn_challenge>": base64URL(challenge), "<credential_id>": base64URL(assertion.credentialID),
            "<clientDataJSON>": base64URL(assertion.clientDataJSON), "<authenticatorData>": base64URL(assertion.authenticatorData),
            "<signature>": base64URL(assertion.signature),
        ]
        return placeholders.reduce(value) { $0.replacingOccurrences(of: $1.key, with: $1.value) }
    }

    static func base64URL(_ bytes: Data) -> String {
        bytes.base64EncodedString().split(separator: "=")[0]
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "+", with: "-")
    }
}

/// A real loopback redirect exercises URLSession's task delegate, not a stub
/// that returns a 307 without ever proposing a redirected request.
private final class RedirectReplay: @unchecked Sendable {
    let listener: NWListener
    private let lock = NSLock()
    private var received: [String] = []

    var requests: [String] { lock.withLock { received } }

    init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { connection.cancel(); return }
            connection.start(queue: .global())
            self.read(connection)
        }
        listener.start(queue: .global())
    }

    func origin() async throws -> URL {
        for _ in 0..<300 {
            if let port = listener.port?.rawValue, port != 0 {
                return try #require(URL(string: "http://127.0.0.1:\(port)"))
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw URLError(.cannotConnectToHost)
    }

    private func read(_ connection: NWConnection, buffered: Data = Data()) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [self] data, _, done, error in
            guard let data, error == nil else { connection.cancel(); return }
            let bytes = buffered + data
            let headers = Data("\r\n\r\n".utf8)
            guard let end = bytes.range(of: headers) else {
                if done || bytes.count > 16_384 { connection.cancel() } else { read(connection, buffered: bytes) }
                return
            }
            let lines = String(decoding: bytes[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
            let length = lines.first { $0.lowercased().hasPrefix("content-length:") }
                .flatMap { Int($0.dropFirst("content-length:".count).trimmingCharacters(in: .whitespaces)) } ?? 0
            guard bytes.count >= end.upperBound + length, let first = lines.first else {
                if done { connection.cancel() } else { read(connection, buffered: bytes) }
                return
            }
            lock.withLock { received.append(first) }
            let status: String
            let body: String
            if first.contains(" /v1/login/apple/native/start ") {
                status = "200 OK"
                body = PhoneReplay.substitute(#"{"login_handle":"<login_handle>","nonce":"<nonce>","expires_in":600}"#)
            } else {
                status = first.contains(" /sink ") ? "200 OK" : "307 Temporary Redirect\r\nLocation: /sink"
                body = ""
            }
            let reply = "HTTP/1.1 \(status)\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
            connection.send(content: Data(reply.utf8), completion: .contentProcessed { _ in connection.cancel() })
        }
    }
}
