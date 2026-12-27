import Foundation
import Observation

/// The state of one flow install card that asks for secrets, on this phone:
/// where an Allow stands.
///
/// Allow runs in the order a `secret_use` card's does (`SecretUseCardModel`):
/// Face ID signs one envelope over every secret on the card with duration
/// `version`; the envelope goes to the vault as `secret.approve`; and only
/// once the vault has granted every secret is the card answered allow,
/// carrying the exact envelope bytes the vault was sent. There is no choice
/// of secrets or of duration, and no step before Face ID: the grant lasts
/// for the installed version, which the card says in its one line of
/// explanation.
///
/// When the vault refuses any secret, the card is not answered allow, since
/// the flow would be installed without a secret it needs. Each secret shows
/// the vault's answer and only Decline is offered.
///
/// The store keeps one model per card, so leaving the card and coming back
/// keeps an approval the vault already holds, rather than signing again.
@MainActor
@Observable
final class FlowSecretsCardModel {
    enum Stage: Equatable {
        /// Allow and Decline are offered.
        case choosing
        /// Waiting for Face ID, then for the vault.
        case approving
        /// The vault's answer was lost, so whether it holds the approval is
        /// unknown until the transport's record of the call says
        /// (`resolveUnconfirmed`). Nothing is sent again by itself and
        /// Decline isn't offered. The person can still inspect the grants.
        case unconfirmed
        /// The vault answered and refused at least one secret, so the card
        /// wasn't answered. Only Decline is offered.
        case notAllAllowed
        /// The vault granted every secret and the card is being answered.
        case answeringCard
        /// The vault granted every secret and the card answer has ended,
        /// landed or not; `heldEnvelope` says which.
        case finished
    }

