import Observation
import SignedKit
import UIKit

/// Keeps the review on screen while the store checks the answer. The review
/// owns scrolling; the surrounding approval page supplies the header and clock.
final class GrantCardBody: UIView {
    private(set) var record: ElicitationRecord
    private let store: ElicitationStore
    private let fixtureComputerName: String?
    private let now: () -> Int64
    private let review: GrantReviewView
    private var presented = false
    private var active = false
    private var observation = 0
    private var sending: Task<Void, Never>?

    init(record: ElicitationRecord, store: ElicitationStore, computerName: String?, clock: (() -> Date)?) {
        self.record = record
        self.store = store
        fixtureComputerName = computerName
        let now = { clock.map { Int64($0().timeIntervalSince1970 * 1_000) } ?? Int64(clamping: store.nowMillis(for: record.computer)) }
        self.now = now
        review = GrantReviewView(clock: now)
        super.init(frame: .zero)
        addSubview(review)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        review.frame = bounds
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { retire() }
    }

    func present(in state: UIScene.ActivationState) {
        guard state == .foregroundActive || state == .foregroundInactive else { return retire() }
        // The system's owner check can make the scene inactive. It must not
        // cancel the check it just started, or accept a second tap.
        active = state == .foregroundActive
        let first = !presented
        presented = true
        render(replace: first)
    }

    func retire() {
        presented = false
        active = false
        observation &+= 1
        sending?.cancel()
        sending = nil
        review.invalidate()
    }

    func update(_ next: ElicitationRecord) {
        guard next != record else { return }
        if !record.keepsGrantReviewOpen(with: next) {
            sending?.cancel()
            sending = nil
        }
        record = next
        if presented { render(replace: true) }
    }

    func refreshTime() {
        if presented { review.setDisplayState(displayState()) }
    }

    private func render(replace: Bool) {
        observation &+= 1
        let token = observation
        let (state, names) = withObservationTracking {
            (displayState(), store.pairedDisplayNames?())
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.presented, self.observation == token else { return }
                self.render(replace: false)
            }
        }
        review.setComputerDisplayNames(names)
        guard replace else {
            review.setDisplayState(state)
            return
        }
        let shown = record
        if let card = shown.permissionCard {
            review.show(card, reviewExpiresAtMs: shown.expiresAtMs, state: state, onApprove: { [weak self] in
                self?.answer(shown, approve: true)
            }, onDecline: { [weak self] in
                self?.answer(shown, approve: false)
            })
        } else {
            review.showUnreadable(reviewExpiresAtMs: shown.expiresAtMs, state: state) { [weak self] in
                self?.answer(shown, approve: false)
            }
        }
    }

    private func displayState() -> GrantReviewView.DisplayState {
        GrantCardState.of(record, store: store, nowMs: now(), isSending: sending != nil, isActive: active,
            computerName: store.displayComputerName(at: record.computer, fixtureName: fixtureComputerName))
    }

    private func answer(_ shown: ElicitationRecord, approve: Bool) {
        guard presented, active, window != nil, sending == nil, record == shown,
              store.currentGrant(for: shown) != nil else { return }
        // Disable both controls synchronously, before the first suspension.
        review.setDisplayState(.busy)
        sending = Task { [weak self, store] in
            if approve { await store.approveGrant(shown) } else { await store.declineGrant(shown) }
            guard !Task.isCancelled, let self else { return }
            self.sending = nil
            if self.presented { self.render(replace: false) }
        }
    }
}

/// What the page of a permission card offers now, and the line that says why. Both pages of such cards ask here.
@MainActor enum GrantCardState {
    static func of(_ record: ElicitationRecord, store: ElicitationStore, nowMs: Int64, isSending: Bool, isActive: Bool = true,
                   computerName: String?) -> GrantReviewView.DisplayState {
        let id = record.id
        if !record.isPending {
            if record.state == "answered" {
                if record.answeredChoiceID == "decline" { return .outcome("Declined.") }
                return .outcome(record.answeredOption?.effect.isGrant == true
                    ? "Approved. Check Permissions to see where access is active." : ConfigPlanCard.noLongerPending)
            }
            return .outcome(ElicitationCardPresentation.outcomeLine(record, local: .none) ?? ConfigPlanCard.noLongerPending)
        }
        if isSending || store.signingGrantID == id { return .busy }
        let failure = store.failure.flatMap { $0.cardKey == id ? $0.text : nil }
        if store.localState(id: id) == .settling {
            return failure.map(GrantReviewView.DisplayState.error) ?? .busy
        }
        if store.isSettledElsewhere(id) || store.isLocallySettled(id) {
            return .outcome(failure ?? ConfigPlanCard.noLongerPending)
        }
        if let line = ElicitationCardPresentation.consoleNotice(record) { return .disabled(line) }
        if let expiry = record.expiresAtMs, nowMs >= expiry { return .outcome(GrantReviewView.timeElapsed) }
        guard isActive, store.currentGrant(for: record) != nil, store.signingGrantID == nil else { return .disabled("Waiting to confirm…") }
        guard record.soleOrdinaryOption(effect: .decline)?.id == "decline" else {
            return .disabled("This request can't be answered on this phone.")
        }
        guard let card = record.permissionCard else { return .declineOnly(failure ?? "You can still decline.") }
        guard store.namesOwnVault(card, on: record.computer) else {
            return .declineOnly("This request names the vault of another computer, so you can only decline it.")
        }
        switch card.timeState(nowMs: nowMs) {
        case .open: break
        case .deliveryOver: return .deadlinePassed(failure ?? "The delivery deadline has passed.")
        case .permissionOver:
            return .declineOnly(failure ?? (card.permissions.count <= 1 ? "This permission has expired."
                : "One of these permissions has expired."))
        case .checkClock: return .declineOnly(failure ?? "Check the date and time on this phone.")
        // The card itself still waits, but the vault's request on it has ended.
        case .requestOver: return .declineOnly(failure ?? GrantReviewView.timeElapsed)
        case nil: return .declineOnly(failure ?? "You can still decline.")
        }
        let computerName = computerName ?? "the computer"
        if card.signsList, !record.signatureList {
            return .declineOnly([failure, SignatureList.updateLine(computer: computerName)].compactMap { $0 }.joined(separator: " "))
        }
        guard store.configPlanRegistration(record) != nil else {
            return .declineOnly(failure ?? "This phone isn't set up to approve permissions on \(computerName) yet. You can still decline.")
        }
        return failure.map(GrantReviewView.DisplayState.retry) ?? .pending
    }
}
