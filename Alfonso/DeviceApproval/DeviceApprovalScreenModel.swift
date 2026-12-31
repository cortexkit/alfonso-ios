import Foundation
import Observation
import SubcFed

/// A card this phone has seen end while the screens were open, kept as
/// static text so the person sees how it ended. The data layer drops a
/// resolved card at once, so without this an answered card would vanish
/// without a word.
struct DeviceApprovalFinishedCard: Identifiable, Sendable {
    let subject: DeviceApprovalSubject
    let resolution: DeviceApprovalResolution
    var id: String { subject.id }
}

/// What the device-approval screens hold between taps: the last outcome per
/// card, the cards that ended here, the remove-this-phone attempt, and which
/// card has an action in flight.
///
/// Every decision goes through `DeviceApprovalCenter`, which fetches a fresh
/// challenge, checks it against the card and signs it with one system
/// prompt. This only sequences the taps, sets this phone's approval key up
/// when the first answer needs it, and keeps what the person should be told.
@MainActor
@Observable
final class DeviceApprovalScreenModel {
    let center: DeviceApprovalCenter
    var model: DeviceApprovalModel { center.model }

    /// The last outcome per card id, shown once on that card until the next
    /// action on it.
    var outcomes: [String: DeviceApprovalActionOutcome] = [:]
    /// Cards that ended while shown here, newest first.
    var finished: [DeviceApprovalFinishedCard] = []
    /// Cards with an action or a check in flight.
    private(set) var working: Set<String> = []
    var removePhoneOutcome: DeviceApprovalActionOutcome?
    private(set) var isRemovingPhone = false
    /// What this phone would lose with its account. The sheet that asks before the removal lists it.
    @ObservationIgnored var losses: @MainActor () async -> AccountLosses = { AccountLosses() }
    init(center: DeviceApprovalCenter) {
        self.center = center
    }

    // MARK: What to show

    /// The pending cards in the model, removals and merges before
    /// enrollments, so the requests that take something away come first.
    var pendingSubjects: [DeviceApprovalSubject] {
        Self.pendingSubjects(in: model, finished: finished)
    }

    private static func pendingSubjects(in model: DeviceApprovalModel, finished: [DeviceApprovalFinishedCard]) -> [DeviceApprovalSubject] {
        let finishedIDs = Set(finished.map(\.id))
        let all = model.removals.map(DeviceApprovalSubject.removal)
            + model.merges.map(DeviceApprovalSubject.merge)
            + model.enrollments.map(DeviceApprovalSubject.enrollment)
        return all.filter { !finishedIDs.contains($0.id) }
    }

    var keyPresentation: DeviceApprovalKeyPresentation? {
        DeviceApprovalKeyPresentation.make(model.actionKey)
    }

    /// Whether the bell's list shows an Account section.
    var isShown: Bool { shownCount > 0 }

    /// How many entries the Account section holds.
    var shownCount: Int { Self.shownCount(in: model, finished: finished) }

    /// How many of them wait for the person. A card that says how a request ended doesn't.
    var waitingCount: Int { shownCount - finished.count }

    /// Called when the person has closed the page on which these cards stood. They have read how each one ended.
    func forgetFinished() {
        if !finished.isEmpty { finished = [] }
    }

    /// Whether a computer that the person approved here hasn't been online yet. Nothing tells the phone when it is, so the open list reads
    /// again.
    var waitsForAJoin: Bool {
        finished.contains { $0.resolution == .decidedHere(.approve) && !hasJoined($0.subject) }
    }

    private func hasJoined(_ subject: DeviceApprovalSubject) -> Bool {
        guard case let .enrollment(card) = subject else { return false }
        return model.hasBeenOnline(card.view.target)
    }

    static func shownCount(in model: DeviceApprovalModel, finished: [DeviceApprovalFinishedCard] = []) -> Int {
        let key = DeviceApprovalKeyPresentation.make(model.actionKey)
        return (key == nil ? 0 : 1) + pendingSubjects(in: model, finished: finished).count + finished.count
    }

    func presentation(for subject: DeviceApprovalSubject, now: Date) -> DeviceApprovalCardPresentation {
        let predecessorName: String?
        if case let .enrollment(card) = subject, let predecessor = card.predecessor {
            predecessorName = model.predecessorName(predecessor)
        } else {
            predecessorName = nil
        }
        return DeviceApprovalCardPresentation.make(
            subject, outcome: outcomes[subject.id],
            resolution: finished.first { $0.id == subject.id }?.resolution,
            keyStatus: model.actionKey, predecessorName: predecessorName,
            isAlsoJoining: isAlsoJoining(subject), hasJoined: hasJoined(subject), clock: DeviceApprovalClock(now: now))
    }

    /// Whether the device of this removal is waiting to join as well. A device
    /// that kept its keys has one code in both requests.
    func isAlsoJoining(_ subject: DeviceApprovalSubject) -> Bool {
        guard case let .removal(removal) = subject else { return false }
        return model.enrollments.contains {
            $0.view.state == "pending" && $0.comparisonCode == removal.comparisonCode
        }
    }

    func isWorking(_ subject: DeviceApprovalSubject) -> Bool { working.contains(subject.id) }

