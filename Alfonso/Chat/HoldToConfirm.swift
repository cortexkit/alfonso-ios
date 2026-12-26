import UIKit

/// The deliberate hold used for actions that cannot be taken back. SwiftUI
/// and UIKit own their gestures, but share the duration, movement and feedback.
enum HoldToConfirm {
    /// A second and a half, matching the desktop: three seconds felt slow to
    /// hold, and half that is still deliberate enough to avoid an accidental
    /// press.
    static let duration: TimeInterval = 1.5
    /// Stop ends a run, which can be asked for again. Its hold matches the
    /// desktop's Stop, and today it equals `duration`.
    static let stopDuration: TimeInterval = 1.5
    static let allowedMovement: CGFloat = 40
}
