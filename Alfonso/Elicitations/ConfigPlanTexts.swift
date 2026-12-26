import Foundation

/// The changes of a settings card in words, as the settings service of the
/// computer that filed it writes them: "Waiting time, 30 min → 2 h 15 min".
///
/// The words stand beside the plan and nobody signs them. So they only say
/// again what the plan says: the exact paths and values are one tap away, and
/// whether the card can be approved never depends on them. Words that don't fit
/// the plan change for change are dropped, all of them.
struct ConfigPlanTexts: Equatable, Sendable {
    struct Row: Equatable, Sendable {
        let title: String
        let old: String
        let new: String
        let projectID: String?
        let loosens: Bool
    }

    struct Module: Equatable, Sendable {
        let id: String
        let name: String
        var rows: [Row]
    }

    static let loosens = "Loosens a protection"
    static let exactValues = "Exact values"
    /// More than any setting is worth reading in a row. The exact values show it whole.
    private static let limit = 4_096

    /// What the card shows, with everything that loosens a protection first.
    /// Empty when only the directions came.
    let modules: [Module]
    /// The places in the plan of the changes that loosen a protection.
    let loosening: Set<Int>

    init?(texts: Any?, directions: Any?, plan: ConfigPlanCard.Plan?) {
        guard let changes = plan?.changes, !changes.isEmpty else { return nil }
        let loosening = Set((Self.rows(directions, for: changes) ?? []).enumerated().compactMap { index, row in
            row["direction"] as? String == "loosens" ? index : nil
        })
        self.loosening = loosening
        modules = Self.modules(Self.rows(texts, for: changes) ?? [], changes: changes, loosening: loosening) ?? []
        if modules.isEmpty, loosening.isEmpty { return nil }
    }

    /// The list, if it has exactly one row for each change of the plan, in its order.
    private static func rows(_ raw: Any?, for changes: [ConfigPlanCard.Change]) -> [[String: Any]]? {
        guard let rows = raw as? [[String: Any]], rows.count == changes.count,
              zip(rows, changes).allSatisfy({ row, change in
                  let project = row["project_id"].flatMap { $0 is NSNull ? nil : $0 }
                  return row["module_id"] as? String == change.moduleID && row["path"] as? String == change.path
                      && (project == nil ? change.projectID == nil : project as? String == change.projectID)
              }) else { return nil }
        return rows
    }

    private static func modules(_ rows: [[String: Any]], changes: [ConfigPlanCard.Change], loosening: Set<Int>) -> [Module]? {
        var modules: [Module] = []
        func text(_ row: [String: Any], _ key: String) -> String? {
            (row[key] as? String).flatMap { ConfigPlanCard.isPlain($0, limit: limit) ? $0 : nil }
        }
        for (index, row) in rows.enumerated() {
            guard let name = text(row, "module_name"), let title = text(row, "title"),
                  let old = text(row, "from"), let new = text(row, "to") else { return nil }
            let made = Row(title: title, old: old, new: new, projectID: changes[index].projectID, loosens: loosening.contains(index))
            if let place = modules.firstIndex(where: { $0.id == changes[index].moduleID }) {
                modules[place].rows.append(made)
            } else {
                modules.append(Module(id: changes[index].moduleID, name: name, rows: [made]))
            }
        }
        // Nobody should find what loosens a protection last, or not at all.
        for place in modules.indices { modules[place].rows = first(modules[place].rows, where: \.loosens) }
        return first(modules) { $0.rows.contains(where: \.loosens) }
    }

    /// Those that match before the others, both in the order they have.
    static func first<Element>(_ elements: [Element], where matches: (Element) -> Bool) -> [Element] {
        elements.filter(matches) + elements.filter { !matches($0) }
    }
}
