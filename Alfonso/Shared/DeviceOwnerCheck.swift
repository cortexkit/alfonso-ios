import Foundation
import LocalAuthentication
import Synchronization

enum DeviceOwnerCheck: CaseIterable, Sendable {
    case faceID
    case touchID
    case passcode

    private static let shared = Cache(makeContext: { LAContext() })
    #if DEBUG
    @TaskLocal static var testCache: Cache?
    #endif

    private static var cache: Cache {
        #if DEBUG
        if let testCache { return testCache }
        #endif
        return shared
    }

    static func current() -> Self { cache.current() }

    /// Without a passcode nobody can verify it's them, and the phone has no key that asks for it.
    static func passcodeIsSet() -> Bool {
        var problem: NSError?
        return LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: &problem)
            || problem?.code != LAError.Code.passcodeNotSet.rawValue
    }

    /// Cache the wording only. Authentication still creates and evaluates
    /// its own context when the person confirms an action.
    @discardableResult static func refresh() -> Task<Void, Never>? { cache.refresh() }

    static func current(context: LAContext) -> Self {
        guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil) else {
            return .passcode
        }
        switch context.biometryType {
        case .faceID: return .faceID
        case .touchID: return .touchID
        default: return .passcode
        }
    }

    final class Cache: Sendable {
        private struct State {
            var check: DeviceOwnerCheck?
            var refreshing = false
            var refreshAgain = false
        }

        private let state = Mutex(State())
        private let makeContext: @Sendable () -> LAContext

        init(makeContext: @escaping @Sendable () -> LAContext) {
            self.makeContext = makeContext
        }

        func current() -> DeviceOwnerCheck {
            state.withLock { state in
                if let check = state.check { return check }
                let check = detect()
                state.check = check
                return check
            }
        }

        func refresh() -> Task<Void, Never>? {
            let shouldRefresh = state.withLock { state in
                if state.refreshing {
                    // An activation can arrive while the launch probe is
                    // pending. Recheck after it rather than keeping launch wording.
                    state.refreshAgain = true
                    return false
                }
                state.refreshing = true
                return true
            }
            guard shouldRefresh else { return nil }
            return Task.detached(priority: .userInitiated) { [self] in
                // Do not hold the cache lock while LocalAuthentication talks
                // to the system. A reader can use the last known wording.
                var again: Bool
                repeat {
                    let check = detect()
                    again = state.withLock {
                        $0.check = check
                        let queued = $0.refreshAgain
                        $0.refreshAgain = false
                        $0.refreshing = queued
                        return queued
                    }
                } while again
            }
        }

        private func detect() -> DeviceOwnerCheck {
            DeviceOwnerCheck.current(context: makeContext())
        }
    }

    var name: String {
        switch self {
        case .faceID: "Face ID"
        case .touchID: "Touch ID"
        case .passcode: "your passcode"
        }
    }

    var symbol: String {
        switch self {
        case .faceID: "faceid"
        case .touchID: "touchid"
        case .passcode: "lock"
        }
    }

}

/// The step has one name regardless of how the phone verifies the person.
enum VerificationWords {
    static let title = String(localized: .Shared.checkTitle)
    static let approve = String(localized: .Shared.offerChecks)
    static let save = String(localized: .Shared.makeupSaveCheck)
    static let delete = String(localized: .Shared.checkToDelete)
    static let waiting = String(localized: .Shared.approvalVerifying)
    static let phoneAsks = String(localized: .Shared.checkPhoneAsks)
    static let incomplete = String(localized: .Shared.verifyIncomplete)

    static func after(_ action: String) -> String { String(localized: .Shared.checkAfterAction(action: action)) }
}
