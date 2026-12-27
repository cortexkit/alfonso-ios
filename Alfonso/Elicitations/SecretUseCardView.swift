import UIKit

/// The signed agent's identity and any attribution warning on a secret-use card.
@MainActor struct SecretUseAgentRow {
    let agent: SecretUseAgent
    let askedFrom: String?
    var accessibilityLabel: String { agent.title }

    func view() -> UIView {
        let palette = AgentPagePalette.UIColors.self
        var identity: [UIView] = [ApprovalUI.selectable(agent.title, AskPageFonts.option)]
        if let note = agent.note { identity.append(ApprovalUI.text(note, AskPageFonts.meta, palette.inkSoft)) }
        if let askedFrom { identity.append(AskPageUI.caption(askedFrom, symbol: "desktopcomputer")) }
        let face: UIView
        if let image = agent.asker.creature {
            let view = UIImageView(image: image)
            view.contentMode = .scaleAspectFit
            view.isAccessibilityElement = false
            face = view
        } else {
            let mark = AskPageUI.symbol("bubble.left.fill", font: .systemFont(ofSize: 12, weight: .semibold),
                                        color: agent.asker.tint.accentColor)
            mark.backgroundColor = palette.card
            mark.layer.cornerRadius = 15
            face = mark
        }
        var rows: [UIView] = [ApprovalIconRow(face, content: ApprovalUI.column(identity, gap: 2), width: 30, gap: 10, centered: true)]
        if let warning = agent.mismatchWarning {
            rows.append(AskPageUI.caption(warning, symbol: "exclamationmark.triangle.fill", font: AskPageFonts.body, color: palette.brick))
        }
        return ApprovalUI.column(rows, gap: 6)
    }
}

/// Draws vault statements and lets the model choose or confirm only the
/// explicitly selected items. The model owns all vault and card dispatch.
final class SecretUseCardView: ApprovalCardBody {
    private typealias Palette = AgentPagePalette.UIColors
    private typealias Furniture = SecretApprovalFurniture
    private let store: ElicitationStore
    private let fixtureComputerName: String?
    private let fixtureComputerNames: [String]
    private var computerName: String? { store.displayComputerName(at: record.computer, fixtureName: fixtureComputerName) }
    private var computerNames: [String] { store.displayComputerNames(fixtureNames: fixtureComputerNames) }
    private let directory: AgentCreatureDirectory
    private let clock: (() -> Date)?
    private let showVault: (SecretsViewModel) -> Void
    private var resolution: Task<Void, Never>?
    private var resolving = false
    private var fingerprintTask: Task<Void, Never>?
    private var fingerprint: String?
    private var lastTiming: Timing?

    private var model: SecretUseCardModel { store.secretUseModel(for: record) }
    private var items: [SecretUseCardItem] { SecretUseCard.items(record, members: store.secretVaultMembers) }
    private var vaultComputer: Int? { model.recoveryVaultComputer ?? store.secretVaultComputer(for: record) }
    private var vaultComputerName: String? {
        if let index = vaultComputer {
            let names = computerNames
            if names.indices.contains(index), !names[index].isEmpty { return names[index] }
            if index != record.computer { return nil }
        }
        if let recovery = model.recoveryVaultComputer, recovery != record.computer { return nil }
        return computerName
    }
    /// Fleet Allow needs a registered key; a decline-only card doesn't sign anything.
    private var answerable: Bool {
        store.canAnswer(record) && !store.isSettledElsewhere(record.id)
            && (model.stage != .choosing || !model.offersAllow(items) || store.offersSecretApproval(items))
    }

