import Foundation

/// A presentation snapshot of the whole paired set, including offline computers.
/// The pairing key identifies a row; names and machine IDs only label it.
package struct ComputerDisplayNames: Equatable {
    package enum MachineMatch {
        case unpaired, ambiguous, paired(key: String)
    }

    private let labels: [String: String]
    private let machineIDs: [String: String]

    package init(names: [String: String], machineIDs: [String: String] = ComputerMachineIDs.load(),
         compare: (String, String) -> ComparisonResult = { $0.localizedCaseInsensitiveCompare($1) }) {
        let pairedIDs = machineIDs.filter { names[$0.key] != nil }
        self.machineIDs = pairedIDs
        let trimmed = names.mapValues { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        var groups: [[String]] = []
        for key in trimmed.keys.sorted() {
            let name = trimmed[key, default: ""]
            if let group = groups.firstIndex(where: { compare(trimmed[$0[0], default: ""], name) == .orderedSame }) {
                groups[group].append(key)
            } else {
                groups.append([key])
            }
        }

        var labels: [String: String] = [:]
        var marks: [String: Mark] = [:]
        var markedGroups: [String: [String]] = [:]
        for group in groups {
            guard let first = group.first else { continue }
            if group.count == 1, let name = trimmed[first], !name.isEmpty {
                labels[first] = name
                continue
            }
            for key in group { markedGroups[key] = group }
            let ids = pairedIDs.filter { group.contains($0.key) && Self.nonblank($0.value) != nil }
            let idLengths = ids.count == group.count ? Self.prefixLengths(ids, compare: compare) : nil
            for key in group {
                let title = Self.nonblank(trimmed[key]) ?? String(localized: .Shared.computerWithoutName)
                if let id = ids[key], let length = idLengths?[key] {
                    marks[key] = Mark(title: title, value: id, length: length)
                } else {
                    marks[key] = Self.keyMark(key, title: title, group: group, compare: compare)
                }
            }
        }

        // A literal name can spell another row's generated label. Leave the literal
        // alone and lengthen only the marks involved, then check the whole set again.
        while true {
            for (key, mark) in marks { labels[key] = mark.label }
            let collisions = marks.keys.filter { key in
                labels.contains { $0.key != key && compare($0.value, labels[key, default: ""]) == .orderedSame }
            }
            if collisions.isEmpty { break }
            let useKeys = Set(collisions.flatMap { key -> [String] in
                guard let mark = marks[key], !mark.usesKey, mark.length == mark.value.count else { return [] }
                return markedGroups[key] ?? []
            })
            for key in useKeys {
                guard let mark = marks[key], let group = markedGroups[key] else { continue }
                marks[key] = Self.keyMark(key, title: mark.title, group: group, compare: compare)
            }
            if !useKeys.isEmpty { continue }
            for key in collisions {
                guard var mark = marks[key] else { continue }
                if mark.length < mark.value.count {
                    mark.length += 1
                } else {
                    mark.dots += 1
                }
                marks[key] = mark
            }
        }
        self.labels = labels
    }

    package func label(for key: String) -> String? { labels[key] }

    /// Labels for the machine IDs that a sentence stored with a permission record may name. An ambiguous ID names neither pairing.
    package var labelsByMachineID: [String: String] {
        var result: [String: String] = [:]
        for id in Set(machineIDs.values) {
            if case let .paired(key) = match(machineID: id) { result[id] = labels[key] }
        }
        return result
    }

    package func match(machineID: String) -> MachineMatch {
        guard Self.nonblank(machineID) != nil else { return .unpaired }
        let matches = machineIDs.filter { $0.value.utf8.elementsEqual(machineID.utf8) }
        if matches.count > 1 { return .ambiguous }
        if let key = matches.first?.key { return .paired(key: key) }
        return .unpaired
    }

    private static func nonblank(_ value: String?) -> String? {
        guard let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return value
    }

    private static func prefixLengths(_ values: [String: String], compare: (String, String) -> ComparisonResult) -> [String: Int]? {
        var lengths: [String: Int] = [:]
        for (key, value) in values {
            let others = values.filter { $0.key != key }.values
            guard let length = shortMark(value, among: others, compare: compare) else { return nil }
            lengths[key] = length
        }
        return lengths
    }

    private static func shortMark(_ value: String, among others: some Collection<String>,
                                  compare: (String, String) -> ComparisonResult) -> Int? {
        var length = min(8, value.count)
        while others.contains(where: { compare(String($0.prefix(length)), String(value.prefix(length))) == .orderedSame }) {
            guard length < value.count else { return nil }
            length += 1
        }
        return length
    }

    private static func keyMark(_ key: String, title: String, group: [String],
                                compare: (String, String) -> ComparisonResult) -> Mark {
        let length = shortMark(key, among: group.filter { $0 != key }, compare: compare) ?? key.count
        return Mark(title: title, value: key, length: length, usesKey: true)
    }

    private struct Mark {
        let title: String
        let value: String
        var length: Int
        var usesKey = false
        var dots = 1

        var label: String {
            let mark = String(value.prefix(length))
            return "\(title) \(String(repeating: "·", count: dots)) "
                + (usesKey ? String(localized: .Shared.computerKeyMark(key: mark)) : mark)
        }
    }
}
