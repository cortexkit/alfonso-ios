import AuthenticationServices
import CryptoKit
import Foundation
import SubcFed
import Testing
import UIKit
@testable import Alfonso

@MainActor @Suite
struct SystemLoginPromptTests {
    private func presentationAnchor() throws -> UIWindow {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        return UIWindow(windowScene: scene)
    }

    @Test func applePassesTheUnchangedNonceAndSubmitsOnlyTheNativeProofAndHandle() async throws {
        let rig = try SystemPromptReplay()
        try rig.script("Apple returning start", "Apple phone sign-in")
        let anchor = try presentationAnchor()
        let prompt = AppleLoginPrompt(anchor: anchor) { request, window in
            #expect(window === anchor)
            #expect(request.nonce == SystemPromptReplay.nonce)
            #expect(request.requestedScopes == [.email])
            return try AppleLoginPrompt.proof(identityToken: Data(SystemPromptReplay.appleToken.utf8),
                                              authorizationCode: Data(SystemPromptReplay.appleCode.utf8))
        }
        let start = try await rig.client.startAppleLogin()
        let proof = try await prompt.run(start)
        let login = try await rig.client.completeAppleLogin(start, proof: proof)
        #expect(try login.ordinaryAccountID() == SystemPromptReplay.account)
        #expect(rig.sent.map(\.path) == ["/v1/login/apple/native/start", "/v1/login/apple/native/complete"])
        #expect(rig.sent.last?.bodyObject as? [String: String] == [
            "login_handle": SystemPromptReplay.handle, "identity_token": SystemPromptReplay.appleToken,
            "authorization_code": SystemPromptReplay.appleCode,
        ])

        let pinned = "01K00000000000000000000E05"
        var settings = FedSettings.load(preferences: rig.preferences)
        settings.accountULID = pinned
        settings.save(preferences: rig.preferences)
        let tokens = TokenCapture()
        await #expect(throws: EnrollmentError.accountMismatch(recorded: pinned, signingIn: SystemPromptReplay.account)) {
            try await rig.client.enroll(accountJWT: login.accountJWT, signinContext: login.signinContext, deviceName: "Test phone",
                persistToken: tokens.store, persistPending: { _, token in tokens.store(token) }, protectedDataAvailable: { true })
        }
        #expect(rig.sent.count == 2)
        #expect(tokens.stored.isEmpty)
        #expect(FedSettings.load(preferences: rig.preferences).accountULID == pinned)
    }

    @Test func nativePromptsRefuseAnUnrelatedCredentialAndMissingProofFields() throws {
        let password = ASPasswordCredential(user: "unused", password: "unused")
        #expect(throws: PhoneLogin.Failure.invalidProof) { try AppleLoginPrompt.proof(from: password) }
        #expect(throws: PhoneLogin.Failure.invalidProof) { try PasskeyLoginPrompt.proof(from: password) }
        let text = Data("proof".utf8)
        for absent in [nil, Data(), Data([0xFF])] as [Data?] {
            #expect(throws: PhoneLogin.Failure.invalidProof) {
                try AppleLoginPrompt.proof(identityToken: absent, authorizationCode: text)
            }
            #expect(throws: PhoneLogin.Failure.invalidProof) {
                try AppleLoginPrompt.proof(identityToken: text, authorizationCode: absent)
            }
        }
        for missing in 0..<4 {
            let fields = (0..<4).map { $0 == missing ? Data() : text }
            #expect(throws: PhoneLogin.Failure.invalidProof) {
                try PasskeyLoginPrompt.proof(credentialID: fields[0], clientDataJSON: fields[1],
                                             authenticatorData: fields[2], signature: fields[3])
            }
        }
    }

    @Test func passkeyRequestsOnlyAnAssertionThenVerifiesCodeReadyInternally() async throws {
        let rig = try SystemPromptReplay()
        try rig.script("Passkey phone start", "Passkey phone callback", "Passkey phone sign-in")
        let anchor = try presentationAnchor()
        let prompt = PasskeyLoginPrompt(anchor: anchor) { request, window, timeout in
            #expect(window === anchor)
            #expect(request.challenge == SystemPromptReplay.challenge)
            #expect(request.userVerificationPreference == .required)
            #expect(request.allowedCredentials.isEmpty)
            #expect(request.prf == nil)
            #expect(timeout == .seconds(60))
            return try PasskeyLoginPrompt.proof(credentialID: Data([0xFF, 0xFE]), clientDataJSON: Data([1]),
                                                authenticatorData: Data([2]), signature: Data([3]))
        }
        let start = try await rig.client.startPasskeyLogin()
        let assertion = try await prompt.run(start)
        let code = try await rig.client.submitPasskeyAssertion(start, assertion: assertion)
        let login = try await rig.client.completePasskeyLogin(code)
        #expect(try login.ordinaryAccountID() == SystemPromptReplay.account)
        #expect(rig.sent.map(\.path) == ["/v1/login/passkey/start", "/v1/login/passkey/callback", "/v1/login/verify"])
        #expect(rig.sent.last?.bodyObject as? [String: String] == ["login_handle": SystemPromptReplay.handle, "code": "01234567"])
        let wire = try #require(rig.sent[1].bodyObject["response"] as? [String: Any])
        #expect(wire["id"] as? String == "__4")
        #expect(wire["rawId"] as? String == "__4")
        #expect(wire["type"] as? String == "public-key")
        #expect(wire["clientExtensionResults"] as? [String: String] == [:])
        #expect(wire["response"] as? [String: String] == ["clientDataJSON": "AQ", "authenticatorData": "Ag", "signature": "Aw"])
    }

    @Test(arguments: ["register", "recovery.cortexkit.io", "preferred"])
    func passkeyRefusesOtherCeremoniesBeforePresenting(replacement: String) async throws {
        let rig = try SystemPromptReplay()
        let original = replacement == "register" ? "authenticate" : replacement == "preferred" ? "required" : "cortexkit.io"
        try rig.script("Passkey phone start", replacing: { $0.replacingOccurrences(of: original, with: replacement) })
        await #expect(throws: PhoneLogin.Failure.malformedReply) { try await rig.client.startPasskeyLogin() }
        #expect(rig.sent.map(\.path) == ["/v1/login/passkey/start"])
    }

    @Test func theBrowserCanReturnOnItsOwnQueue() async throws {
        let session = SystemLoginSession<URL>()
        let returned = try #require(URL(string: "https://example.invalid/return"))
        let callback: @Sendable (URL?, (any Error)?) -> Void = session.browserReturned
        let received = try await session.run(start: {
            DispatchQueue.global().async { callback(returned, nil) }
            return true
        }, cancel: { Issue.record("Cancelled a completed browser return") })
        #expect(received == returned)
    }

    /// iOS refuses to open the page of an app that doesn't name the address it
    /// waits for, and reports it with the code of a person's cancel.
    @Test(arguments: [true, false])
    func aRefusalByTheSystemIsNoCancel(refused: Bool) async throws {
        let session = SystemLoginSession<URL>()
        let reason = [NSLocalizedFailureReasonErrorKey: "Application is not associated with domain account.cortexkit.io."]
        let error = NSError(domain: ASWebAuthenticationSessionErrorDomain, code: ASWebAuthenticationSessionError.Code.canceledLogin.rawValue,
                            userInfo: refused ? reason : [:])
        do {
            _ = try await session.run(start: { session.browserReturned(nil, error); return true }, cancel: {})
            Issue.record("A failed attempt gave an address")
        } catch {
            #expect((error as? PhoneLogin.Failure == .refused) == refused)
            #expect((error is CancellationError) == !refused)
        }
    }

    /// Without its address among the app's own, GitHub's page never opens.
    @Test func theAppNamesTheAddressGitHubsPageReturnsTo() throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Alfonso/Alfonso.entitlements")
        let list = try #require(try PropertyListSerialization.propertyList(from: Data(contentsOf: file), format: nil) as? [String: Any])
        let domains = try #require(list["com.apple.developer.associated-domains"] as? [String])
        #expect(domains.contains("webcredentials:\(GitHubLoginPrompt.returnHost)"))
    }

    @Test func aCancelledPresentationDropsBothLateAndDuplicateCallbacks() async throws {
        let session = SystemLoginSession<String>()
        let (started, signal) = AsyncStream<Void>.makeStream()
        var iterator = started.makeAsyncIterator()
        var cancellations = 0
        let task = Task {
            try await session.run(start: { signal.yield(()); return true }, cancel: { cancellations += 1 })
        }
        await iterator.next()
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(cancellations == 1)
        #expect(!session.finish(.success("late proof")))
        let replacement = SystemLoginSession<String>()
        let proof = try await replacement.run(start: {
            #expect(replacement.finish(.success("replacement proof")))
            #expect(!replacement.finish(.success("duplicate proof")))
            return true
        }, cancel: { Issue.record("Cancelled a completed presentation") })
        #expect(proof == "replacement proof")
    }

    @Test func passkeyPromptTimeoutCancelsThePresentationAndDiscardsLateProof() async {
        let session = SystemLoginSession<String>()
        var presentations = 0
        var cancellations = 0
        await #expect(throws: PhoneLogin.Failure.expired) {
            try await session.run(timeout: .zero, start: { presentations += 1; return true }, cancel: { cancellations += 1 })
        }
        #expect(presentations == 1)
        #expect(cancellations == 1)
        #expect(!session.finish(.success("late proof")))
    }

    @Test(arguments: ["wrong-host", "wrong-path", "wrong-handle", "wrong-redirect", "duplicate", "fragment"])
    func githubDoesNotOpenAnUnexpectedAuthorizeURL(change: String) async throws {
        let rig = try SystemPromptReplay()
        try rig.script("GitHub phone start", replacing: { body in
            switch change {
            case "wrong-host": body.replacingOccurrences(of: "github.com", with: "github.com.invalid")
            case "wrong-path": body.replacingOccurrences(of: "/login/oauth/authorize", with: "/login/oauth/%61uthorize")
            case "wrong-handle": body.replacingOccurrences(of: "state=\(SystemPromptReplay.handle)", with: "state=another")
            case "wrong-redirect": body.replacingOccurrences(of: "account.cortexkit.io%2F", with: "elsewhere.invalid%2F")
            case "duplicate": body.replacingOccurrences(of: "&state=", with: "&client_id=other&state=")
            default: body.replacingOccurrences(of: "\(SystemPromptReplay.handle)\",\"expires_in", with: "\(SystemPromptReplay.handle)#\",\"expires_in")
            }
        })
        let start = try await rig.client.startGitHubLogin()
        let anchor = try presentationAnchor()
        let prompt = GitHubLoginPrompt(anchor: anchor) { _, _, _ in
            Issue.record("Opened an unexpected authorization URL")
            throw PhoneLogin.Failure.refused
        }
        await #expect(throws: PhoneLogin.Failure.malformedReply) { try await prompt.run(start) }
        #expect(rig.sent.map(\.path) == ["/v1/login/github/app/start"])
    }

    @Test func githubValidatesTheHTTPSReturnAndSpendsEachAttemptsVerifierOnlyOnce() async throws {
        let rig = try SystemPromptReplay(host: "account.cortexkit.io")
        let otherHandle = String(repeating: "B", count: 43)
        try rig.script("GitHub phone start", "GitHub phone sign-in")
        try rig.script("GitHub start with expiring return code", handle: otherHandle)
        try rig.script("GitHub expired code", handle: otherHandle)
        let first = try await rig.client.startGitHubLogin()
        let valid = try rig.returnURL("GitHub success return")
        let anchor = try presentationAnchor()
        let url = "https://account.cortexkit.io/v1/login/app-return"
        let query = "?login_handle=\(SystemPromptReplay.handle)&code=\(SystemPromptReplay.githubCode)"
        for invalid in [
            "http://account.cortexkit.io/v1/login/app-return" + query,
            "https://elsewhere.invalid/v1/login/app-return" + query,
            "https://account.cortexkit.io:/v1/login/app-return" + query,
            "https://account.cortexkit.io:443/v1/login/app-return" + query,
            "https://name@account.cortexkit.io/v1/login/app-return" + query,
            "https://account.cortexkit.io/v1/login/app%2Dreturn" + query,
            url + query + "#", url + query + "&code=duplicate", url + query + "&error=refused",
            url + query + "&unexpected=x", url + "?login_handle=\(otherHandle)&code=\(SystemPromptReplay.githubCode)",
            url + "?login_handle=\(SystemPromptReplay.handle)&%63ode=\(SystemPromptReplay.githubCode)",
            url + "?login_handle=\(SystemPromptReplay.handle)&error=unexpected",
        ] {
            let badURL = try #require(URL(string: invalid))
            let prompt = GitHubLoginPrompt(anchor: anchor) { _, _, _ in badURL }
            await #expect(throws: PhoneLogin.Failure.invalidReturn) { try await prompt.run(first) }
        }
        #expect(rig.sent.count == 1)

        let prompt = GitHubLoginPrompt(anchor: anchor) { authorize, callback, window in
            #expect(window === anchor)
            #expect(authorize == first.authorizeURL)
            #expect(callback.matchesURL(valid))
            let customScheme = try #require(URL(string: "github://account.cortexkit.io/v1/login/app-return"))
            let wrongPath = try #require(URL(string: "https://account.cortexkit.io/v1/login/wrong"))
            #expect(!callback.matchesURL(customScheme))
            #expect(!callback.matchesURL(wrongPath))
            return valid
        }
        let returned = try await prompt.run(first)
        await #expect(throws: EnrollmentError.accountChanged) {
            try await rig.client.completeGitHubLogin(first, returnURL: returned, checkAttempt: { throw EnrollmentError.accountChanged })
        }
        #expect(rig.sent.count == 1)
        let login = try await rig.client.completeGitHubLogin(first, returnURL: returned)
        #expect(try login.ordinaryAccountID() == SystemPromptReplay.account)
        await #expect(throws: PhoneLogin.Failure.alreadyRedeemed) {
            try await rig.client.completeGitHubLogin(first, returnURL: returned)
        }

        let next = try await rig.client.startGitHubLogin()
        let expired = try rig.returnURL("GitHub expiring code return", handle: otherHandle)
        let nextPrompt = GitHubLoginPrompt(anchor: anchor) { _, _, _ in expired }
        let nextReturn = try await nextPrompt.run(next)
        await #expect(throws: PhoneLogin.Failure.expired) {
            try await rig.client.completeGitHubLogin(next, returnURL: nextReturn)
        }
        let requests = rig.sent
        try #require(requests.count == 4)
        let firstVerifier = try checkPKCE(start: requests[0], verify: requests[1], handle: first.loginHandle)
        let nextVerifier = try checkPKCE(start: requests[2], verify: requests[3], handle: next.loginHandle)
        #expect(firstVerifier != nextVerifier)
    }

    private func checkPKCE(start: EnrollFlowStub.Sent, verify: EnrollFlowStub.Sent, handle: String) throws -> String {
        let verifier = try #require(verify.bodyObject["code_verifier"] as? String)
        #expect(verifier.utf8.count == 43)
        #expect(verify.bodyObject as? [String: String] == [
            "login_handle": handle, "code": SystemPromptReplay.githubCode, "code_verifier": verifier,
        ])
        let digest = Data(SHA256.hash(data: Data(verifier.utf8)))
        #expect(start.bodyObject as? [String: String] == ["code_challenge": SystemPromptReplay.base64URL(digest)])
        return verifier
    }
}

