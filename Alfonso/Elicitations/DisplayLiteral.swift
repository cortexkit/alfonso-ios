import Foundation

/// A text from outside, for display only: a character that nobody can see, or that turns the order of the others around,
/// is written out as `\u{202E}`. Bytes that are signed or sent never pass through here.
///
/// A permission card needs none of this. SignedKit writes such characters out itself, and such a card can only be declined.
enum DisplayLiteral {
    static func text(_ text: String) -> String {
        var result = ""
        for scalar in text.unicodeScalars {
            if isSafe(scalar) {
                result.unicodeScalars.append(scalar)
            } else {
                result += "\\u{\(String(scalar.value, radix: 16, uppercase: true))}"
            }
        }
        return result
    }

    private static func isSafe(_ scalar: Unicode.Scalar) -> Bool {
        guard scalar.properties.generalCategory != .control else { return false }
        switch scalar.value {
        case 0x061C, 0x200E...0x200F, 0x2028...0x2029, 0x202A...0x202E, 0x2066...0x2069: return false
        default: return true
        }
    }
}
