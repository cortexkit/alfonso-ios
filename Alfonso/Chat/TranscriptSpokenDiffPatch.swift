import Foundation

/// Associates the artifact's unified diff hunks with the files named in the message.
enum TranscriptSpokenDiffPatch {
    typealias File = TranscriptSpokenMessage.Diff.File

    private struct Side {
        var next: Int?
        var remaining: Int

        init?(_ field: Substring, sign: Character) {
            guard field.first == sign else { return nil }
            let numbers = field.dropFirst().split(separator: ",", omittingEmptySubsequences: false)
            guard let start = numbers.first.flatMap({ Int($0) }), start >= 0 else { return nil }
            switch numbers.count {
            case 1: remaining = 1
            case 2:
                guard let count = Int(numbers[1]), count >= 0 else { return nil }
                remaining = count
            default: return nil
            }
            next = start
        }

        mutating func take() -> Int? {
            guard remaining > 0 else { return nil }
            remaining -= 1
            let number = next
            next = number.flatMap { $0 < Int.max ? $0 + 1 : nil }
            return number
        }
    }

    static func hunks(in text: String, files: [File]) -> [String: [ToolDiff.Hunk]] {
        let paths = Set(files.lazy.filter { !$0.binary }.map(\.path))
        var result: [String: [ToolDiff.Hunk]] = [:]
        var path: String?, oldPath: String?
        var old: Side?, new: Side?
        var hunk: ToolDiff.Hunk?
        var remaining = ToolDiff.lineCap

        func finishHunk() {
            if let path, let hunk, !hunk.lines.isEmpty || hunk.omitted > 0 {
                if hunk.lines.isEmpty, let last = result[path]?.indices.last {
                    result[path]?[last].omitted += hunk.omitted
                } else {
                    result[path, default: []].append(hunk)
                }
            }
            old = nil
            new = nil
            hunk = nil
        }

        for bytes in text.utf8.split(separator: 0x0A) {
            let line = String(decoding: bytes.last == 0x0D ? bytes.dropLast() : bytes, as: UTF8.self)
            if line.hasPrefix("diff --git ") {
                finishHunk()
                path = nil
                oldPath = nil
            } else if line.hasPrefix("@@ ") {
                finishHunk()
                let fields = line.split(separator: " ", maxSplits: 4)
                if path != nil, fields.count >= 4, fields[3] == "@@",
                   let oldSide = Side(fields[1], sign: "-"), let newSide = Side(fields[2], sign: "+") {
                    old = oldSide
                    new = newSide
                    hunk = ToolDiff.Hunk(title: line, hasGutter: true, lines: [])
                }
            } else if hunk != nil, let marker = line.first,
                      marker == "\\" || (old?.remaining ?? 0) > 0 || (new?.remaining ?? 0) > 0 {
                let kind: ToolDiff.Kind
                switch marker {
                case " ": kind = .context
                case "+": kind = .add
                case "-": kind = .delete
                case "\\": kind = .plain
                default: continue
                }
                let oldNumber = kind == .context || kind == .delete ? old?.take() : nil
                let newNumber = kind == .context || kind == .add ? new?.take() : nil
                if remaining > 0 {
                    remaining -= 1
                    let (prefix, clipped) = ToolDiff.clip(String(kind == .plain ? line[...] : line.dropFirst()))
                    hunk?.lines.append(.init(kind: kind, text: String(prefix) + (clipped ? "…" : ""),
                                             old: oldNumber, new: newNumber, marks: []))
                } else {
                    hunk?.omitted += 1
                }
            } else if line.hasPrefix("--- ") {
                finishHunk()
                oldPath = matchingPath(line.dropFirst(4), prefix: "a/", paths: paths)
            } else if line.hasPrefix("+++ ") {
                let field = line.dropFirst(4)
                path = field == "/dev/null" ? oldPath : matchingPath(field, prefix: "b/", paths: paths)
            }
        }
        finishHunk()
        return result
    }

    private static func matchingPath(_ field: Substring, prefix: String, paths: Set<String>) -> String? {
        let name: String
        if field.first == "\"" {
            guard let unquoted = unquote(field.dropFirst()) else { return nil }
            name = unquoted
        } else {
            name = String(field.prefix { $0 != "\t" })
        }
        if name.hasPrefix(prefix) {
            let stripped = String(name.dropFirst(prefix.count))
            if paths.contains(stripped) { return stripped }
        }
        return paths.contains(name) ? name : nil
    }

    // Git quotes names containing tabs or non-ASCII bytes with C-style escapes.
    private static func unquote(_ field: Substring) -> String? {
        var input = field.utf8.makeIterator(), bytes: [UInt8] = []
        while let byte = input.next() {
            switch byte {
            case 0x22: return String(bytes: bytes, encoding: .utf8)
            case 0x5C:
                guard let escaped = input.next() else { return nil }
                switch escaped {
                case 0x22, 0x5C: bytes.append(escaped)
                case 0x61: bytes.append(0x07)
                case 0x62: bytes.append(0x08)
                case 0x74: bytes.append(0x09)
                case 0x6E: bytes.append(0x0A)
                case 0x76: bytes.append(0x0B)
                case 0x66: bytes.append(0x0C)
                case 0x72: bytes.append(0x0D)
                case 0x30...0x33:
                    guard let second = input.next(), let third = input.next(),
                          (0x30...0x37).contains(second), (0x30...0x37).contains(third) else { return nil }
                    bytes.append((escaped - 0x30) * 64 + (second - 0x30) * 8 + (third - 0x30))
                default: return nil
                }
            default: bytes.append(byte)
            }
        }
        return nil
    }
}
