import UIKit

/// The rooms screens' visual language, taken from the agent page's: warm
/// paper, cards with a hairline, and each agent's creature beside what it
/// says, in the creature's own colour. Every colour has a dark value too, as
/// the agent page's do.
package enum RoomStyle {
    package static let prose = ProseStyle(font: .systemFont(ofSize: 15.5), color: AgentPagePalette.UIColors.ink)
    @MainActor package static let author = PaperText.font(13.5, weight: .semibold, design: .rounded)
    @MainActor package static let title = PaperText.font(17, weight: .semibold, design: .serif)
    @MainActor package static let line = PaperText.font(12.5, weight: .medium, design: .rounded)
    @MainActor package static let meta = PaperText.font(12, weight: .medium, design: .rounded, monoDigits: true)

    /// The reader's own posts sit on a slightly deeper paper than everyone
    /// else's cards, on the right.
    package static let mineFillUIColor = UIColor(
        light: UIColor(red: 0.925, green: 0.91, blue: 0.88, alpha: 1),
        dark: UIColor(red: 0.208, green: 0.196, blue: 0.180, alpha: 1))

    /// A colour of its own for something that has no creature, such as a
    /// room or an author the fleet doesn't list: the same every time for the
    /// same id, and pale enough to sit on paper.
    package static func tint(for id: String) -> CreatureTint {
        // FNV-1a: String.hashValue changes between launches, and a room
        // changing colour on every launch would read as a different room.
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in id.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01B3
        }
        return CreatureTint(hue: Double(hash % 360) / 360, accentSaturation: 0.5)
    }
}


/// Who wrote a post, as a room shows it.
package struct RoomAuthor: Equatable {
    package let name: String
    package let creature: UIImage?
    package let tint: CreatureTint
    package let isSelf: Bool
    /// Whether `name` is the app's "You" rather than a name, so that a
    /// sentence about the reader takes a form of its own.
    package var isCalledYou = false

    package static func == (lhs: RoomAuthor, rhs: RoomAuthor) -> Bool {
        lhs.name == rhs.name && lhs.creature === rhs.creature && lhs.tint == rhs.tint
            && lhs.isSelf == rhs.isSelf && lhs.isCalledYou == rhs.isCalledYou
    }

    package init(name: String, creature: UIImage?, tint: CreatureTint, isSelf: Bool, isCalledYou: Bool = false) {
        self.name = name
        self.creature = creature
        self.tint = tint
        self.isSelf = isSelf
        self.isCalledYou = isCalledYou
    }
}
