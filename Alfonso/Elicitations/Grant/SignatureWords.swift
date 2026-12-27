import Foundation
import SignedKit

extension SignatureList {
    /// Stands in Allow's place while a computer doesn't take a list. There is
    /// no way back to one signature for each permission.
    static func updateLine(computer: String?) -> String {
        String(localized: .Elicitations.noTooOld(computer: computer))
    }
}

/// What the system asks when it checks that it's the person: which card this
/// one check approves, and how much is on it.
enum GrantCheckReason {
    /// Counts the permissions as the card's own button does.
    static func permissions(_ card: PermissionCard) -> String {
        // The same words as for a saved secret that is asked for in any other way.
        if card.offersLengths { return SecretVaultSession.approveReason }
        guard card.keepsExisting else { return String(localized: .Elicitations.promptPermission) }
        return String(localized: .Elicitations.promptKeep(count: card.rows.count))
    }

    /// A choice on an ordinary card: the words on its button.
    static func choice(_ option: ElicitationRecord.Option) -> String {
        let label = DisplayLiteral.text(option.label)
        return label.count <= limit ? label : label.prefix(limit - 1) + "…"
    }

    private static let limit = 200

    /// `body.flow` is what every signed record and statement of the card
    /// names; a card where one differs is unreadable. A saved key can also be
    /// asked for with a statement, and then still reads "Saved key" on the card.
    static func automation(_ body: FlowGrantsCardBody) -> String {
        let connections = body.connections.filter {
            if case .connect = $0.statement.entry { return true }
            return false
        }.count
        let keys = body.items.count + body.connections.count - connections
        let parts = [keys == 0 ? nil : String(localized: .Elicitations.promptFlowKeys(count: keys)),
                     connections == 0 ? nil : String(localized: .Elicitations.promptFlowConnections(count: connections))]
            .compactMap(\.self).joined(separator: ", ")
        func question(_ name: String) -> String { String(localized: .Elicitations.promptFlow(name: name, parts: parts)) }
        let id = DisplayLiteral.text(body.flow.flowID)
        let room = limit - question("").count
        return question(id.count <= room ? id : id.prefix(room - 1) + "…")
    }
}
