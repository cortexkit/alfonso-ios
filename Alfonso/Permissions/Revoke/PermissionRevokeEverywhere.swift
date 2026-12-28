import Foundation

/// How far one `permissions.revoke` reaches, for a permission that counts on several computers. It names the grant that the person has
/// seen, so that a newer one under the same row is never removed in its place.
struct PermissionRevokeScope: Equatable, Sendable {
    enum Reach: String, Sendable {
        case allComputers = "all_computers"
        case thisComputer = "this_computer"
    }

    let reach: Reach
    let grantID: String
    let rowKey: String

    /// Nil for a row without a readable record.
    init?(_ reach: Reach, of grant: PermissionGrant) {
        guard let record = grant.shared?.record else { return nil }
        (self.reach, grantID, rowKey) = (reach, record.id, record.rowKey)
    }

    func params(module: String, id: String) -> [String: any Sendable] {
        let target: [String: any Sendable] = ["module": module, "id": id, "grant_id": grantID, "row_key": rowKey]
        return ["scope": reach.rawValue, "targets": [target]]
    }
}

/// "Revoke this permission?" with one choice for all computers and one for each computer that this phone can ask.
struct PermissionRevokeQuestion: Equatable {
    struct Choice: Equatable {
        /// The row whose computer gets the request.
        let row: LocatedPermissionGrant
        /// Nil asks as for a permission of one computer.
        let reach: PermissionRevokeScope.Reach?
        let title: String
        let detail: String
        let button: String

        var isEverywhere: Bool { reach == .allComputers }
    }

    let sentence: String
    let details: [String]
    /// The first one is for all computers.
    let choices: [Choice]
}

enum PermissionRevokeWords {
    static let title = String(localized: .Permissions.permEverywhereTitle)
    static let everywhere = String(localized: .Permissions.permEverywhereChoice)
    static let offline = String(localized: .Permissions.permEverywhereOffline)
    static let everywhereButton = String(localized: .Permissions.permEverywhereButton)

    static func only(_ computer: String) -> String { String(localized: .Permissions.signInOnlyOn(computer: computer)) }
    static func button(_ computer: String) -> String { String(localized: .Permissions.permEverywhereButtonOne(computer: computer)) }

    /// Both say "Home", "Home and Mini", and from four names on "Home and 3 others".
    static func keeps(_ names: [String]) -> String {
        switch names.count {
        case 1: String(localized: .Permissions.permStays(computer: names[0]))
        case 4...: String(localized: .Permissions.permStaysOthers(computer: names[0], count: names.count - 1))
        default: String(localized: .Permissions.permStaysSeveral(computers: PermissionSigningWords.list(names)))
        }
    }
    static func unconfirmed(_ names: [String]) -> String {
        switch names.count {
        case 1: String(localized: .Permissions.permUnconfirmed(computer: names[0]))
        case 4...: String(localized: .Permissions.permUnconfirmedOthers(computer: names[0], count: names.count - 1))
        default: String(localized: .Permissions.permUnconfirmedSeveral(computers: PermissionSigningWords.list(names)))
        }
    }
    static func removed(on names: [String]) -> String { String(localized: .Permissions.permRemovedOn(computers: PermissionSigningWords.list(names))) }

    static let changed = String(localized: .Permissions.permRevokeChanged)

    /// Refusals that only a request with a reach can get.
    static func refusal(_ code: String?, on computer: String?) -> String? {
        switch code {
        case "row_changed": changed
        case "grant_id_required": String(localized: .Permissions.makeupPluginUnclearRevokeTarget(computer: computer))
        case "scope_unsupported": String(localized: .Permissions.makeupPluginCannotRevokeAll(computer: computer))
        default: nil
        }
    }
}

extension PermissionsFleetViewModel {
    /// Nil if the permission isn't on several computers, or if its computer can't remove it from all of them. Then the question is about
    /// this computer alone.
    func revokeQuestion(for row: LocatedPermissionGrant) -> PermissionRevokeQuestion? {
        guard row.grant.grantsAccess, canRevoke(row), let shared = row.grant.shared, shared.record != nil, shared.revokesEverywhere else { return nil }
        // A computer that waits or hasn't answered may have access, too.
        let holding = shared.computers.filter { ![.removed, .expired, .superseded].contains($0.state) }
        guard holding.count > 1, let own = holding.first(where: \.isThis) else { return nil }
        let places = ([own] + holding.filter { $0 != own }).map { computer in
            (name: placeName(of: computer, in: row), row: computer.isThis ? row : listed(row, on: computer))
        }
        let names = places.map(\.name)
        var choices = [PermissionRevokeQuestion.Choice(row: row, reach: .allComputers, title: PermissionRevokeWords.everywhere,
                                                       detail: "\(PermissionSigningWords.list(names)).", button: PermissionRevokeWords.everywhereButton)]
        for (index, place) in places.enumerated() {
            guard let asked = place.row else { continue }
            let others = names.enumerated().filter { $0.offset != index }.map(\.element)
            choices.append(.init(row: asked, reach: asked.grant.shared?.revokesEverywhere == true ? .thisComputer : nil,
                                 title: PermissionRevokeWords.only(place.name), detail: PermissionRevokeWords.keeps(others),
                                 button: PermissionRevokeWords.button(place.name)))
        }
        let text = recordText(for: row)
        let note = [text?.text(at: "removal_note", filed: row.grant.removalNote)?.text ?? row.grant.removalNote].compactMap(\.self)
        if let line = row.grant.line {
            return .init(sentence: text?.text(at: "line", filed: line)?.text ?? line, details: note, choices: choices)
        }
        let scope = row.grant.scopeLabel == row.grant.subjectLabel || row.grant.scopeLabel.isEmpty ? []
            : [text?.text(at: "scope_label", filed: row.grant.scopeLabel)?.text ?? row.grant.scopeLabel]
        let subject = text?.text(at: "subject_label", filed: row.grant.subjectLabel)?.text ?? row.grant.permissionTitle
        return .init(sentence: "\(holderPhrase(for: row)): \(subject)", details: (emailDetails(for: row) ?? scope) + note, choices: choices)
    }

    /// The same permission as another paired computer lists it itself. Nil if this phone hasn't read that row, or can't remove it.
    private func listed(_ row: LocatedPermissionGrant, on computer: PermissionShared.Computer) -> LocatedPermissionGrant? {
        guard case let .paired(key) = computerDisplayNames.match(machineID: computer.machineID), key != row.computerID,
              let paired = computers.first(where: { $0.id == key }), let record = row.grant.shared?.record else { return nil }
        let same = sections.flatMap(\.grants).filter {
            $0.computerID == key && $0.grant.module == row.grant.module && $0.grant.grantsAccess
                && $0.grant.shared?.record?.id == record.id && $0.grant.shared?.record?.rowKey == record.rowKey
        }
        guard same.count == 1, canRevoke(same[0]) else { return nil }
        return LocatedPermissionGrant(computerID: paired.id, computerName: paired.name, grant: same[0].grant)
    }

    /// This phone's own name for a computer, or another computer's name for it with its id.
    func placeName(of computer: PermissionShared.Computer, in row: LocatedPermissionGrant) -> String {
        if computer.isThis { return row.computerName }
        let names = computerDisplayNames
        if case let .paired(key) = names.match(machineID: computer.machineID), let label = names.label(for: key) { return label }
        return "\(computer.name) ‹\(computer.machineID.prefix(8))›"
    }

    func revoke(_ choice: PermissionRevokeQuestion.Choice) async {
        await list(of: choice.row)?.revoke(choice.row.grant, reach: choice.reach)
    }
}