@MainActor
private final class SystemPromptReplay {
    static let account = "01K00000000000000000000E04"
    static let handle = String(repeating: "A", count: 43)
    static let nonce = String(repeating: "N", count: 42) + "_"
    static let githubCode = String(repeating: "X", count: 41) + "-_"
    static let appleToken = "synthetic-apple-identity-token"
    static let appleCode = "apple-fixture-authorization"
    static let challenge = Data(repeating: 0xFE, count: 32)

    private struct Vector: Decodable {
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

    private let defaults: UserDefaults
    private let domain = "system-login-prompt-\(UUID())"
    private let vectors: [Vector]
    private let host: String
    let preferences: SharedPreferences
    let client: AccountClient
    var sent: [EnrollFlowStub.Sent] { EnrollFlowStub.sent(host) }

    init(host: String = EnrollFlowStub.newHost()) throws {
        self.host = host
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/account-login-v3")
        vectors = try JSONDecoder().decode([Vector].self, from: Data(contentsOf: folder.appendingPathComponent("phone-replies.json")))
        defaults = try #require(UserDefaults(suiteName: domain))
        preferences = SharedPreferences(shared: nil, legacy: defaults)
        let url = try #require(URL(string: "https://\(host)"))
        client = AccountClient(accountBaseURL: url, rendezvousBaseURL: url, session: EnrollFlowStub.session(),
                               deletionGate: AccountDeletionGate(defaults: defaults), preferences: preferences)
    }