    init(store: ElicitationStore, record: ElicitationRecord, computerName: String? = nil, computerNames: [String] = [],
         directory: AgentCreatureDirectory = .shared, clock: (() -> Date)? = nil,
         showVault: @escaping (SecretsViewModel) -> Void = { _ in }) {
        self.store = store
        fixtureComputerName = computerName
        fixtureComputerNames = computerNames
        self.directory = directory
        self.clock = clock
        self.showVault = showVault
        super.init(record: record)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used") }

    override func disappeared() {
        resolving = false
        resolution?.cancel()
        resolution = nil
        fingerprintTask?.cancel()
        fingerprintTask = nil
    }

    private struct Timing: Equatable { let expiry: String?; let blocker: String? }

    private func timing(_ items: [SecretUseCardItem]) -> Timing {
        let now = Int64((clock?() ?? Date()).timeIntervalSince1970 * 1_000)
        return Timing(expiry: record.isPending ? ElicitationCardPresentation.expiryLine(
            expiresAtMs: SecretUseCard.earliestExpiry(items) ?? record.expiresAtMs, nowMs: now) : nil,
            blocker: model.stage == .choosing && answerable ? model.allowBlocker(record, items: items, nowMillis: now) : nil)
    }

    override func secondDidChange() {
        if record.isPending, lastTiming != timing(items) { refreshContent() }
    }

    override func rows() -> [UIView] {
        let model = model
        let items = items
        let timing = timing(items)
        lastTiming = timing
        if resolving != (model.stage == .unconfirmed) {
            resolving = model.stage == .unconfirmed
            resolution?.cancel()
            resolution = resolving ? Task { [record, store] in await model.resolveUnconfirmed(record, store: store) } : nil
        }
        let heading = SecretUseCard.heading(record, items: items, computer: computerName)
        var header: [UIView] = [ApprovalUI.title(heading, traits: traitCollection)]
        if let worker = SecretUseCard.workerLine(record, items: items) { header.append(ApprovalUI.text(worker)) }
        if model.offersAllow(items), !items.contains(where: { $0.statement?.localUse != nil }) {
            header.append(ApprovalUI.text(SecretUseCard.explanation(items), AskPageFonts.body, Palette.inkSoft))
        }
        if let expiry = timing.expiry { header.append(ApprovalUI.expiry(expiry)) }
        var rows: [UIView] = [ApprovalUI.header(header)]
        if let unverified = ElicitationUnverifiedLine.view(record) { rows.append(unverified) }
        if let outcome = ElicitationCardPresentation.outcomeLine(record, local: store.localState(id: record.id)) {
            rows.append(ApprovalUI.block(String(localized: .Elicitations.askOutcome), [ApprovalUI.text(outcome, AskPageFonts.option)]))
        }
        if items.isEmpty, let problem = SecretUseCard.bodyProblem(record) {
            rows.append(ApprovalUI.block(nil, [ApprovalUI.warning(problem)]))
        }
        let choosing = answerable && model.stage == .choosing && model.offersAllow(items)
        rows += items.map { itemSection($0, of: items, choosing: choosing) }
        if answerable, model.stage == .choosing, let durations = durationSection(items) { rows.append(durations) }
        rows += statusSection()
        if answerable || model.recoveryVaultComputer != nil {
            let actions = actionsSection(items, timing: timing)
            if !actions.isEmpty { rows.append(ApprovalUI.column(actions)) }
        }
        return rows
    }

    private func itemSection(_ item: SecretUseCardItem, of items: [SecretUseCardItem], choosing: Bool) -> UIView {
        let model = model
        let count = items.count
        let on = model.isOn(item)
        var rows: [UIView] = []
        if count > 1, choosing, item.readable != nil {
            rows.append(ApprovalToggle(String(localized: .Elicitations.requestInclude), on: on) { model.setOn($0, item: item, among: items) })
        }
        if let statement = item.statement {
            var details: [UIView] = []
            let showsAgentDetails = !SecretUseCard.isUnattributedFleetRequest(statement)
            let askedFrom = SecretUseCard.askedFromLine(statement, computer: computerName)
            if showsAgentDetails {
                let agent = SecretUseCard.agent(for: statement, subject: record.subject) { directory.entry(agentID: $0) }
                details.append(SecretUseAgentRow(agent: agent, askedFrom: askedFrom).view())
            } else if let askedFrom {
                details.append(AskPageUI.caption(askedFrom, symbol: "desktopcomputer"))
            }
            if let local = statement.localUse {
                if local.program == "sudo" { details.append(secretRow(statement)) }
                details.append(SecretLocalUseDetailsView.view(use: local, computer: computerName,
                                                              includesAgentClaims: showsAgentDetails))
            } else {
                details.append(secretRow(statement))
                let signsIn = statement.signsIn && SecretUseCard.signingIn(items) < count
                details.append(Furniture.scope(SecretUseCard.useDetails(statement) + (signsIn ? [SecretUseCard.alsoSignsIn] : []),
                                               traits: traitCollection))
            }
            if showsAgentDetails {
                details.append(AskPageUI.caption(SecretUseCard.coverageLine(statement), symbol: "person.2",
                                                font: AskPageFonts.body, color: Palette.inkSoft))
            }
            let detail = ApprovalUI.column(details)
            detail.alpha = on || !choosing ? 1 : 0.45
            rows.append(detail)
            if let result = resultLine(item) {
                let request = item.requestID
                let included = request != nil && model.sentIndexes.contains(item.index)
                let granted = request.flatMap { model.results[$0] } == .granted
                rows.append(AskPageUI.caption(result, symbol: !included ? "minus.circle" : granted ? "checkmark.seal.fill" : "xmark.circle",
                    font: AskPageFonts.action, color: !included ? Palette.inkSoft : granted ? Palette.ink : Palette.brick))
            }
        } else {
            rows.append(ApprovalUI.warning(SecretUseCard.unreadableLine))
        }
        return ApprovalUI.block(count > 1 ? String(localized: .Elicitations.requestPosition(number: item.index + 1, count: count)) : nil, rows)
    }

    private func secretRow(_ statement: SecretUseStatement) -> UIView {
        let secret = SecretUseCard.secretLine(statement)
        return Furniture.secret(name: secret.name, kind: secret.kind, traits: traitCollection)
    }

    private func resultLine(_ item: SecretUseCardItem) -> String? {
        guard let duration = model.sentDuration, item.readable != nil else { return nil }
        guard model.sentIndexes.contains(item.index) else { return model.results.isEmpty ? nil : SecretUseCard.leftOutLine }
        guard let requestID = item.requestID, let outcome = model.results[requestID] else { return nil }
        return SecretUseCard.resultLine(outcome, duration: duration, computer: vaultComputerName)
    }

    private func durationSection(_ items: [SecretUseCardItem]) -> UIView? {
        let model = model
        guard let current = model.duration(items) else { return nil }
        return Furniture.durations(model.offeredDurations(items), current: current, traits: traitCollection) {
            model.chosenDuration = $0
        }
    }

    private func statusSection() -> [UIView] {
        var rows: [UIView] = []
        switch model.stage {
        case .approving: rows.append(Furniture.statusProgress(VerificationWords.waiting))
        case .answeringCard: rows.append(Furniture.statusProgress(String(localized: .Elicitations.requestAnswering)))
        case .unconfirmed: rows.append(Furniture.unconfirmed())
        case .choosing, .noneGranted, .finished: break
        }
        if let hold = model.vaultHold {
            if fingerprintTask == nil, fingerprint == nil {
                fingerprintTask = Task { [weak self] in
                    let fingerprint = await QRPairingModel.phoneFingerprint()
                    guard let self, !Task.isCancelled else { return }
                    self.fingerprint = fingerprint
                    refreshContent()
                }
            }
            rows.append(Furniture.hold(hold, fingerprint: fingerprint))
        } else if let notice = model.notice { rows.append(Furniture.warning(notice)) }
        if let failure = store.failure, failure.cardKey == record.id { rows.append(Furniture.warning(failure.text)) }
        if model.stage == .finished, model.heldEnvelope != nil, record.isPending { rows.append(Furniture.heldApproval(vaultComputerName)) }
        return rows
    }

    private func actionsSection(_ items: [SecretUseCardItem], timing: Timing) -> [UIView] {
        let busy = store.submittingID != nil
        let model = model
        switch model.stage {
        case .choosing:
            guard model.offersAllow(items) else { return declineButton(busy: busy) }
            let allow: UIView
            if model.isConfirmingPermanent, record.soleOrdinaryOption(effect: .grant) != nil {
                allow = permanentConfirmation(items, enabled: timing.blocker == nil && !busy)
            } else {
                var rows: [UIView] = [ApprovalUI.capsule(String(localized: .Elicitations.actAllow), ownerCheck: model.ownerCheck,
                    traits: traitCollection, kind: .primary, enabled: timing.blocker == nil && !busy) { [model, record, store, computer = vaultComputerName, clock] in
                    Task { await model.allow(record, store: store, computer: computer, now: clock?() ?? Date()) }
                }]
                if let blocker = timing.blocker {
                    rows.append(ApprovalUI.padded(ApprovalUI.text(blocker, AskPageFonts.meta, Palette.inkSoft), horizontally: 4))
                }
                allow = ApprovalUI.column(rows, gap: 8)
            }
            return [allow] + declineButton(busy: busy)
        case .unconfirmed, .answeringCard:
            return [openVaultButton()]
        case .noneGranted:
            return declineButton(busy: busy)
        case .finished where model.heldEnvelope != nil && record.isPending:
            guard answerable, model.canResendCardAnswer(record, members: store.secretVaultMembers) else {
                return [openVaultButton()]
            }
            let retry = ApprovalUI.capsule(String(localized: .Elicitations.answerSendAgain), symbol: "arrow.up.circle", traits: traitCollection,
                         kind: .primary, enabled: !busy) { [model, record, store] in
                Task { await model.resendCardAnswer(record, store: store) }
            }
            return [retry, openVaultButton(kind: .secondary)]
        case .finished, .approving:
            return []
        }
    }

    /// This second button has its own target: the tap choosing Allow cannot
    /// also confirm permanent or worker-wide access.
    private func permanentConfirmation(_ items: [SecretUseCardItem], enabled: Bool) -> UIView {
        let model = model
        let lines = SecretUseCard.permanentLines(model.chosen(items), subject: record.subject) { directory.entry(agentID: $0) }
        return Furniture.permanentConfirmation(lines, ownerCheck: model.ownerCheck, traits: traitCollection, enabled: enabled,
            confirm: { [model, record, store, computer = vaultComputerName, clock] in
                Task { await model.allow(record, store: store, computer: computer, now: clock?() ?? Date()) }
            }, cancel: { model.cancelPermanentConfirmation() })
    }

    private func declineButton(busy: Bool) -> [UIView] {
        guard model.offersDecline, record.soleOrdinaryOption(effect: .decline) != nil else { return [] }
        return [ApprovalUI.capsule(String(localized: .Elicitations.actDecline), symbol: "xmark.circle", traits: traitCollection, enabled: !busy) { [store, record] in
            Task { await store.declineSecretUse(record) }
        }]
    }

    private func openVaultButton(kind: ApprovalUI.CapsuleKind = .primary) -> UIView {
        ApprovalUI.capsule(SecretUseCard.openSecretsLabel(computer: vaultComputerName), symbol: "key",
                           traits: traitCollection, kind: kind) { [weak self] in self?.openVault() }
    }

    private func openVault() {
        let computer = vaultComputer ?? record.computer
        let session = store.secretSession(forComputer: computer)
        let memberID = store.secretVaultMembers.memberIDs[computer] ?? ""
        showVault(SecretsViewModel(home: .fixed(session: session, memberID: memberID,
                                              computerName: vaultComputerName)))
    }
}

extension SecretApprovalFurniture {
    /// HOW LONG, with a chip for each length. `choose` also hears of a tap on the current one.
    static func durations(_ offered: [SecretModule.Duration], current: SecretModule.Duration, traits: UITraitCollection,
                          choose: @escaping (SecretModule.Duration) -> Void) -> UIView {
        let font = ApprovalUI.scaledFont(.footnote, traits, rounded: true, weight: .semibold)
        let buttons = offered.map { duration -> (AskPageButton, UILabel) in
            let chosen = current == duration
            let tint = duration == .permanent ? Palette.brick : Palette.amber
            let title = SecretUseCard.durationLabel(duration)
            let label = ApprovalUI.text(title, font, chosen ? tint : Palette.inkSoft)
            label.textAlignment = .center
            let words = AskPageColumn([.init(view: label)], padding: ApprovalDurationChips.padding)
            let card = AskPageCard(words, radius: 0, fill: chosen ? tint.withAlphaComponent(0.14) : Palette.card,
                stroke: chosen ? tint.withAlphaComponent(0.4) : Palette.hairline, inset: 0, castsShadow: false, isCapsule: true)
            let button = AskPageButton(title, content: card, traits: chosen ? .selected : []) {
                if current != duration { Haptics.play(.selection) }
                choose(duration)
            }
            return (button, label)
        }
        let chips = ApprovalDurationChips(buttons)
        let headingFont = ApprovalUI.scaledFont(.caption1, traits, rounded: true, weight: .bold)
        let title = String(localized: .Elicitations.howLongHeading)
        let heading = ApprovalUI.text(title, headingFont, Palette.inkSoft)
        heading.attributedText = NSAttributedString(string: title, attributes: [.kern: 1.1])
        return ApprovalUI.column([ApprovalUI.padded(heading, horizontally: 2), chips], gap: 8)
    }

