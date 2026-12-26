import Foundation
import Observation

/// The state of one `secret_use` card on this phone: which items are switched
/// on, the duration chosen, and where an Allow stands.
///
/// Allow runs in a fixed order. Face ID signs one envelope over the chosen
/// items; the envelope goes to the vault as `secret.approve`; and only once the
/// vault has answered is the card answered allow, carrying the exact envelope
/// bytes the vault was sent. The vault must hold the grant before Cingulate
/// wakes the agent, or the agent would ask again and find nothing.
///
/// Fleet-mode statements take another path: the issuing vault filed the card
/// with its own computer's Cingulate and reads the signed answer back from
/// there. So Face ID signs the envelope with the consent key, and the card is
/// answered with it and its signature; nothing is sent to the vault.
///
/// The store keeps one model per card, so leaving the card and coming back
/// keeps an approval the vault already holds, rather than signing again.
@MainActor
@Observable
final class SecretUseCardModel {
    enum Stage: Equatable {
        /// Allow and Decline are offered.
        case choosing
        /// Waiting for Face ID, then for the vault.
        case approving
        /// The vault's answer was lost, so whether it holds the approval is
        /// unknown until the transport's record of the call says
        /// (`resolveUnconfirmed`). Nothing is sent again by itself and Decline
        /// isn't offered; the person can open the Secrets page on the
        /// computer that received the approval to see and revoke grants. For a
        /// fleet-mode approval it is the card answer's reply that was lost.
        case unconfirmed
        /// The vault answered and allowed nothing, so the card wasn't
        /// answered. Decline is still offered.
        case noneGranted
        /// The vault holds the approval and the card is being answered.
        case answeringCard
        /// The vault holds the approval and the card answer has ended,
        /// landed or not; `heldEnvelope` says which.
        case finished
    }

    private(set) var stage: Stage = .choosing
    /// Items switched off, by their index on the card. Every item starts on.
    private(set) var switchedOff: Set<Int> = []
    /// The duration the person chose, when they chose one. Changing it puts
    /// away a permanent-access confirmation that was showing.
    var chosenDuration: SecretModule.Duration? {
        didSet { if chosenDuration != oldValue { isConfirmingPermanent = false } }
    }
    /// Whether the confirmation for permanent access is showing, after a
    /// first Allow that would grant it. Only the confirmation's own button
    /// goes on to Face ID.
    private(set) var isConfirmingPermanent = false
    /// The vault's answer for each item it was sent, by request id.
    private(set) var results: [String: SecretItemResult.Outcome] = [:]
    /// The indexes of the items the latest envelope covered.
    private(set) var sentIndexes: Set<Int> = []
    /// The duration the latest envelope granted.
    private(set) var sentDuration: SecretModule.Duration?
    /// A sentence about the latest Allow, when it needs one.
    private(set) var notice: String?
    private(set) var vaultHold: RemotePairingVaultHold?
    /// The envelope the vault holds, kept until the card's answer lands, so a
    /// card answer that failed can be sent again with the very same bytes.
    private(set) var heldEnvelope: Data?
    /// The approval whose vault answer was lost, kept with its exact
    /// envelope so that, once its outcome can be learned, the card is
    /// answered with those bytes and no others.
    private(set) var unconfirmed: SecretUnconfirmedApproval?
    /// An approval the vault has answered, whose journal entry is kept until
    /// the card has been answered with its envelope.
    @ObservationIgnored private var settledApproval: SecretUnconfirmedApproval?
    /// The computer whose vault the latest approval was sent to, by its
    /// index into the store's computers: the one the statements'
    /// `member_id` names. Its transport holds the call's record, so a lost
    /// answer is looked up there, never on the card's computer.
    @ObservationIgnored private var approvalComputer: Int?
    private var approvalBinding: SecretApprovalBinding?
    /// A fleet-mode approval sent as the card's answer, kept until that
    /// answer is settled: its exact envelope and the requests it covers.
    @ObservationIgnored private var fleetAnswer: (envelope: Data, requestIDs: [String])?

    /// Recovery follows the vault that received the approval, not a later
    /// version of the card's statements.
    var recoveryVaultComputer: Int? {
        stage == .unconfirmed || stage == .answeringCard || heldEnvelope != nil ? approvalComputer : nil
    }
    /// Whether a resolution is under way, so the card's page and the app's
    /// start don't ask twice at once.
    @ObservationIgnored private var isResolving = false

