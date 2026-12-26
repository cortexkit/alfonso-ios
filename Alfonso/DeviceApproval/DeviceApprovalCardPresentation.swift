import Foundation
import SubcFed

/// One device-approval card the screens can show: a pending enrollment, a
/// pending removal or token rotation, or a held account merge.
enum DeviceApprovalSubject: Identifiable, Sendable {
    case enrollment(DeviceApprovalEnrollmentCard)
    case removal(DeviceApprovalRemovalCard)
    case merge(DeviceApprovalMergeCard)

    /// The family and operation id together, since the three families
    /// number their operations separately and can share an id.
    var id: String { "\(kind.rawValue):\(operationID)" }

    var operationID: String {
        switch self {
        case let .enrollment(card): return card.id
        case let .removal(card): return card.id
        case let .merge(card): return card.id
        }
    }

    var kind: DeviceApprovalNotice.Kind {
        switch self {
        case .enrollment: return .approval
        case .removal: return .removal
        case .merge: return .merge
        }
    }

    /// What the data layer allows on this card. Empty once it is resolved.
    var actions: [DeviceApprovalAction] {
        switch self {
        case let .enrollment(card): return card.actions
        case let .removal(card): return card.actions
        case let .merge(card): return card.actions
        }
    }

    var state: String {
        switch self {
        case let .enrollment(card): return card.view.state
        case let .removal(card): return card.view.state
        case let .merge(card): return card.view.state
        }
    }

    var isThisPhone: Bool {
        switch self {
        case let .enrollment(card): return card.isThisPhone
        case let .removal(card): return card.isThisPhone
        case .merge: return false
        }
    }

    var noticeID: String? {
        switch self {
        case let .enrollment(card): return card.noticeID
        case let .removal(card): return card.noticeID
        case let .merge(card): return card.noticeID
        }
    }
}

/// How a card ended, as far as this phone knows.
enum DeviceApprovalResolution: Equatable, Sendable {
    /// The account recorded this phone's own decision.
    case decidedHere(DeviceApprovalAction)
    /// It ended some other way: another device, its deadline, or the account.
    /// The state is the one the resolved notice or final view gave, or nil
    /// when the phone knows only that it is no longer pending.
    case ended(state: String?)
}

/// Writes times on the cards: the time alone today, the weekday within the
/// week either side, and the date beyond. Each follows the reader's 12 or
/// 24 hour setting.
struct DeviceApprovalClock {
    var now: Date
    var calendar: Calendar = .current
    var locale: Locale = .current
    var timeZone: TimeZone = .current

    /// For the end of a row: "14:30", "Fri 14:30" or "Jan 2, 14:30".
    func text(_ date: Date) -> String {
        switch distance(to: date) {
        case .today: format(date, "jmm")
        case .week: format(date, "EEEjmm")
        case .further: format(date, "dMMMjmm")
        }
    }

    /// Inside a sentence: "at 14:30", "on Friday at 14:30" or "on January 2 at 14:30".
    func moment(_ date: Date) -> String {
        let time = format(date, "jmm")
        return switch distance(to: date) {
        case .today: "at \(time)"
        case .week: "on \(format(date, "EEEE")) at \(time)"
        case .further: "on \(format(date, "dMMMM")) at \(time)"
        }
    }

    private enum Distance { case today, week, further }

    /// A weekday alone would be wrong for a day that is a week away.
    private func distance(to date: Date) -> Distance {
        var calendar = calendar
        calendar.timeZone = timeZone
        if calendar.isDate(date, inSameDayAs: now) { return .today }
        return abs(date.timeIntervalSince(now)) < 6 * 86_400 ? .week : .further
    }

    private func format(_ date: Date, _ template: String) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = locale
        formatter.timeZone = timeZone
        formatter.setLocalizedDateFormatFromTemplate(template)
        return formatter.string(from: date)
    }
}

/// What one device-approval card shows, worked out from the card's type and
/// fields alone. No text the service sent is shown as the app's own words;
/// the device name is the one piece of outside text, and it is shown quoted
/// as what the device calls itself.
struct DeviceApprovalCardPresentation: Equatable {
    /// A button on the card. None is drawn as the default choice.
    enum Button: Equatable {
        case approve, cancel, authorizeRemoval, cancelRemoval, vetoMerge
        /// Re-reads the account after an answer that may have been lost.
        /// It never sends the decision again.
        case checkAgain
    }

