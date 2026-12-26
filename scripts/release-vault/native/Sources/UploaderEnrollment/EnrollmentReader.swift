import Foundation

/// The vault token of an approved enrollment. Its description is redacted, so
/// printing or logging the value never shows the token.
public struct EnrollmentToken: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible {
    public let value: String

    public var description: String { "EnrollmentToken(<redacted>)" }
    public var debugDescription: String { description }
}

/// Reads the stored enrollment without ever changing it.
///
/// Each read holds the lock only while it loads the state, so a caller that
/// goes on to talk to the vault does not block the next one.
public struct EnrollmentReader: Sendable {
    private let store: any EnrollmentStateStore
    private let lock: any EnrollmentLock

    public init(store: any EnrollmentStateStore, lock: any EnrollmentLock) {
        self.store = store
        self.lock = lock
    }

    /// The production wiring. Several uploads read the state at the same
    /// moment, so a busy lock is waited for instead of failing the upload.
    public static func live() -> EnrollmentReader {
        EnrollmentReader(store: KeychainEnrollmentStore(), lock: FileEnrollmentLock(waitUpTo: .seconds(5)))
    }

    /// The stored state and its public request ID.
    public func status() -> EnrollmentResult {
        switch read() {
        case .failure(let refusal): refusal.result
        case .success(let state): Self.result(for: state)
        }
    }

    /// The vault token of an approved enrollment, or the status that explains
    /// why there is none.
    public func approvedToken() -> Result<EnrollmentToken, EnrollmentRefusal> {
        read().flatMap { state in
            if case .approved(_, let token, _)? = state { return .success(EnrollmentToken(value: token)) }
            return .failure(EnrollmentRefusal(result: Self.result(for: state)))
        }
    }

    private func read() -> Result<EnrollmentState?, EnrollmentRefusal> {
        do {
            let handle = try lock.acquire()
            defer { handle.release() }
            return .success(try store.load().map(EnrollmentState.decode))
        } catch EnrollmentStoreError.missingEntitlement {
            return .failure(EnrollmentRefusal(result: EnrollmentResult(.keychainEntitlementMissing)))
        } catch EnrollmentStoreError.locked {
            return .failure(EnrollmentRefusal(result: EnrollmentResult(.keychainLocked)))
        } catch {
            return .failure(EnrollmentRefusal(result: EnrollmentResult(.failed)))
        }
    }

    private static func result(for state: EnrollmentState?) -> EnrollmentResult {
        switch state {
        case nil: EnrollmentResult(.missing)
        case .prepared?: EnrollmentResult(.prepared)
        case .pending(_, let requestID)?: EnrollmentResult(.pending, requestID: requestID)
        // The stored state cannot tell a poll that was interrupted from one
        // whose reply was lost; neither may be repeated.
        case .collecting(let requestID)?: EnrollmentResult(.recoveryRequired, requestID: requestID)
        case .denied(let requestID)?: EnrollmentResult(.denied, requestID: requestID)
        case .approved(let requestID, _, _)?: EnrollmentResult(.approved, requestID: requestID)
        }
    }
}

/// Why the stored enrollment cannot be used.
public struct EnrollmentRefusal: Error, Sendable, Equatable {
    public let result: EnrollmentResult
}
