import Foundation

struct ElicitationComparison: Equatable, Sendable {
    let against: String
    let note: String?
    let rows: [Row]

    struct Row: Equatable, Sendable {
        let label: String
        let change: String
        let before: String?
        let after: String?

        var accessibilityLabel: String {
            switch change {
            case "changed":
                if let before { return "\(label): was \(before), now \(after ?? "")" }
                return "\(label): \(after ?? "")"
            case "added": return "\(label): added \(after ?? "")"
            case "removed": return "\(label): removed \(before ?? "")"
            default: return "\(label): " + [before, after].compactMap { $0 }.joined(separator: ", ")
            }
        }
    }
}

struct ElicitationCapabilities: Equatable, Sendable {
    let rows: [ElicitationRecord.Fact]
}

/// Optional members are independent. Reject an entire malformed member rather
/// than showing a partial comparison that could hide part of the decision.
enum ElicitationStructuredContent {
    static func warnings(_ value: Any?) -> [String]? {
        guard let items = value as? [Any], (1...4).contains(items.count) else { return nil }
        let strings = items.compactMap { text($0, limit: 300) }
        return strings.count == items.count ? strings : nil
    }

    static func comparison(_ value: Any?) -> ElicitationComparison? {
        guard let object = value as? [String: Any],
              closed(object, required: ["against", "rows"], optional: ["note"]),
              let against = text(object["against"], limit: 120),
              optionalText(object, "note", limit: 1_200),
              let rows = object["rows"] as? [Any], (1...24).contains(rows.count)
        else { return nil }
        let decoded = rows.compactMap(comparisonRow)
        guard decoded.count == rows.count else { return nil }
        return .init(against: against, note: object["note"] as? String, rows: decoded)
    }

    static func capabilities(_ value: Any?) -> ElicitationCapabilities? {
        guard let object = value as? [String: Any], closed(object, required: ["rows"]),
              let rows = object["rows"] as? [Any], (1...24).contains(rows.count)
        else { return nil }
        let decoded = rows.compactMap { raw -> ElicitationRecord.Fact? in
            guard let row = raw as? [String: Any], closed(row, required: ["label", "value"]),
                  let label = text(row["label"], limit: 64),
                  let value = text(row["value"], limit: 1_200, newlines: true)
            else { return nil }
            return .init(label: label, value: value)
        }
        return decoded.count == rows.count ? .init(rows: decoded) : nil
    }

    private static func comparisonRow(_ raw: Any) -> ElicitationComparison.Row? {
        guard let row = raw as? [String: Any],
              closed(row, required: ["label", "change"], optional: ["before", "after"]),
              let label = text(row["label"], limit: 64),
              let change = text(row["change"], limit: 32),
              change.utf8.allSatisfy({ (97...122).contains($0) || $0 == 95 }),
              optionalText(row, "before", limit: 1_200),
              optionalText(row, "after", limit: 1_200)
        else { return nil }
        let before = row["before"] as? String
        let after = row["after"] as? String
        switch change {
        case "changed": guard after != nil else { return nil }
        case "added": guard after != nil, before == nil else { return nil }
        case "removed": guard before != nil, after == nil else { return nil }
        default: guard before != nil || after != nil else { return nil }
        }
        return .init(label: label, change: change, before: before, after: after)
    }

    private static func closed(_ object: [String: Any], required: Set<String>, optional: Set<String> = []) -> Bool {
        let keys = Set(object.keys)
        return required.isSubset(of: keys) && keys.isSubset(of: required.union(optional))
    }

    private static func optionalText(_ object: [String: Any], _ key: String, limit: Int) -> Bool {
        !object.keys.contains(key) || text(object[key], limit: limit, newlines: true) != nil
    }

    private static func text(_ value: Any?, limit: Int, newlines: Bool = false) -> String? {
        guard let string = value as? String, (1...limit).contains(string.utf8.count),
              string.unicodeScalars.allSatisfy({ scalar in
                  if newlines && scalar.value == 10 { return true }
                  return scalar.value > 31 && !(127...159).contains(scalar.value)
              })
        else { return nil }
        return string
    }
}