    struct Action: Equatable {
        let button: Button
        let title: String

        var isDestructive: Bool { button == .authorizeRemoval }
    }

    struct Row: Equatable {
        let label: String
        let value: String
    }

    let title: String
    /// What the device calls itself, already quoted. Untrusted text. Nil when
    /// there is no device, or when the name itself could be read as a code.
    let deviceName: String?
    /// The comparison code this phone computed from the device's keys. Only a
    /// removal shows one: a joining device's code has to be read from that
    /// device, so it must appear nowhere on this phone.
    let code: String?
    /// A sentence about the request, drawn under the device's name: what a
    /// merge does, which has no device, or what approving a computer pair lets
    /// that computer do.
    let summary: String?
    let rows: [Row]
    let deadline: String?
    /// Said while the account holds the request: the time is the earliest.
    let holdNote: String?
    /// The device an approval also removes.
    let predecessor: String?
    /// Why this card offers less than usual (it is about this phone, or this
    /// phone can't sign), or that this phone's first answer asks twice.
    let note: String?
    /// How this phone's last action on the card went, in plain words.
    let notice: String?
    /// How the card ended. A resolved card offers no buttons.
    let resolved: String?
    let actions: [Action]
    /// A merge links two accounts; every other card is about one device.
    var linksAccounts = false
    /// The note is about what the buttons do, so it is drawn below them.
    var isNoteBelowActions: Bool { note == Self.firstAnswerLine }

    var isResolved: Bool { resolved != nil }
    var buttons: [Button] { actions.map(\.button) }

