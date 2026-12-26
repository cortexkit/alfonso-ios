import Foundation
import Testing
import UIKit
@testable import Alfonso

@MainActor @Suite(.serialized)
struct GoogleLoginPromptTests: RoomTestWaits {
    @Test func noInjectedClientOrRegisteredSchemeMeansNoPresentation() async throws {
        let replay = try GoogleReplay()
        let start = try await replay.client.startGoogleLogin()
        try await withPresenter { _, _, presenter in
            let sdk = GoogleSDKProbe()
            let unconfigured = GoogleLoginPrompt(presenter: presenter, iOSClientID: nil, sdk: sdk.adapter)
            await #expect(throws: PhoneLogin.Failure.refused) { try await unconfigured.run(start) }
            #expect(sdk.starts.isEmpty)
            #expect(sdk.clearCount == 0)
            let unregistered = GoogleLoginPrompt(presenter: presenter, iOSClientID: GoogleSDKProbe.clientID)
            await #expect(throws: PhoneLogin.Failure.refused) { try await unregistered.run(start) }
        }
        #expect(replay.sent.count == 1)
    }

    @Test func onlyTheRegisteredPhoneCallbackReachesTheScriptedPrompt() async throws {
        let clientID = try #require(GoogleLoginPrompt.registeredClientID)
        let scheme = clientID.components(separatedBy: ".").reversed().joined(separator: ".")
        let types = try #require(Bundle.main.object(forInfoDictionaryKey: "CFBundleURLTypes") as? [[String: Any]])
        try #require(types.count == 1)
        #expect(types[0]["CFBundleURLSchemes"] as? [String] == [scheme])
        #expect(Bundle.main.object(forInfoDictionaryKey: "GIDServerClientID") == nil)
        let replay = try GoogleReplay()
        let start = try await replay.client.startGoogleLogin()
        try await withPresenter { delegate, scene, presenter in
            let probe = GoogleSDKProbe()
            let stub = probe.adapter
            // Read the installed app's callback list, but never start a real sign-in.
            let adapter = GoogleLoginPrompt.SDK(supportsCallbackScheme: GoogleLoginPrompt.SDK.live.supportsCallbackScheme,
                                               signIn: stub.signIn, handle: stub.handle, clearSignIn: stub.clearSignIn)
            let prompt = GoogleLoginPrompt(presenter: presenter, sdk: adapter)
            let callback = try #require(URL(string: "\(scheme):/oauth2callback?state=active"))
            probe.acceptedURL = callback
            let task = Task { try await prompt.run(start) }
            defer { task.cancel(); probe.finish(nil) }
            try #require(await eventually { probe.starts.count == 1 })
            #expect(probe.starts.first?.0 == clientID)
            #expect(probe.starts.first?.2 == GoogleReplay.nonce)
            let other = try #require(URL(string: "\(GoogleSDKProbe.scheme):/oauth2callback?state=active"))
            #expect(!delegate.forwardGoogleReturn(other, from: ObjectIdentifier(scene)))
            try #require(delegate.forwardGoogleReturn(callback, from: ObjectIdentifier(scene)))
            let proof = try await task.value
            #expect(proof.idToken == GoogleReplay.idToken)
            #expect(probe.returns == [callback])
            #expect(probe.clearCount == 1)
        }
    }

