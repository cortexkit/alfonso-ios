import Foundation

/// Whom a room post addresses, which decides what urgency does to it.
enum RoomAddressing: Equatable {
    case nobody
    case members
    case everyone
}

/// Whom a room draft's mentions address. The names offered after an "@"
/// and the chips picking one writes are shared with the chat
/// (`Alfonso/Mentions`).
enum RoomMentions {
    /// The handle that reaches every member of the room.
    static let everyone = "all"

    /// Whom a draft addresses: everyone ("@all"), named members, or no one.
    /// An urgent post that addresses anyone wakes them at once, even in their
    /// quiet hours; on a post that addresses no one, urgency does nothing.
    static func addressing(of text: String, memberHandles: [String]) -> RoomAddressing {
        let draft = text as NSString
        if mentions(everyone, in: draft) { return .everyone }
        return memberHandles.contains { !$0.isEmpty && mentions($0, in: draft) } ? .members : .nobody
    }

    /// Whether `draft` mentions `handle` the way the prefrontal service's room
    /// service matches a mention: "@" and the name, comparing ASCII letters
    /// without case, not right after a letter, digit or "_", and not followed
    /// by a letter, digit, "_", "-" or a combining mark. So "@all," counts,
    /// and "x@all", "@all-hands" and "@allison" don't.
    static func mentions(_ handle: String, in draft: NSString) -> Bool {
        let target = Array(("@" + handle).utf16)
        let count = target.count
        guard count > 1, draft.length >= count else { return false }
        for start in 0...(draft.length - count) {
            guard (0..<count).allSatisfy({ asciiLower(draft.character(at: start + $0)) == asciiLower(target[$0]) })
            else { continue }
            let before = start > 0 ? draft.character(at: start - 1) : nil
            let end = start + count
            let after = end < draft.length ? draft.character(at: end) : nil
            if !(before.map(isWordUnit) ?? false), !(after.map(continuesName) ?? false) { return true }
        }
        return false
    }

    private static func asciiLower(_ unit: unichar) -> unichar {
        (0x41...0x5A).contains(unit) ? unit + 0x20 : unit
    }

    /// A letter, digit or "_": a mention right after one is part of a word.
    /// Combining marks are left out here, because Foundation's alphanumerics
    /// include them and the room service counts them only after a name.
    private static func isWordUnit(_ unit: unichar) -> Bool {
        guard let scalar = Unicode.Scalar(unit) else { return false }
        return wordCharacters.contains(scalar) || scalar == "_"
    }

    private static let wordCharacters = CharacterSet.alphanumerics.subtracting(.nonBaseCharacters)

    /// A character that would carry a name on: a letter, digit, "_", "-" or
    /// a combining mark.
    private static func continuesName(_ unit: unichar) -> Bool {
        guard let scalar = Unicode.Scalar(unit) else { return false }
        return isWordUnit(unit) || scalar == "-" || CharacterSet.nonBaseCharacters.contains(scalar)
    }
}