    /// The presentation of `subject`.
    ///
    /// - Parameters:
    ///   - outcome: how this phone's last action on the card ended, if it
    ///     hasn't been shown and replaced since.
    ///   - resolution: how the card ended, when this phone knows it has.
    ///   - keyStatus: whether this phone can sign. A card offers no decision
    ///     while it can't, and says why. A phone without a key can: its first
    ///     answer makes one.
    ///   - predecessorName: the registry's name for the device an
    ///     enrollment replaces, when it lists one.
    ///   - isAlsoJoining: for a removal, whether the same device is asking to
    ///     join as well. It then has the same code in both requests, and this
    ///     card must not give away what the join asks the person to read from
    ///     the device.
    static func make(
        _ subject: DeviceApprovalSubject,
        outcome: DeviceApprovalActionOutcome? = nil,
        resolution: DeviceApprovalResolution? = nil,
        keyStatus: DeviceApprovalActionKeyStatus,
        predecessorName: String? = nil,
        isAlsoJoining: Bool = false,
        clock: DeviceApprovalClock
    ) -> DeviceApprovalCardPresentation {
        let ending = resolution ?? implicitResolution(subject, outcome: outcome)
        if let ending {
            return resolvedPresentation(subject, ending: ending, isAlsoJoining: isAlsoJoining, clock: clock)
        }
        let canSign: Bool
        let keyNote: String?
        switch keyStatus {
        case .successorRequired:
            canSign = false
            keyNote = "This phone can't answer this until it's added to your account again."
        case .unknown, .ready, .setupNeeded:
            canSign = true
            keyNote = nil
        }
        var actions = canSign ? orderedActions(subject) : []
        // Going ahead means typing the code, so only the no is left.
        if isAlsoJoining { actions.removeAll { $0.button == .authorizeRemoval } }
        if outcome == .outcomeUnknown {
            // The answer may already have landed, so nothing is offered that
            // could send it twice; Check again only reads.
            actions = [Action(button: .checkAgain, title: "Check again")]
        }
        let firstAnswerNote = keyStatus == .setupNeeded && outcome != .outcomeUnknown ? firstAnswerLine : nil
        let thisPhoneNote = subject.isThisPhone ? thisPhoneLine(subject) : nil

        switch subject {
        case let .enrollment(card):
            let noun = noun(platformName: card.platformName, roster: card.view.target.roster)
            return DeviceApprovalCardPresentation(
                title: card.isThisPhone ? "This phone is waiting to join your account"
                    : "\(article(noun)) wants to join your account",
                deviceName: joiningName(card.deviceName),
                code: nil,
                summary: card.view.target.roster == .pair ? pairLine : nil,
                rows: rows(signInMethod: card.signInMethod, platformName: card.platformName,
                           createdAt: card.createdAt, clock: clock),
                deadline: deadlineLine("Joins", at: card.deadline, held: card.automaticHold != nil,
                                       verb: "cancelled", clock: clock),
                holdNote: card.automaticHold == nil ? nil : holdLine,
                predecessor: card.predecessor.map { _ in
                    predecessorLine(name: predecessorName, roster: card.view.target.roster, thisPhone: card.isThisPhone)
                },
                note: keyNote ?? thisPhoneNote ?? firstAnswerNote,
                notice: outcome.flatMap(noticeLine),
                resolved: nil,
                actions: actions)
        case let .removal(card):
            let noun = noun(platformName: card.platformName, roster: card.view.target.roster)
            let isRotation = card.kind == "rotate-token"
            let title: String
            let lead: String
            if isRotation {
                title = card.isThisPhone ? "This phone's access token is being replaced"
                    : "\(article(noun))'s access token is being replaced"
                lead = "Replaces its access token"
            } else {
                title = card.isThisPhone ? "This phone is being removed from your account"
                    : "\(article(noun)) is being removed from your account"
                lead = card.isThisPhone ? "Removes this phone's access" : "Removes its access"
            }
            return DeviceApprovalCardPresentation(
                title: title,
                deviceName: quoted(card.deviceName),
                code: isAlsoJoining ? nil : card.comparisonCode,
                summary: nil,
                rows: rows(signInMethod: card.signInMethod, platformName: card.platformName,
                           createdAt: card.createdAt, clock: clock),
                deadline: deadlineLine(lead, at: card.deadline, held: card.automaticHold != nil,
                                       verb: "cancelled", clock: clock),
                holdNote: card.automaticHold == nil ? nil : holdLine,
                predecessor: nil,
                note: keyNote ?? thisPhoneNote ?? (isAlsoJoining ? alsoJoiningLine : firstAnswerNote),
                notice: outcome.flatMap(noticeLine),
                resolved: nil,
                actions: actions)
        case let .merge(card):
            return DeviceApprovalCardPresentation(
                title: "Two accounts are being linked",
                deviceName: nil,
                code: nil,
                summary: "Someone asked to link another account with yours. If it wasn't you, stop it.",
                rows: [Row(label: "Asked", value: clock.text(card.createdAt))],
                deadline: deadlineLine("Links them", at: card.deadline, held: card.automaticHold != nil,
                                       verb: "stopped", clock: clock),
                holdNote: card.automaticHold == nil ? nil : holdLine,
                predecessor: nil,
                note: keyNote ?? firstAnswerNote,
                notice: outcome.flatMap(noticeLine),
                resolved: nil,
                actions: actions,
                linksAccounts: true)
        }
    }

    // MARK: Pieces

    static let alsoJoiningLine = "This device is also asking to join your account. Answer that request first."

    static let firstAnswerLine = "The first time, this phone asks twice: "
        + "once to let Alfonso approve here, once for this request."

    static let holdLine = "This is the earliest time. It may be later."

    /// A pair is a computer joining with both of its parts, its connection
    /// to the other devices and its account key, under one code. The card
    /// says what that lets it do and nothing about keys or parts: the person
    /// approves one computer. The desktop's card uses the same words.
    static let pairLine = "Approving lets it use your account and connect to your other devices."

    /// A resolved card, or a done or settled outcome, ends the card.
    private static func implicitResolution(
        _ subject: DeviceApprovalSubject, outcome: DeviceApprovalActionOutcome?
    ) -> DeviceApprovalResolution? {
        if subject.state != "pending" { return .ended(state: subject.state) }
        switch outcome {
        case .done?, .settled?: return .ended(state: nil)
        default: return nil
        }
    }

    /// The card's buttons, Cancel first: the decision that only stops
    /// something comes before the one that lets something in.
    private static func orderedActions(_ subject: DeviceApprovalSubject) -> [Action] {
        let isRotation: Bool
        if case let .removal(card) = subject { isRotation = card.kind == "rotate-token" } else { isRotation = false }
        let order: [DeviceApprovalAction] = [.cancel, .cancelRemoval, .vetoMerge, .approve, .authorizeRemoval]
        return order.filter(subject.actions.contains).map { action in
            switch action {
            case .approve: return Action(button: .approve, title: "Approve")
            case .cancel: return Action(button: .cancel, title: "Cancel request")
            case .authorizeRemoval:
                return Action(button: .authorizeRemoval, title: isRotation ? "Replace now" : "Remove now")
            case .cancelRemoval:
                return Action(button: .cancelRemoval, title: isRotation ? "Cancel" : "Cancel removal")
            case .vetoMerge: return Action(button: .vetoMerge, title: "Stop linking")
            }
        }
    }

