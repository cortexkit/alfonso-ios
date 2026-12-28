import Foundation

/// The words a room uses for its own events and for reactions, kept apart
/// from the views so they can be tested.
enum RoomWording {
    /// Names joined the way a sentence lists them: "ALE", "ALE and SUKI",
    /// "ALE, SUKI and BROOK", and past three, "ALE, SUKI and 6 others".
    /// Nil when there is no name, so that a sentence about "someone" can be written as a whole.
    static func names(_ names: [String]) -> String? {
        var unique: [String] = []
        for name in names where !unique.contains(name) { unique.append(name) }
        switch unique.count {
        case 0: return nil
        case 1: return unique[0]
        case 2: return String(localized: .Rooms.listTwo(first: unique[0], second: unique[1]))
        case 3: return String(localized: .Rooms.listThree(first: unique[0], second: unique[1], third: unique[2]))
        default: return String(localized: .Rooms.roomAndOthers(list: "\(unique[0]), \(unique[1])", count: unique.count - 2))
        }
    }

    /// The sentence for a line of room events. `authors` are the names of
    /// who caused each event, in order; `targets` the names each one acted
    /// on, where it acted on someone; `reasons` each event's reason, empty
    /// where it has none. `byReader` says that the reader alone caused the
    /// events, and `toReader` that they acted on the reader alone: those
    /// sentences are written as a whole. A list with more names keeps "You" in it.
    static func systemLine(
        kind: String, authors: [String], targets: [String], reasons: [String], rsvps: [String],
        byReader: Bool = false, toReader: Bool = false
    ) -> String {
        let who = names(authors)
        switch kind {
        case "enter", "joined":
            return String(localized: byReader ? .Rooms.roomYouJoined : .Rooms.roomJoined(who: who))
        case "leave":
            // The computer records a member the reader removed as that
            // member leaving, for the reason `removed_by_operator`.
            if !reasons.isEmpty, reasons.allSatisfy({ $0 == "removed_by_operator" }) {
                return String(localized: .Rooms.roomRemoved(who: who))
            }
            return String(localized: byReader ? .Rooms.roomYouLeft : .Rooms.roomLeft(who: who))
        case "invite":
            guard let whom = names(targets) else {
                return String(localized: byReader ? .Rooms.roomYouInvitedMembers : .Rooms.roomInvitedMembers(who: who))
            }
            if byReader { return String(localized: .Rooms.roomYouInvited(whom: whom)) }
            return String(localized: toReader ? .Rooms.roomInvitedReader(who: who) : .Rooms.roomInvited(who: who, whom: whom))
        case "rsvp":
            if !rsvps.isEmpty, rsvps.allSatisfy({ $0 == "accepted" }) {
                return String(localized: byReader ? .Rooms.roomYouAccepted : .Rooms.roomAccepted(who: who))
            }
            if !rsvps.isEmpty, rsvps.allSatisfy({ $0 == "declined" }) {
                return String(localized: byReader ? .Rooms.roomYouDeclined : .Rooms.roomDeclined(who: who))
            }
            return String(localized: byReader ? .Rooms.roomYouReplied : .Rooms.roomReplied(who: who))
        case "stage_grant":
            guard let whom = names(targets) else {
                return String(localized: byReader ? .Rooms.roomYouGaveFloor : .Rooms.roomGaveFloor(who: who))
            }
            if byReader { return String(localized: .Rooms.roomYouGaveFloorTo(whom: whom)) }
            return String(localized: toReader ? .Rooms.roomGaveFloorToReader(who: who) : .Rooms.roomGaveFloorTo(who: who, whom: whom))
        case "stage_release":
            return String(localized: byReader ? .Rooms.roomYouGaveUpFloor : .Rooms.roomGaveUpFloor(who: who))
        case "starting": return String(localized: .Rooms.roomStarting)
        case "meeting_started": return String(localized: .Rooms.roomBegan)
        case "adjourn":
            guard let who else { return String(localized: .Rooms.roomWasAdjourned) }
            return String(localized: byReader ? .Rooms.roomYouAdjourned : .Rooms.roomAdjournedBy(who: who))
        case "cancelled", "canceled":
            if reasons.contains("entry_quorum") {
                return String(localized: .Rooms.roomCancelledQuorum)
            }
            return String(localized: .Rooms.roomCancelled)
        case "seat_failed": return String(localized: .Rooms.roomSeatFailed)
        default:
            let spaced = kind.replacingOccurrences(of: "_", with: " ")
            guard let who else { return spaced.prefix(1).uppercased() + spaced.dropFirst() }
            return "\(who) · \(spaced)"
        }
    }

    /// The sentence for a reaction, as in "ALE agreed". `byReader` says that
    /// nobody but the reader reacted this way. A kind the app doesn't know is
    /// shown as the computer spells it.
    static func reaction(_ kind: String, by who: String, byReader: Bool) -> String {
        switch kind {
        case "ACK": String(localized: byReader ? .Rooms.reactionYouAcknowledged : .Rooms.reactionAcknowledged(who: who))
        case "ACK_AGREE": String(localized: byReader ? .Rooms.reactionYouAgreed : .Rooms.reactionAgreed(who: who))
        case "ACK_DISAGREE": String(localized: byReader ? .Rooms.reactionYouDisagreed : .Rooms.reactionDisagreed(who: who))
        case "ACK_ABSTAIN": String(localized: byReader ? .Rooms.reactionYouAbstained : .Rooms.reactionAbstained(who: who))
        default: "\(who) \(kind.lowercased().replacingOccurrences(of: "_", with: " "))"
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
        if calendar.isDate(day, inSameDayAs: now) { return String(localized: .Rooms.dayToday) }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(day, inSameDayAs: yesterday) { return String(localized: .Rooms.dayYesterday) }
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
        if seconds < 60 { return String(localized: .Rooms.ageJustNow) }
        if seconds < 3_600 { return String(localized: .Rooms.ageMinAgo(minutes: Int(seconds / 60))) }
        if seconds < 86_400 { return String(localized: .Rooms.ageHAgo(hours: Int(seconds / 3_600))) }
        let days = Int(seconds / 86_400)
        if days < 7 { return days == 1 ? String(localized: .Rooms.ageYesterday) : String(localized: .Rooms.ageDaysAgo(n: days)) }
        if days < 30 { return days < 14 ? String(localized: .Rooms.ageLastWeek) : String(localized: .Rooms.ageWeeksAgo(count: days / 7)) }
        return date.formatted(.dateTime.day().month(.abbreviated))
    }
}