    var ownerCheck: DeviceOwnerCheck

    init(ownerCheck: DeviceOwnerCheck = .current()) { self.ownerCheck = ownerCheck }

    /// Whether Decline is offered. Not while an approval's answer is lost:
    /// Decline answers only the card, so a grant the vault did make would
    /// stay live after the person declined.
    var offersDecline: Bool {
        stage == .choosing || stage == .noneGranted
    }

    // MARK: Choosing

    func isOn(_ item: SecretUseCardItem) -> Bool {
        item.readable != nil && !switchedOff.contains(item.index)
    }

    /// Switches one of the card's `items` on or off. A chosen duration that the
    /// items switched on no longer all offer is forgotten, so a longer one
    /// never comes back without the person choosing it again.
    func setOn(_ on: Bool, item: SecretUseCardItem, among items: [SecretUseCardItem]) {
        guard stage == .choosing else { return }
        if on { switchedOff.remove(item.index) } else { switchedOff.insert(item.index) }
        isConfirmingPermanent = false
        if let chosenDuration, !offeredDurations(items).contains(chosenDuration) { self.chosenDuration = nil }
    }

    /// The readable items switched on.
    func chosen(_ items: [SecretUseCardItem]) -> [SecretUseCardItem] {
        items.filter(isOn)
    }

    /// An entirely unattributed fleet card can be reviewed and declined, but not allowed.
    func offersAllow(_ items: [SecretUseCardItem]) -> Bool {
        !SecretUseCard.hasOnlyUnattributedRequests(items)
    }

    /// The durations the chosen items all offer, narrowest first.
    func offeredDurations(_ items: [SecretUseCardItem]) -> [SecretModule.Duration] {
        let selected = chosen(items)
        guard offersAllow(selected) else { return [] }
        return SecretUseCard.offeredDurations(selected)
    }

    /// The duration Allow would grant: the person's choice while still
    /// offered, else the narrowest offered by the contract's order. When
    /// permanent is the only offer it is the default, and Allow still asks
    /// for its confirmation.
    func duration(_ items: [SecretUseCardItem]) -> SecretModule.Duration? {
        let offered = offeredDurations(items)
        if let chosenDuration, offered.contains(chosenDuration) { return chosenDuration }
        return SecretModule.Duration.shortest(of: offered)
    }

    /// Whether Allow would grant access that lasts until revoked, or that
    /// reaches the agent's workers, either of which needs its own
    /// confirmation before Face ID.
    func needsPermanentConfirmation(_ items: [SecretUseCardItem]) -> Bool {
        duration(items) == .permanent
            || chosen(items).contains { $0.statement?.coverage == SecretUseStatement.agentAndWorkers }
    }

    /// Puts the permanent-access confirmation away without allowing.
    func cancelPermanentConfirmation() {
        isConfirmingPermanent = false
    }

    /// Why Allow can't be tapped now, or nil when it can.
    func allowBlocker(_ record: ElicitationRecord, items: [SecretUseCardItem], nowMillis: Int64) -> String? {
        guard offersAllow(items), record.soleOrdinaryOption(effect: .grant) != nil else { return SecretUseCard.unreadableLine }
        if let problem = SecretUseCard.bodyProblem(record) { return problem }
        let chosen = chosen(items)
        if chosen.isEmpty {
            return items.contains { $0.readable != nil }
                ? "Switch on at least one request to allow it." : SecretUseCard.unreadableLine
        }
        if let expiry = SecretUseCard.earliestExpiry(chosen), nowMillis >= expiry {
            return "This request has expired. The Fonso has to ask again."
        }
        if duration(items) == nil {
            return "The requests switched on don't share a duration. Switch one off to allow the rest."
        }
        return nil
    }

    // MARK: Allow