    /// The pending card with this operation id, for a tapped notification.
    func pendingSubject(cardID: DeviceApprovalCardID) -> DeviceApprovalSubject? {
        pendingSubjects.first { $0.kind == cardID.family && $0.operationID == cardID.operationID }
    }

    func finishedCard(cardID: DeviceApprovalCardID) -> DeviceApprovalFinishedCard? {
        finished.first { $0.subject.kind == cardID.family && $0.subject.operationID == cardID.operationID }
    }

    // MARK: Actions

    /// The typed check is local: it gates the challenge and signing prompt, but the
    /// entry is never passed to the center, signed, or sent to the account.
    func perform(_ action: DeviceApprovalAction, on subject: DeviceApprovalSubject, codeEntry: String = "") async {
        guard subject.actions.contains(action), !working.contains(subject.id), outcomes[subject.id] != .outcomeUnknown,
              action != .authorizeRemoval || !isAlsoJoining(subject) else { return }
        if action == .approve || action == .authorizeRemoval {
            guard let confirmation = DeviceApprovalConfirmation.make(subject, action: action),
                  confirmation.matches(codeEntry) else {
                Haptics.play(.error)
                return
            }
        }
        working.insert(subject.id)
        outcomes[subject.id] = nil
        let outcome = await settingUpIfNeeded { [center] in
            switch (action, subject) {
            case let (.approve, .enrollment(card)): await center.approve(card)
            case let (.cancel, .enrollment(card)): await center.cancel(card)
            case let (.authorizeRemoval, .removal(card)): await center.authorizeRemoval(card)
            case let (.cancelRemoval, .removal(card)): await center.cancelRemoval(card)
            case let (.vetoMerge, .merge(card)): await center.vetoMerge(card)
            default: .cardChanged
            }
        }
        working.remove(subject.id)
        Self.playFeedback(outcome, action: action)
        record(outcome, of: action, on: subject)
    }

    /// Runs an action. When this phone has no approval key yet, sets one up
    /// and runs the action once more.
    ///
    /// Only `setupRequired` leads to a second run, because it proves that no
    /// decision was sent. A second `setupRequired` is the answer: it never
    /// loops.
    private func settingUpIfNeeded(
        _ action: () async -> DeviceApprovalActionOutcome
    ) async -> DeviceApprovalActionOutcome {
        let outcome = await action()
        guard outcome == .setupRequired else { return outcome }
        switch await center.setUpApprovals() {
        case .ready: return await action()
        case .notSigned: return .notSigned
        case let failure: return .setupFailed(failure)
        }
    }

    static func playFeedback(_ outcome: DeviceApprovalActionOutcome, action: DeviceApprovalAction) {
        switch outcome {
        case .done where action == .approve: Haptics.play(.success)
        case .settled, .cardChanged: Haptics.play(.warning)
        case .notRecorded, .outcomeUnknown, .removalStored, .setupRequired, .setupFailed, .refused, .failed:
            Haptics.play(.error)
        default: break
        }
    }

    func record(_ outcome: DeviceApprovalActionOutcome, of action: DeviceApprovalAction, on subject: DeviceApprovalSubject) {
        switch outcome {
        case .done:
            finish(subject, .decidedHere(action))
        case .settled:
            finish(subject, .ended(state: model.ending(subject.kind, id: subject.operationID)?.state))
        case .notSigned:
            // Face ID was cancelled. Nothing was sent, and nothing is said.
            break
        default:
            outcomes[subject.id] = outcome
        }
    }

    /// After an answer that may have been lost: reads the account again and
    /// never sends the decision again. A card that is gone has ended; one
    /// still pending never received the answer.
    func checkAgain(_ subject: DeviceApprovalSubject) async {
        guard !working.contains(subject.id) else { return }
        working.insert(subject.id)
        let read = await center.refresh()
        working.remove(subject.id)
        guard read else { return }
        if pendingSubjects.contains(where: { $0.id == subject.id }) {
            outcomes[subject.id] = .notRecorded
        } else {
            outcomes[subject.id] = nil
            finish(subject, .ended(state: model.ending(subject.kind, id: subject.operationID)?.state))
        }
    }

    func isLastApprover() async -> Bool { await center.isLastApprover() }

    func removeThisPhone() async {
        guard !isRemovingPhone else { return }
        isRemovingPhone = true
        removePhoneOutcome = nil
        removePhoneOutcome = await settingUpIfNeeded { [center] in await center.removeThisPhone() }
        isRemovingPhone = false
    }

    /// A lost self-removal reply must not offer another signature. The lists
    /// can't say whether the removal finished, only the account's answer to a
    /// token renewal can; until then the outcome stays unknown.
    func checkPhoneRemoval() async {
        guard removePhoneOutcome == .outcomeUnknown, !isRemovingPhone else { return }
        isRemovingPhone = true
        if await !center.refresh(), await center.thisPhoneWasRemoved() { removePhoneOutcome = .settled }
        isRemovingPhone = false
    }

    private func finish(_ subject: DeviceApprovalSubject, _ resolution: DeviceApprovalResolution) {
        outcomes[subject.id] = nil
        finished.removeAll { $0.id == subject.id }
        finished.insert(DeviceApprovalFinishedCard(subject: subject, resolution: resolution), at: 0)
    }
}
