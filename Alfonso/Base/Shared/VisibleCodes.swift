import Foundation

/// Display copies of text another device or computer chose, such as a
/// computer's name or a confirmation's summary. An invisible character that
/// starts a new line or changes the reading order can make one name look like
/// another, so each one is shown as a visible code like `\u{202E}`.
///
/// Display only: signed bytes, comparisons, stored values and anything sent
/// keep the original text.
package enum VisibleCodes {
    /// The mark a folder path shows for a space at the start or end of a
    /// folder name: U+2420 SYMBOL FOR SPACE.
    package static let spaceMark: Unicode.Scalar = "\u{2420}"
    /// The word VoiceOver reads for each space mark.
    package static let spokenSpaceMark = "space"

    /// Shows each hidden character as `\u{XXXX}`, uppercase with at least four
    /// digits. A run of backslashes right before such a code, or before the
    /// text `u{`, is doubled so a name that already reads like a code can't
    /// pass for one. Every other character, other backslashes included, is
    /// unchanged.
    package static func display(_ text: String) -> String {
        render(text.unicodeScalars.map(unit), spoken: false)
    }

    /// Display copy of a folder path. A space at the start or end of a folder
    /// name is easy to miss, so the path is split at each separator
    /// `ComputerPath` finds (they stay as they are) and every leading and every
    /// trailing space of each name shows as ␠. Spaces inside a name are unchanged. A ␠ already in a
    /// name shows as the code `\u{2420}` so it can't pass for a mark. Hidden
    /// characters show as codes as in `display(_:)`, and a backslash run right
    /// before a mark, a code or the text `u{` is doubled. In a Windows path the
    /// backslashes before a mark separate names and can't be part of a code, so
    /// they stay single.
    ///
    /// Display only: the path that is matched, stored, sent or copied keeps
    /// its original text.
    package static func folderPath(_ path: String) -> String {
        folderText(path, spoken: false)
    }

    /// VoiceOver copy of `folderPath(_:)`: the same text, except that each ␠
    /// mark reads as the word "space", set apart from its neighbours by a
    /// space so it isn't read as part of the name.
    package static func spokenFolderPath(_ path: String) -> String {
        folderText(path, spoken: true)
    }

    /// `path` for a label, which then breaks a long path after a separator
    /// instead of inside a name. Only a name wider than the whole line still breaks in
    /// its middle. The added characters draw nothing and belong to the label:
    /// VoiceOver, comparisons and anything sent take the path itself.
    package static func breakingAtSlashes(_ path: String) -> String {
        let computerPath = ComputerPath(path)
        if computerPath.isWindows {
            return computerPath.linePieces.map { $0.map(String.init).joined(separator: "\u{2060}") }
                .joined(separator: "\u{200B}")
        }
        return path.split(separator: "/", omittingEmptySubsequences: false)
            .map { $0.map(String.init).joined(separator: "\u{2060}") }
            .joined(separator: "/\u{200B}")
    }

    /// A path or an argument whose parts stand from left to right in the order in which they're written, also when some are Hebrew or Arabic.
    /// Between two such names the system would take a slash for a part of their script and show the second folder first. Every name itself
    /// still reads from right to left. The added marks draw nothing and belong to the label, whose paragraph runs from left to right:
    /// VoiceOver, comparisons and what is copied take the text without them (`withoutOrderMarks(_:)`).
    package static func inWrittenOrder(_ text: String) -> String {
        var result = String.UnicodeScalarView(), previousIsRightToLeft = false
        for scalar in text.unicodeScalars {
            let isRightToLeft = isRightToLeft(scalar)
            if previousIsRightToLeft && !isRightToLeft { result.append(orderMark) }
            result.append(scalar)
            previousIsRightToLeft = isRightToLeft
        }
        return String(result)
    }

    /// The text again without the marks of `inWrittenOrder(_:)`. A mark that came with the text isn't among them, because it shows as a code.
    package static func withoutOrderMarks(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.filter { $0 != orderMark }))
    }

    /// U+200E LEFT-TO-RIGHT MARK.
    private static let orderMark: Unicode.Scalar = "\u{200E}"

    /// Whether the character is in one of the blocks that Unicode keeps for scripts written from right to left.
    private static func isRightToLeft(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x0590...0x08FF, 0xFB1D...0xFDFF, 0xFE70...0xFEFF, 0x10800...0x10FFF, 0x1E800...0x1EFFF: true
        default: false
        }
    }

    /// Controls, line and paragraph separators, and the marks that set or
    /// override reading direction.
    package static func isShownAsCode(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x0000...0x001F, 0x007F...0x009F, 0x061C, 0x200E...0x200F, 0x2028...0x2029,
             0x202A...0x202E, 0x2066...0x2069: true
        default: false
        }
    }

    /// One piece of display input: a character shown as itself, a character
    /// shown as a code, or a space shown as the space mark.
    private enum Unit: Equatable {
        case scalar(Unicode.Scalar)
        case code(Unicode.Scalar)
        case spaceMark
    }

    private static func unit(_ scalar: Unicode.Scalar) -> Unit {
        isShownAsCode(scalar) ? .code(scalar) : .scalar(scalar)
    }

    private static func folderText(_ path: String, spoken: Bool) -> String {
        let path = ComputerPath(path)
        return render(folderUnits(path), spoken: spoken, backslashSeparates: path.isWindows)
    }

    private static func folderUnits(_ path: ComputerPath) -> [Unit] {
        var units: [Unit] = []
        let scalars = path.text.unicodeScalars
        for name in scalars.split(omittingEmptySubsequences: false, whereSeparator: path.separates) {
            if name.startIndex > scalars.startIndex { units.append(.scalar(scalars[scalars.index(before: name.startIndex)])) }
            let leading = name.prefix(while: { $0 == " " }).count
            let trailing = name.reversed().prefix(while: { $0 == " " }).count
            for (offset, scalar) in name.enumerated() {
                if scalar == " ", offset < leading || offset >= name.count - trailing {
                    units.append(.spaceMark)
                } else if scalar == spaceMark {
                    units.append(.code(scalar))
                } else {
                    units.append(unit(scalar))
                }
            }
        }
        return units
    }

    private static func render(_ units: [Unit], spoken: Bool, backslashSeparates: Bool = false) -> String {
        var result = ""
        // In spoken text, a space goes between a mark and whatever follows it.
        var spaceBeforeNext = false
        func append(_ text: String) {
            if spaceBeforeNext { result.unicodeScalars.append(" ") }
            spaceBeforeNext = false
            result.unicodeScalars.append(contentsOf: text.unicodeScalars)
        }
        var index = 0
        while index < units.count {
            switch units[index] {
            case .scalar("\\"):
                var end = index
                while end < units.count, units[end] == .scalar("\\") { end += 1 }
                let marked = end < units.count && units[end] == .spaceMark
                let doubled = marked ? !backslashSeparates : startsCode(units, at: end)
                append(String(repeating: "\\", count: (end - index) * (doubled ? 2 : 1)))
                index = end
                continue
            case .scalar(let scalar):
                append(String(Character(scalar)))
            case .code(let scalar):
                append(code(scalar))
            case .spaceMark:
                if spoken {
                    spaceBeforeNext = !result.isEmpty
                    append(spokenSpaceMark)
                    spaceBeforeNext = true
                } else {
                    append(String(Character(spaceMark)))
                }
            }
            index += 1
        }
        return result
    }

    /// Whether the input at `index` shows as a code or starts the text `u{`, so
    /// a backslash run just before it is doubled.
    private static func startsCode(_ units: [Unit], at index: Int) -> Bool {
        guard index < units.count else { return false }
        switch units[index] {
        case .code:
            return true
        case .spaceMark:
            return false
        case .scalar(let scalar):
            return scalar == "u" && index + 1 < units.count && units[index + 1] == .scalar("{")
        }
    }

    private static func code(_ scalar: Unicode.Scalar) -> String {
        let hex = String(scalar.value, radix: 16, uppercase: true)
        return "\\u{" + String(repeating: "0", count: max(0, 4 - hex.count)) + hex + "}"
    }
}