    @Test func onlyTheActiveScenesReturnHandsOffTheIDTokenAndClearsTheSDK() async throws {
        let replay = try GoogleReplay(withCompletion: true)
        let start = try await replay.client.startGoogleLogin()
        #expect(start.expiresIn == 600)
        try await withPresenter { delegate, scene, presenter in
            let sdk = GoogleSDKProbe()
            let prompt = sdk.prompt(presenter)
            let sameScene = ObjectIdentifier(scene)
            let otherDelegate = AlfonsoSceneDelegate()
            let otherScene = ObjectIdentifier(otherDelegate)
            let callback = try #require(URL(string: "\(GoogleSDKProbe.scheme):/oauth2callback?state=active"))
            let stale = try #require(URL(string: "\(GoogleSDKProbe.scheme):/oauth2callback?state=stale"))
            let unrelated = try #require(URL(string: "\(GoogleSDKProbe.scheme):/unrelated?state=active"))
            let otherScheme = try #require(URL(string: "other:/oauth2callback?state=active"))
            sdk.acceptedURL = callback

            #expect(!delegate.forwardGoogleReturn(callback, from: sameScene))
            #expect(sdk.returns.isEmpty)

            let task = Task { try await prompt.run(start) }
            defer { task.cancel(); sdk.finish(nil) }
            try #require(await eventually { sdk.starts.count == 1 })
            #expect(sdk.starts.first?.0 == GoogleSDKProbe.clientID)
            #expect(sdk.starts.first?.1 == ObjectIdentifier(presenter))
            #expect(sdk.starts.first?.2 == GoogleReplay.nonce)

            #expect(!delegate.forwardGoogleReturn(callback, from: otherScene))
            #expect(!otherDelegate.forwardGoogleReturn(callback, from: sameScene))
            #expect(!delegate.forwardGoogleReturn(unrelated, from: sameScene))
            #expect(!delegate.forwardGoogleReturn(otherScheme, from: sameScene))
            #expect(sdk.returns.isEmpty)
            #expect(!delegate.forwardGoogleReturn(stale, from: sameScene))
            #expect(sdk.returns == [stale])
            #expect(sdk.isWaiting && sdk.clearCount == 0)
            #expect(replay.sent.count == 1)

            #expect(delegate.forwardGoogleReturn(callback, from: sameScene))
            #expect(!delegate.forwardGoogleReturn(callback, from: sameScene))
            let proof = try await task.value
            #expect(proof.idToken == GoogleReplay.idToken)
            #expect(sdk.clearCount == 1)
            #expect(!delegate.forwardGoogleReturn(callback, from: sameScene))
            #expect(sdk.returns == [stale, callback])

            let login = try await replay.client.completeGoogleLogin(start, proof: proof)
            #expect(try login.ordinaryAccountID() == GoogleReplay.account)
            #expect(replay.sent.map(\.path) == ["/v1/login/google/native/start", "/v1/login/google/native/complete"])
            #expect(replay.sent.last?.bodyObject as? [String: String] == [
                "login_handle": GoogleReplay.handle, "id_token": GoogleReplay.idToken,
            ])
        }
    }

    @Test func cancelledAttemptDropsURLsAndLateProofButClearsTheSDKWhenItReturns() async throws {
        let replay = try GoogleReplay()
        let start = try await replay.client.startGoogleLogin()
        try await withPresenter { delegate, scene, presenter in
            let sdk = GoogleSDKProbe()
            let prompt = sdk.prompt(presenter)
            let replacement = sdk.prompt(presenter)
            let callback = try #require(URL(string: "\(GoogleSDKProbe.scheme):/oauth2callback?state=cancelled"))
            sdk.acceptedURL = callback
            let task = Task { try await prompt.run(start) }
            defer { task.cancel(); sdk.finish(nil) }
            try #require(await eventually { sdk.isWaiting })
            task.cancel()
            await #expect(throws: CancellationError.self) { try await task.value }
            #expect(!delegate.forwardGoogleReturn(callback, from: ObjectIdentifier(scene)))
            #expect(sdk.returns.isEmpty)
            await #expect(throws: PhoneLogin.Failure.refused) { try await replacement.run(start) }
            #expect(sdk.starts.count == 1 && sdk.clearCount == 0)

            sdk.finish("late-id-token")
            try #require(await eventually { sdk.clearCount == 1 })

            let next = Task { try await replacement.run(start) }
            defer { next.cancel() }
            try #require(await eventually { sdk.isWaiting })
            sdk.finish("replacement-id-token")
            let proof = try await next.value
            #expect(proof.idToken == "replacement-id-token")
            #expect(sdk.clearCount == 2)
        }
        #expect(replay.sent.count == 1)
    }

    @Test(arguments: [nil, ""] as [String?])
    func absentIDTokenDoesNotDeliverProof(token: String?) async throws {
        let replay = try GoogleReplay()
        let start = try await replay.client.startGoogleLogin()
        try await withPresenter { _, _, presenter in
            let sdk = GoogleSDKProbe()
            let prompt = sdk.prompt(presenter)
            let task = Task { try await prompt.run(start) }
            defer { task.cancel(); sdk.finish(nil) }
            try #require(await eventually { sdk.isWaiting })
            sdk.finish(token)
            await #expect(throws: PhoneLogin.Failure.invalidProof) { try await task.value }
            #expect(sdk.clearCount == 1)
        }
        #expect(replay.sent.count == 1)
    }

    private func withPresenter(_ check: @MainActor (AlfonsoSceneDelegate, UIWindowScene, UIViewController) async throws -> Void) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let delegate = try #require(scene.delegate as? AlfonsoSceneDelegate)
        try await AppearanceProbe.withWindow(in: scene, make: { UIViewController() }) { _, presenter in
            try await check(delegate, scene, presenter)
        }
    }
}

