import SignedKit

/// The shared rules for permissions say how a connection's rule stands and do all of its removal, because the Permissions page lists the same
/// rules.
extension ConnectionsModel {
    /// The rules on the computer of the open connection, by their ids.
    var removals: [String: PermissionRules.Removable] {
        guard let key = selectedKey, let permissions else { return [:] }
        return Dictionary(permissions.serviceRules(on: key.computerID).map { ($0.id, $0.removable) }, uniquingKeysWith: { first, _ in first })
    }

    /// Asks for the removal of a rule that is still the one on the screen. The question comes from the shared rules (``PermissionAskSheet``).
    func askToRemove(_ rule: ConnectionWire.Rule, in presentation: ConnectionPresentation) -> PermissionDriver? {
        guard accepts(presentation), policies.value?.uniqueRule(for: rule.id) == rule, let permissions,
              case .offered? = removals[rule.id] else { return nil }
        permissions.tell(.pressId(computer: presentation.key.computerID, module: ConnectionWire.moduleID, id: rule.id))
        return permissions
    }
}

extension PermissionRules.Removable {
    var isUnderWay: Bool { self == .underway || self == .pending }
}
