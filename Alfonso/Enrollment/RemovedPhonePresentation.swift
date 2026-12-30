import Foundation

/// The words about what a phone loses when it leaves its account: in the sheet
/// that asks first, and on the sign-in page afterwards.
enum RemovedPhonePresentation {
    static let lostTitle = String(localized: .Enrollment.lostTitle)

    /// The amber box: one line for each thing, or none when nothing is lost.
    /// Every one is listed, because the person decides here whether they can do
    /// without them.
    static func lostLines(_ losses: AccountLosses) -> [String] {
        losses.lost.map { item in
            switch item {
            case .post(let text): String(localized: .Enrollment.lostToRoom(text: beginning(text, files: 0)))
            case .roomDraft(let text, let files): String(localized: .Enrollment.lostToRoom(text: beginning(text, files: files)))
            case .message(let name, let text, let files), .draft(let name, let text, let files):
                String(localized: .Enrollment.lostToFonso(name: fonso(name), text: beginning(text, files: files)))
            case .notes(let name, let count): String(localized: .Enrollment.lostNotes(name: fonso(name), count: count))
            case .answer: String(localized: .Enrollment.lostAnswer)
            case .voiceMessages(let count):
                String(localized: .Enrollment.lostVoice(count: count))
            }
        }
    }

    /// What is on its way isn't lost: only this phone won't hear about it.
    static func onTheWayLine(_ losses: AccountLosses) -> String? {
        guard !losses.onTheWay.isEmpty else { return nil }
        return String(localized: .Enrollment.onTheWay(list: names(of: losses.onTheWay).joined(separator: ", ")))
    }

    /// What stands on the card above the sign-in page.
    static func card(_ removal: AccountDeletionGate.Removal) -> String {
        let why = switch removal.reason {
        case .removedElsewhere: String(localized: .Enrollment.removedElsewhere)
        case .newPhone: String(localized: .Enrollment.newPhoneText)
        case .removedHere, .accountDeleted: failureTitle
        }
        var sentences = [why]
        let counts = removal.losses
        let lost = [
            counted(counts.messages, .Enrollment.countMessages(count: counts.messages)),
            counted(counts.drafts, .Enrollment.countDrafts(count: counts.drafts)),
            counted(counts.answers, .Enrollment.countAnswers(count: counts.answers)),
            counted(counts.notes, .Enrollment.noteCount(count: counts.notes)),
            counted(counts.voiceMessages, .Enrollment.countVoice(count: counts.voiceMessages)),
        ].compactMap { $0 }
        if let last = lost.last {
            let list = lost.count == 1 ? last
                : String(localized: .Enrollment.listTwo(first: lost.dropLast().joined(separator: ", "), second: last))
            sentences.append(String(localized: .Enrollment.lostList(list: list)))
        }
        if counts.onTheWay > 0 { sentences.append(String(localized: .Enrollment.othersUnknown(count: counts.onTheWay))) }
        return sentences.joined(separator: " ")
    }

    /// The page that stays when the phone couldn't leave the account.
    static let failureTitle = String(localized: .Enrollment.refusalRemoved)
    static let failureButton = String(localized: .Enrollment.signIn)

    // MARK: Pieces

    private static func counted(_ count: Int, _ words: LocalizedStringResource) -> String? {
        count > 0 ? String(localized: words) : nil
    }

    /// A name and a text are somebody else's words: on one line, and without the
    /// characters that turn the direction of what stands beside them.
    private static func fonso(_ name: String?) -> String? {
        name.flatMap { PushPayloadReader.displayText($0, limit: 80) }
    }

    private static func beginning(_ text: String, files: Int) -> String {
        // Far more than one line shows, so the page cuts it where the line ends.
        let line = text.split(whereSeparator: \.isNewline).joined(separator: " ")
        return PushPayloadReader.displayText(line, limit: 200) ?? String(localized: .Enrollment.fileCount(count: files))
    }

    /// Approvals carry their number in front. Other things that would read the
    /// same stand once, with the number behind.
    private static func names(of things: [ThingOnTheWay]) -> [String] {
        let approvals = things.count { $0 == .approval }
        var names: [String] = []
        if approvals > 0 { names.append(String(localized: .Enrollment.pendingApprovals(count: approvals))) }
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
        case .approval: String(localized: .Enrollment.pendingApprovals(count: 1))
        case .message(let name): String(localized: .Enrollment.pendingMessage(name: fonso(name)))
        case .post: String(localized: .Enrollment.pendingPost)
        case .answer: String(localized: .Enrollment.pendingAnswer)
        case .question: String(localized: .Enrollment.pendingQuestion)
        case .parking: String(localized: .Enrollment.pendingParking)
        case .openingAgain: String(localized: .Enrollment.pendingOpeningAgain)
        case .dismissal: String(localized: .Enrollment.pendingDismissal)
        case .notes(let name, let count): String(localized: .Enrollment.pendingNotes(count: count, name: fonso(name)))
        case .stoppingReply: String(localized: .Enrollment.pendingStoppingReply)
        case .doNotDisturb(let on): on ? String(localized: .Enrollment.pendingQuietOn) : String(localized: .Enrollment.pendingQuietOff)
        case .creatingRoom: String(localized: .Enrollment.pendingCreatingRoom)
        case .invitingToRoom: String(localized: .Enrollment.pendingInviting)
        case .removingFromRoom: String(localized: .Enrollment.pendingRemoving)
        case .leavingRoom: String(localized: .Enrollment.pendingLeavingRoom)
        case .endingRoom: String(localized: .Enrollment.pendingEndingRoom)
        case .agreeingToPost: String(localized: .Enrollment.pendingAgreeing)
        case .unmutingNotices: String(localized: .Enrollment.pendingUnmuting)
        case .command: String(localized: .Enrollment.pendingCommand)
        case .permission: String(localized: .Enrollment.pendingPermission)
        case .savedReset: String(localized: .Enrollment.pendingSavedReset)
        case .plan: String(localized: .Enrollment.pendingPlan)
        case .harnessMove: String(localized: .Enrollment.pendingHarnessMove)
        case .stoppingHarnessMove: String(localized: .Enrollment.pendingStoppingHarnessMove)
        case .somethingElse: String(localized: .Enrollment.pendingSomethingElse)
        }
    }
}
