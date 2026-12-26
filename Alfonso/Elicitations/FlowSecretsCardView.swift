import UIKit

/// A flow install draws its signed identity and all scope statements. It has
/// no switches: Allow covers every listed secret, or the install is declined.
final class FlowSecretsCardView: ApprovalCardBody {
    private var explanationExpanded = false
    private typealias Palette = AgentPagePalette.UIColors
    private typealias Furniture = SecretApprovalFurniture
    private let store: ElicitationStore
    /// Opens Permissions, supplied by the screen that hosts the card. The card
    /// never holds a navigator: the hosting screen owns navigation, the same
    /// way it presents the vault sheet through `showVault`. Nil disables the
    /// Open Permissions button.
    private let openPermissions: (() -> Void)?
    private let fixtureComputerName: String?
    private let fixtureComputerNames: [String]
    private var computerName: String? { store.displayComputerName(at: record.computer, fixtureName: fixtureComputerName) }
    private var computerNames: [String] { store.displayComputerNames(fixtureNames: fixtureComputerNames) }
    private let clock: () -> Date
    private let showVault: (SecretsViewModel) -> Void
    private var resolution: Task<Void, Never>?
    private var resolving = false
    private var fingerprintTask: Task<Void, Never>?
    private var fingerprint: String?
    private var lastTiming: Timing?

    private var model: FlowSecretsCardModel { store.flowSecretsModel(for: record) }
    private var readBody: FlowSecretsCardBody? { FlowSecretsCard.body(record, members: store.secretVaultMembers) }
    /// Reads the grants-form card, which can also carry connections.
    private func readGrants(_ body: FlowSecretsCardBody?) -> FlowGrantsCardBody? {
        body == nil ? store.flowInstallGrants(record) : nil
    }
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
    private var computer: String { vaultComputerName ?? "the computer" }
    private var answerable: Bool { store.canAnswer(record) && !store.isSettledElsewhere(record.id) }

