import Foundation

enum ConfigPlanCard {
    static let kind = "config_plan"
    static let idLimit = 128
    /// Whether `text` can be shown exactly as it reads: at most `limit`
    /// Unicode scalars, in Normalization Form C (NFC), with no invisible or formatting characters.
    static func isPlain(_ text: String, limit: Int, allowsEmpty: Bool = false) -> Bool {
        // Swift String equality treats different canonical spellings as equal.
        guard allowsEmpty || !text.isEmpty, text.unicodeScalars.count <= limit,
              text.utf8.elementsEqual(text.precomposedStringWithCanonicalMapping.utf8) else { return false }
        return text.unicodeScalars.allSatisfy { scalar in
            guard !scalar.properties.isDefaultIgnorableCodePoint else { return false }
            switch scalar.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator, .privateUse, .unassigned, .surrogate:
                return false
            case .spaceSeparator:
                return scalar == " "
            default:
                return !CharacterSet.newlines.contains(scalar)
            }
        }
    }
}
