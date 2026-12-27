import Foundation
import SignedKit

// The words that a permission's page has for what SignedKit says.

extension PermissionCard {
    var rows: [SignedCard.Row] { says.flatMap(\.rows) }

    /// Several on one card all have the same one.
    var decision: SignedCard.Decision? { says.first?.decision }
    var keepsExisting: Bool { decision == .keepExisting }

    /// The question of the card. The computers draw the same one, from the same facts.
    var title: String {
        switch decision {
        case .install: String(localized: .Elicitations.permissionInstall)
        case .installAndUse: String(localized: .Elicitations.permissionInstallUse)
        case .keepExisting:
            String(localized: rows.allSatisfy { $0.subject.kind == .bot } ? .Elicitations.permissionKeepBots : .Elicitations.permissionKeep)
        case .use, nil: String(localized: .Elicitations.permissionUse)
        }
    }

    /// The card in one line, for a list of cards. Their question is often the
    /// same, so the line also says who asks for what, or how much there is to
    /// read. It uses the same rows and names as the opened card, never the
    /// served prompt, which nothing ties to what is signed.
    var attentionLine: String {
        let rows = rows
        guard rows.count == 1, let row = rows.first else { return String(localized: .Elicitations.permissionMany(question: title, count: rows.count)) }
        let names = [row.holder.shownName, row.subject.shownName, row.resource?.label].compactMap(\.self)
        return "\(title) \(names.joined(separator: " · "))"
    }
}

extension SignedCard.Row {
    var sets: [SignedCard.Ability] { abilities.filter(\.isSet) }
    var actions: [SignedCard.Ability] { abilities.filter { !$0.isSet } }

    /// The name of this row in the contract. The page shows it in Details. Its separators are escaped inside of an id.
    var key: String {
        func escaped(_ part: String, colon: Bool = false) -> String {
            var text = part.replacingOccurrences(of: "%", with: "%25").replacingOccurrences(of: "|", with: "%7C")
                .replacingOccurrences(of: "*", with: "%2A")
            if colon { text = text.replacingOccurrences(of: ":", with: "%3A") }
            return text
        }
        let holder = switch holder {
        case let .fonso(name, workers): (workers == true ? "agent+workers:" : "agent:") + escaped(name.id)
        case let .project(name): "project:" + escaped(name.id)
        case let .package(name): "package:" + escaped(name.id)
        case .computer: "computer"
        case let .automation(one):
            ["flow", one.computer?.machineID ?? "", escaped(one.flowID, colon: true), escaped(one.installID, colon: true),
             "\(one.version)", one.codeHash].joined(separator: ":")
        }
        let resource = resource.map { "\($0.kind.rawValue):\(escaped($0.key))" } ?? "*"
        return "\(holder)|\(subject.kind.rawValue):\(escaped(subject.name.id))|\(resource)"
    }
}

extension SignedCard.Named {
    /// A thing without a name is called by its id.
    var shown: String { name ?? id }
    /// The library says that the name isn't enough here. Without a name the id stands there already.
    var needsIDBesideName: Bool { name != nil && needsID }
}

extension SignedCard.Holder {
    /// Nil for a computer and for an automation, which is named by its signed id.
    var name: SignedCard.Named? {
        switch self {
        case let .fonso(name, _), let .project(name), let .package(name): name
        case .computer, .automation: nil
        }
    }

    var shownName: String {
        switch self {
        case let .fonso(name, _), let .project(name), let .package(name): name.shown
        case .computer: String(localized: .Elicitations.holderThisComputer)
        case let .automation(automation): automation.flowID
        }
    }

    var id: String {
        switch self {
        case let .fonso(name, _), let .project(name), let .package(name): name.id
        case .computer: "computer"
        case let .automation(automation): automation.flowID
        }
    }

    var automation: SignedCard.Automation? {
        if case let .automation(automation) = self { automation } else { nil }
    }
}

extension SignedCard.Subject {
    /// A secret's id is its name, and the page says what it is.
    var shownName: String { kind == .secret ? String(localized: .Elicitations.subjectNamedSecret(name: name.id)) : name.shown }
}

extension SignedCard.Record {
    /// The first moment at which it can't be signed any more. The end of its delivery still counts, its own end doesn't.
    var cutoffMs: Int64 { min(deliverUntilMs == .max ? .max : deliverUntilMs + 1, endsAtMs ?? .max) }
}

extension SignedCard.Holder {
    /// The card's name for whoever gets the permission together with the signed id, wherever the name alone isn't enough,
    /// or nil. The names on a card aren't signed, so a computer could give one Fonso the name of another. A Fonso's name
    /// is enough only if this phone knows exactly that one by it.
    @MainActor func nameWithID(_ directory: AgentCreatureDirectory) -> String? {
        guard let name, let called = name.name else { return nil }
        let both = "\(called) ‹\(name.id)›"
        guard case .fonso = self else { return name.needsIDBesideName ? both : nil }
        let known = directory.namesByAgentID
        guard let own = known[name.id] else { return both }
        guard own == called else { return String(localized: .Elicitations.nameOnPhone(name: both, own: DisplayLiteral.text(own))) }
        return name.needsID || known.values.count(where: { $0 == own }) > 1 ? both : nil
    }
}

extension SignedCard.Computer {
    /// Always with its short id, so that nobody can call a computer like another one.
    var label: String { "\(name ?? String(localized: .Elicitations.computerUnknown)) ‹\(shortID)›" }
}