    private static func thisPhoneLine(_ subject: DeviceApprovalSubject) -> String {
        switch subject {
        case .enrollment:
            return "Another device has to approve this phone. If you didn't ask for this, cancel it."
        case .removal, .merge:
            return "If you didn't ask for this, cancel it."
        }
    }

    /// "computer" for a desktop platform, a machine or a computer pair,
    /// "device" otherwise.
    static func noun(platformName: String?, roster: DeviceApprovalRoster) -> String {
        platformName != nil || roster == .machine || roster == .pair ? "computer" : "device"
    }

    static func article(_ noun: String) -> String { "A \(noun)" }

    /// Device names are chosen by whoever enrolled the device, so they are
    /// quoted and never read as the app's own label. Hidden characters that
    /// break lines or change reading order show as visible codes.
    static func quoted(_ name: String) -> String { "\u{201C}\(VisibleCodes.display(name))\u{201D}" }

    /// The name of a device that wants to join, or nil when it holds as many
    /// digits as a code. A device knows its own code and chooses its own name,
    /// so the name could put the code on this phone, where nobody should be
    /// able to copy it from.
    static func joiningName(_ name: String) -> String? {
        let digits = name.unicodeScalars.count { (0...9).contains(Character($0).wholeNumberValue ?? -1) }
        return digits < DeviceApprovalConfirmation.codeLength ? quoted(name) : nil
    }

    static func signInName(_ method: String) -> String {
        switch method {
        case "email": return "Email"
        case "github": return "GitHub"
        case "passkey": return "Passkey"
        case "apple": return "Apple"
        case "google": return "Google"
        default: return "Not recorded"
        }
    }

    private static func rows(
        signInMethod: String, platformName: String?, createdAt: Date, clock: DeviceApprovalClock
    ) -> [Row] {
        var rows = [Row(label: "Sign-in", value: signInName(signInMethod))]
        if let platformName { rows.append(Row(label: "Platform", value: platformName)) }
        rows.append(Row(label: "Asked", value: clock.text(createdAt)))
        return rows
    }

    /// "Joins on Tuesday at 14:30 unless cancelled". While the account holds the
    /// request the time is only the earliest, and the line says so.
    private static func deadlineLine(
        _ lead: String, at deadline: Date, held: Bool, verb: String, clock: DeviceApprovalClock
    ) -> String {
        let moment = clock.moment(deadline)
        if held { return "\(lead) \(moment) at the earliest, unless \(verb)" }
        if deadline <= clock.now { return "\(lead) soon unless \(verb). It was due \(moment)" }
        return "\(lead) \(moment) unless \(verb)"
    }

    /// The predecessor is on the same roster as the device replacing it.
    private static func predecessorLine(name: String?, roster: DeviceApprovalRoster, thisPhone: Bool) -> String {
        let named = name.map(quoted) ?? "the \(roster == .machine ? "computer" : "device") it replaces"
        return thisPhone ? "When it joins, \(named) is removed." : "Approving also removes \(named)."
    }

    /// One plain sentence for how an action ended, or nil for nothing to say.
    static func noticeLine(_ outcome: DeviceApprovalActionOutcome) -> String? {
        switch outcome {
        case .done, .settled, .notSigned: return nil
        case .cardChanged: return "This request changed. Check it again before you decide."
        case .notRecorded: return "Your answer didn't reach your account. Nothing changed. You can try again."
        case .outcomeUnknown: return "Your answer may not have reached your account. Check again to see what happened."
        case .removalStored: return "Your account has this removal but hasn't finished it. Remove it again to finish."
        case .setupRequired: return refusalLine(.actionKeyRequired)
        case let .setupFailed(setup): return setupNotice(setup)
        case .successorRequired: return "This phone can't answer requests until it's added to your account again."
        case let .refused(refusal): return refusalLine(refusal)
        case let .failed(error): return failureLine(error)
        }
    }

