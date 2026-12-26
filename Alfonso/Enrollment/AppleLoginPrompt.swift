import AuthenticationServices
import Foundation
import UIKit

@MainActor
final class AppleLoginPrompt: PhoneLoginPrompt {
    typealias Perform = @MainActor (ASAuthorizationAppleIDRequest, UIWindow) async throws -> PhoneLogin.AppleProof
    typealias PerformTimed = @MainActor (ASAuthorizationAppleIDRequest, UIWindow, Duration) async throws -> PhoneLogin.AppleProof

    private weak var anchor: UIWindow?
    private let perform: Perform

    init(anchor: UIWindow, perform: @escaping Perform = { request, anchor in
        try await NativeLoginSession(request, anchor: anchor, readProof: AppleLoginPrompt.proof(from:)).run()
    }) {
        self.anchor = anchor
        self.perform = perform
    }

    func run(_ start: PhoneLogin.NonceStart<PhoneLogin.AppleProof>) async throws -> PhoneLogin.AppleProof {
        try await run(start, perform: perform)
    }

    func run(_ start: PhoneLogin.NonceStart<PhoneLogin.AppleProof>, timeout: Duration,
             performTimed: PerformTimed = { request, anchor, timeout in
                 try await NativeLoginSession(request, anchor: anchor, readProof: AppleLoginPrompt.proof(from:))
                     .run(timeout: timeout)
             }) async throws -> PhoneLogin.AppleProof {
        guard timeout > .zero else { throw PhoneLogin.Failure.expired }
        return try await run(start, perform: { request, anchor in try await performTimed(request, anchor, timeout) })
    }

    private func run(_ start: PhoneLogin.NonceStart<PhoneLogin.AppleProof>,
                     perform: Perform) async throws -> PhoneLogin.AppleProof {
        try Task.checkCancellation()
        guard let anchor else { throw PhoneLogin.Failure.refused }
        let request = ASAuthorizationAppleIDProvider().createRequest()
        request.nonce = start.nonce
        // The address shows the account service that a person already has an account, and Apple gives it only the first time.
        // The person can share the real one or let Apple hide it.
        request.requestedScopes = [.email]
        let proof = try await perform(request, anchor)
        try Task.checkCancellation()
        return proof
    }

    static func proof(from credential: any ASAuthorizationCredential) throws -> PhoneLogin.AppleProof {
        guard let apple = credential as? ASAuthorizationAppleIDCredential else { throw PhoneLogin.Failure.invalidProof }
        return try proof(identityToken: apple.identityToken, authorizationCode: apple.authorizationCode)
    }

    static func proof(identityToken: Data?, authorizationCode: Data?) throws -> PhoneLogin.AppleProof {
        guard let identityToken, let authorizationCode,
              let token = String(data: identityToken, encoding: .utf8), !token.isEmpty,
              let code = String(data: authorizationCode, encoding: .utf8), !code.isEmpty else {
            throw PhoneLogin.Failure.invalidProof
        }
        return PhoneLogin.AppleProof(identityToken: token, authorizationCode: code)
    }
}

/// A pending continuation belongs to exactly one system presentation. Clear it
/// before resuming so a callback after cancellation cannot deliver a proof.
@MainActor
final class SystemLoginSession<Output: Sendable> {
    private var continuation: CheckedContinuation<Output, any Error>?

    func run(timeout: Duration? = nil, start: () -> Bool, cancel: @escaping @MainActor () -> Void) async throws -> Output {
        let output = try await withTaskCancellationHandler {
            try Task.checkCancellation()
            let timer = timeout.map { duration in
                Task { @MainActor in
                    do { try await Task.sleep(for: duration) } catch { return }
                    if self.finish(.failure(PhoneLogin.Failure.expired)) { cancel() }
                }
            }
            defer { timer?.cancel() }
            return try await withCheckedThrowingContinuation { continuation in
                self.continuation = continuation
                if !start() { finish(.failure(PhoneLogin.Failure.refused)) }
            }
        } onCancel: {
            Task { @MainActor in
                if self.finish(.failure(CancellationError())) { cancel() }
            }
        }
        try Task.checkCancellation()
        return output
    }

    @discardableResult
    func finish(_ result: Result<Output, any Error>) -> Bool {
        guard let continuation else { return false }
        self.continuation = nil
        continuation.resume(with: result)
        return true
    }
}

@MainActor
final class NativeLoginSession<Output: Sendable>: NSObject, ASAuthorizationControllerDelegate,
    ASAuthorizationControllerPresentationContextProviding {
    private let controller: ASAuthorizationController
    private let anchor: UIWindow
    private let readProof: @MainActor (any ASAuthorizationCredential) throws -> Output
    private let result = SystemLoginSession<Output>()

    init(_ request: ASAuthorizationRequest, anchor: UIWindow,
         readProof: @escaping @MainActor (any ASAuthorizationCredential) throws -> Output) {
        self.controller = ASAuthorizationController(authorizationRequests: [request])
        self.anchor = anchor
        self.readProof = readProof
        super.init()
        controller.delegate = self
        controller.presentationContextProvider = self
    }

    func run(timeout: Duration? = nil) async throws -> Output {
        try await result.run(timeout: timeout, start: {
            controller.performRequests()
            return true
        }, cancel: { self.controller.cancel() })
    }

    func presentationAnchor(for controller: ASAuthorizationController) -> ASPresentationAnchor { anchor }

    func authorizationController(controller: ASAuthorizationController, didCompleteWithAuthorization authorization: ASAuthorization) {
        guard controller === self.controller else { return }
        result.finish(Result { try readProof(authorization.credential) })
    }

    func authorizationController(controller: ASAuthorizationController, didCompleteWithError error: any Error) {
        guard controller === self.controller else { return }
        if (error as? ASAuthorizationError)?.code == .canceled {
            result.finish(.failure(CancellationError()))
        } else {
            result.finish(.failure(PhoneLogin.Failure.refused))
        }
    }
}