@MainActor
private final class GoogleSDKProbe {
    static let clientID = "fixture-not-registered.apps.googleusercontent.com"
    static let scheme = "com.googleusercontent.apps.fixture-not-registered"

    private(set) var starts: [(String, ObjectIdentifier, String)] = []
    private(set) var returns: [URL] = []
    private(set) var clearCount = 0
    var acceptedURL: URL?
    private var completion: CheckedContinuation<String?, Never>?
    var isWaiting: Bool { completion != nil }

    var adapter: GoogleLoginPrompt.SDK {
        GoogleLoginPrompt.SDK(
            supportsCallbackScheme: { $0 == Self.scheme },
            signIn: { clientID, presenter, nonce in
                await withCheckedContinuation { completion in
                    self.starts.append((clientID, ObjectIdentifier(presenter), nonce))
                    self.completion = completion
                }
            },
            handle: { url in
                self.returns.append(url)
                guard url == self.acceptedURL else { return false }
                self.finish(GoogleReplay.idToken)
                return true
            },
            clearSignIn: { self.clearCount += 1 })
    }

    func prompt(_ presenter: UIViewController) -> GoogleLoginPrompt {
        GoogleLoginPrompt(presenter: presenter, iOSClientID: Self.clientID, sdk: adapter)
    }

    func finish(_ token: String?) {
        let pending = completion
        completion = nil
        pending?.resume(returning: token)
    }
}

@MainActor
private struct GoogleReplay {
    static let nonce = String(repeating: "N", count: 41) + "-_"
    static let handle = String(repeating: "H", count: 43)
    static let account = "01K00000000000000000000E04"
    static let idToken = "synthetic-google-id-token"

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

    private let host = EnrollFlowStub.newHost()
    let client: AccountClient
    var sent: [EnrollFlowStub.Sent] { EnrollFlowStub.sent(host) }

    init(withCompletion: Bool = false) throws {
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/account-login-v3/phone-replies.json")
        let vectors = try JSONDecoder().decode([Vector].self, from: Data(contentsOf: fixture))
        let names = withCompletion ? ["Google native start", "Google phone sign-in"] : ["Google native start"]
        let replacements = ["<login_handle>": Self.handle, "<nonce>": Self.nonce,
                            "<account_jwt>": EnrollFlowSamples.accountJWT(Self.account), "<signin_context>": "synthetic-context"]
        let replies = try names.map { name -> EnrollFlowSamples.Case in
            let vector = try #require(vectors.first { $0.name == name })
            let body = replacements.reduce(vector.body) { $0.replacingOccurrences(of: $1.key, with: $1.value) }
            return .init(name: name, method: vector.request.method, path: vector.request.path, authorization: nil,
                         requestBody: vector.request.body, status: vector.status, headers: vector.headers, body: Data(body.utf8))
        }
        let url = try #require(URL(string: "https://\(host)"))
        client = AccountClient(accountBaseURL: url, rendezvousBaseURL: url, session: EnrollFlowStub.session(),
                               deletionGate: try AccountDeletionVectors.gate())
        EnrollFlowStub.script(host, replies)
    }
}
