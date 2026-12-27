import UIKit

final class VaultAccessCardView: ApprovalCardBody {
    private typealias Copy = VaultAccessCardPresentation
    private typealias Palette = ApprovalUI.Palette

    private let store: ElicitationStore
    private let fixtureComputerNames: [String]
    private var computerNames: [String] { store.displayComputerNames(fixtureNames: fixtureComputerNames) }
    private let clock: () -> Date
    private let close: () -> Void
    private let ownerCheck: DeviceOwnerCheck
    private var operation: Task<Void, Never>?
    private var activeAction: Action?
    private var homeProof: Task<Void, Never>?
    private var originIsHome: Bool?
    private var expanded = Set<LiteralPlace>()
    private var outcome: VaultAccessOutcome? { store.vaultAccessOutcome(for: record) }
    private var timing: Timing?

    init(store: ElicitationStore, record: ElicitationRecord, computerNames: [String], clock: (() -> Date)? = nil,
         ownerCheck: DeviceOwnerCheck = .current(), close: @escaping () -> Void) {
        self.store = store
        fixtureComputerNames = computerNames
        self.clock = clock ?? Date.init
        self.ownerCheck = ownerCheck
        self.close = close
        super.init(record: record)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used") }

    override func appeared() { inspectCard() }

    override func disappeared() {
        store.vetoVaultAccessReview(record)
        operation?.cancel()
        homeProof?.cancel()
    }

    override func recordDidChange(from previous: ElicitationRecord) {
        if !VaultAccessCard.sameCard(previous, record) {
            expanded.removeAll()
            if isPresentingCard { inspectCard() }
        }
    }

    private func inspectCard() {
        homeProof?.cancel()
        originIsHome = nil
        Task { [store, record] in await store.resolveVaultAccess(record) }
        guard statement != nil, record.isPending, !timing(at: clock()).expired else { return }
        homeProof = Task { [weak self, store, record] in
            let isHome = await store.proveVaultAccessHome(record)
            guard let self, !Task.isCancelled else { return }
            originIsHome = isHome
            refreshContent()
        }
    }

    #if DEBUG
    func waitForHomeProofForTesting() async { await homeProof?.value }
    #endif

    private struct Timing: Equatable { let expired: Bool; let day: Date }

    private func timing(at now: Date) -> Timing {
        let expired = record.state == ElicitationWireKeys.stateExpired || outcome == .refused(.expired)
            || record.expiresAtMs.map { Double($0) <= now.timeIntervalSince1970 * 1_000 } == true
        return Timing(expired: expired, day: Calendar.current.startOfDay(for: now))
    }

    override func secondDidChange() {
        if timing != timing(at: clock()) { refreshContent() }
    }

    private var statement: VaultAccessStatement? {
        Copy.statement(record)
    }

    private enum Stage: Equatable {
        case ready, waiting, checkingDecline, approved, lost, blocked, refused, expired, closed, unreadable
    }

    private func stage(expired: Bool) -> Stage {
        switch store.vaultAccessAttemptPhase(for: record) {
        case .approved: return .approved
        case .couldNotConfirm: return operation == nil ? .lost : .waiting
        case .inProgress: return .waiting
        case .blocked: return .blocked
        case nil: break
        }
        if activeAction == .decline || store.localState(id: record.id) == .settling { return .checkingDecline }
        if operation != nil { return .waiting }
        if statement == nil { return .unreadable }
        if case let .refused(code)? = outcome, code.isFinalDecision, code != .expired { return .refused }
        if record.state == ElicitationWireKeys.stateAnswered { return .closed }
        if expired { return .expired }
        if !record.isPending || store.isSettledElsewhere(record.id) || store.isLocallySettled(record.id) { return .closed }
        return .ready
    }

    override func rows() -> [UIView] {
        let now = clock()
        let timing = timing(at: now)
        self.timing = timing
        let stage = stage(expired: timing.expired)
        var rows: [UIView] = []
        if let statement {
            rows.append(header(statement, stage: stage, now: now, expired: timing.expired))
            if stage == .approved {
                rows.append(ApprovalUI.block(String(localized: .Elicitations.askOutcome), [ApprovalUI.text(Copy.approved(statement.kind), font(.body, weight: .semibold))]))
            }
            rows.append(grants(statement))
        } else {
            rows.append(ApprovalUI.block(nil, [warning(Copy.Words(Copy.unreadable))]))
        }
        if let status = status(stage, statement: statement) { rows.append(status) }
        if stage == .ready, originIsHome == false, outcome != .unprovenHome {
            rows.append(ApprovalUI.padded(warning(Copy.Words(Copy.wrongComputer)), horizontally: 4))
        }
        if let failure = store.failure, failure.cardKey == record.id {
            rows.append(ApprovalUI.padded(warning(Copy.Words(failure.text)), horizontally: 4))
        }
        let offered = actions(stage, expired: timing.expired)
        let buttons = offered.map { button($0, primary: $0 == offered.first) }
        if !buttons.isEmpty { rows.append(ApprovalUI.column(buttons)) }
        return rows
    }

    private func header(_ statement: VaultAccessStatement, stage: Stage, now: Date, expired: Bool) -> UIView {
        let title = Copy.title(statement)
        let heading: UIView
        if title.code == nil {
            heading = ApprovalUI.title(title.text, traits: traitCollection)
            heading.accessibilityLabel = title.text
            heading.accessibilityTraits.insert(.header)
        } else {
            heading = words(title, font: ApprovalUI.scaledFont(.title2, traitCollection, rounded: true, weight: .semibold),
                            weight: .semibold, place: .title, header: true)
        }
        let names = computerNames
        let computer = statement.computer.flatMap { store.secretVaultMembers.computer(named: $0) }
            .flatMap { names.indices.contains($0) && !names[$0].isEmpty ? names[$0] : nil }
            .map { VaultAccessLiteral(value: $0, monospaced: false).spelling(expanded: false) }
        var rows = [heading] + Copy.names(statement, computer: computer).enumerated().map {
            words($0.element, font: font(.body), color: Palette.inkSoft, place: .name($0.offset))
        }
        if let computer = Copy.computer(statement, members: store.secretVaultMembers, names: computerNames) {
            let font = font(.body, weight: .semibold)
            if computer.code == nil, !traitCollection.preferredContentSizeCategory.isAccessibilityCategory {
                rows.append(AskPageUI.caption(computer.text, symbol: "desktopcomputer", font: font, color: Palette.ink))
            } else {
                let icon = AskPageUI.symbol("desktopcomputer", font: font, color: Palette.ink)
                icon.contentMode = .scaleAspectFit
                let width = max(icon.image?.size.width ?? 0, font.lineHeight)
                let mark = AskPageFixedView(icon, width: width, height: font.lineHeight)
                rows.append(AskPageLine(leading: mark, body: words(computer, font: font, place: .computer), topAligned: true))
            }
        }
        if !expired, record.isPending, [.ready, .waiting, .lost].contains(stage) {
            let expiry = Copy.expiry(statement.expiresAtMillis, now: now)
            let clockFont = UIFont.preferredFont(forTextStyle: .caption1, compatibleWith: traitCollection)
            rows.append(ApprovalOffsetRow(AskPageUI.caption(expiry, symbol: "clock", font: clockFont, color: Palette.amber),
                                         top: 0.44, spokenClock: expiry))
        }
        return ApprovalUI.header(rows)
    }

    private func grants(_ statement: VaultAccessStatement) -> UIView {
        guard !statement.grants.isEmpty else { return ApprovalUI.block(nil, [ApprovalUI.text(Copy.noGrants, font(.body))]) }
        let heading = ApprovalUI.text(Copy.grantsHeading, font(.caption1, weight: .bold), Palette.inkSoft)
        heading.attributedText = NSAttributedString(string: Copy.grantsHeading, attributes: [.kern: 1.1])
        heading.accessibilityTraits.insert(.header)
        let block = ApprovalUI.block(nil, statement.grants.enumerated().map {
            words(Copy.grant($0.element), font: font(.body), place: .grant($0.offset))
        })
        return ApprovalUI.column([ApprovalUI.padded(heading, horizontally: 2), block], gap: 8)
    }

    private func status(_ stage: Stage, statement: VaultAccessStatement?) -> UIView? {
        let message: UIView
        switch stage {
        case .checkingDecline: return ApprovalUI.progress(String(localized: .Elicitations.approvalChecking))
        case .waiting:
            let indicator = UIActivityIndicatorView(style: .medium)
            indicator.startAnimating()
            return ApprovalUI.column([AskPageFixedView(indicator, width: 24, height: 24)])
        case .lost, .blocked:
            message = AskPageUI.caption(Copy.unconfirmed, symbol: "questionmark.circle", font: font(.body, weight: .semibold),
                                       color: Palette.brick)
        case .expired: message = warning(Copy.Words(Copy.expired))
        case .closed:
            if let statement, outcome == .notAnswerable, let copy = Copy.outcome(.notAnswerable, statement: statement) {
                message = warning(copy)
            } else if record.state == ElicitationWireKeys.stateAnswered || store.localState(id: record.id) == .answeredHere {
                message = warning(Copy.Words(Copy.alreadyAnswered))
            } else { return nil }
        case .ready, .refused:
            let computer = computerNames.indices.contains(record.computer)
                ? VaultAccessLiteral(value: computerNames[record.computer]).spelling(expanded: false) : nil
            guard let outcome, let statement,
                   let copy = Copy.outcome(outcome, statement: statement, computer: computer) else { return nil }
            message = warning(copy)
        case .unreadable, .approved: return nil
        }
        return ApprovalUI.padded(message, horizontally: 4)
    }

    private func warning(_ text: Copy.Words) -> UIView {
        let font = font(.body)
        if text.code == nil {
            return AskPageUI.caption(text.text, symbol: "exclamationmark.triangle", font: font, color: Palette.brick)
        }
        let icon = AskPageUI.symbol("exclamationmark.triangle", font: font, color: Palette.brick)
        let mark = AskPageFixedView(icon, width: icon.image?.size.width ?? 0, height: font.lineHeight)
        return AskPageLine(leading: mark, body: words(text, font: font, color: Palette.brick), gap: 6, topAligned: true)
    }

    private enum LiteralPlace: Hashable { case title, name(Int), computer, grant(Int), status }

    private func words(_ words: Copy.Words, font: UIFont, color: UIColor = Palette.ink, weight: UIFont.Weight = .regular,
                       place: LiteralPlace = .status, header: Bool = false) -> UIView {
        func line(_ value: Copy.Words) -> UIView {
            let view = value.code.map { VaultAccessLiteralLine(value, code: $0, font: font, color: color, weight: weight) as UIView }
                ?? ApprovalUI.text(value.text, font, color)
            if header { view.accessibilityTraits.insert(.header) }
            return view
        }
        guard words.literal?.canExpand == true else { return line(words) }
        return ApprovalUI.textDisclosure(expanded: expanded.contains(place), color: color,
            makeBody: { line($0 ? words.expanded() : words) }, didToggle: { [weak self] open in
                if open { self?.expanded.insert(place) } else { self?.expanded.remove(place) }
            }, relayout: { [weak self] in self?.layoutDisclosure($0) })
    }

    private func font(_ style: UIFont.TextStyle, weight: UIFont.Weight = .regular) -> UIFont {
        if style == .body {
            let base = UIFont.systemFont(ofSize: AskPageFonts.body.pointSize, weight: weight)
            return UIFontMetrics(forTextStyle: .body).scaledFont(for: base, compatibleWith: traitCollection)
        }
        return ApprovalUI.scaledFont(style, traitCollection, rounded: true, weight: weight)
    }

    private enum Action {
        case approve, decline, check

        var title: String {
            switch self {
            case .approve: String(localized: .Elicitations.actApprove)
            case .decline: String(localized: .Elicitations.actDecline)
            case .check: String(localized: .Elicitations.approvalCheckAgain)
            }
        }
    }

    private func actions(_ stage: Stage, expired: Bool) -> [Action] {
        switch stage {
        case .lost: return [.check]
        case .expired: return [.decline]
        case .unreadable where expired && record.isPending: return [.decline]
        case .ready, .unreadable:
            guard store.canAnswer(record) else { return [] }
            var result: [Action] = []
            if stage == .ready, originIsHome == true, outcome != .unprovenHome,
               VaultAccessCard.Choice.allow.isOffered(on: record) { result.append(.approve) }
            if VaultAccessCard.Choice.decline.isOffered(on: record) { result.append(.decline) }
            return result
        case .waiting, .checkingDecline, .approved, .refused, .closed, .blocked: return []
        }
    }

    private func button(_ action: Action, primary: Bool) -> AskPageButton {
        let symbol: String? = switch action {
        case .approve: nil
        case .decline: "xmark.circle"
        case .check: "arrow.clockwise"
        }
        return ApprovalUI.capsule(action.title, symbol: symbol, ownerCheck: action == .approve ? ownerCheck : nil,
            traits: traitCollection, kind: primary ? .primary : .secondary) {
            [weak self, record] in self?.perform(action, on: record)
        }
    }

    private func perform(_ action: Action, on presented: ElicitationRecord) {
        let expired = timing(at: clock()).expired
        guard isPresentingCard, operation == nil, record.hasSameTerms(as: presented),
              actions(stage(expired: expired), expired: expired).contains(action) else { return }
        if action == .decline, expired {
            close()
            return
        }
        activeAction = action
        operation = Task { [weak self, store] in
            if !Task.isCancelled {
                switch action {
                case .approve: _ = await store.approveVaultAccess(presented, reason: String(localized: .Elicitations.promptVaultRequest))
                case .check: _ = await store.checkVaultAccess(presented)
                case .decline: await store.declineVaultAccess(presented)
                }
            }
            guard let self else { return }
            operation = nil
            activeAction = nil
            refreshContent()
        }
        refreshContent()
    }
}