    isolated deinit { defaults.removePersistentDomain(forName: domain) }

    func script(_ names: String...) throws {
        for name in names { try script(name, handle: Self.handle) }
    }

    func script(_ name: String, handle: String = SystemPromptReplay.handle, replacing: (String) -> String = { $0 }) throws {
        let vector = try #require(vectors.first { $0.name == name })
        let body = replacing(Self.substitute(vector.body, handle: handle, code: "01234567"))
        EnrollFlowStub.script(host, [.init(name: name, method: vector.request.method, path: vector.request.path,
            authorization: nil, requestBody: vector.request.body, status: vector.status, headers: vector.headers, body: Data(body.utf8))])
    }

    func returnURL(_ name: String, handle: String = SystemPromptReplay.handle) throws -> URL {
        let vector = try #require(vectors.first { $0.name == name })
        let location = try #require(vector.headers["location"])
        return try #require(URL(string: Self.substitute(location, handle: handle, code: Self.githubCode)))
    }

    private static func substitute(_ value: String, handle: String, code: String) -> String {
        let placeholders = ["<login_handle>": handle, "<code>": code, "<nonce>": nonce,
            "<webauthn_challenge>": base64URL(challenge), "<account_jwt>": EnrollFlowSamples.accountJWT(account),
            "<signin_context>": "synthetic-context"]
        return placeholders.reduce(value) { $0.replacingOccurrences(of: $1.key, with: $1.value) }
    }

    static func base64URL(_ bytes: Data) -> String {
        bytes.base64EncodedString().replacingOccurrences(of: "=", with: "")
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
    }
}