    private(set) var stage: Stage = .choosing
    /// The vault's answer for each secret, by request id.
    private(set) var results: [String: SecretItemResult.Outcome] = [:]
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
    /// This phone's one signature over a card with saved keys and connections,
    /// kept from the moment it may have reached the vault until the card is
    /// answered. While it is here, the same bytes finish the approval and
    /// nothing is signed again.
    struct ListApproval: Equatable {
        let signed: SecretApproval.Signed
        /// Whether the vault said that it granted every connection.
        var isGranted = false
    }
    var listApproval: ListApproval?
    private(set) var reviewInPermissions = false
    private var approvalBinding: SecretApprovalBinding?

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
        listApproval == nil && (stage == .choosing || stage == .notAllAllowed)
    }

    /// Why Allow can't be tapped now, or nil when it can.
    func allowBlocker(_ record: ElicitationRecord, members: SecretVaultMembers, nowMillis: Int64) -> String? {
        guard record.soleOrdinaryOption(effect: .grant) != nil else { return FlowSecretsCard.unreadableLine }
        guard let body = FlowSecretsCard.body(record, members: members) else { return FlowSecretsCard.unreadableLine }
        if let expiry = FlowSecretsCard.earliestExpiry(body), nowMillis >= expiry {
            return FlowSecretsCard.expiredLine
        }
        return nil
    }

    // MARK: Allow

    /// Signs and sends the approval of every secret on the card, then answers
    /// the card allow when the vault granted them all.
    func allow(
        _ record: ElicitationRecord, store: ElicitationStore, computer: String?, now: Date = Date()
    ) async {
        guard stage == .choosing, store.canAnswer(record) else { return }
        let nowMillis = Int64(now.timeIntervalSince1970 * 1000)
        let members = store.secretVaultMembers
        guard allowBlocker(record, members: members, nowMillis: nowMillis) == nil,
              let body = FlowSecretsCard.body(record, members: members)
        else {
            return
        }
        stage = .approving
        notice = nil
        vaultHold = nil
        results = [:]
        approvalComputer = body.vaultComputer
        reviewInPermissions = body.needsPermissionsPage
        // The approval goes to the vault that serves the grants, which for a
        // forwarded request is the home rather than the card's computer;
        // the card is still answered on the computer that filed it.
        let session = store.secretSession(forComputer: body.vaultComputer)
        let connections = body.items.map(\.statement).filter(\.isConnectionEntry)
        if !connections.isEmpty {
            guard let mode = await session.freshFlowConnectionMode(),
                  connections.allSatisfy({ mode.agrees(with: $0) }) else {
                return reset(notice: FlowSecretsCard.unconfirmedAnswerLine)
            }
            guard mode == .forwarded else { return reset(notice: FlowSecretsCard.unsupportedAnswerLine) }
            guard store.canAnswer(record), !Task.isCancelled else {
                return reset(notice: FlowSecretsCard.unconfirmedAnswerLine)
            }
        }
        let outcome = await session.approveUse(
            body.items.map(\.request), duration: .version, cardRef: record.elicitationID,
            cardComputerKey: store.secretCardComputerKey(record), reason: SecretVaultSession.flowApproveReason, round: record.round)
        switch outcome {
        case let .answered(envelope, itemResults):
            approvalBinding = SecretApprovalBinding(record, envelope: envelope)
            settledApproval = session.keepGranted(
                itemResults, envelope: envelope, cardID: record.elicitationID,
                cardComputerKey: store.secretCardComputerKey(record), round: record.round)
            if itemResults.isEmpty || !itemResults.allSatisfy(\.isGranted) { Haptics.play(.error) }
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
            // The vault granted nothing, so Allow may be tried again.
            if connections.isEmpty {
                reset(refusal: refusal, vault: session, computer: computer)
            } else {
                reset(notice: FlowSecretsCard.connectionRefusalLine(code: refusal.code, refusal: refusal, computer: computer ?? SecretUseCard.unnamedComputer),
                      vaultHold: session.remotePairingHold(for: refusal))
            }
        case let .unconfirmed(approval):
            approvalBinding = SecretApprovalBinding(record, envelope: approval.envelope)
            unconfirmed = approval
            stage = .unconfirmed
            notice = nil
        }
    }

    /// Asks the vault session what became of an approval whose answer was
    /// lost, from the transport's record of the call. Nothing is sent to the
    /// vault, and the envelope is never sent again.
    ///
    /// The vault's recorded results can answer the card if the envelope's
    /// binding still matches.
    /// A recorded refusal reads as a direct one. A call that never reached
    /// the vault left nothing granted, so Allow is offered again and signs
    /// afresh. Anything else leaves the card unconfirmed.
    func resolveUnconfirmed(_ record: ElicitationRecord, store: ElicitationStore) async {
        guard record.soleOrdinaryOption(effect: .grant) != nil else { return }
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
            reset(notice: FlowSecretsCard.notSentAfterAllLine)
        case .unresolved:
            break
        }
    }

    /// Puts the card back in the unconfirmed state of an approval the journal
    /// kept, as after a relaunch. `computer` is the computer whose vault it
    /// was sent to, by its index into the store's computers.
    func restore(_ approval: SecretUnconfirmedApproval, for journaledCard: ElicitationRecord, sentTo computer: Int,
                 members: SecretVaultMembers) {
        guard stage == .choosing, unconfirmed == nil else { return }
        unconfirmed = approval
        approvalComputer = computer
        approvalBinding = SecretApprovalBinding(journaledCard, envelope: approval.envelope)
        // A forwarded request can only use agent secrets. For a local request
        // that changed while we were away, Permissions covers both kinds.
        if computer == journaledCard.computer {
            reviewInPermissions = approvalBinding?.matches(journaledCard, members: members) != true
                || FlowSecretsCard.body(journaledCard, members: members)?.needsPermissionsPage == true
        }
        stage = .unconfirmed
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

    /// Records the vault's answer and, only when it granted every secret,
    /// answers the card allow with the envelope the vault was sent.
    private func settle(
        _ itemResults: [SecretItemResult], envelope: Data, record: ElicitationRecord, store: ElicitationStore,
        feedback: Bool = false
    ) async {
        for result in itemResults { results[result.requestID] = result.outcome }
        guard !itemResults.isEmpty, itemResults.allSatisfy(\.isGranted) else {
            stage = .notAllAllowed
            notice = FlowSecretsCard.notAllAllowedLine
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

    private func reset(refusal: SecretRefusal, vault: SecretVaultSession, computer: String?) {
        let hold = vault.remotePairingHold(for: refusal)
        reset(notice: hold?.text ?? SecretUseCard.vaultRefusalLine(refusal, computer: computer ?? SecretUseCard.unnamedComputer), vaultHold: hold)
    }

    private func reset(notice: String, vaultHold: RemotePairingVaultHold? = nil) {
        stage = .choosing
        self.notice = notice
        self.vaultHold = vaultHold
    }
}
