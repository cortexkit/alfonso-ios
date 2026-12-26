import UIKit

/// The rooms screens' visual language, taken from the agent page's: warm
/// paper, cards with a hairline, and each agent's creature beside what it
/// says, in the creature's own colour. Every colour has a dark value too, as
/// the agent page's do.
enum RoomStyle {
    static let prose = ProseStyle(font: .systemFont(ofSize: 15.5), color: AgentPagePalette.UIColors.ink)
    @MainActor static let author = PaperText.font(13.5, weight: .semibold, design: .rounded)
    @MainActor static let title = PaperText.font(17, weight: .semibold, design: .serif)
    @MainActor static let line = PaperText.font(12.5, weight: .medium, design: .rounded)
    @MainActor static let meta = PaperText.font(12, weight: .medium, design: .rounded, monoDigits: true)

    /// The reader's own posts sit on a slightly deeper paper than everyone
    /// else's cards, on the right.
    static let mineFillUIColor = UIColor(
        light: UIColor(red: 0.925, green: 0.91, blue: 0.88, alpha: 1),
        dark: UIColor(red: 0.208, green: 0.196, blue: 0.180, alpha: 1))

    /// A colour of its own for something that has no creature, such as a
    /// room or an author the fleet doesn't list: the same every time for the
    /// same id, and pale enough to sit on paper.
    static func tint(for id: String) -> CreatureTint {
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
struct RoomAuthor: Equatable {
    let name: String
    let creature: UIImage?
    let tint: CreatureTint
    let isSelf: Bool

    static func == (lhs: RoomAuthor, rhs: RoomAuthor) -> Bool {
        lhs.name == rhs.name && lhs.creature === rhs.creature && lhs.tint == rhs.tint
            && lhs.isSelf == rhs.isSelf
    }
}


/// The words a room uses for its own events and for reactions, kept apart
/// from the views so they can be tested.
enum RoomWording {
    /// Names joined the way a sentence lists them: "ALF", "ALF and SUBC",
    /// "ALF, SUBC and BROCA", and past three, "ALF, SUBC and 6 others".
    static func names(_ names: [String]) -> String {
        var unique: [String] = []
        for name in names where !unique.contains(name) { unique.append(name) }
        switch unique.count {
        case 0: return "Someone"
        case 1: return unique[0]
        case 2: return "\(unique[0]) and \(unique[1])"
        case 3: return "\(unique[0]), \(unique[1]) and \(unique[2])"
        default: return "\(unique[0]), \(unique[1]) and \(unique.count - 2) others"
        }
    }

    /// The sentence for a line of room events. `authors` are the names of
    /// who caused each event, in order; `targets` the names each one acted
    /// on, where it acted on someone; `reasons` each event's reason, empty
    /// where it has none.
    static func systemLine(
        kind: String, authors: [String], targets: [String], reasons: [String], rsvps: [String]
    ) -> String {
        let who = names(authors)
        switch kind {
        case "enter", "joined": return "\(who) joined"
        case "leave":
            // The computer records a member the reader removed as that
            // member leaving, for the reason `removed_by_operator`.
            if !reasons.isEmpty, reasons.allSatisfy({ $0 == "removed_by_operator" }) {
                return "You removed \(who)"
            }
            return "\(who) left"
        case "invite":
            return targets.isEmpty ? "\(who) invited members" : "\(who) invited \(names(targets))"
        case "rsvp":
            if !rsvps.isEmpty, rsvps.allSatisfy({ $0 == "accepted" }) { return "\(who) accepted" }
            if !rsvps.isEmpty, rsvps.allSatisfy({ $0 == "declined" }) { return "\(who) declined" }
            return "\(who) replied to the invitation"
        case "stage_grant":
            return targets.isEmpty ? "\(who) gave the floor" : "\(who) gave the floor to \(names(targets))"
        case "stage_release": return "\(who) gave up the floor"
        case "starting": return "The meeting is starting"
        case "meeting_started": return "The meeting started"
        case "adjourn": return authors.isEmpty ? "The room was adjourned" : "\(who) adjourned the room"
        case "cancelled", "canceled":
            if reasons.contains("entry_quorum") {
                return "The meeting was cancelled: not enough members came"
            }
            return "The meeting was cancelled"
        case "seat_failed": return "A member couldn't join"
        default:
            let spaced = kind.replacingOccurrences(of: "_", with: " ")
            return authors.isEmpty ? spaced.prefix(1).uppercased() + spaced.dropFirst() : "\(who) · \(spaced)"
        }
    }

    /// The verb for a reaction, as in "ALF agreed".
    static func reactionVerb(_ kind: String) -> String {
        switch kind {
        case "ACK": "acknowledged"
        case "ACK_AGREE": "agreed"
        case "ACK_DISAGREE": "disagreed"
        case "ACK_ABSTAIN": "abstained"
        default: kind.lowercased().replacingOccurrences(of: "_", with: " ")
        }
    }

    static func reactionSymbol(_ kind: String) -> String {
        switch kind {
        case "ACK_AGREE": "hand.thumbsup.fill"
        case "ACK_DISAGREE": "hand.thumbsdown.fill"
        case "ACK_ABSTAIN": "minus.circle.fill"
        default: "checkmark.circle.fill"
        }
    }

    /// A day as the transcript names it: "Today", "Yesterday", the weekday
    /// within the past week, and otherwise the date.
    static func day(_ day: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        if calendar.isDate(day, inSameDayAs: now) { return "Today" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(day, inSameDayAs: yesterday) { return "Yesterday" }
        let days = calendar.dateComponents(
            [.day], from: calendar.startOfDay(for: day), to: calendar.startOfDay(for: now)).day ?? 0
        if days > 0 && days < 7 {
            return day.formatted(.dateTime.weekday(.wide))
        }
        if calendar.component(.year, from: day) == calendar.component(.year, from: now) {
            return day.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))
        }
        return day.formatted(.dateTime.day().month(.abbreviated).year())
    }

    /// When a room last had activity, for its row in the list.
    static func lastActivity(_ date: Date?, now: Date = Date()) -> String? {
        guard let date else { return nil }
        let seconds = now.timeIntervalSince(date)
        if seconds < 60 { return "just now" }
        if seconds < 3_600 { return "\(Int(seconds / 60)) min ago" }
        if seconds < 86_400 { return "\(Int(seconds / 3_600)) h ago" }
        let days = Int(seconds / 86_400)
        if days < 7 { return days == 1 ? "yesterday" : "\(days) days ago" }
        if days < 30 { return days < 14 ? "last week" : "\(days / 7) weeks ago" }
        return date.formatted(.dateTime.day().month(.abbreviated))
    }
}
