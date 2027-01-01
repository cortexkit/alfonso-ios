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
        case .today: String(localized: .DeviceApproval.momentToday(time: time))
        case .week: String(localized: .DeviceApproval.momentDay(day: format(date, "EEEE"), time: time))
        case .further: String(localized: .DeviceApproval.momentDay(day: format(date, "dMMMM"), time: time))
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
    /// What cancelling costs the device that wants to join, said before anybody presses it. Drawn below the buttons.
    var cancelNote: String?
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
        hasJoined: Bool = false,
        clock: DeviceApprovalClock
    ) -> DeviceApprovalCardPresentation {
        let ending = resolution ?? implicitResolution(subject, outcome: outcome)
        if let ending {
            return resolvedPresentation(subject, ending: ending, isAlsoJoining: isAlsoJoining, hasJoined: hasJoined, clock: clock)
        }
        let canSign: Bool
        let keyNote: String?
        switch keyStatus {
        case .successorRequired:
            canSign = false
            keyNote = String(localized: .DeviceApproval.answerAfterReadding)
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
            actions = [Action(button: .checkAgain, title: String(localized: .DeviceApproval.deviceCheckAgain))]
        }
        let firstAnswerNote = keyStatus == .setupNeeded && outcome != .outcomeUnknown ? firstAnswerLine : nil
        let thisPhoneNote = subject.isThisPhone ? thisPhoneLine(subject) : nil

        switch subject {
        case let .enrollment(card):
            let computer = isComputer(platformName: card.platformName, roster: card.view.target.roster)
            return DeviceApprovalCardPresentation(
                title: card.isThisPhone ? String(localized: .DeviceApproval.deviceJoinsThis)
                    : computer ? String(localized: .DeviceApproval.joinsTitleComputer)
                    : String(localized: .DeviceApproval.joinsTitleDevice),
                deviceName: joiningName(card.deviceName),
                code: nil,
                summary: card.view.target.roster == .pair ? pairLine : nil,
                rows: rows(signInMethod: card.signInMethod, platformName: card.platformName,
                           createdAt: card.createdAt, clock: clock),
                deadline: deadlineLine(.joins, at: card.deadline, held: card.automaticHold != nil, clock: clock),
                holdNote: card.automaticHold == nil ? nil : holdLine,
                predecessor: card.predecessor.map { _ in
                    predecessorLine(name: predecessorName, roster: card.view.target.roster, thisPhone: card.isThisPhone)
                },
                note: keyNote ?? thisPhoneNote ?? firstAnswerNote,
                notice: outcome.flatMap(noticeLine),
                resolved: nil,
                actions: actions,
                cancelNote: actions.contains { $0.button == .cancel } ? String(localized: .DeviceApproval.cancelCostsADay) : nil)
        case let .removal(card):
            let computer = isComputer(platformName: card.platformName, roster: card.view.target.roster)
            let isRotation = card.kind == "rotate-token"
            let title: String
            let happens: AtDeadline
            if isRotation {
                title = card.isThisPhone ? String(localized: .DeviceApproval.deviceTokenThis)
                    : computer ? String(localized: .DeviceApproval.tokenTitleComputer)
                    : String(localized: .DeviceApproval.tokenTitleDevice)
                happens = .replacesToken
            } else {
                title = card.isThisPhone ? String(localized: .DeviceApproval.deviceRemovedThis)
                    : computer ? String(localized: .DeviceApproval.removalTitleComputer)
                    : String(localized: .DeviceApproval.removalTitleDevice)
                happens = card.isThisPhone ? .removesThisPhone : .removes
            }
            return DeviceApprovalCardPresentation(
                title: title,
                deviceName: quoted(card.deviceName),
                code: isAlsoJoining ? nil : card.comparisonCode,
                summary: nil,
                rows: rows(signInMethod: card.signInMethod, platformName: card.platformName,
                           createdAt: card.createdAt, clock: clock),
                deadline: deadlineLine(happens, at: card.deadline, held: card.automaticHold != nil, clock: clock),
                holdNote: card.automaticHold == nil ? nil : holdLine,
                predecessor: nil,
                note: keyNote ?? thisPhoneNote ?? (isAlsoJoining ? alsoJoiningLine : firstAnswerNote),
                notice: outcome.flatMap(noticeLine),
                resolved: nil,
                actions: actions)
        case let .merge(card):
            return DeviceApprovalCardPresentation(
                title: String(localized: .DeviceApproval.deviceLinks),
                deviceName: nil,
                code: nil,
                summary: String(localized: .DeviceApproval.deviceLinksText),
                rows: [Row(label: String(localized: .DeviceApproval.delAsked), value: clock.text(card.createdAt))],
                deadline: deadlineLine(.links, at: card.deadline, held: card.automaticHold != nil, clock: clock),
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

    static let alsoJoiningLine = String(localized: .DeviceApproval.deviceSameJoins)

    static let firstAnswerLine = String(localized: .DeviceApproval.firstAnswerNote)

    static let holdLine = String(localized: .DeviceApproval.earliestTimeNote)

    /// A pair is a computer joining with both of its parts, its connection
    /// to the other devices and its account key, under one code. The card
    /// says what that lets it do and nothing about keys or parts: the person
    /// approves one computer. The desktop's card uses the same words.
    static let pairLine = String(localized: .DeviceApproval.deviceWholeComputer)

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
            case .approve: return Action(button: .approve, title: String(localized: .DeviceApproval.actApprove))
            case .cancel: return Action(button: .cancel, title: String(localized: .DeviceApproval.deviceCancelRequest))
            case .authorizeRemoval:
                return Action(button: .authorizeRemoval, title: isRotation ? String(localized: .DeviceApproval.deviceReplaceNow) : String(localized: .DeviceApproval.deviceRemoveNow))
            case .cancelRemoval:
                return Action(button: .cancelRemoval, title: isRotation ? String(localized: .DeviceApproval.cancel) : String(localized: .DeviceApproval.deviceCancelRemoval))
            case .vetoMerge: return Action(button: .vetoMerge, title: String(localized: .DeviceApproval.deviceStopLink))
            }
        }
    }

    private static func thisPhoneLine(_ subject: DeviceApprovalSubject) -> String {
        switch subject {
        case .enrollment:
            return String(localized: .DeviceApproval.waitingText)
        case .removal, .merge:
            return String(localized: .DeviceApproval.deviceNotYou)
        }
    }

    /// Whether the cards call it a computer: a desktop platform, a machine or a
    /// computer pair. They call everything else a device.
    private static func isComputer(platformName: String?, roster: DeviceApprovalRoster) -> Bool {
        platformName != nil || roster == .machine || roster == .pair
    }

    /// Device names are chosen by whoever enrolled the device, so they are
    /// quoted and never read as the app's own label. Hidden characters that
    /// break lines or change reading order show as visible codes.
    static func quoted(_ name: String) -> String { String(localized: .DeviceApproval.quotedName(name: VisibleCodes.display(name))) }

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
        case "email": return String(localized: .DeviceApproval.signInWayEmail)
        case "github": return "GitHub"
        case "passkey": return String(localized: .DeviceApproval.signInWayPasskey)
        case "apple": return "Apple"
        case "google": return "Google"
        default: return String(localized: .DeviceApproval.signInWayUnknown)
        }
    }

    private static func rows(
        signInMethod: String, platformName: String?, createdAt: Date, clock: DeviceApprovalClock
    ) -> [Row] {
        var rows = [Row(label: String(localized: .DeviceApproval.signInLabel), value: signInName(signInMethod))]
        if let platformName { rows.append(Row(label: String(localized: .DeviceApproval.platformLabel), value: platformName)) }
        rows.append(Row(label: String(localized: .DeviceApproval.delAsked), value: clock.text(createdAt)))
        return rows
    }

    /// What the account does by itself at the deadline, unless somebody stops it.
    private enum AtDeadline { case joins, replacesToken, removesThisPhone, removes, links }

    /// "Joins on Tuesday at 14:30 unless cancelled". While the account holds the
    /// request the time is only the earliest, and the line says so.
    private static func deadlineLine(
        _ happens: AtDeadline, at deadline: Date, held: Bool, clock: DeviceApprovalClock
    ) -> String {
        let moment = clock.moment(deadline)
        let overdue = deadline <= clock.now
        switch happens {
        case .joins:
            if held { return String(localized: .DeviceApproval.joinsEarliest(time: moment)) }
            return String(localized: overdue ? .DeviceApproval.joinsOverdue(time: moment)
                : .DeviceApproval.joinsUnlessCancelled(time: moment))
        case .replacesToken:
            if held { return String(localized: .DeviceApproval.replacesTokenEarliest(time: moment)) }
            return String(localized: overdue ? .DeviceApproval.replacesTokenOverdue(time: moment)
                : .DeviceApproval.replacesTokenUnlessCancelled(time: moment))
        case .removesThisPhone:
            if held { return String(localized: .DeviceApproval.removesThisEarliest(time: moment)) }
            return String(localized: overdue ? .DeviceApproval.removesThisOverdue(time: moment)
                : .DeviceApproval.removesThisUnlessCancelled(time: moment))
        case .removes:
            if held { return String(localized: .DeviceApproval.removesEarliest(time: moment)) }
            return String(localized: overdue ? .DeviceApproval.removesOverdue(time: moment)
                : .DeviceApproval.removesUnlessCancelled(time: moment))
        case .links:
            if held { return String(localized: .DeviceApproval.linksEarliest(time: moment)) }
            return String(localized: overdue ? .DeviceApproval.linksOverdue(time: moment)
                : .DeviceApproval.linksUnlessStopped(time: moment))
        }
    }

    /// The predecessor is on the same roster as the device replacing it.
    private static func predecessorLine(name: String?, roster: DeviceApprovalRoster, thisPhone: Bool) -> String {
        let computer = roster == .machine
        if let name = name.map(quoted) {
            return String(localized: thisPhone ? .DeviceApproval.deviceAlsoRemovesThis(name: name)
                : .DeviceApproval.deviceAlsoRemoves(name: name))
        }
        if thisPhone {
            return String(localized: computer ? .DeviceApproval.deviceAlsoRemovesThisTheComputer
                : .DeviceApproval.deviceAlsoRemovesThisTheDevice)
        }
        return String(localized: computer ? .DeviceApproval.deviceAlsoRemovesTheComputer
            : .DeviceApproval.deviceAlsoRemovesTheDevice)
    }

    /// One plain sentence for how an action ended, or nil for nothing to say.
    static func noticeLine(_ outcome: DeviceApprovalActionOutcome) -> String? {
        switch outcome {
        case .done, .settled, .notSigned: return nil
        case .cardChanged: return String(localized: .DeviceApproval.deviceChanged)
        case .notRecorded: return String(localized: .DeviceApproval.deviceNotArrived)
        case .outcomeUnknown: return String(localized: .DeviceApproval.deviceMayHaveArrived)
        case .removalStored: return String(localized: .DeviceApproval.deviceNotFinished)
        case .setupRequired: return refusalLine(.actionKeyRequired)
        case let .setupFailed(setup): return setupNotice(setup)
        case .onlyFromAnotherDevice: return String(localized: .DeviceApproval.leaveOnlyElsewhere)
        case .successorRequired: return String(localized: .DeviceApproval.cannotAnswerUntilReadded)
        case let .refused(refusal): return refusalLine(refusal)
        case let .failed(error): return failureLine(error)
        }
    }

    /// Why this phone's approval key couldn't be set up before an answer, or
    /// nil when there is nothing to say or the card says it already.
    static func setupNotice(_ outcome: DeviceApprovalSetupOutcome) -> String? {
        switch outcome {
        case .ready, .notSigned, .successorRequired: return nil
        case .contextMismatch: return String(localized: .DeviceApproval.keyMismatch)
        case .outcomeUnknown: return String(localized: .DeviceApproval.keyNotFinished)
        case .keyUnavailable: return String(localized: .DeviceApproval.keyNotMade)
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
        case .notSignedIn: String(localized: .DeviceApproval.deviceNotSignedIn)
        case .malformedReply: unreadableLine
        case .appTooOld: AppTooOld.sentence
        default: String(localized: .DeviceApproval.joiningNoConnection)
        }
    }

    static let unreadableLine = String(localized: .DeviceApproval.deviceUnreadableReply)

    static func refusalLine(_ refusal: DeviceApprovalRefusal) -> String {
        switch refusal {
        case .actionKeyConflict: return String(localized: .DeviceApproval.cannotAnswerUntilReadded)
        case .devicePending: return String(localized: .DeviceApproval.stillWaiting)
        case .accountNotActive: return String(localized: .DeviceApproval.refusalNotActive)
        case .notAuthenticated: return String(localized: .DeviceApproval.accountSignInAgain)
        case .signatureInvalid: return String(localized: .DeviceApproval.deviceSignatureRefused)
        case .approverRemoved: return String(localized: .DeviceApproval.devicePhoneRemoved)
        case .approverChanged, .challengeExpired, .challengeSpent: return String(localized: .DeviceApproval.troubleExpired)
        case .operationNotFound: return String(localized: .DeviceApproval.refusalRequestGone)
        case .operationChanged: return String(localized: .DeviceApproval.deviceChanged)
        case .alreadyDecided: return String(localized: .DeviceApproval.deviceDecided)
        case .accountFull:
            return String(localized: .DeviceApproval.deviceNoRoom)
        case .retryLater: return String(localized: .DeviceApproval.deviceBusy)
        case .sequenceExhausted: return String(localized: .DeviceApproval.deviceNotNow)
        case .actionKeyRequired, .invalidRequest, .payloadTooLarge, .other:
            return String(localized: .DeviceApproval.refusalOther)
        }
    }

    // MARK: Resolved cards

    private static func resolvedPresentation(
        _ subject: DeviceApprovalSubject, ending: DeviceApprovalResolution, isAlsoJoining: Bool,
        hasJoined: Bool, clock: DeviceApprovalClock
    ) -> DeviceApprovalCardPresentation {
        let title: String
        var deviceName: String?
        var code: String?
        let facts: [Row]
        switch subject {
        case let .enrollment(card):
            title = card.isThisPhone ? String(localized: .DeviceApproval.deviceTitleJoinThis) : String(localized: .DeviceApproval.deviceTitleJoin)
            deviceName = joiningName(card.deviceName)
            code = nil
            facts = rows(signInMethod: card.signInMethod, platformName: card.platformName,
                         createdAt: card.createdAt, clock: clock)
        case let .removal(card):
            let isRotation = card.kind == "rotate-token"
            title = isRotation ? String(localized: .DeviceApproval.deviceTitleToken) : (card.isThisPhone ? String(localized: .DeviceApproval.deviceTitleRemoveThis) : String(localized: .DeviceApproval.deviceTitleRemove))
            deviceName = quoted(card.deviceName)
            code = isAlsoJoining ? nil : card.comparisonCode
            facts = rows(signInMethod: card.signInMethod, platformName: card.platformName,
                         createdAt: card.createdAt, clock: clock)
        case let .merge(card):
            title = String(localized: .DeviceApproval.deviceTitleLink)
            facts = [Row(label: String(localized: .DeviceApproval.delAsked), value: clock.text(card.createdAt))]
        }
        return DeviceApprovalCardPresentation(
            title: title, deviceName: deviceName, code: code, summary: nil, rows: facts,
            deadline: nil, holdNote: nil, predecessor: nil, note: nil, notice: nil,
            resolved: resolvedLine(subject, ending: ending, hasJoined: hasJoined), actions: [])
    }

    static func resolvedLine(_ subject: DeviceApprovalSubject, ending: DeviceApprovalResolution, hasJoined: Bool) -> String {
        let isRotation: Bool
        if case let .removal(card) = subject { isRotation = card.kind == "rotate-token" } else { isRotation = false }
        switch ending {
        case let .decidedHere(action):
            switch action {
            case .approve:
                // A computer still has to hear of the approval, and looks for it only every few minutes.
                guard !hasJoined, case let .enrollment(card) = subject,
                      isComputer(platformName: card.platformName, roster: card.view.target.roster) else {
                    return String(localized: .DeviceApproval.youJoined)
                }
                return String(localized: .DeviceApproval.youJoinedSoon)
            case .cancel: return String(localized: .DeviceApproval.youNotJoined)
            case .authorizeRemoval:
                return isRotation ? String(localized: .DeviceApproval.youReplaced) : String(localized: .DeviceApproval.youRemoved)
            case .cancelRemoval:
                return isRotation ? String(localized: .DeviceApproval.youKeptToken)
                    : String(localized: .DeviceApproval.youKept)
            case .vetoMerge: return String(localized: .DeviceApproval.youStoppedLink)
            }
        case let .ended(state):
            return endedLine(kind: subject.kind, state: state, isRotation: isRotation)
        }
    }

    /// How an operation ended, from its family and final state alone.
    static func endedLine(kind: DeviceApprovalNotice.Kind, state: String?, isRotation: Bool) -> String {
        switch (kind, state) {
        case (.approval, "active"?): return String(localized: .DeviceApproval.itJoined)
        case (.approval, "cancelled"?): return String(localized: .DeviceApproval.itNotJoined)
        case (.removal, "cancelled"?):
            return isRotation ? String(localized: .DeviceApproval.itKeptToken) : String(localized: .DeviceApproval.itKept)
        // While it's retiring, a device that hasn't heard of the removal yet may still answer it.
        case (.removal, "retiring"?): return String(localized: .DeviceApproval.itRemoved)
        case (.removal, "removed"?): return String(localized: .DeviceApproval.itRemovedForGood)
        case (.removal, "rotated"?): return String(localized: .DeviceApproval.itReplaced)
        case (.removal, "superseded"?): return String(localized: .DeviceApproval.itSuperseded)
        case (.merge, "cancelled"?): return String(localized: .DeviceApproval.itStoppedLink)
        case (.merge, "closing"?), (.merge, "merged"?): return String(localized: .DeviceApproval.itLinked)
        default: return String(localized: .DeviceApproval.deviceSettled)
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
    /// The same name without quotation marks, for a sentence that has its own.
    private let bareName: String?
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
        guard let bareName else { return String(localized: .DeviceApproval.deviceWrongNew) }
        return String(localized: .DeviceApproval.deviceWrong(name: bareName))
    }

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
            let bareName = name == nil ? nil : VisibleCodes.display(card.deviceName)
            return DeviceApprovalConfirmation(
                title: String(localized: .DeviceApproval.checkCodeTitle),
                lead: bareName.map { String(localized: .DeviceApproval.deviceTypeCode(name: $0)) }
                    ?? String(localized: .DeviceApproval.deviceTypeCodeNew),
                deviceName: name,
                bareName: bareName,
                code: nil,
                expectedCode: card.comparisonCode,
                warning: String(localized: .DeviceApproval.approveWarning) + " " + String(localized: .DeviceApproval.cancelCostsADay),
                confirmTitle: VerificationWords.approve,
                isDestructive: false,
                otherTitle: String(localized: .DeviceApproval.deviceCancelRequest),
                otherCancelsRequest: true)
        case let (.removal(card), .authorizeRemoval):
            guard card.actions.contains(.authorizeRemoval) else { return nil }
            let isRotation = card.kind == "rotate-token"
            let bareName = VisibleCodes.display(card.deviceName)
            return DeviceApprovalConfirmation(
                title: isRotation ? String(localized: .DeviceApproval.replaceTokenQuestion) : String(localized: .DeviceApproval.removeQuestion),
                lead: String(localized: .DeviceApproval.retypeCode(name: bareName)),
                deviceName: DeviceApprovalCardPresentation.quoted(card.deviceName),
                bareName: bareName,
                code: card.comparisonCode,
                expectedCode: card.comparisonCode,
                warning: String(localized: .DeviceApproval.notYouCancel) + " "
                    + (isRotation ? String(localized: .DeviceApproval.replacingWarning) : String(localized: .DeviceApproval.removingWarning)),
                confirmTitle: isRotation ? String(localized: .DeviceApproval.deviceReplaceNow) : String(localized: .DeviceApproval.deviceRemoveNow),
                isDestructive: true,
                otherTitle: String(localized: .DeviceApproval.notNow),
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
                title: String(localized: .DeviceApproval.cannotApproveTitle),
                body: String(localized: .DeviceApproval.cannotApproveText))
        case .unknown, .ready, .setupNeeded:
            return nil
        }
    }
}