    /// Signs and sends the approval of the chosen items, then answers the card.
    ///
    /// When the approval would last until revoked or reach the agent's
    /// workers, the first call only shows the confirmation
    /// (`isConfirmingPermanent`); the call made from the confirmation goes on
    /// to Face ID.
    func allow(
        _ record: ElicitationRecord, store: ElicitationStore, computer: String, now: Date = Date()
    ) async {
        guard stage == .choosing, store.canAnswer(record) else { return }
        let items = SecretUseCard.items(record, members: store.secretVaultMembers)
        let nowMillis = Int64(now.timeIntervalSince1970 * 1000)
        guard allowBlocker(record, items: items, nowMillis: nowMillis) == nil,
              store.offersSecretApproval(items),
              let duration = duration(items),
              let vaultComputer = SecretUseCard.vaultComputer(self.chosen(items))
        else { return }
        if needsPermanentConfirmation(items), !isConfirmingPermanent {
            isConfirmingPermanent = true
            return
        }
        isConfirmingPermanent = false
        let chosen = chosen(items).compactMap(\.readable)
        stage = .approving
        notice = nil
        vaultHold = nil
        results = [:]
        sentIndexes = Set(self.chosen(items).map(\.index))
        sentDuration = duration
        approvalComputer = vaultComputer
        // The approval goes to the vault that serves the grant, which for a
        // forwarded request is the home rather than the card's computer;
        // the card is still answered on the computer that filed it.
        let session = store.secretSession(forComputer: vaultComputer)
        let requests = chosen.map(\.request)
        if SecretApprovalMode(requests) == .fleet {
            await allowFleet(requests, duration: duration, record: record, store: store, session: session,
                             vaultComputer: vaultComputer, computer: computer)
            return
        }
        let outcome = await session.approveUse(
            requests, duration: duration, cardRef: record.elicitationID,
            cardComputerKey: store.secretCardComputerKey(record), round: record.round)
        switch outcome {
        case let .answered(envelope, itemResults):
            approvalBinding = SecretApprovalBinding(record, envelope: envelope)
            settledApproval = session.keepGranted(
                itemResults, envelope: envelope, cardID: record.elicitationID,
                cardComputerKey: store.secretCardComputerKey(record), round: record.round)
            if !itemResults.contains(where: \.isGranted) { Haptics.play(.error) }
            await settle(itemResults, envelope: envelope, record: record, store: store, feedback: true)
        case .cancelled:
            reset(notice: SecretUseCard.cancelledLine)
        case let .cannotSign(state):
            Haptics.play(.error)
            reset(notice: state.sentence)
        case let .notSent(failure):
            Haptics.play(.error)
            reset(notice: SecretUseCard.notSentLine(failure, computer: computer))
        case let .refused(refusal):
            Haptics.play(.error)
            // The vault granted nothing, so the card is not answered allow.
            reset(refusal: refusal, vault: session, computer: computer)
        case let .unconfirmed(approval):
            approvalBinding = SecretApprovalBinding(record, envelope: approval.envelope)
            unconfirmed = approval
            stage = .unconfirmed
            notice = nil
        }
    }

    /// Signs a fleet-mode approval with the consent key, one device check,
    /// and answers the card with it (`ElicitationStore.answerFleetSecretUse`).
    /// Nothing is sent to the vault, which reads the answer from the card.
    private func allowFleet(
        _ requests: [SecretUseRequest], duration: SecretModule.Duration, record: ElicitationRecord,
        store: ElicitationStore, session: SecretVaultSession, vaultComputer: Int, computer: String
    ) async {
        let signing = await session.signFleetApproval(
            requests, duration: duration, cardRef: record.elicitationID,
            key: { @MainActor in await store.fleetApprovalKey(forComputer: vaultComputer) })
        let signed: SecretApproval.Signed
        let dispatchCheck: SecretApprovalDispatchCheck
        switch signing {
        case let .signed(value, check):
            signed = value
            dispatchCheck = check
        case .notSigned(.cancelled):
            reset(notice: SecretUseCard.cancelledLine)
            return
        case let .notSigned(.cannotSign(state)):
            Haptics.play(.error)
            reset(notice: state.sentence)
            return
        case let .notSigned(.notSent(failure)):
            Haptics.play(.error)
            reset(notice: SecretUseCard.notSentLine(failure, computer: computer))
            return
        case .notSigned:
            // The session never reports another outcome without signing.
            reset(notice: ElicitationFailure.notAnsweredLine)
            return
        }
        fleetAnswer = (signed.envelope, requests.map(\.requestID))
        stage = .answeringCard
        let state = await store.answerFleetSecretUse(record, signed: signed, dispatchCheck: dispatchCheck)
        settleFleetAnswer(state, record: record, store: store)
    }

