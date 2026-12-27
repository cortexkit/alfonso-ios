import SignedKit
import UIKit

/// The page of a card where the person chooses how long a Fonso may use a saved secret. It's the page of a `secret_use`
/// card, made of the same parts. What is signed underneath is a permission card, so the store answers it as one.
final class SecretGrantCardView: ApprovalCardBody {
    private typealias Palette = AgentPagePalette.UIColors
    private typealias Furniture = SecretApprovalFurniture
    private let store: ElicitationStore
    private let fixtureComputerName: String?
    private let directory: AgentCreatureDirectory
    private let clock: () -> Date
    private let ownerCheck: DeviceOwnerCheck
    let model: SecretGrantCardModel
    private var sending: Task<Void, Never>?
    private var lastTiming: Timing?

    private var nowMs: Int64 { Int64(clock().timeIntervalSince1970 * 1_000) }
    private var computerName: String? { store.displayComputerName(at: record.computer, fixtureName: fixtureComputerName) }

    init(store: ElicitationStore, record: ElicitationRecord, computerName: String?, directory: AgentCreatureDirectory,
         clock: @escaping () -> Date, model: SecretGrantCardModel = .init(), ownerCheck: DeviceOwnerCheck = .current()) {
        self.store = store
        fixtureComputerName = computerName
        self.directory = directory
        self.clock = clock
        self.model = model
        self.ownerCheck = ownerCheck
        super.init(record: record)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used") }

    /// Leaving the page stops an answer that isn't on its way yet.
    override func disappeared() { stop() }

    override func recordDidChange(from previous: ElicitationRecord) {
        model.cancelConfirmation()
        if !previous.keepsGrantReviewOpen(with: record) { stop() }
    }

    private func stop() {
        sending?.cancel()
        sending = nil
    }

    private struct Timing: Equatable {
        let expiry: String?
        let state: GrantReviewView.DisplayState
        let open: [String]
    }

    private func timing() -> Timing {
        let now = nowMs
        return Timing(
            expiry: record.isPending ? ElicitationCardPresentation.expiryLine(expiresAtMs: record.expiresAtMs, nowMs: now) : nil,
            state: GrantCardState.of(record, store: store, nowMs: now, isSending: sending != nil, computerName: computerName),
            open: record.permissionCard?.openChoices(nowMs: now).map(\.id) ?? [])
    }

    override func secondDidChange() {
        if record.isPending, lastTiming != timing() { refreshContent() }
    }

    override func rows() -> [UIView] {
        guard let card = record.permissionCard, card.offersLengths else { return [] }
        let timing = timing()
        lastTiming = timing
        let open = card.choices.filter { timing.open.contains($0.id) }
        let choice = model.current(open)
        let choosing = switch timing.state {
        case .pending, .retry: true
        default: false
        }
        var header: [UIView] = [
            ApprovalUI.title(card.secretsHeading, traits: traitCollection),
            ApprovalUI.text(card.secretsExplanation, AskPageFonts.body, Palette.inkSoft),
        ]
        if let notice = ElicitationCardPresentation.consoleNotice(record) {
            header.append(AskPageUI.caption(notice, symbol: "desktopcomputer", font: AskPageFonts.action, color: Palette.ink))
        }
        if let expiry = timing.expiry { header.append(ApprovalUI.expiry(expiry)) }
        var rows: [UIView] = [ApprovalUI.header(header)]
        if case let .outcome(text) = timing.state {
            rows.append(ApprovalUI.block("Outcome", [ApprovalUI.text(text, AskPageFonts.option)]))
        }
        rows += secrets(card, coverage: choice?.coverageLine)
        if choosing, let choice { rows.append(lengths(open, current: choice)) }
        rows += status(timing.state)
        let actions = actions(timing.state, card: card, choice: choice)
        if !actions.isEmpty { rows.append(ApprovalUI.column(actions)) }
        return rows
    }

    private func secrets(_ card: PermissionCard, coverage: String?) -> [UIView] {
        let agent = card.secretAgent { directory.entry(agentID: $0) }
        let rows = card.rows
        return rows.enumerated().map { index, row in
            var details: [UIView] = [
                // Such a card always comes from the computer that asked, so there's no other computer to name.
                SecretUseAgentRow(agent: agent, askedFrom: nil).view(),
                Furniture.secret(name: row.subject.name.id, kind: SecretPresentation.kindLabel(row.secretKind?.rawValue ?? ""),
                                 traits: traitCollection),
                Furniture.scope(row.secretUseDetails + (row.signsIn && !rows.allSatisfy(\.signsIn) ? [SecretUseCard.alsoSignsIn] : []),
                                traits: traitCollection),
            ]
            if let coverage {
                details.append(AskPageUI.caption(coverage, symbol: "person.2", font: AskPageFonts.body, color: Palette.inkSoft))
            }
            return ApprovalUI.block(rows.count > 1 ? "Request \(index + 1) of \(rows.count)" : nil, [ApprovalUI.column(details)])
        }
    }

    private func lengths(_ open: [SignedCard.Choice], current: SignedCard.Choice) -> UIView {
        let model = model
        var rows: [UIView] = []
        if let length = current.length {
            rows.append(Furniture.durations(model.lengths(open), current: length, traits: traitCollection) { model.choose($0) })
        }
        if let workers = model.workersSwitch(open) {
            rows.append(ApprovalUI.padded(ApprovalToggle("Also for its workers", on: workers) { model.setWorkers($0) }, horizontally: 4))
        }
        return ApprovalUI.column(rows, gap: 14)
    }

    private func status(_ state: GrantReviewView.DisplayState) -> [UIView] {
        switch state {
        case .busy:
            [Furniture.statusProgress(store.signingGrantID == record.id && store.localState(id: record.id) != .settling
                ? VerificationWords.waiting : "Answering the request…")]
        case let .retry(text), let .error(text): [Furniture.warning(text)]
        case let .declineOnly(text), let .deadlinePassed(text), let .disabled(text):
            [ApprovalUI.padded(ApprovalUI.text(text, AskPageFonts.body, Palette.inkSoft), horizontally: 4)]
        case .pending, .outcome: []
        }
    }

    private func actions(_ state: GrantReviewView.DisplayState, card: PermissionCard, choice: SignedCard.Choice?) -> [UIView] {
        let decline = ApprovalUI.capsule("Decline", symbol: "xmark.circle", traits: traitCollection) { [weak self] in
            self?.answer(nil)
        }
        switch state {
        case .pending, .retry:
            guard let choice else { return [decline] }
            let allow: () -> Void = { [weak self] in
                guard let self else { return }
                if model.allows(choice) { answer(choice.id) }
            }
            guard model.isConfirming(choice) else {
                return [ApprovalUI.capsule("Allow", ownerCheck: ownerCheck, traits: traitCollection, kind: .primary, action: allow),
                        decline]
            }
            let agent = card.secretAgent { directory.entry(agentID: $0) }
            let lines = card.rows.map {
                SecretUseCard.permanentLine(agent, workers: choice.workers == true, secret: $0.subject.name.id)
            }
            return [Furniture.permanentConfirmation(lines, ownerCheck: ownerCheck, traits: traitCollection, enabled: true,
                                                    confirm: allow, cancel: { [model] in model.cancelConfirmation() }), decline]
        case .declineOnly, .deadlinePassed: return [decline]
        case .busy, .disabled, .outcome, .error: return []
        }
    }

    /// Sends the choice that was on the page with this tap, or the no.
    private func answer(_ choice: String?) {
        guard isPresentingCard, sending == nil, store.currentGrant(for: record) != nil else { return }
        sending = Task { [weak self, store, record] in
            if let choice { await store.approveGrant(record, choice: choice) } else { await store.declineGrant(record) }
            guard !Task.isCancelled, let self else { return }
            sending = nil
            if isPresentingCard { refreshContent() }
        }
        refreshContent()
    }
}