// MARK: - Removing this phone

/// The Settings row that removes this phone from the account, and its sheet.
enum DeviceApprovalRemovePhonePresentation {
    static let rowTitle = String(localized: .DeviceApproval.leavePhoneYes)
    static let sheetTitle = String(localized: .DeviceApproval.leavePhone)
    static let sheetBody = String(localized: .DeviceApproval.leavePhoneText)
    static let confirmTitle = String(localized: .DeviceApproval.leavePhoneYes)
    static let keepTitle = String(localized: .DeviceApproval.leaveKeep)
    static let lastApprover = String(localized: .DeviceApproval.leaveLastApprover)

    /// What the row says after the attempt, or nil for nothing.
    static func outcomeLine(_ outcome: DeviceApprovalActionOutcome) -> String? {
        switch outcome {
        case .done, .settled: return String(localized: .DeviceApproval.refusalRemoved)
        case .notSigned: return nil
        // Settings has no card that says it.
        case .setupFailed(.successorRequired): return DeviceApprovalCardPresentation.noticeLine(.successorRequired)
        case .notRecorded: return String(localized: .DeviceApproval.removalNotArrived)
        case .outcomeUnknown: return String(localized: .DeviceApproval.leaveNotConfirmed)
        case .removalStored: return String(localized: .DeviceApproval.removalNotFinished)
        case .cardChanged: return String(localized: .DeviceApproval.removalChanged)
        default: return DeviceApprovalCardPresentation.noticeLine(outcome)
        }
    }
}

// MARK: - Tapped notifications

/// What the sheet a tapped security notification opens shows before, or
/// instead of, a card.
enum DeviceApprovalOpeningPresentation {
    static let checking = String(localized: .DeviceApproval.accountChecking)
    static let unavailable = String(localized: .DeviceApproval.arrivalFailed)

    /// The line for a notification whose request is no longer pending.
    static func settledLine(_ ending: DeviceApprovalEnding?) -> String {
        guard let ending else { return String(localized: .DeviceApproval.arrivalNothing) }
        return DeviceApprovalCardPresentation.endedLine(kind: ending.kind, state: ending.state, isRotation: false)
    }
}