    /// The second step before access without an end. `lines` say who can use what.
    static func permanentConfirmation(_ lines: [String], ownerCheck: DeviceOwnerCheck, traits: UITraitCollection, enabled: Bool,
                                      confirm: @escaping () -> Void, cancel: @escaping () -> Void) -> UIView {
        let title = ApprovalUI.scaledFont(.subheadline, traits, rounded: true, weight: .semibold)
        let meta = ApprovalUI.scaledFont(.caption1, traits, rounded: true, weight: .medium)
        var rows: [UIView] = [AskPageUI.caption(SecretUseCard.permanentTitle, symbol: "exclamationmark.triangle.fill", font: title, color: Palette.brick)]
        rows += lines.map { ApprovalUI.text($0) }
        rows.append(ApprovalUI.text(SecretUseCard.permanentFooter, meta, Palette.inkSoft))
        let warning = ApprovalDangerDrawing(content: ApprovalUI.column(rows))
        let card = AskPageCard(warning, radius: 18, stroke: Palette.brick.withAlphaComponent(0.45), inset: 0)
        let confirm = ApprovalUI.capsule(SecretUseCard.permanentChoice, ownerCheck: ownerCheck, traits: traits,
                                         kind: .destructive, enabled: enabled, action: confirm)
        let cancel = ApprovalUI.capsule(String(localized: .Elicitations.shorterTime), symbol: "arrow.uturn.backward", traits: traits, action: cancel)
        return ApprovalUI.column([card, confirm, cancel])
    }
}

private final class ApprovalDurationChips: UIView {
    static let padding = UIEdgeInsets(top: 8, left: 14, bottom: 8, right: 14)
    private let items: [(AskPageButton, UILabel)]

