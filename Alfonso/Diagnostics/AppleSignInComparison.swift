import UIKit

/// Compares an ordinary Apple sign-in with the account already pinned on this phone.
@MainActor
final class AppleSignInComparison {
    static let actionTitle = "Check Apple sign-in with CortexKit…"
    static let confirmationTitle = "Check Apple sign-in?"
    static let confirmationMessage = "CortexKit will count a sign-in. It may update your email or create an account if it doesn’t recognize your Apple account. This phone will stay signed in as it is."

    enum State: Equatable {
        case idle, confirming, checking, matched, different, failed

        var line: String? {
            switch self {
            case .matched: "Apple sign-in matched this phone’s account."
            case .different: "Apple sign-in returned a different account."
            case .failed: "Couldn’t verify Apple sign-in."
            case .idle, .confirming, .checking: nil
            }
        }

        var isBusy: Bool { self == .confirming || self == .checking }
    }

    typealias Prompt = @MainActor (UIWindow, PhoneLogin.NonceStart<PhoneLogin.AppleProof>, Duration) async throws -> PhoneLogin.AppleProof
    typealias Presentation = @MainActor () -> UIScene.ActivationState?
    typealias LiveFactory = @MainActor () async -> AppleSignInComparison?

    private struct Baseline {
        let account: String
        let deletionGeneration: UUID
    }

    private let client: AccountClient
    private let prompt: Prompt
    private let now: () -> ContinuousClock.Instant
    private var attempt: UUID?
    private var foregroundWait: SystemLoginSession<Void>?
    var isWaitingForForeground: Bool { foregroundWait != nil }
    private(set) var pendingCheck: Task<Void, Never>?
    private(set) var state: State = .idle {
        didSet { if oldValue != state { onChange?() } }
    }
    var onChange: (() -> Void)?

    static func sessionConfiguration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCredentialStorage = nil
        return configuration
    }

    static func liveFactory(deletionGate: AccountDeletionGate) -> LiveFactory? {
        #if ALFONSO_PRIVATE_APPLE_CHECK
        return verifiedSandboxFactory(readReceipt: ExperimentEligibility.readAppTransaction) {
            // Both login POSTs already refuse redirects in AccountClient.
            AppleSignInComparison(client: AccountClient(session: URLSession(configuration: sessionConfiguration()),
                                                         deletionGate: deletionGate))
        }
        #else
        return nil
        #endif
    }

    static func verifiedSandboxFactory(
        readReceipt: @escaping @MainActor () async -> ExperimentEligibility.Receipt,
        makeComparison: @escaping @MainActor () -> AppleSignInComparison
    ) -> LiveFactory {
        {
            guard !Task.isCancelled, await readReceipt() == .sandbox, !Task.isCancelled else { return nil }
            return makeComparison()
        }
    }

    init(client: AccountClient, now: @escaping () -> ContinuousClock.Instant = { ContinuousClock().now },
         prompt: @escaping Prompt = { try await AppleLoginPrompt(anchor: $0).run($1, timeout: $2) }) {
        self.client = client
        self.now = now
        self.prompt = prompt
    }

    deinit { pendingCheck?.cancel() }

    func beginConfirmation() -> Bool {
        guard !state.isBusy else { return false }
        state = .confirming
        return true
    }

    func runConfirmed(anchor: UIWindow, presentation: @escaping Presentation) {
        guard state == .confirming else { return }
        guard presentation() == .foregroundActive else { clear(); return }
        guard let generation = try? client.deletionGate.activeGeneration(),
              let account = Self.installedAccount(client),
              (try? client.deletionGate.check(generation)) != nil else {
            state = .failed
            return
        }
        let baseline = Baseline(account: account, deletionGeneration: generation)
        let attempt = UUID()
        self.attempt = attempt
        pendingCheck = Task { [weak self, weak anchor, client, prompt, now] in
            @MainActor
            func ownsPresentation() -> Bool {
                let phase = presentation()
                return phase == .foregroundActive || phase == .foregroundInactive
            }

            @MainActor
            func checkCurrent() throws {
                try Task.checkCancellation()
                guard ownsPresentation(), self?.isCurrent(attempt, baseline) == true else { throw CancellationError() }
            }

            let outcome: State
            do {
                try checkCurrent()
                guard presentation() == .foregroundActive else { throw CancellationError() }
                // Start counting before the request so network delay never extends a challenge.
                let requestedAt = now()
                let start = try await client.startAppleLogin()
                try checkCurrent()
                guard let expiresIn = start.expiresIn, expiresIn > 0 else { throw PhoneLogin.Failure.malformedReply }
                let deadline = requestedAt.advanced(by: .seconds(expiresIn))
                let promptTime = now().duration(to: deadline)
                guard promptTime > .zero else { throw PhoneLogin.Failure.expired }
                guard let anchor, presentation() == .foregroundActive else { throw CancellationError() }
                let proof = try await prompt(anchor, start, promptTime)
                try checkCurrent()
                // Apple's sheet can resign the scene before returning a proof. Wait for
                // the scene to resume, but never let that extend the challenge.
                while presentation() == .foregroundInactive {
                    let remaining = now().duration(to: deadline)
                    guard remaining > .zero else { throw PhoneLogin.Failure.expired }
                    let waiter = SystemLoginSession<Void>()
                    self?.foregroundWait = waiter
                    try await waiter.run(timeout: remaining, start: {
                        if !ownsPresentation() { waiter.finish(.failure(CancellationError())) }
                        else if presentation() == .foregroundActive { waiter.finish(.success(())) }
                        return true
                    }, cancel: {})
                    try checkCurrent()
                    self?.foregroundWait = nil
                }
                guard presentation() == .foregroundActive else { throw CancellationError() }
                guard now() < deadline else { throw PhoneLogin.Failure.expired }
                let reply = try await client.completeAppleLogin(start, proof: proof)
                try checkCurrent()
                outcome = try reply.ordinaryAccountID() == baseline.account ? .matched : .different
            } catch is CancellationError {
                outcome = .idle
            } catch {
                outcome = .failed
            }
            guard let self, self.attempt == attempt else { return }
            let canShow = !Task.isCancelled && ownsPresentation() && isCurrent(attempt, baseline)
            self.attempt = nil
            foregroundWait = nil
            pendingCheck = nil
            state = canShow ? outcome : .idle
        }
        state = .checking
    }

    func sceneDidBecomeActive() {
        foregroundWait?.finish(.success(()))
    }

    func clear() {
        attempt = nil
        foregroundWait = nil
        pendingCheck?.cancel()
        pendingCheck = nil
        state = .idle
    }

    private func isCurrent(_ attempt: UUID, _ baseline: Baseline) -> Bool {
        self.attempt == attempt && Self.installedAccount(client) == baseline.account
            && (try? client.deletionGate.check(baseline.deletionGeneration)) != nil
    }

    private static func installedAccount(_ client: AccountClient) -> String? {
        let pin = client.pinnedAccountID()
        guard CrockfordULID.isCanonical(pin), client.deletionGate.allowsCredential(accountID: pin),
              let bearer = client.installedDeviceBearer(), hasCompleteDeviceBearerShape(bearer),
              AccountClient.accountULID(fromDeviceToken: bearer) == pin
        else { return nil }
        return pin
    }

    // The local check only rejects incomplete records; the bearer is not authenticated here.
    private static func hasCompleteDeviceBearerShape(_ bearer: String) -> Bool {
        let parts = bearer.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 2 && parts.allSatisfy { part in
            let bytes = part.utf8
            return !bytes.isEmpty && bytes.count % 4 != 1 && bytes.allSatisfy {
                (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95
            }
        }
    }
}
