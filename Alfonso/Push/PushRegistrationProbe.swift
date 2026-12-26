import Foundation
import SubcFed
import UserNotifications
#if canImport(UIKit)
import UIKit
#endif

/// Checks whether this build can obtain an APNs device token.
///
/// A diagnostic rather than the feature: it establishes that the entitlement,
/// the enabled capability and the signing profile agree, and that Apple issues a
/// token to this install. None of that is observable from the project file, and
/// each layer fails silently — a build signed without the entitlement registers
/// for nothing and reports no error, and a build carrying the wrong environment
/// registers successfully and receives nothing.
///
/// Deliberately NOT run at launch. Asking for notification permission before any
/// notification can arrive spends the one prompt iOS gives on a feature that
/// cannot yet deliver, and a refusal is not cheap to undo — it sends the user to
/// Settings.
@MainActor
@Observable
final class PushRegistrationReport {
    /// The newest outcome, or nil before the probe has been run.
    ///
    /// Shared between the screen that starts the probe and the app delegate that
    /// receives the result, because the token arrives on a callback rather than
    /// as a return value — there is no continuation to resume.
    var outcome: PushRegistrationProbe.Outcome?

    /// The full device token, for addressing a push to this install.
    ///
    /// Held separately from the outcome's summary, which reports only a prefix:
    /// a summary is read at a glance and should not put a routing address on
    /// screen, but sending the first push to a device requires the whole thing
    /// and there is no other way to obtain it.
    ///
    /// Not a secret — it identifies where a notification goes, and possessing it
    /// grants nothing without the sending key — but it is still an identifier for
    /// one install, so it is shown only on deliberate request.
    var deviceTokenHex: String?
    /// What happened the last time this device published its delivery route.
    ///
    /// Recorded rather than surfaced as an alert: a failed publish is invisible
    /// to a person until a notification does not arrive, and nothing they could
    /// do about it differs from what they would do about silence. This is what
    /// tells a diagnostician whether the account plane knows where to reach this
    /// device at all.
    var routeOutcome: String?

    /// Taps can arrive before the root view exists. Queue each tapped
    /// notification's target with the computer it was verified to come from,
    /// even if several taps arrive before the view wakes up.
    private(set) var pendingTaps: [NotificationTapRouting] = []

    func enqueueTap(_ tap: NotificationTapRouting) {
        guard tap.claim != .nothing else { return }
        pendingTaps.append(tap)
    }

    func takeTaps() -> [NotificationTapRouting] {
        let taps = pendingTaps
        pendingTaps.removeAll(keepingCapacity: true)
        return taps
    }

    static let shared = PushRegistrationReport()
}

enum PushRegistrationProbe {

    /// What the probe established, in the order the chain fails.
    enum Outcome: Equatable {
        /// The user has not been asked yet.
        case notDetermined
        /// The user refused. The chain below this is untestable, and this is a
        /// decision rather than a fault.
        case denied
        /// Permission held, and Apple issued a token. The token is reported by
        /// length and prefix only: it is a routing address for this install, and
        /// a diagnostic screen is not a place to put one in full.
        case registered(tokenPrefix: String, byteCount: Int)
        /// Permission held and registration failed. Carries the system's reason,
        /// which distinguishes a missing entitlement from an unreachable APNs.
        case failed(String)

        var summary: String {
            switch self {
            case .notDetermined: "not asked yet"
            case .denied: "notifications refused for this app"
            case let .registered(prefix, count):
                "registered — token \(count) bytes, starts \(prefix)"
            case let .failed(reason): "registration failed: \(reason)"
            }
        }

        /// Whether the chain is proven end to end. False for every other case
        /// including `denied`, because a refusal leaves the entitlement
        /// untested rather than testing it successfully.
        var isProven: Bool {
            if case .registered = self { return true }
            return false
        }
    }

    /// Formats a token for display without reproducing it.
    ///
    /// Separate from the registration call so it is testable: the call needs a
    /// device and a user, and this needs neither.
    static func describe(token: Data) -> Outcome {
        let prefix = token.prefix(4).map { String(format: "%02x", $0) }.joined()
        return .registered(tokenPrefix: prefix, byteCount: token.count)
    }

    /// Asks for permission if needed, registers, and reports what happened.
    ///
    /// Returns as soon as the outcome is decided WITHOUT waiting for the token,
    /// because the token arrives on an app-delegate callback rather than as a
    /// return value; `receive(token:)` completes the report when it lands. A
    /// caller that waited here would hang on a device where APNs never answers,
    /// which is one of the states this exists to reveal.
    @MainActor
    static func run() async -> Outcome {
        let center = UNUserNotificationCenter.current()
        let existing = await center.notificationSettings().authorizationStatus
        let request: Result<Bool, Error>
        do {
            request = .success(try await center.requestAuthorization(options: [.alert, .sound]))
        } catch {
            request = .failure(error)
        }

        if let decided = outcome(forRequest: request, existing: existing) { return decided }

        #if canImport(UIKit)
        UIApplication.shared.registerForRemoteNotifications()
        return .notDetermined
        #else
        return .failed("remote notifications are unavailable on this platform")
        #endif
    }

    /// Maps an authorization result to an outcome, before registration is
    /// attempted.
    ///
    /// A granted authorization is NOT an outcome on its own — it means the chain
    /// can now be tested, not that it worked. Returning nil says "keep going"
    /// rather than reporting a success the registration has not earned.
    ///
    /// A request that FAILED is not a refusal. Reporting one as the other tells a
    /// reader that notifications are refused for this app when nobody was ever
    /// asked — on the screen they opened to find out why notifications do not
    /// arrive, and it sends them to Settings to re-enable something nobody turned
    /// off. The system's reason is carried instead, since it is the only thing
    /// that distinguishes the causes.
    static func outcome(
        forRequest request: Result<Bool, Error>,
        existing: UNAuthorizationStatus
    ) -> Outcome? {
        if existing == .denied { return .denied }
        switch request {
        case let .failure(error):
            return .failed("could not ask for permission: \(error.localizedDescription)")
        case let .success(granted):
            return granted ? nil : .denied
        }
    }
}