    init(store: ElicitationStore, record: ElicitationRecord, computerName: String? = nil,
         computerNames: [String] = [],
         showVault: @escaping (SecretsViewModel) -> Void = { _ in },
         openPermissions: (() -> Void)? = nil, clock: (() -> Date)? = nil) {
        self.store = store
        self.openPermissions = openPermissions
        fixtureComputerName = computerName
        fixtureComputerNames = computerNames
        self.clock = clock ?? { store.time(on: record.computer) }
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

    private struct Timing: Equatable {
        let expiry: String?
        let blocker: String?
    }

    private func timing(_ body: FlowSecretsCardBody?, grants: FlowGrantsCardBody?) -> Timing {
        let now = Int64(clock().timeIntervalSince1970 * 1_000)
        let blocker: String?
        if body != nil, model.stage == .choosing, answerable {
            blocker = model.allowBlocker(record, members: store.secretVaultMembers, nowMillis: now)
        } else if grants != nil, model.stage == .choosing, answerable {
            blocker = FlowSecretsCard.grantsAllowBlocker(record, body: grants, nowMillis: now, computer: computerName)
        } else {
            blocker = nil
        }
        return Timing(expiry: record.isPending ? ElicitationCardPresentation.expiryLine(
            expiresAtMs: body.flatMap(FlowSecretsCard.earliestExpiry) ?? record.expiresAtMs, nowMs: now) : nil,
            blocker: blocker)
    }

    override func secondDidChange() {
        let body = readBody
        if record.isPending, lastTiming != timing(body, grants: readGrants(body)) { refreshContent() }
    }

    override func rows() -> [UIView] {
        let body = readBody
        let grants = readGrants(body)
        let timing = timing(body, grants: grants)
        lastTiming = timing
        let model = model
        // Resolve an unconfirmed approval from its existing result; never resend it.
        let unconfirmed = model.stage == .unconfirmed || model.listApproval?.isGranted == false
        if resolving != unconfirmed {
            resolving = unconfirmed
            resolution?.cancel()
            resolution = resolving ? Task { [record, store] in await store.resolveUnconfirmedFlow(record) } : nil
        }
        var heading: [UIView] = []
        if let flow = body?.flow ?? grants?.flow {
            heading.append(ApprovalUI.title(FlowSecretsCard.heading(flow), traits: traitCollection, selectable: true))
            heading.append(AskPageUI.caption(FlowSecretsCard.versionLine(flow, computer: computerName),
                symbol: "desktopcomputer", font: AskPageFonts.body, color: Palette.inkSoft))
        } else {
            heading.append(ApprovalUI.title(FlowSecretsCard.heading(nil), traits: traitCollection))
        }
        if model.stage == .choosing, answerable { heading.append(ApprovalUI.text(FlowSecretsCard.explanation)) }
        if let notice = ElicitationCardPresentation.consoleNotice(record) {
            heading.append(AskPageUI.caption(notice, symbol: "desktopcomputer", font: AskPageFonts.action, color: Palette.ink))
        }
        if let expiry = timing.expiry { heading.append(ApprovalUI.expiry(expiry)) }
        var rows: [UIView] = [ApprovalUI.header(heading)]
        rows += ElicitationStructuredSections.warningsSection(record)
        if let comparison = ElicitationStructuredSections.comparisonSection(record) { rows.append(comparison) }
        if let body {
            var secrets: [UIView] = []
            for item in body.items {
                if item.index > 0 {
                    let line = UIView()
                    line.backgroundColor = Palette.hairline
                    secrets.append(AskPageFixedView(line, height: 1 / max(1, traitCollection.displayScale)))
                }
                secrets.append(secretRow(item))
            }
            rows.append(keySection(secrets))
        } else if let grants {
            var entries = grants.items.map { item -> (index: Int, row: UIView) in
                let secret = FlowSecretsCard.secretLine(item)
                return (item.index, ApprovalUI.column([
                    Furniture.secret(name: secret.name, kind: secret.kind, traits: traitCollection),
                    Furniture.scope(FlowSecretsCard.useDetails(item.use), traits: traitCollection),
                ], gap: 8))
            }
            entries += grants.connections.map { ($0.index, secretRow($0)) }
            var secrets: [UIView] = []
            // Grants and connections are read separately; their indices restore the served order.
            for entry in entries.sorted(by: { $0.index < $1.index }) {
                if !secrets.isEmpty { secrets.append(hairline()) }
                secrets.append(entry.row)
            }
            rows.append(keySection(secrets))
        } else {
            rows.append(ApprovalUI.block(nil, [ApprovalUI.warning(FlowSecretsCard.unreadableLine)]))
        }
        if let capabilities = ElicitationStructuredSections.capabilitiesSection(record) { rows.append(capabilities) }
        if let unverified = ElicitationUnverifiedLine.view(record) { rows.append(unverified) }
        if let changes = record.changes, record.comparison == nil { rows.append(ElicitationAuthorTextBlock.views(changes)) }
        if let explanation = record.explanation {
            rows.append(ElicitationAuthorTextBlock.explanation(explanation, expanded: explanationExpanded,
                didToggle: { [weak self] in self?.explanationExpanded = $0 },
                relayout: { [weak self] in self?.layoutDisclosure($0) }))
        }
        if let outcome = outcomeSection() { rows.append(outcome) }
        rows += statusSection()
        if answerable || model.recoveryVaultComputer != nil {
            let actions = actionsSection(body, grants: grants, timing: timing)
            if !actions.isEmpty { rows.append(ApprovalUI.column(actions)) }
        }
        return rows
    }

    private func keySection(_ rows: [UIView]) -> UIView {
        ApprovalUI.column([
            ApprovalUI.text(FlowSecretsCard.keyAccessCoverage),
            ApprovalUI.block(FlowSecretsCard.keyAccessTitle, rows, gap: 16),
        ])
    }

    private func hairline() -> UIView {
        let line = UIView()
        line.backgroundColor = Palette.hairline
        return AskPageFixedView(line, height: 1 / max(1, traitCollection.displayScale))
    }

    private func outcomeSection() -> UIView? {
        var rows: [UIView] = []
        if let outcome = ElicitationCardPresentation.outcomeLine(record, local: store.localState(id: record.id)) {
            rows.append(ApprovalUI.text(outcome, AskPageFonts.option))
        }
        if let execution = ElicitationCardPresentation.executionLine(record) {
            rows.append(AskPageUI.caption(execution, symbol: ElicitationCardPresentation.executionSymbol(record),
                                          font: AskPageFonts.body, color: Palette.ink))
        }
        return rows.isEmpty ? nil : ApprovalUI.block("Outcome", rows)
    }

    private func secretRow(_ item: FlowSecretsCardItem) -> UIView {
        let secret = FlowSecretsCard.secretLine(item.statement)
        var rows: [UIView] = [Furniture.secret(name: secret.name, kind: secret.kind,
                                              savedKeyID: secret.savedKeyID, traits: traitCollection)]
        if let provider = secret.provider, provider != secret.name {
            rows.append(ApprovalUI.selectable("Provider: \(provider)", AskPageFonts.meta, Palette.inkSoft))
        }
        rows.append(Furniture.scope(FlowSecretsCard.useDetails(item.statement), traits: traitCollection))
        if let outcome = model.results[item.requestID] {
            let text: String
            if item.statement.isConnectionEntry, case let .refused(code, refusal) = outcome {
                text = FlowSecretsCard.connectionRefusalLine(code: code, refusal: refusal)
            } else {
                text = outcome == .granted && model.stage == .notAllAllowed
                     ? FlowSecretsCard.grantedButNotInstalledLine : FlowSecretsCard.resultLine(outcome, computer: vaultComputerName)
            }
            rows.append(AskPageUI.caption(text, symbol: outcome == .granted ? "checkmark.seal.fill" : "xmark.circle",
                font: AskPageFonts.action, color: outcome == .granted ? Palette.ink : Palette.brick))
        }
        return ApprovalUI.column(rows, gap: 8)
    }

    private func statusSection() -> [UIView] {
        var rows: [UIView] = []
        let listUnconfirmed = record.isPending && model.listApproval?.isGranted == false
        switch model.stage {
        case .approving: rows.append(Furniture.statusProgress(VerificationWords.waiting))
        case .answeringCard: rows.append(Furniture.statusProgress("Answering the request…"))
        case .unconfirmed: rows.append(Furniture.unconfirmed())
        case .choosing where listUnconfirmed: rows.append(Furniture.unconfirmed())
        case .choosing, .notAllAllowed, .finished: break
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
        // The block above already says that the approval couldn't be confirmed.
        if let failure = store.failure, failure.cardKey == record.id,
           !(listUnconfirmed && failure.text == FlowSecretsCard.unconfirmedAnswerLine) { rows.append(Furniture.warning(failure.text)) }
        if model.stage == .finished && model.heldEnvelope != nil || model.listApproval?.isGranted == true, record.isPending { rows.append(Furniture.heldApproval(computer)) }
        return rows
    }

    private func actionsSection(_ body: FlowSecretsCardBody?, grants: FlowGrantsCardBody?, timing: Timing) -> [UIView] {
        let busy = store.submittingID != nil || store.signingGrantID == record.id
        let model = model
        switch model.stage {
        case .choosing:
            var actions: [UIView] = []
            // What was signed goes out as it is, or not at all: a second
            // approval, or a decline of the card alone, could leave the vault
            // with a grant nobody sees.
            if grants != nil, let held = model.listApproval {
                let label = held.isGranted ? "Send the answer again" : FlowSecretsCard.checkAgainLabel
                let button = ApprovalUI.capsule(label, symbol: "arrow.clockwise", traits: traitCollection, kind: .primary,
                    enabled: timing.blocker == nil && !busy) { [record, store] in
                    Task { await store.approveFlowInstallGrants(record) }
                }
                return [ApprovalUI.column([button] + blockerLine(timing), gap: 8)]
            }
            // There is nothing to tap while the card can't be approved here at all.
            if let grants, FlowSecretsCard.grantsUnavailableLine(record, body: grants, computer: computerName) != nil {
                return blockerLine(timing) + declineButton(busy: busy)
            }
            // An unreadable statement or flow identity leaves only Decline.
            if body != nil || grants != nil {
                let signsGrants = grants != nil
                let button = ApprovalUI.capsule("Allow", ownerCheck: model.ownerCheck,
                    traits: traitCollection, kind: .primary, enabled: timing.blocker == nil && !busy) { [model, record, store, computer, clock] in
                    // Vault grants are signed and sent with the card's answer;
                    // statements go to the vault first.
                    if signsGrants {
                        Task { await store.approveFlowInstallGrants(record) }
                    } else {
                        Task { await model.allow(record, store: store, computer: computer, now: clock()) }
                    }
                }
                actions.append(ApprovalUI.column([button] + blockerLine(timing), gap: 8))
            }
            return actions + declineButton(busy: busy)
        case .unconfirmed, .answeringCard:
            return [reviewAccess()]
        case .notAllAllowed:
            return declineButton(busy: busy)
        case .finished where model.heldEnvelope != nil && record.isPending:
            guard answerable, model.canResendCardAnswer(record, members: store.secretVaultMembers) else {
                return [reviewAccess()]
            }
            let retry = ApprovalUI.capsule("Send the answer again", symbol: "arrow.up.circle", traits: traitCollection,
                         kind: .primary, enabled: !busy) { [model, record, store] in
                Task { await model.resendCardAnswer(record, store: store) }
            }
            return [retry, reviewAccess(kind: .secondary)]
        case .finished, .approving:
            return []
        }
    }

    private func blockerLine(_ timing: Timing) -> [UIView] {
        guard let blocker = timing.blocker else { return [] }
        return [ApprovalUI.padded(ApprovalUI.text(blocker, AskPageFonts.meta, Palette.inkSoft), horizontally: 4)]
    }

    private func declineButton(busy: Bool) -> [UIView] {
        guard model.offersDecline, record.soleOrdinaryOption(effect: .decline) != nil else { return [] }
        return [ApprovalUI.capsule("Decline", symbol: "xmark.circle", traits: traitCollection, enabled: !busy) { [store, record] in
            Task { await store.declineSecretUse(record) }
        }]
    }

    private func reviewAccess(kind: ApprovalUI.CapsuleKind = .primary) -> UIView {
        if model.reviewInPermissions {
            let hint = ApprovalUI.text("Look under Flows to check what this flow can use.", AskPageFonts.meta, Palette.inkSoft)
            let button = ApprovalUI.capsule("Open Permissions", symbol: "key", traits: traitCollection,
                kind: kind, enabled: openPermissions != nil) { [weak self] in
                guard let self, isPresentingCard else { return }
                openPermissions?()
            }
            return ApprovalUI.column([ApprovalUI.padded(hint, horizontally: 4), button], gap: 8)
        }
        return ApprovalUI.capsule(SecretUseCard.openSecretsLabel(computer: vaultComputerName), symbol: "key",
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
