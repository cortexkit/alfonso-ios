import Foundation
import SignedKit

// A Fonso asks for a saved secret, and the vault offers permissions of different lengths for it. To the person it's the
// same question as a `secret_use` card, so it has the same words. All of them are about what is signed.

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

extension PermissionCard {
    var secretsHeading: String {
        guard rows.count == 1, case let .login(origins)? = rows[0].subject.destination else {
            return SecretUseCard.heading(itemCount: rows.count)
        }
        return SecretUseCard.signInHeading(name: rows[0].subject.name.id, origins: origins)
    }

    /// The Fonso that all rows are for. The name is this phone's own, as on a `secret_use` card.
    func secretAgent(_ lookup: (String) -> AgentCreatureDirectory.Entry?) -> SecretUseAgent {
        SecretUseCard.agent(agentID: rows.first?.holder.id, lookup: lookup)
    }

    func secretAsker(_ lookup: (String) -> AgentCreatureDirectory.Entry?) -> AskAsker {
        let agent = secretAgent(lookup)
        guard case .known = agent.identity else { return AskAsker(title: String(localized: .Elicitations.whoAFonsoAsks), creature: nil, tint: .neutral) }
        return AskAsker(title: String(localized: .Elicitations.whoAsks(name: agent.title)), creature: agent.creature, tint: agent.tint)
    }
}