    /// Why this phone's approval key couldn't be set up before an answer, or
    /// nil when there is nothing to say or the card says it already.
    static func setupNotice(_ outcome: DeviceApprovalSetupOutcome) -> String? {
        switch outcome {
        case .ready, .notSigned, .successorRequired: return nil
        case .contextMismatch: return "Something didn't match your account. Nothing was set up."
        case .outcomeUnknown: return "Set-up may not have finished. Try again."
        case .keyUnavailable: return "This phone couldn't make a key for approvals."
        case let .refused(refusal): return refusalLine(refusal)
        case let .failed(error):
            // An unreadable reply can come after the signed registration was
            // sent, so this can't claim nothing was set up.
            return failureLine(error)
        }
    }

    /// A call that failed without a refusal. A reply the app can't read is
    /// said apart from no reply at all: the account was reached, so "couldn't
    /// reach your account" would send the person checking their network.
    static func failureLine(_ error: DeviceApprovalCallError) -> String {
        switch error {
        case .notSignedIn: "This phone isn't signed in to an account."
        case .malformedReply: unreadableLine
        case .appTooOld: AppTooOld.sentence
        default: "Couldn't reach your account. Try again."
        }
    }

    static let unreadableLine = "Your account answered in a way this version of Alfonso can't read."

    static func refusalLine(_ refusal: DeviceApprovalRefusal) -> String {
        switch refusal {
        case .actionKeyConflict: return "This phone can't answer requests until it's added to your account again."
        case .devicePending: return "This phone is still waiting to be approved."
        case .accountNotActive: return "This account is no longer active."
        case .notAuthenticated: return "Your account didn't accept this phone's sign-in. Sign in again."
        case .signatureInvalid: return "Your account didn't accept the signature. Nothing changed."
        case .approverRemoved: return "This phone can no longer answer for this account."
        case .approverChanged, .challengeExpired, .challengeSpent: return "That took too long. Try again."
        case .operationNotFound: return "This request is gone."
        case .operationChanged: return "This request changed. Check it again before you decide."
        case .alreadyDecided: return "Someone already decided this."
        case .accountFull:
            return "Your account has no room for another device. Remove one you don't use, then approve this one again."
        case .retryLater: return "Your account is busy. Try again in a minute."
        case .sequenceExhausted: return "Your account can't take this right now. Nothing changed."
        case .actionKeyRequired, .invalidRequest, .payloadTooLarge, .other:
            return "Your account refused this. Nothing changed."
        }
    }

    // MARK: Resolved cards

    private static func resolvedPresentation(
        _ subject: DeviceApprovalSubject, ending: DeviceApprovalResolution, isAlsoJoining: Bool,
        clock: DeviceApprovalClock
    ) -> DeviceApprovalCardPresentation {
        let title: String
        var deviceName: String?
        var code: String?
        let facts: [Row]
        switch subject {
        case let .enrollment(card):
            title = card.isThisPhone ? "This phone's request to join" : "Request to join your account"
            deviceName = joiningName(card.deviceName)
            code = nil
            facts = rows(signInMethod: card.signInMethod, platformName: card.platformName,
                         createdAt: card.createdAt, clock: clock)
        case let .removal(card):
            let isRotation = card.kind == "rotate-token"
            title = isRotation ? "Access token replacement" : (card.isThisPhone ? "Removing this phone" : "Device removal")
            deviceName = quoted(card.deviceName)
            code = isAlsoJoining ? nil : card.comparisonCode
            facts = rows(signInMethod: card.signInMethod, platformName: card.platformName,
                         createdAt: card.createdAt, clock: clock)
        case let .merge(card):
            title = "Linking two accounts"
            facts = [Row(label: "Asked", value: clock.text(card.createdAt))]
        }
        return DeviceApprovalCardPresentation(
            title: title, deviceName: deviceName, code: code, summary: nil, rows: facts,
            deadline: nil, holdNote: nil, predecessor: nil, note: nil, notice: nil,
            resolved: resolvedLine(subject, ending: ending), actions: [])
    }

