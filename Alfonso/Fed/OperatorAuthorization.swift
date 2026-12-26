import CryptoKit
import Foundation
import LocalAuthentication
import SubcFed
import UIKit

/// App-owned vocabulary, never a reason supplied by a catalog, card or agent.
enum OperatorAction: Sendable {
    case changePermissions
    case changeConfiguration
    case manageComputer
    case approveConsent
    case saveCatalogKey

    var authenticationReason: String {
        switch self {
        case .changePermissions: "Authorize this permission change in Alfonso."
        case .changeConfiguration: "Authorize this configuration change in Alfonso."
        case .manageComputer: "Authorize this computer management action in Alfonso."
        case .approveConsent: "Approve the request shown in Alfonso"
        case .saveCatalogKey: "Confirm that you want to save this key to the computer’s vault."
        }
    }
}

protocol OperatorAuthenticating: Sendable {
    func authenticate(action: OperatorAction) async throws
}

struct DeviceOwnerOperatorAuthenticator: OperatorAuthenticating {
    // LAContext supports invalidation while evaluation is pending. The wrapper
    // lets task cancellation reach that same context without sharing it with
    // another action.
    private final class Evaluation: @unchecked Sendable {
        let context = LAContext()
    }

    func authenticate(action: OperatorAction) async throws {
        let evaluation = Evaluation()
        evaluation.context.touchIDAuthenticationAllowableReuseDuration = 0
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            guard try await evaluation.context.evaluatePolicy(
                .deviceOwnerAuthentication, localizedReason: action.authenticationReason)
            else { throw OperatorAuthorizationError.authenticationFailed }
            try Task.checkCancellation()
        } onCancel: {
            evaluation.context.invalidate()
        }
    }
}

enum OperatorAuthorizationError: Error, Equatable {
    case required, mismatch, expired, alreadyUsed, invalidated, authenticationFailed
}

/// The exact immutable request the UI showed. Params use the SDK's strict,
/// recursively sorted JSON writer, including the identity fields sent on wire.
struct OperatorRequest: Sendable, Equatable {
    let computerKey: Data
    let module: String
    let method: String
    let paramsDigest: Data
    let stateRevision: String?

    init(computerKey: Data, module: String, method: String, params: FedJSONObject, stateRevision: String?) throws {
        self.computerKey = computerKey
        self.module = module
        self.method = method
        paramsDigest = Data(SHA256.hash(data: try params.jsonData()))
        self.stateRevision = stateRevision
    }
}

/// A screen owns a scope only while its displayed action is current. Invalidate
/// it on disappearance, focus/presentation changes or a relevant policy change;
/// create a new scope for the newly displayed snapshot. Also cancels an
/// authentication still in progress, so its eventual result cannot mint a token.
final class OperatorAuthorizationScope: @unchecked Sendable {
    private let lock = NSLock()
    private var invalidated = false
    private var authorizations: [OperatorAuthorization] = []

    func invalidate() {
        lock.withLock {
            invalidated = true
            authorizations.forEach { $0.cancel() }
            authorizations.removeAll()
        }
    }

    fileprivate func insert(_ authorization: OperatorAuthorization) throws {
        try lock.withLock {
            guard !invalidated else { throw OperatorAuthorizationError.invalidated }
            authorizations.removeAll { !$0.isLive }
            authorizations.append(authorization)
        }
    }

    deinit { invalidate() }
}

/// Opaque and process-local: not serialized, attached to the request or usable
/// as a daemon approval. Its lock makes double dispatch fail before any await.
final class OperatorAuthorization: @unchecked Sendable {
    private let lock = NSLock()
    private let request: OperatorRequest
    private let expires: ContinuousClock.Instant
    private let now: @Sendable () -> ContinuousClock.Instant
    private var used = false
    private var invalidated = false
    private var consumedAt: ContinuousClock.Instant?

    fileprivate init(request: OperatorRequest, now: @escaping @Sendable () -> ContinuousClock.Instant) {
        self.request = request
        self.now = now
        expires = now().advanced(by: .seconds(10))
    }

    func cancel() { lock.withLock { invalidated = true } }

    fileprivate var computerKey: Data { request.computerKey }
    fileprivate var isLive: Bool { lock.withLock { !invalidated && now() < expires } }

    /// Reserves the one request synchronously at entry to the send path. The
    /// second check at dispatch catches expiry or lifecycle changes during dial.
    func consume(for request: OperatorRequest) throws {
        try lock.withLock {
            guard !used else { throw OperatorAuthorizationError.alreadyUsed }
            guard !invalidated else { throw OperatorAuthorizationError.invalidated }
            guard now() < expires else { throw OperatorAuthorizationError.expired }
            guard self.request == request else { throw OperatorAuthorizationError.mismatch }
            used = true
            consumedAt = now()
        }
    }