    /// Shows where a fleet-mode card answer stands. An answer whose reply
    /// was lost and isn't settled yet leaves the card unconfirmed, without
    /// Decline, until `resolveUnconfirmed` learns more; it is never sent
    /// again by itself.
    private func settleFleetAnswer(_ state: ElicitationLocalState, record: ElicitationRecord, store: ElicitationStore) {
        guard let answer = fleetAnswer else { return }
        switch state {
        case .settling:
            stage = .unconfirmed
            notice = nil
            return
        case .answeredHere:
            // Cingulate recorded this phone's signed allow; the vault makes
            // the grant when it reads it.
            for id in answer.requestIDs { results[id] = .granted }
            stage = .finished
        case .alreadySettled, .gone:
            stage = .finished
        case .none:
            // Nothing was recorded, so Allow is offered again and signs
            // afresh. The store's failure on the card says why, when it has one.
            let explained = store.failure?.cardKey == record.id
            reset(notice: explained ? nil : ElicitationFailure.notAnsweredLine)
        }
        fleetAnswer = nil
    }

    /// Asks the vault session what became of an approval whose answer was
    /// lost, from the transport's record of the call. Nothing is sent to the
    /// vault, and the envelope is never sent again.
    ///
    /// The vault's recorded results can answer the card if the kept envelope's
    /// binding still matches. A recorded refusal reads as a direct one. A call
    /// that never reached the vault leaves nothing granted, so Allow is offered
    /// again and signs afresh. Anything else leaves the card unconfirmed.
    func resolveUnconfirmed(_ record: ElicitationRecord, store: ElicitationStore) async {
        guard record.soleOrdinaryOption(effect: .grant) != nil else { return }
        if stage == .unconfirmed, unconfirmed == nil, let sent = fleetAnswer?.envelope {
            guard !isResolving else { return }
            isResolving = true
            defer { isResolving = false }
            let state = await store.settleFleetSecretUse(id: record.id)
            guard stage == .unconfirmed, fleetAnswer?.envelope == sent else { return }
            settleFleetAnswer(state, record: record, store: store)
            return
        }
        guard stage == .unconfirmed, !isResolving, let approval = unconfirmed,
              let approvalComputer
        else { return }
        isResolving = true
        defer { isResolving = false }
        let session = store.secretSession(forComputer: approvalComputer)
        let resolution = await session.resolution(of: approval)
        guard stage == .unconfirmed, unconfirmed == approval else { return }
        switch resolution {
        case let .answered(itemResults):
            unconfirmed = nil
            settledApproval = approval
            await settle(itemResults, envelope: approval.envelope, record: record, store: store)
        case let .refused(refusal):
            unconfirmed = nil
            let computer = store.displayComputerName(at: approvalComputer, fixtureName: nil) ?? HiringWords.unnamedComputer
            reset(refusal: refusal, vault: session, computer: computer)
        case .notSent:
            unconfirmed = nil
            reset(notice: SecretUseCard.notSentAfterAllLine)
        case .unresolved:
            break
        }
    }

    /// Puts the card back in the unconfirmed state of an approval the journal
    /// kept, as after a relaunch: its duration and the items its envelope
    /// covered come from the envelope itself. `computer` is the computer
    /// whose vault it was sent to, by its index into the store's computers.
    func restore(_ approval: SecretUnconfirmedApproval, for journaledCard: ElicitationRecord,
                 items: [SecretUseCardItem], sentTo computer: Int) {
        guard stage == .choosing, unconfirmed == nil else { return }
        unconfirmed = approval
        approvalComputer = computer
        approvalBinding = SecretApprovalBinding(journaledCard, envelope: approval.envelope)
        stage = .unconfirmed
        sentDuration = approval.duration
        sentIndexes = Set(items.filter { $0.requestID.map(approval.requestIDs.contains) == true }.map(\.index))
    }

    /// Sends the card's allow again, with the envelope the vault already holds.
    /// Nothing goes to the vault.
    func resendCardAnswer(_ record: ElicitationRecord, store: ElicitationStore) async {
        guard stage == .finished, heldEnvelope != nil else { return }
        await answerCard(record, store: store, feedback: true)
    }

    func canResendCardAnswer(_ record: ElicitationRecord, members: SecretVaultMembers) -> Bool {
        stage == .finished && heldEnvelope != nil && approvalBinding?.matches(record, members: members) == true
    }