    static func resolvedLine(_ subject: DeviceApprovalSubject, ending: DeviceApprovalResolution) -> String {
        let isRotation: Bool
        if case let .removal(card) = subject { isRotation = card.kind == "rotate-token" } else { isRotation = false }
        switch ending {
        case let .decidedHere(action):
            switch action {
            case .approve:
                // A computer still has to hear of the approval, and looks for it only every few minutes.
                guard case let .enrollment(card) = subject,
                      noun(platformName: card.platformName, roster: card.view.target.roster) == "computer" else {
                    return "You approved it. It has joined your account."
                }
                return "You approved it. This computer is being added. That can take some minutes."
            case .cancel: return "You cancelled it. It won't join your account."
            case .authorizeRemoval:
                return isRotation ? "You replaced its access token." : "You removed it from your account."
            case .cancelRemoval:
                return isRotation ? "You cancelled it. Its access token stays the same."
                    : "You cancelled the removal. It keeps its access."
            case .vetoMerge: return "You stopped it. The accounts stay separate."
            }
        case let .ended(state):
            return endedLine(kind: subject.kind, state: state, isRotation: isRotation)
        }
    }

    /// How an operation ended, from its family and final state alone.
    static func endedLine(kind: DeviceApprovalNotice.Kind, state: String?, isRotation: Bool) -> String {
        switch (kind, state) {
        case (.approval, "active"?): return "It has joined your account."
        case (.approval, "cancelled"?): return "Cancelled. It didn't join your account."
        case (.removal, "cancelled"?):
            return isRotation ? "Cancelled. Its access token stays the same." : "Cancelled. It keeps its access."
        // While it's retiring, a device that hasn't heard of the removal yet may still answer it.
        case (.removal, "retiring"?): return "Removed from your account."
        case (.removal, "removed"?): return "Removed. It no longer has access."
        case (.removal, "rotated"?): return "Its access token was replaced."
        case (.removal, "superseded"?): return "A newer request replaced this one."
        case (.merge, "cancelled"?): return "Stopped. The accounts stay separate."
        case (.merge, "closing"?), (.merge, "merged"?): return "The accounts were linked."
        default: return "Already settled. Nothing to do here."
        }
    }
}

// MARK: - Code check

/// The sheet between a card's Approve or Remove now and the system prompt:
/// a local retype check before any challenge or biometric prompt is started.
struct DeviceApprovalConfirmation: Equatable {
    static let codeLength = 12

    let title: String
    let lead: String
    /// Nil for a joining device whose name could be read as a code.
    let deviceName: String?
    /// Only removals display the expected code. A join must be checked from
    /// the joining device's screen, not copied from the approving phone.
    let code: String?
    private let expectedCode: String
    let warning: String
    let confirmTitle: String
    let isDestructive: Bool
    /// Cancelling is explicit: a typing mistake alone never cancels a join.
    let otherTitle: String
    let otherCancelsRequest: Bool

    /// Compare every digit before deciding; never reveal a matching prefix.
    /// The expected code's length is checked too, so a malformed code refuses
    /// every entry instead of reading past its end.
    func matches(_ entry: String) -> Bool {
        let entered = Array(Self.ungroup(entry).utf8)
        let expected = Array(Self.ungroup(expectedCode).utf8)
        guard entered.count == Self.codeLength, expected.count == Self.codeLength,
              entered.allSatisfy({ (48...57).contains($0) }) else { return false }
        var difference: UInt8 = 0
        for index in 0..<Self.codeLength {
            difference |= entered[index] ^ expected[index]
        }
        return difference == 0
    }

    func mismatchMessage(for entry: String) -> String? {
        guard Self.ungroup(entry).count == Self.codeLength, !matches(entry) else { return nil }
        return "The code doesn't match. Check the code shown on \(deviceName ?? Self.unnamed)."
    }

    private static let unnamed = "the new device"

    private static func ungroup(_ entry: String) -> String {
        entry.replacingOccurrences(of: "-", with: "")
    }

    /// Use the joining screen's three groups of four, without truncating a
    /// paste: extra digits must not turn into a valid twelve-digit answer.
    static func groupedEntry(_ entry: String) -> String {
        ungroup(entry).enumerated().map { index, character in
            (index > 0 && index.isMultiple(of: 4) ? "-" : "") + String(character)
        }.joined()
    }

