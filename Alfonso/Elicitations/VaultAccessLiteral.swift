import Foundation

/// A presentation-only spelling. The decoder and signer keep the original bytes.
struct VaultAccessLiteral: Hashable {
    static let previewLimit = 120
    static let isolate = "\u{2068}"
    static let endIsolate = "\u{2069}"

    let value: String
    var monospaced = true

    var canExpand: Bool { value.unicodeScalars.prefix(Self.previewLimit + 1).count > Self.previewLimit }

    func spelling(expanded: Bool) -> String {
        if expanded || !canExpand { return Self.escaped(value.unicodeScalars) }
        return Self.escaped(value.unicodeScalars.prefix(Self.previewLimit)) + "…"
    }

    private static func escaped(_ scalars: some Sequence<Unicode.Scalar>) -> String {
        var spelling = String.UnicodeScalarView()
        for scalar in scalars {
            if needsEscape(scalar) {
                spelling.append(contentsOf: String(format: "⟦U+%04X⟧", scalar.value).unicodeScalars)
            } else {
                spelling.append(scalar)
            }
        }
        return String(spelling)
    }

    private static func needsEscape(_ scalar: Unicode.Scalar) -> Bool {
        // All bidi controls are format scalars. Escape the visible delimiters
        // too, so a literal spelling can't be mistaken for an inserted escape.
        switch scalar.properties.generalCategory {
        case .control, .format, .lineSeparator, .paragraphSeparator: return true
        default: return scalar.properties.isDefaultIgnorableCodePoint || scalar == "⟦" || scalar == "⟧"
        }
    }
}
