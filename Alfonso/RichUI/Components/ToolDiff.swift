import Foundation

/// Presentation data for an evaluated Diff. A limit applies across all hunks,
/// so a later hunk cannot draw more lines after an earlier hunk hits the cap.
struct ToolDiff: Equatable, Sendable {
    enum Kind: String, Sendable {
        case context, add, delete, plain
    }

    struct Line: Equatable, Sendable {
        var kind: Kind
        var text: String
        var old: Int?
        var new: Int?
        var marks: [NSRange]
    }

    struct Hunk: Equatable, Sendable {
        var title: String?
        var hasGutter: Bool
        var lines: [Line]
        var omitted: Int = 0
    }

    let hunks: [Hunk]
    static let lineCap = 2_000
    private static let byteCap = 4 * 1024

    init(parsedHunks: [Hunk]) { hunks = parsedHunks }

    init(hunks values: [RichJSON], lineLimit: Int = Self.lineCap, singleSided: Bool = false) {
        var hunks: [Hunk] = []
        var remaining = min(Self.lineCap, lineLimit)
        var omitted = 0
        for encoded in values {
            guard let value = Self.record(encoded) else { continue }
            let lines = value["lines"]?.array ?? []
            if omitted > 0 {
                omitted += lines.lazy.compactMap(Self.record).count
                continue
            }
            var old = Self.integer(value["oldStart"]), new = Self.integer(value["newStart"])
            // A new file has only a new start; a deletion has only the old one.
            let numbered = singleSided ? old != nil || new != nil : old != nil && new != nil
            var hunk = Hunk(title: value["title"]?.string.flatMap { $0.isEmpty ? nil : $0 },
                            hasGutter: numbered, lines: [])
            for encodedLine in lines {
                guard let entry = Self.record(encodedLine) else { continue }
                guard remaining > 0 else { omitted += 1; continue }
                remaining -= 1
                let kind = entry["kind"]?.string.flatMap(Kind.init(rawValue:)) ?? .plain
                let takesOld = numbered && (kind == .context || kind == .delete)
                let takesNew = numbered && (kind == .context || kind == .add)
                let text = entry["text"]?.string ?? ""
                hunk.lines.append(Line(kind: kind, text: text,
                                        old: takesOld ? old : nil, new: takesNew ? new : nil,
                                        marks: Self.marks(entry["marks"]?.array ?? [], in: text)))
                if takesOld { old = old.flatMap(Self.increment) }
                if takesNew { new = new.flatMap(Self.increment) }
            }
            hunks.append(hunk)
        }
        if omitted > 0, let last = hunks.indices.last { hunks[last].omitted = omitted }
        self.hunks = hunks
    }

    private static func record(_ value: RichJSON) -> RichJSON? {
        guard let record = value["record"], record.members != nil else { return nil }
        return record
    }

    private static func integer(_ value: RichJSON?) -> Int? {
        if case .number(let raw)? = value { return Int(raw) }
        return value?["number"]?.string.flatMap(Int.init)
    }

    private static func increment(_ value: Int) -> Int? {
        value == Int.max ? nil : value + 1
    }

    /// Only the separate preview of an attached patch has a per-line byte budget.
    static func clip(_ text: String) -> (Substring, Bool) {
        guard text.utf8.count > byteCap else { return (text[...], false) }
        let room = byteCap - "…".utf8.count
        var cut = text.startIndex, used = 0
        while cut < text.endIndex {
            let next = text.index(after: cut)
            let bytes = text[cut..<next].utf8.count
            guard bytes <= room - used else { break }
            used += bytes
            cut = next
        }
        return (text[..<cut], true)
    }

    /// UIKit uses UTF-16 offsets, but the mark ranges count Unicode scalars.
    private static func marks(_ entries: [RichJSON], in text: String) -> [NSRange] {
        guard !entries.isEmpty, !text.isEmpty else { return [] }
        var offsets = [0]
        for scalar in text.unicodeScalars {
            offsets.append(offsets[offsets.count - 1] + (scalar.value > 0xFFFF ? 2 : 1))
        }
        let count = offsets.count - 1
        return entries.compactMap { encoded in
            guard let entry = record(encoded), let start = integer(entry["start"]), let end = integer(entry["end"]),
                  start >= 0, start < count, end > start else { return nil }
            return NSRange(location: offsets[start], length: offsets[min(end, count)] - offsets[start])
        }
    }
}
