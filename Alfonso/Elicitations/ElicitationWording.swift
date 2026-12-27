import Foundation

// The words that the types of a request have of their own, apart from the files that read them.

extension ElicitationRecord {
    /// The name of the chat that asks, when no agent runs it: "Quick session".
    /// Only chats ask with these two kinds of card. On any other kind, a subject
    /// without an agent's id is the service that made the card.
    var askingSession: String? {
        guard isSandboxEscape || kind == "tool_permission",
              (subject.headAgentID ?? "").isEmpty, (subject.agentID ?? "").isEmpty, !subject.label.isEmpty else { return nil }
        // Approvals before 0.78.0 put the internal name of the service there,
        // such as "reserved:aft".
        return subject.label.hasPrefix("reserved:") ? String(localized: .Elicitations.quickSession) : subject.label
    }
}

extension SpendingMediaCard {
    static let approveLabel = String(localized: .Elicitations.mediaApproveOnce)
    static let denyLabel = String(localized: .Elicitations.mediaDeny)
}

extension ElicitationComparison.Row {
    var accessibilityLabel: String {
        switch change {
        case "changed":
            if let before { return String(localized: .Elicitations.compareWasNow(label: label, before: before, after: after ?? "")) }
            return "\(label): \(after ?? "")"
        case "added": return String(localized: .Elicitations.compareAdded(label: label, value: after ?? ""))
        case "removed": return String(localized: .Elicitations.compareRemoved(label: label, value: before ?? ""))
        default: return "\(label): " + [before, after].compactMap { $0 }.joined(separator: ", ")
        }
    }
}