    static func make(_ subject: DeviceApprovalSubject, action: DeviceApprovalAction) -> DeviceApprovalConfirmation? {
        switch (subject, action) {
        case let (.enrollment(card), .approve):
            guard card.actions.contains(.approve) else { return nil }
            let name = DeviceApprovalCardPresentation.joiningName(card.deviceName)
            return DeviceApprovalConfirmation(
                title: "Check the code",
                lead: "Type the code shown on \(name ?? unnamed).",
                deviceName: name,
                code: nil,
                expectedCode: card.comparisonCode,
                warning: "Only approve if you asked to add this device. If you didn't, cancel the request.",
                confirmTitle: VerificationWords.approve,
                isDestructive: false,
                otherTitle: "Cancel request",
                otherCancelsRequest: true)
        case let (.removal(card), .authorizeRemoval):
            guard card.actions.contains(.authorizeRemoval) else { return nil }
            let isRotation = card.kind == "rotate-token"
            return DeviceApprovalConfirmation(
                title: isRotation ? "Replace its access token now?" : "Remove it now?",
                lead: "Retype the code below for \(DeviceApprovalCardPresentation.quoted(card.deviceName)).",
                deviceName: DeviceApprovalCardPresentation.quoted(card.deviceName),
                code: card.comparisonCode,
                expectedCode: card.comparisonCode,
                warning: "If you didn't ask for this, cancel the request instead. "
                    + (isRotation ? "Replacing its token makes it sign in again." : "Removing it stops its access right away."),
                confirmTitle: isRotation ? "Replace now" : "Remove now",
                isDestructive: true,
                otherTitle: "Not now",
                otherCancelsRequest: false)
        default:
            return nil
        }
    }
}

// MARK: - A key this phone doesn't have

/// The card that says this phone can't approve. A phone without any approval
/// key gets no card, because its first answer sets one up.
struct DeviceApprovalKeyPresentation: Equatable {
    let title: String
    let body: String

    /// Nil unless the account holds another key for this phone.
    static func make(_ status: DeviceApprovalActionKeyStatus) -> DeviceApprovalKeyPresentation? {
        switch status {
        case .successorRequired:
            // Making a new key here would be refused, and must not be tried:
            // only another device's approval can replace the key the account
            // holds for this phone.
            return DeviceApprovalKeyPresentation(
                title: "This phone can't approve",
                body: "Your account holds a different approval key for this phone. "
                    + "This phone can't approve or cancel requests until it's added to your account again.")
        case .unknown, .ready, .setupNeeded:
            return nil
        }
    }
}

// MARK: - Removing this phone

/// The Settings row that removes this phone from the account, and its sheet.
enum DeviceApprovalRemovePhonePresentation {
    static let rowTitle = "Remove this phone"
    static let sheetTitle = "Remove this phone from your account?"
    static let sheetBody = "It stops getting asks and notifications until it's added again."
    static let confirmTitle = "Remove this phone"
    static let keepTitle = "Keep it"

    /// What the row says after the attempt, or nil for nothing.
    static func outcomeLine(_ outcome: DeviceApprovalActionOutcome) -> String? {
        switch outcome {
        case .done, .settled: return "This phone was removed from your account."
        case .notSigned: return nil
        // Settings has no card that says it.
        case .setupFailed(.successorRequired): return DeviceApprovalCardPresentation.noticeLine(.successorRequired)
        case .notRecorded: return "The removal didn't reach your account. Nothing changed. You can try again."
        case .outcomeUnknown: return "The removal may not have reached your account. It hasn't been confirmed."
        case .removalStored: return "Your account has this removal but hasn't finished it. Try again to finish."
        case .cardChanged: return "Something changed on your account. Try again."
        default: return DeviceApprovalCardPresentation.noticeLine(outcome)
        }
    }
}

// MARK: - Tapped notifications

/// What the sheet a tapped security notification opens shows before, or
/// instead of, a card.
enum DeviceApprovalOpeningPresentation {
    static let checking = "Checking with your account\u{2026}"
    static let unavailable = "Couldn't check with your account. The request will show under the bell once this phone can check."

    /// The line for a notification whose request is no longer pending.
    static func settledLine(_ ending: DeviceApprovalEnding?) -> String {
        guard let ending else { return "This request is no longer waiting. Nothing to do here." }
        return DeviceApprovalCardPresentation.endedLine(kind: ending.kind, state: ending.state, isRotation: false)
    }
}
