import Foundation
import SubcFed
import Testing
import UIKit
@testable import Alfonso

struct OperatorAuthorizationTests {
    @Test func canonicalParamsIgnoreObjectInsertionOrderButBindArrayOrder() async throws {
        let gate = OperatorAuthorizationGate(notifications: NotificationCenter())
        let scope = OperatorAuthorizationScope()
        defer { scope.invalidate() }
        let first = try request(params: ["b": ["z": 2, "a": 1], "a": [1, 2]])
        let same = try request(params: ["a": [1, 2], "b": ["a": 1, "z": 2]])
        let different = try request(params: ["a": [2, 1], "b": ["a": 1, "z": 2]])
        let token = try await gate.authorize(
            request: first, action: .changePermissions, scope: scope, authenticator: AcceptOperatorAuthentication())
        #expect(first == same)
        #expect(first != different)
        #expect(throws: OperatorAuthorizationError.mismatch) { try token.consume(for: different) }
        try token.consume(for: same)
        try token.checkDispatch()
        #expect(throws: OperatorAuthorizationError.alreadyUsed) { try token.consume(for: first) }
    }

    @Test func exactlyTenMonotonicSecondsExpiresTheAuthorization() async throws {
        let clock = OperatorTestClock()
        let gate = OperatorAuthorizationGate(notifications: NotificationCenter(), now: { clock.now })
        let scope = OperatorAuthorizationScope()
        defer { scope.invalidate() }
        let snapshot = try request()
        let token = try await gate.authorize(
            request: snapshot, action: .manageComputer, scope: scope, authenticator: AcceptOperatorAuthentication())
        clock.advance(.seconds(10))
        #expect(throws: OperatorAuthorizationError.expired) { try token.consume(for: snapshot) }
    }

    /// The check SubcFed runs just before writing a marked request's frame
    /// passes only a consumed, live approval: a request still queued when its
    /// ten seconds end, or when the app backgrounds or locks, is never written.
    @Test func theLastCheckBeforeTheWriteNeedsAConsumedLiveApproval() async throws {
        let clock = OperatorTestClock()
        let notifications = NotificationCenter()
        let gate = OperatorAuthorizationGate(notifications: notifications, now: { clock.now })
        let scope = OperatorAuthorizationScope()
        defer { scope.invalidate() }
        let snapshot = try request()
        let token = try await gate.authorize(
            request: snapshot, action: .manageComputer, scope: scope, authenticator: AcceptOperatorAuthentication())
        #expect(!token.allowsWrite(), "an approval nobody consumed must not let a frame out")
        try token.consume(for: snapshot)
        #expect(token.allowsWrite())
        clock.advance(.seconds(10))
        #expect(!token.allowsWrite())
        #expect(token.refusal == .expired)

        let other = try await gate.authorize(
            request: snapshot, action: .manageComputer, scope: scope, authenticator: AcceptOperatorAuthentication())
        try other.consume(for: snapshot)
        notifications.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        #expect(!other.allowsWrite())
        #expect(other.refusal == .invalidated)
        notifications.post(name: UIApplication.didBecomeActiveNotification, object: nil)
    }

    @Test func backgroundLockPresentationCancellationAndDisconnectInvalidate() async throws {
        let notifications = NotificationCenter()
        let gate = OperatorAuthorizationGate(notifications: notifications)
        let snapshot = try request()
        for event in [UIApplication.didEnterBackgroundNotification,
                      UIApplication.protectedDataWillBecomeUnavailableNotification] {
            let scope = OperatorAuthorizationScope()
            defer { scope.invalidate() }
            let token = try await gate.authorize(
                request: snapshot, action: .manageComputer, scope: scope, authenticator: AcceptOperatorAuthentication())
            notifications.post(name: event, object: nil)
            #expect(throws: OperatorAuthorizationError.invalidated) { try token.consume(for: snapshot) }
            notifications.post(name: UIApplication.didBecomeActiveNotification, object: nil)
            notifications.post(name: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil)
        }
        let scope = OperatorAuthorizationScope()
        defer { scope.invalidate() }
        let token = try await gate.authorize(
            request: snapshot, action: .manageComputer, scope: scope, authenticator: AcceptOperatorAuthentication())
        scope.invalidate()
        #expect(throws: OperatorAuthorizationError.invalidated) { try token.consume(for: snapshot) }
        let nextScope = OperatorAuthorizationScope()
        defer { nextScope.invalidate() }
        let cancelled = try await gate.authorize(
            request: snapshot, action: .manageComputer, scope: nextScope, authenticator: AcceptOperatorAuthentication())
        cancelled.cancel()
        #expect(throws: OperatorAuthorizationError.invalidated) { try cancelled.consume(for: snapshot) }
        let disconnected = try await gate.authorize(
            request: snapshot, action: .manageComputer, scope: nextScope, authenticator: AcceptOperatorAuthentication())
        gate.disconnect(computerKey: snapshot.computerKey)
        #expect(throws: OperatorAuthorizationError.invalidated) { try disconnected.consume(for: snapshot) }
    }

    @Test func lifecycleChangeDuringAuthenticationCannotMintAndFailedAuthenticationCannotMint() async throws {
        let notifications = NotificationCenter()
        let gate = OperatorAuthorizationGate(notifications: notifications)
        let scope = OperatorAuthorizationScope()
        defer { scope.invalidate() }
        await #expect(throws: OperatorAuthorizationError.invalidated) {
            try await gate.authorize(
                request: request(), action: .changeConfiguration, scope: scope,
                authenticator: AuthenticationCallback {
                    notifications.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
                    notifications.post(name: UIApplication.didBecomeActiveNotification, object: nil)
                })
        }
        await #expect(throws: OperatorAuthorizationError.authenticationFailed) {
            try await gate.authorize(
                request: request(), action: .changeConfiguration, scope: scope,
                authenticator: AuthenticationCallback { throw OperatorAuthorizationError.authenticationFailed })
        }
    }

    private func request(params: [String: Any] = [:]) throws -> OperatorRequest {
        try OperatorRequest(
            computerKey: Data(repeating: 1, count: 32), module: "test-module", method: "test.confirm",
            params: FedJSONObject.snapshot(params), stateRevision: "revision-1")
    }
}

struct AcceptOperatorAuthentication: OperatorAuthenticating {
    func authenticate(action: OperatorAction) async throws {}
}

private struct AuthenticationCallback: OperatorAuthenticating {
    let body: @Sendable () throws -> Void
    init(_ body: @escaping @Sendable () throws -> Void) { self.body = body }
    func authenticate(action: OperatorAction) async throws { try body() }
}

final class OperatorTestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var instant = ContinuousClock().now
    var now: ContinuousClock.Instant { lock.withLock { instant } }
    func advance(_ duration: Duration) { lock.withLock { instant = instant.advanced(by: duration) } }
}
