import Foundation
import SignedKit

// The signed choices and rows that the Swift permission-card reader can carry.

extension SignedCard.Choice {
    /// Its length in the vault's words. Nil for one that the page has no chip for.
    var length: SecretModule.Duration? {
        switch lasts {
        case .once: .once
        case .hour, .hourFromNow: .hour
        case .day: .session
        case .untilRevoked: .permanent
        case .until, .whileInstalled, nil: nil
        }
    }

    /// Whether the page has words for this choice: a chip for its length, and a line for whom it covers. Workers can only be
    /// covered by the choice that lasts until it's revoked.
    var hasSecretWords: Bool { length != nil && workers != nil && (workers == false || length == .permanent) }

}

extension SignedCard.Row {
    /// Whether the page can say who asks for which secret, and where that may be sent.
    var isSavedSecretOfAFonso: Bool {
        guard case .fonso = holder, subject.kind == .secret else { return false }
        return secretKind != nil
    }

    /// `sudo`'s password never comes on such a card.
    var secretKind: SecretModule.Kind? {
        switch subject.destination {
        case .key: .agentAPIKey
        case .login: .siteLogin
        case .sudo, nil: nil
        }
    }
}
