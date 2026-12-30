import Foundation
import SignedKit

/// Keeps the rules' projection for the current list, not the view or its countdown. The computer can replace a card in place.
@MainActor
final class ApprovalGlanceCache {
    private struct Entry {
        let computer: Int
        let card: Data
        let glance: ApprovalGlance?
    }

    private var facts: [Int: ApprovalGlance.Facts] = [:]
    private var entries: [String: Entry] = [:]

    func know(_ facts: [Int: ApprovalGlance.Facts]) {
        // Compare names and app facts once per computer, not once per card.
        let changed = Set(self.facts.keys.filter { self.facts[$0] != facts[$0] })
        if !changed.isEmpty { entries = entries.filter { !changed.contains($0.value.computer) } }
        self.facts = facts
    }

    func glance(id: String, computer: Int, card: Data?) -> ApprovalGlance? {
        guard let facts = facts[computer] else { return nil }
        let card = card ?? Data()
        if let entry = entries[id], entry.computer == computer, entry.card == card { return entry.glance }
        let glance = try? ApprovalGlance.read(card: card, facts: facts)
        entries[id] = Entry(computer: computer, card: card, glance: glance)
        return glance
    }

    func retain(_ ids: Set<String>) {
        entries = entries.filter { ids.contains($0.key) }
    }
}
