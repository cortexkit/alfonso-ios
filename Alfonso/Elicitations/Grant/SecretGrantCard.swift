import Foundation
import Observation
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

    var coverageLine: String { SecretUseCard.coverageLine(workers: workers == true) }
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

    var secretUseDetails: [SecretScopeDetail] {
        switch subject.destination {
        case let .key(rules, location):
            if rules.count == 1, let rule = rules.first, rule.port == nil, !rule.host.hasPrefix("*.") {
                return SecretPresentation.useDetails(
                    .apiKey(host: rule.host, pathPrefix: rule.pathPrefix.isEmpty ? nil : rule.pathPrefix, location: location),
                    forApproval: true)
            }
            // Each place as the library spells it, because its port is part of what is signed.
            let places = rules.map {
                SecretScopeDetail.destination($0.text, explanation: SecretHostRule(host: $0.host).wildcardExplanation)
            }
            let signsIn = SecretScopeDetail.location(SecretPresentation.locationLine(location))
            return SecretPresentation.basicUser(location) == nil ? places + [signsIn] : [signsIn] + places
        case let .login(origins):
            if origins.count == 1, let origin = origins.first { return SecretPresentation.useDetails(.siteLogin(origin: origin)) }
            return SecretPresentation.useDetails(.extended(.siteLogin(origins: origins)), forApproval: true)
        case .sudo, nil: return []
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

    var secretsExplanation: String {
        let logins = rows.filter { if case .login? = $0.subject.destination { true } else { false } }.count
        return SecretUseCard.explanation(logins: logins, signingIn: rows.filter(\.signsIn).count, others: rows.count - logins)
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

/// What the person has chosen on the page of such a card. Each function takes the choices that can be signed now, so one
/// that has run out is never the current one.
@MainActor @Observable
final class SecretGrantCardModel {
    private var length: SecretModule.Duration?
    private var withWorkers = false
    /// The choice whose second step is showing.
    private var confirming: String?

    /// Narrowest first.
    func lengths(_ choices: [SignedCard.Choice]) -> [SecretModule.Duration] {
        Set(choices.compactMap(\.length)).sorted { ($0.safetyRank ?? .max) < ($1.safetyRank ?? .max) }
    }

    /// What Allow signs: the length that was chosen, or else the shortest, and with workers only if the person says so.
    func current(_ choices: [SignedCard.Choice]) -> SignedCard.Choice? {
        let lengths = lengths(choices)
        let current = length.flatMap { lengths.contains($0) ? $0 : nil } ?? lengths.first
        let same = choices.filter { $0.length == current }
        return same.first { $0.workers == withWorkers } ?? same.first
    }

    /// Whether the current length comes with and without workers. Nil if there's nothing to switch.
    func workersSwitch(_ choices: [SignedCard.Choice]) -> Bool? {
        guard let current = current(choices), Set(choices.filter { $0.length == current.length }.map(\.workers)).count > 1
        else { return nil }
        return current.workers
    }

    func choose(_ length: SecretModule.Duration) {
        guard self.length != length else { return }
        self.length = length
        confirming = nil
    }

    func setWorkers(_ on: Bool) {
        guard withWorkers != on else { return }
        withWorkers = on
        confirming = nil
    }

    func isConfirming(_ choice: SignedCard.Choice) -> Bool { confirming == choice.id }

    /// Whether this tap on Allow goes on to the owner's check. What reaches further than the request asks for a second step.
    func allows(_ choice: SignedCard.Choice) -> Bool {
        guard choice.reachesFar, !isConfirming(choice) else { confirming = nil; return true }
        confirming = choice.id
        return false
    }

    func cancelConfirmation() { confirming = nil }
}