    init(_ items: [(AskPageButton, UILabel)]) {
        self.items = items
        super.init(frame: .zero)
        for (button, _) in items { addSubview(button) }
        accessibilityLabel = String(localized: .Elicitations.howLongLabel)
        accessibilityElements = items.map(\.0)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used") }

    private func frames(width: CGFloat) -> [CGRect] {
        let padding = Self.padding
        let horizontal = padding.left + padding.right
        let vertical = padding.top + padding.bottom
        let proposal = CGSize(width: max(0, width - horizontal), height: .greatestFiniteMagnitude)
        var x: CGFloat = 0, y: CGFloat = 0, height: CGFloat = 0
        return items.map { _, label in
            let words = label.sizeThatFits(proposal)
            let w = min(width, words.width + horizontal)
            let h = words.height + vertical
            if x > 0, x + w > width { x = 0; y += height + 8; height = 0 }
            let frame = CGRect(x: x, y: y, width: w, height: h)
            x += w + 8
            height = max(height, h)
            return frame
        }
    }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        CGSize(width: size.width, height: frames(width: size.width).map(\.maxY).max() ?? 0)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        for ((button, _), frame) in zip(items, frames(width: bounds.width)) { button.frame = frame }
    }
}

private final class ApprovalDangerDrawing: UIView {
    private let content: UIView
    private let watermark = AskPageUI.symbol("exclamationmark.shield", font: .systemFont(ofSize: 120),
                                              color: ApprovalUI.Palette.brick.withAlphaComponent(0.07))

    init(content: UIView) {
        self.content = content
        super.init(frame: .zero)
        clipsToBounds = true
        layer.cornerRadius = 18
        layer.cornerCurve = .continuous
        watermark.isUserInteractionEnabled = false
        addSubview(watermark)
        addSubview(content)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used") }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        let height = content.sizeThatFits(CGSize(width: max(0, size.width - 32), height: size.height)).height
        return CGSize(width: size.width, height: height + 32)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let size = watermark.image?.size ?? .zero
        watermark.frame = CGRect(x: bounds.width - size.width + 22, y: bounds.height - size.height + 26,
                                 width: size.width, height: size.height)
        content.frame = bounds.insetBy(dx: 16, dy: 16)
    }
}
