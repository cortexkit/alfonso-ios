import Foundation

/// What an opened silent push asks the app to do.
///
/// The silent-push handler is a UIKit callback no unit test can call, and it
/// removes notifications from a notification centre a test cannot fill. This
/// is the decision it makes, kept pure so the real payloads the host sends can
/// be driven through it; the handler only performs the result.
enum SilentPushRoute: Equatable {
    /// An ask changed: the live-update pipeline refetches it.
    case liveEvent(LiveEvent)
    /// A record no longer needs an answer: its notifications are removed.
    case retraction(PushRetraction)
    /// A new consent request: opened as its card when the notification is
    /// tapped. Nothing is refetched on a background wake, because the card
    /// list is read by the screen that shows it.
    case consentAppeared(String)
    /// Nothing this build knows how to act on.
    case notActionable

    /// Decides from decrypted plaintext. Live events are checked first because
    /// the kinds are mutually exclusive and a live event is not a withdrawal.
    init(plaintext: Data) {
        if let event = LiveEvent.fromSealedPlaintext(plaintext) {
            self = .liveEvent(event)
        } else if let retraction = PushPayloadReader.retraction(inPlaintext: plaintext) {
            self = .retraction(retraction)
        } else if case let .elicitation(id)? = PushPayloadReader.subject(inPlaintext: plaintext),
                  Self.kind(plaintext) == PushPayloadKeys.kindElicitation {
            self = .consentAppeared(id)
        } else {
            self = .notActionable
        }
    }

    private static func kind(_ plaintext: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: plaintext) else { return nil }
        return (object as? [String: Any])?[PushPayloadKeys.kind] as? String
    }
}
