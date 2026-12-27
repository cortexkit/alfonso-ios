import AuthenticationServices
import CryptoKit
import UIKit

/// A temporary check on the Diagnostics page, for a private TestFlight build:
/// it asks Apple who is signed in on this phone and shows a short code derived
/// from Apple's account identifier, so two devices can be compared by eye.
///
/// The identity token, the identifier read from it and the code live in memory
/// only. Nothing here logs, stores, sends, caches or copies them, and the
/// Diagnostics page clears them when it closes or the app goes to the background.
enum AppleAccountCheck {
    static let title = String(localized: .Settings.appleCompareTitle)
    static let actionTitle = String(localized: .Settings.appleCompareAction)
    static let failure = String(localized: .Settings.appleCompareFailed)
    static let codePrefix = String(localized: .Settings.comparisonCode) + " "
    static let staysNote = String(localized: .Settings.appleCompareStays)

    /// Mixed into the hash so the code can't be matched against any other
    /// digest of the same identifier.
    static let hashPrefix = "cortexkit-apple-phone-check-v1:"

    /// The `sub` claim (Apple's account identifier for this app) from an
    /// identity token's payload. The signature is not
    /// checked: the value is only shown as a code and is never trusted or sent.
    static func subject(ofIdentityToken token: Data) -> String? {
        guard let text = String(data: token, encoding: .utf8) else { return nil }
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return nil }
        var base64 = String(parts[1])
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
        guard let payload = Data(base64Encoded: base64),
              let claims = try? JSONSerialization.jsonObject(with: payload) as? [String: Any],
              let subject = claims["sub"] as? String, !subject.isEmpty
        else { return nil }
        return subject
    }

    /// The first eight lowercase hex characters of the SHA-256 of the prefixed identifier.
    static func comparisonCode(subject: String) -> String {
        let digest = SHA256.hash(data: Data((hashPrefix + subject).utf8))
        return String(HexEncoding.encode(Data(digest)).prefix(8))
    }

    /// The code for a credential, or nil when the token's `sub` is missing or
    /// names a different account than the credential's user.
    static func comparisonCode(user: String, identityToken: Data?) -> String? {
        guard let identityToken, let subject = subject(ofIdentityToken: identityToken),
              subject == user else { return nil }
        return comparisonCode(subject: subject)
    }
}

/// What Apple's sheet answered.
enum AppleIDCheckResult {
    case credential(user: String, identityToken: Data?)
    case canceled
    case failed
}

/// The check's state for one Diagnostics page.
@MainActor
final class AppleAccountCheckModel {
    enum State: Equatable {
        case idle
        case checking
        case code(String)
        case refused
    }

    typealias Authorize = @MainActor (UIWindow) async -> AppleIDCheckResult

    private(set) var state: State = .idle
    /// Called after every state change, so the page can draw it.
    var onChange: (() -> Void)?

    private let authorize: Authorize
    private var task: Task<Void, Never>?
    /// Bumped by every start and clear, so an answer that arrives after a
    /// clear is dropped instead of showing a code again.
    private var attempt = 0
    private let observers: AppleAccountCheckObservers

    init(notifications: NotificationCenter = .default,
         authorize: @escaping Authorize = { await SystemAppleIDCheck.authorize(anchor: $0) }) {
        self.authorize = authorize
        observers = AppleAccountCheckObservers(center: notifications)
        observers.tokens = [UIApplication.didEnterBackgroundNotification, UIScene.didEnterBackgroundNotification].map {
            notifications.addObserver(forName: $0, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.clear() }
            }
        }
    }

    /// The lines the page shows under the button.
    var lines: [String] {
        switch state {
        case .code(let code): ["\(AppleAccountCheck.codePrefix)\(code)", AppleAccountCheck.staysNote]
        case .refused: [AppleAccountCheck.failure]
        case .idle, .checking: []
        }
    }

    /// The running check, for tests that wait for its answer.
    var pendingCheck: Task<Void, Never>? { task }

    func check(anchor: UIWindow) {
        guard state != .checking else { return }
        attempt += 1
        let current = attempt
        state = .checking
        onChange?()
        task = Task { [weak self] in
            guard let authorize = self?.authorize else { return }
            let result = await authorize(anchor)
            guard let self, attempt == current else { return }
            task = nil
            finish(result)
        }
    }

    /// Forgets the code and anything Apple returned, and abandons a running check.
    func clear() {
        attempt += 1
        task?.cancel()
        task = nil
        guard state != .idle else { return }
        state = .idle
        onChange?()
    }

    private func finish(_ result: AppleIDCheckResult) {
        switch result {
        case .canceled:
            state = .idle
        case .failed:
            state = .refused
        case let .credential(user, identityToken):
            state = AppleAccountCheck.comparisonCode(user: user, identityToken: identityToken)
                .map(State.code) ?? .refused
        }
        onChange?()
    }
}

/// Holds the background observers so they are removed when the model goes away.
private final class AppleAccountCheckObservers: @unchecked Sendable {
    let center: NotificationCenter
    var tokens: [NSObjectProtocol] = []

    init(center: NotificationCenter) { self.center = center }

    deinit {
        for token in tokens { center.removeObserver(token) }
    }
}

/// Runs Apple's Sign in with Apple sheet for the check.
@MainActor
enum SystemAppleIDCheck {
    /// No name or email is requested: the check needs only the account identifier.
    static func request() -> ASAuthorizationAppleIDRequest {
        let request = ASAuthorizationAppleIDProvider().createRequest()
        request.requestedScopes = []
        return request
    }

    static func authorize(anchor: UIWindow) async -> AppleIDCheckResult {
        await Ceremony(request(), anchor: anchor).perform()
    }

    private final class Ceremony: NSObject, ASAuthorizationControllerDelegate,
        ASAuthorizationControllerPresentationContextProviding {
        private let controller: ASAuthorizationController
        private let anchor: UIWindow
        private var continuation: CheckedContinuation<AppleIDCheckResult, Never>?

        init(_ request: ASAuthorizationRequest, anchor: UIWindow) {
            controller = ASAuthorizationController(authorizationRequests: [request])
            self.anchor = anchor
            super.init()
            controller.delegate = self
            controller.presentationContextProvider = self
        }

        func perform() async -> AppleIDCheckResult {
            await withTaskCancellationHandler {
                if Task.isCancelled { return .canceled }
                return await withCheckedContinuation { continuation in
                    self.continuation = continuation
                    controller.performRequests()
                }
            } onCancel: {
                Task { @MainActor in
                    self.finish(.canceled)
                    self.controller.cancel()
                }
            }
        }

        func presentationAnchor(for controller: ASAuthorizationController) -> ASPresentationAnchor { anchor }

        func authorizationController(controller: ASAuthorizationController, didCompleteWithAuthorization authorization: ASAuthorization) {
            guard let credential = authorization.credential as? ASAuthorizationAppleIDCredential else {
                finish(.failed)
                return
            }
            finish(.credential(user: credential.user, identityToken: credential.identityToken))
        }

        func authorizationController(controller: ASAuthorizationController, didCompleteWithError error: any Error) {
            finish((error as? ASAuthorizationError)?.code == .canceled ? .canceled : .failed)
        }

        private func finish(_ result: AppleIDCheckResult) {
            let waiting = continuation
            continuation = nil
            waiting?.resume(returning: result)
        }
    }
}
