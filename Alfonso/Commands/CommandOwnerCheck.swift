import Foundation
import LocalAuthentication

/// The phone's own check of its owner before a command whose effects need it
/// (`CommandConfirmation.needsBiometric`): Face ID, or the passcode where
/// Face ID can't be used.
enum CommandOwnerCheck {
    /// Returns whether the owner confirmed. A new context each time, with no
    /// reuse of an earlier unlock, so every run asks again.
    static func confirm(reason: String) async -> Bool {
        let context = LAContext()
        context.touchIDAuthenticationAllowableReuseDuration = 0
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else { return false }
        return (try? await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)) ?? false
    }
}
