import Foundation

/// The words about what a phone loses when it leaves its account: in the sheet
/// that asks first, and on the sign-in page afterwards.
enum RemovedPhonePresentation {
    static let lostTitle = "Lost if you remove this phone"
    static let unknownFonso = "a Fonso"

    /// The amber box: one line for each thing, or none when nothing is lost.
    /// Every one is listed, because the person decides here whether they can do
    /// without them.
    static func lostLines(_ losses: AccountLosses) -> [String] {
        losses.lost.map { item in
            switch item {
            case .post(let text): "To a room: \(beginning(text, files: 0))"
            case .roomDraft(let text, let files): "To a room: \(beginning(text, files: files))"
            case .message(let name, let text, let files), .draft(let name, let text, let files):
                "To \(fonso(name)): \(beginning(text, files: files))"
            case .notes(let name, let count): "To \(fonso(name)): \(notes(count)) not sent"
            case .answer: "An answer you had begun"
            case .voiceMessages(let count):
                count == 1 ? "1 voice message that isn't text yet" : "\(count) voice messages that aren't text yet"
            }
        }
    }

    /// What is on its way isn't lost: only this phone won't hear about it.
    static func onTheWayLine(_ losses: AccountLosses) -> String? {
        guard !losses.onTheWay.isEmpty else { return nil }
        return "Still on the way. This phone won't hear what comes of it: \(names(of: losses.onTheWay).joined(separator: ", "))"
    }

    /// What stands on the card above the sign-in page.
    static func card(_ removal: AccountDeletionGate.Removal) -> String {
        let why = switch removal.reason {
        case .removedElsewhere: "This phone was removed from your account on another device."
        case .newPhone: "This is a new phone. Sign in and pair it with each computer again."
        case .removedHere, .accountDeleted: failureTitle
        }
        var sentences = [why]
        let counts = removal.losses
        let lost = [
            counted(counts.messages, "message", "messages"),
            counted(counts.drafts, "half-written message", "half-written messages"),
            counted(counts.answers, "half-written answer", "half-written answers"),
            counted(counts.notes, "note", "notes"),
            counted(counts.voiceMessages, "voice message", "voice messages"),
        ].compactMap { $0 }
        if let last = lost.last {
            let list = lost.count == 1 ? last : "\(lost.dropLast().joined(separator: ", ")) and \(last)"
            sentences.append("Not sent, and now lost: \(list).")
        }
        if counts.onTheWay == 1 {
            sentences.append("It isn't known whether 1 other thing you asked for was done.")
        } else if counts.onTheWay > 1 {
            sentences.append("It isn't known whether \(counts.onTheWay) other things you asked for were done.")
        }
        return sentences.joined(separator: " ")
    }

    /// The page that stays when the phone couldn't leave the account.
    static let failureTitle = "This phone was removed from your account."
    static let failureButton = "Sign in"

    // MARK: Pieces

    private static func counted(_ count: Int, _ one: String, _ many: String) -> String? {
        count > 0 ? "\(count) \(count == 1 ? one : many)" : nil
    }

    private static func notes(_ count: Int) -> String { count == 1 ? "1 note" : "\(count) notes" }

    /// A name and a text are somebody else's words: on one line, and without the
    /// characters that turn the direction of what stands beside them.
    private static func fonso(_ name: String?) -> String {
        name.flatMap { PushPayloadReader.displayText($0, limit: 80) } ?? unknownFonso
    }

    private static func beginning(_ text: String, files: Int) -> String {
        // Far more than one line shows, so the page cuts it where the line ends.
        let line = text.split(whereSeparator: \.isNewline).joined(separator: " ")
        return PushPayloadReader.displayText(line, limit: 200) ?? (files == 1 ? "1 file" : "\(files) files")
    }

    /// Approvals carry their number in front. Other things that would read the
    /// same stand once, with the number behind.
    private static func names(of things: [ThingOnTheWay]) -> [String] {
        let approvals = things.count { $0 == .approval }
        var names: [String] = []
        if approvals > 0 { names.append(approvals == 1 ? "your answer to an approval" : "\(approvals) approvals") }
        var counted: [(name: String, count: Int)] = []
        for thing in things.filter({ $0 != .approval }).sorted(by: { $0.rank < $1.rank }) {
            let name = name(of: thing)
            if let index = counted.firstIndex(where: { $0.name == name }) { counted[index].count += 1 }
            else { counted.append((name, 1)) }
        }
        return names + counted.map { $0.count == 1 ? $0.name : "\($0.name) (\($0.count))" }
    }

    private static func name(of thing: ThingOnTheWay) -> String {
        switch thing {
        case .approval: "your answer to an approval"
        case .message(let name): "a message to \(fonso(name))"
        case .post: "a post to a room"
        case .answer: "your answer to an ask"
        case .question: "your question about an ask"
        case .parking: "parking an ask"
        case .dismissal: "dismissing an ask"
        case .notes(let name, let count): "\(notes(count)) to \(fonso(name))"
        case .stoppingReply: "stopping a reply"
        case .doNotDisturb(let on): on ? "turning on Do not disturb" : "turning off Do not disturb"
        case .creatingRoom: "creating a room"
        case .invitingToRoom: "inviting a Fonso to a room"
        case .removingFromRoom: "removing a Fonso from a room"
        case .leavingRoom: "leaving a room"
        case .endingRoom: "ending a room"
        case .agreeingToPost: "agreeing to a post"
        case .unmutingNotices: "unmuting notices"
        case .command: "running a command"
        case .permission: "changing a permission"
        case .savedReset: "using a saved reset of a subscription"
        case .plan: "handing a plan to a Fonso"
        case .harnessMove: "moving a Fonso to another harness"
        case .stoppingHarnessMove: "stopping a Fonso's move to another harness"
        case .somethingElse: "something else you asked for"
        }
    }
}