    func checkDispatch() throws {
        try lock.withLock {
            guard !invalidated else { throw OperatorAuthorizationError.invalidated }
            guard now() < expires else { throw OperatorAuthorizationError.expired }
            guard used else { throw OperatorAuthorizationError.required }
        }
    }

    /// The last check, which SubcFed runs synchronously just before it writes
    /// the request's frame (`preSendCheck`). An approved request still waiting
    /// in SubcFed's admission queue when its ten seconds run out, or when the
    /// app goes to the background or locks, is never written: SubcFed settles
    /// it as not sent. It takes the lock and reads the clock, and never waits.
    func allowsWrite() -> Bool {
        lock.withLock { used && !invalidated && now() < expires }
    }

    /// Why `allowsWrite()` refused, for the error the caller sees.
    var refusal: OperatorAuthorizationError {
        lock.withLock { invalidated ? .invalidated : now() < expires ? .required : .expired }
    }

    var callDeadline: ContinuousClock.Instant? {
        lock.withLock { consumedAt?.advanced(by: .seconds(30)) }
    }
}

/// Locks protect both lifecycle invalidation and a pending authentication's
/// generation. Notification callbacks are synchronous: no task can dispatch
/// between receiving a lock/background event and dropping the authorization.
final class OperatorAuthorizationGate: @unchecked Sendable {
    static let shared = OperatorAuthorizationGate()
    private let lock = NSLock()
    private let now: @Sendable () -> ContinuousClock.Instant
    private let notifications: NotificationCenter
    private let sleepUntil: @Sendable (ContinuousClock.Instant) async throws -> Void
    private var observers: [NSObjectProtocol] = []
    private var generation: UInt64 = 0
    private var computerGenerations: [Data: UInt64] = [:]
    private var authorizations: [OperatorAuthorization] = []
    private var backgrounded = false
    private var locked = false

    init(
        notifications: NotificationCenter = .default,
        now: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock().now },
        sleepUntil: @escaping @Sendable (ContinuousClock.Instant) async throws -> Void = {
            try await ContinuousClock().sleep(until: $0)
        }
    ) {
        self.notifications = notifications
        self.now = now
        self.sleepUntil = sleepUntil
        observers = [
            notifications.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: nil) {
                [weak self] _ in self?.invalidate(backgrounded: true)
            },
            notifications.addObserver(forName: UIApplication.protectedDataWillBecomeUnavailableNotification, object: nil, queue: nil) {
                [weak self] _ in self?.invalidate(locked: true)
            },
            notifications.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: nil) {
                [weak self] _ in self?.setAvailable(backgrounded: false)
            },
            notifications.addObserver(forName: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil, queue: nil) {
                [weak self] _ in self?.setAvailable(locked: false)
            },
        ]
    }

    func authorize(
        request: OperatorRequest, action: OperatorAction, scope: OperatorAuthorizationScope,
        authenticator: any OperatorAuthenticating
    ) async throws -> OperatorAuthorization {
        let before = lock.withLock { (generation, computerGenerations[request.computerKey, default: 0]) }
        try Task.checkCancellation()
        try await authenticator.authenticate(action: action)
        try Task.checkCancellation()
        return try lock.withLock {
            guard !backgrounded, !locked, generation == before.0,
                  computerGenerations[request.computerKey, default: 0] == before.1
            else { throw OperatorAuthorizationError.invalidated }
            let authorization = OperatorAuthorization(request: request, now: now)
            try scope.insert(authorization)
            authorizations.removeAll { !$0.isLive }
            authorizations.append(authorization)
            return authorization
        }
    }

    func disconnect(computerKey: Data) {
        lock.withLock {
            computerGenerations[computerKey, default: 0] &+= 1
            authorizations.filter { $0.computerKey == computerKey }.forEach { $0.cancel() }
            authorizations.removeAll { !$0.isLive }
        }
    }

    func performAuthorizedCall(
        authorization: OperatorAuthorization,
        operation: @escaping @Sendable () async throws -> Data
    ) async throws -> Data {
        guard let deadline = authorization.callDeadline else { throw OperatorAuthorizationError.required }
        return try await OperatorCallDeadline.run(until: deadline, now: now, sleepUntil: sleepUntil, operation: operation)
    }

    private func invalidate(backgrounded: Bool? = nil, locked: Bool? = nil) {
        lock.withLock {
            if let backgrounded { self.backgrounded = backgrounded }
            if let locked { self.locked = locked }
            generation &+= 1
            authorizations.forEach { $0.cancel() }
            authorizations.removeAll()
        }
    }

    private func setAvailable(backgrounded: Bool? = nil, locked: Bool? = nil) {
        lock.withLock {
            if let backgrounded { self.backgrounded = backgrounded }
            if let locked { self.locked = locked }
        }
    }

    deinit { observers.forEach { notifications.removeObserver($0) } }
}