    /// Records the vault's answer and, when it granted anything, answers the
    /// card allow with the envelope the vault was sent.
    private func settle(
        _ itemResults: [SecretItemResult], envelope: Data, record: ElicitationRecord, store: ElicitationStore,
        feedback: Bool = false
    ) async {
        for result in itemResults { results[result.requestID] = result.outcome }
        guard itemResults.contains(where: \.isGranted) else {
            stage = .noneGranted
            notice = SecretUseCard.noneGrantedLine
            forgetSettledApproval(store, record: record)
            return
        }
        heldEnvelope = envelope
        await answerCard(record, store: store, feedback: feedback)
    }

    private func answerCard(_ record: ElicitationRecord, store: ElicitationStore, feedback: Bool = false) async {
        guard let envelope = heldEnvelope else { return }
        guard approvalBinding?.matches(record, members: store.secretVaultMembers) == true else {
            stage = .finished
            return
        }
        stage = .answeringCard
        if await store.answerSecretUse(record, envelope: envelope, feedback: feedback) {
            heldEnvelope = nil
            forgetSettledApproval(store, record: record)
        }
        stage = .finished
    }

    /// Deletes the journal entry of an approval the vault has answered, once
    /// the card no longer needs its envelope.
    private func forgetSettledApproval(_ store: ElicitationStore, record: ElicitationRecord) {
        guard let approval = settledApproval, let approvalComputer else { return }
        settledApproval = nil
        store.secretSession(forComputer: approvalComputer).forget(approval)
    }

    private func reset(refusal: SecretRefusal, vault: SecretVaultSession, computer: String) {
        let hold = vault.remotePairingHold(for: refusal)
        reset(notice: hold?.text ?? SecretUseCard.vaultRefusalLine(refusal, computer: computer), vaultHold: hold)
    }

    private func reset(notice: String?, vaultHold: RemotePairingVaultHold? = nil) {
        stage = .choosing
        self.notice = notice
        self.vaultHold = vaultHold
        sentIndexes = []
        sentDuration = nil
    }
}

/// The card and round are known when Allow sends the approval or the journal
/// finds it by that key. The signed envelope supplies the exact statement
/// digests, so recovery never learns them from a refreshed card.
struct SecretApprovalBinding {
    private let cardID: String
    private let round: UInt64
    private let statements: [String: String]

    init?(_ approvedCard: ElicitationRecord, envelope: Data) {
        guard let object = try? JSONSerialization.jsonObject(with: envelope) as? [String: Any],
              object["v"] as? String == SecretModule.envelopeTag,
              object["decision"] as? String == SecretModule.Decision.allow.rawValue,
              let items = object["items"] as? [[String: Any]], !items.isEmpty
        else { return nil }
        var statements: [String: String] = [:]
        for item in items {
            guard let id = item["request_id"] as? String, let digest = item["statement_sha256"] as? String,
                  statements.updateValue(digest, forKey: id) == nil else { return nil }
        }
        self.cardID = approvedCard.id
        self.round = approvedCard.round
        self.statements = statements
    }

    func matches(_ record: ElicitationRecord, members: SecretVaultMembers) -> Bool {
        guard record.id == cardID, record.round == round, !record.inputsUnreadable else { return false }
        if record.isSecretUse, SecretUseCard.bodyProblem(record) == nil {
            // A secret-use envelope can cover a subset. Each covered request
            // must still appear once, with the same readable statement.
            let covered = SecretUseCard.items(record, members: members).filter { item in
                item.requestID.map { statements[$0] != nil } ?? false
            }
            return covered.count == statements.count && covered.allSatisfy { item in
                item.readable.map { matches($0.request) } ?? false
            }
        }
        if let body = FlowSecretsCard.body(record, members: members) {
            return body.items.count == statements.count && body.items.allSatisfy { matches($0.request) }
        }
        return false
    }

    /// Whether the envelope answers exactly these requests, each with the
    /// statement it has now.
    func covers(_ requests: [SecretUseRequest]) -> Bool {
        requests.count == statements.count && requests.allSatisfy(matches)
    }

    private func matches(_ request: SecretUseRequest) -> Bool {
        statements[request.requestID] == request.statementSHA256
    }
}
