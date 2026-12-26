import UIKit

/// One line of the names offered after an "@": someone to mention, or a
/// quiet heading that starts a group of them.
enum MentionSuggestionItem: Equatable {
    case target(MentionTarget)
    /// An agent outside the room. It can still be named, but a post doesn't
    /// wake it, so its row is drawn greyed.
    case outsider(MentionTarget)
    case heading(String)

    /// Whom the line mentions; nil for a heading.
    var target: MentionTarget? {
        switch self {
        case .target(let target), .outsider(let target): target
        case .heading: nil
        }
    }
}

/// Which names an input offers after an "@" followed by `prefix`, in order.
typealias MentionSuggestionSource = @MainActor @Sendable (_ prefix: String) -> [MentionSuggestionItem]

/// Which names are offered, and in what order.
enum MentionSuggestions {
    /// Outside rooms: every agent whose name starts with `prefix`, ignoring
    /// case, by name.
    static func fleet(_ agents: [MentionTarget], prefix: String) -> [MentionSuggestionItem] {
        matching(agents, prefix: prefix).map(MentionSuggestionItem.target)
    }

    /// In a room: its members first, then everyone ("@all"), then the other
    /// agents under a quiet heading, since a post doesn't wake them. Each
    /// group keeps the names that start with `prefix`, ignoring case, by
    /// name. A name a member already has isn't offered again among the
    /// others, and no member is offered as "all", which would read as
    /// everyone.
    static func room(
        members: [MentionTarget], outsiders: [MentionTarget], prefix: String
    ) -> [MentionSuggestionItem] {
        let everyone = MentionWording.everyoneName
        let roomMembers = members.filter { $0.name.lowercased() != everyone }
        var items = matching(roomMembers, prefix: prefix)
            .map { MentionSuggestionItem.target($0.with(detail: MentionWording.member)) }
        if everyone.hasPrefix(prefix.lowercased()) { items.append(.target(.everyone())) }
        let taken = Set(roomMembers.map { $0.name.lowercased() } + [everyone])
        let others = matching(outsiders.filter { !taken.contains($0.name.lowercased()) }, prefix: prefix)
        if !others.isEmpty {
            items.append(.heading(MentionWording.outsidersHeading))
            items += others.map { .outsider($0.with(detail: MentionWording.outsider)) }
        }
        return items
    }

    /// `targets` whose name starts with `prefix`, ignoring case, by name,
    /// each name once.
    private static func matching(_ targets: [MentionTarget], prefix: String) -> [MentionTarget] {
        let wanted = prefix.lowercased()
        var seen = Set<String>()
        return targets
            .filter { !$0.name.isEmpty && $0.name.lowercased().hasPrefix(wanted) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            .filter { seen.insert($0.name.lowercased()).inserted }
    }
}

extension AgentCreatureDirectory {
    /// Every agent the fleet lists, once, by its registry name, with the
    /// computer it runs on as its quiet line: the names a chat, an ask or a
    /// review note offers after an "@".
    var mentionTargets: [MentionTarget] {
        var seen = Set<String>()
        return entries.values
            .sorted { $0.agentID < $1.agentID }
            .filter { seen.insert($0.agentID).inserted }
            .map { .agent($0.name, detail: $0.computerName ?? "", creature: $0.creature, tint: $0.tint) }
    }

    /// The names offered after an "@" outside rooms.
    var mentionSource: MentionSuggestionSource {
        { [weak self] prefix in MentionSuggestions.fleet(self?.mentionTargets ?? [], prefix: prefix) }
    }
}
