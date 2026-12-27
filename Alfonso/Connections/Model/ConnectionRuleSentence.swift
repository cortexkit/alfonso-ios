import Foundation

/// The sentence that says what a rule allows or forbids. Every form is a whole
/// sentence in the catalog, because languages don't agree on the order of its words.
struct ConnectionRuleSentence {
    /// Whom the rule is for, and whether it allows or forbids. The name is nil for a Fonso that has none.
    enum Who { case may(String?), mayNot(String?), anyFonso, noFonso }

    private enum Reach {
        case exact, domain, site

        init(_ target: ConnectionWire.Target) {
            self = switch (target.kind, target.scope) {
            case (.email, .domain): .domain
            case (.webHost, .domain): .site
            default: .exact
            }
        }
    }

    let who: Who

    func everyAction(on connection: String) -> LocalizedStringResource {
        switch who {
        case .may(let name): .Connections.connRuleAllMay(name: name, connection: connection)
        case .mayNot(let name): .Connections.connRuleAllMayNot(name: name, connection: connection)
        case .anyFonso: .Connections.connRuleAllAnyFonso(connection: connection)
        case .noFonso: .Connections.connRuleAllNoFonso(connection: connection)
        }
    }

    func everyActionExceptEmail(on connection: String) -> LocalizedStringResource {
        switch who {
        case .may(let name): .Connections.connRuleButMailMay(name: name, connection: connection)
        case .anyFonso: .Connections.connRuleButMailAnyFonso(connection: connection)
        // A rule that blocks every action blocks sending email, too.
        case .mayNot, .noFonso: everyAction(on: connection)
        }
    }

    func everyTime(_ action: String) -> LocalizedStringResource {
        switch who {
        case .may(let name): .Connections.connRuleEachTimeMay(name: name, action: action)
        case .mayNot(let name): .Connections.connRuleEachTimeMayNot(name: name, action: action)
        case .anyFonso: .Connections.connRuleEachTimeAnyFonso(action: action)
        case .noFonso: .Connections.connRuleEachTimeNoFonso(action: action)
        }
    }

    /// `does` is what the action does in the computer's own words, such as "send mail to".
    func does(_ does: String, to target: ConnectionWire.Target) -> LocalizedStringResource {
        switch (who, Reach(target)) {
        case (.may(let name), .exact): .Connections.connRuleDoesMay(name: name, does: does, target: target.value)
        case (.mayNot(let name), .exact): .Connections.connRuleDoesMayNot(name: name, does: does, target: target.value)
        case (.anyFonso, .exact): .Connections.connRuleDoesAnyFonso(does: does, target: target.value)
        case (.noFonso, .exact): .Connections.connRuleDoesNoFonso(does: does, target: target.value)
        case (.may(let name), .domain): .Connections.connRuleDoesDomainMay(name: name, does: does, domain: target.value)
        case (.mayNot(let name), .domain): .Connections.connRuleDoesDomainMayNot(name: name, does: does, domain: target.value)
        case (.anyFonso, .domain): .Connections.connRuleDoesDomainAnyFonso(does: does, domain: target.value)
        case (.noFonso, .domain): .Connections.connRuleDoesDomainNoFonso(does: does, domain: target.value)
        case (.may(let name), .site): .Connections.connRuleDoesSiteMay(name: name, does: does, site: target.value)
        case (.mayNot(let name), .site): .Connections.connRuleDoesSiteMayNot(name: name, does: does, site: target.value)
        case (.anyFonso, .site): .Connections.connRuleDoesSiteAnyFonso(does: does, site: target.value)
        case (.noFonso, .site): .Connections.connRuleDoesSiteNoFonso(does: does, site: target.value)
        }
    }

    func use(_ action: String, for target: ConnectionWire.Target) -> LocalizedStringResource {
        switch (who, Reach(target)) {
        case (.may(let name), .exact): .Connections.connRuleUseMay(name: name, action: action, target: target.value)
        case (.mayNot(let name), .exact): .Connections.connRuleUseMayNot(name: name, action: action, target: target.value)
        case (.anyFonso, .exact): .Connections.connRuleUseAnyFonso(action: action, target: target.value)
        case (.noFonso, .exact): .Connections.connRuleUseNoFonso(action: action, target: target.value)
        case (.may(let name), .domain): .Connections.connRuleUseDomainMay(name: name, action: action, domain: target.value)
        case (.mayNot(let name), .domain): .Connections.connRuleUseDomainMayNot(name: name, action: action, domain: target.value)
        case (.anyFonso, .domain): .Connections.connRuleUseDomainAnyFonso(action: action, domain: target.value)
        case (.noFonso, .domain): .Connections.connRuleUseDomainNoFonso(action: action, domain: target.value)
        case (.may(let name), .site): .Connections.connRuleUseSiteMay(name: name, action: action, site: target.value)
        case (.mayNot(let name), .site): .Connections.connRuleUseSiteMayNot(name: name, action: action, site: target.value)
        case (.anyFonso, .site): .Connections.connRuleUseSiteAnyFonso(action: action, site: target.value)
        case (.noFonso, .site): .Connections.connRuleUseSiteNoFonso(action: action, site: target.value)
        }
    }
}
