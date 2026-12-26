import Foundation
import Observation

/// This phone's state for one round of a `config_plan` card, and the one path
/// that signs an approval of a settings change.
///
/// Approve signs only the card the person was shown. The card is read again
/// before the Face ID prompt and again after it, and the answer is sent only
/// when both reads are still pending, in the same round, with the same plan
/// digest and base revision. The signed statement names this phone's current
/// pairing with the computer, which the computer's consent key replies gave
/// (`ConfigConsentKeyRegistry`).
@MainActor @Observable
final class ConfigPlanCardModel {
    enum Stage: Equatable { case choosing, approving, answering }
    let round: UInt64
    private(set) var stage: Stage = .choosing
    fileprivate(set) var notice: String?

    var ownerCheck: DeviceOwnerCheck

    init(round: UInt64, ownerCheck: DeviceOwnerCheck = .current()) {
        self.round = round
        self.ownerCheck = ownerCheck
    }

    var offersDecline: Bool { stage == .choosing }

    /// Shows one of the card's own sentences above its buttons.
    func show(_ text: String) { notice = text }

    /// Why Approve isn't offered on `record`, or nil when it is: the one line
    /// the card shows in its place. Nil also for a card that is no longer
    /// answerable, which offers neither. `computer` is the name the app shows
    /// for the computer that filed the card.
    func approveBlocker(_ record: ElicitationRecord, store: ElicitationStore,
                        computer: String = "the computer") -> String? {
        guard let plan = record.configPlan, record.option(id: ConfigPlanCard.approveChoice) != nil
        else { return ConfigPlanCard.unreadable }
        guard ConfigPlanCard.isFullyShown(plan) else { return ConfigPlanCard.declineOnlyLine }
        guard store.configConsent.isEnabled, store.configPlanRegistration(record) != nil
        else { return ConfigPlanCard.noKeyLine(computer: computer) }
        return nil
    }

    func offersApprove(_ record: ElicitationRecord, store: ElicitationStore) -> Bool {
        stage == .choosing && record.isPending && store.canAnswer(record) && !store.configPlanExpired(record)
            && approveBlocker(record, store: store) == nil
    }

    func approve(_ record: ElicitationRecord, store: ElicitationStore, computer: String = "the computer") async {
        guard offersApprove(record, store: store), let shown = ConfigPlanCard.binding(record),
              let plan = record.configPlan else { return }
        stage = .approving
        notice = nil
        defer { if stage == .approving { stage = .choosing } }
        // The card as the computer serves it now must still be the one shown,
        // down to every change drawn.
        guard await store.currentConfigPlan(shown, plan: plan, computer: record.computer) != nil else {
            return reset(ConfigPlanCard.changed, record: record, store: store)
        }
        // Facts read over the session that is live now, and this phone's key.
        guard let registration = await store.currentConfigPlanRegistration(record),
              let signer = store.configConsent.signer(for: registration),
              let publicKey = try? signer.publicKeyX963() else {
            return reset(ConfigPlanCard.noKeyLine(computer: computer), record: record, store: store)
        }
        // Stamped just before the prompt with the computer's own time, since
        // the computer checks it against its clock. It accepts it until the
        // card's expiry (plus clock skew), however long the passcode takes.
        guard let statement = ConfigConsentStatement(facts: registration.facts, card: shown, decision: .approved,
                                                     issuedAtMs: store.nowMillis(for: record.computer)).canonicalBytes else {
            return reset(ConfigPlanCard.keyFailed, record: record, store: store)
        }
        let signature: Data
        do { signature = try await signer.sign(statement, reason: ConfigPlanCard.faceIDReason) }
        catch {
            if case .signingKeyUnavailable(.authenticationRefused) = error {
                return reset(ConfigPlanCard.cancelled, record: record, store: store)
            }
            return reset(ConfigPlanCard.keyFailed, record: record, store: store)
        }
        guard SecretSignature.isValid(signature, for: statement, publicKey: publicKey) else {
            return reset(ConfigPlanCard.keyFailed, record: record, store: store)
        }
        // Face ID suspends. Send only if the card, and the session and pairing
        // the facts came from, are still what was signed.
        guard let current = await store.currentConfigPlan(shown, plan: plan, computer: record.computer),
              await store.currentConfigPlanRegistration(current, refreshing: false) == registration else {
            return reset(ConfigPlanCard.changed, record: record, store: store)
        }
        stage = .answering
        await store.answerConfigPlan(current, signed: ConfigConsentSignedAnswer(statement: statement, signature: signature))
        stage = .choosing
    }

    /// Ends an approve that sent nothing. The notice goes on the model for
    /// the round the card is in now: when a re-read found a reopened card,
    /// the store has already swapped this round's model for a new one, and a
    /// notice left here would never be drawn.
    private func reset(_ text: String, record: ElicitationRecord, store: ElicitationStore) {
        stage = .choosing
        notice = text
        store.configPlanModel(for: record).notice = text
        Haptics.play(.warning)
    }
}
