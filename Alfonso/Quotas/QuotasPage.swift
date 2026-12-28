import UIKit

/// One reading per account across the paired computers.
final class QuotasPage: MenuScrollPage {
    override var reusesTextMeasurements: Bool { true }
    private let model: QuotasModel
    private var active: Bool
    private var visible = false
    private var startedFollowing = false
    private var follow: Task<Void, Never>?
    private var providerOffsets: [Data: CGFloat] = [:]
    var openBudgets: (() -> Void)?
    /// Opens the place of a button beside a reason. Without it there are no such buttons.
    var openPlace: ((TroublePlace) -> Void)?
    override var sides: CGFloat { 18 }
    override var topPadding: CGFloat { 8 }
    override var bottomPadding: CGFloat { 40 }

    init(model: QuotasModel, sceneState: UIScene.ActivationState, clock: MenuPageClock = MenuPageClock()) {
        self.model = model
        active = sceneState == .foregroundActive
        super.init(clock: clock, cadence: .periodic(60))
    }
    required init?(coder: NSCoder) { nil }
    deinit { follow?.cancel() }

    func setSceneState(_ state: UIScene.ActivationState) {
        let isActive = state == .foregroundActive
        guard active != isActive else { return }
        active = isActive
        updateFollow()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        visible = true
        updateFollow()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        visible = false
        startedFollowing = false
        updateFollow()
    }

    private func updateFollow() {
        if active, visible {
            guard follow == nil else { return }
            let resuming = startedFollowing
            follow = Task { [weak self, model] in
                guard !Task.isCancelled else { return }
                self?.startedFollowing = true
                await ManagementReadPriority.withBackground(if: resuming) { await model.follow() }
            }
        } else {
            follow?.cancel()
            follow = nil
        }
    }

    override func renderToken() -> MenuRenderToken? {
        MenuRenderToken([MenuRenderToken(model.accounts), MenuRenderToken(!model.readings.isEmpty),
                         MenuRenderToken(model.readOnce), MenuRenderToken(model.noneAvailable),
                         MenuRenderToken(model.unanswered), MenuRenderToken(now)])
    }

    override func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        providerOffsets.removeAll(keepingCapacity: true)
        var boxes: [MenuBox] = []
        var y = topPadding
        func append(_ box: MenuBox) { boxes.append(box); y += box.size.height }
        if model.readings.isEmpty {
            append(emptyState(width: width, category: category))
        } else {
            let providers = model.accounts
            let groups = providers.map(\.group)
            let names = model.displayNames
            append(QuotaGlanceStrip.box(groups, width: width) { [weak self] provider in
                self?.jump(to: Data(provider.utf8))
            })
            for (provider, group) in zip(providers, groups) {
                append(.empty(18))
                providerOffsets[Data(provider.name.utf8)] = y
                let lines = QuotasPresentation.computerLines(in: group,
                    computerIDs: provider.accounts.map(\.readingComputerID), names: names)
                append(QuotaProviderCard.box(group, now: now, width: width, computerLines: lines,
                                             computers: provider.accounts.map { names[$0.readingComputerID] }) { [weak self] index in
                    self?.open(provider.accounts[index])
                })
            }
            for (index, computer) in model.unanswered.enumerated() {
                append(MenuBox.text(computer.line, MenuFurnitureLayout.meta,
                                    PaperPalette.inkFaint, width: width - 4).inset(x: 2, top: index == 0 ? 26 : 6))
            }
        }
        if let openBudgets {
            append(.empty(18))
            append(BudgetsLayout(width: width, category: category)
                .link(String(localized: .Quotas.quotasSeeBudgets), topPadding: 5, open: openBudgets))
        }
        return boxes
    }

    private func emptyState(width: CGFloat, category: UIContentSizeCategory) -> MenuBox {
        var rows: [MenuBox]
        if model.noneAvailable {
            let symbol = "gauge.with.dots.needle.33percent"
            let image = MenuBox.icon(symbol, size: 30, weight: .light)
            let icon = MenuBox(size: image.size) {
                let frame = CGRect(origin: .zero, size: image.size)
                let view = UIView()
                let graphic = image.make()
                graphic.frame = frame
                view.addSubview(graphic)
                let element = UIAccessibilityElement(accessibilityContainer: view)
                element.accessibilityLabel = symbol
                element.accessibilityTraits = .image
                let inset = MenuFurnitureLayout.align(frame.width / 14)
                element.accessibilityFrameInContainerSpace = frame.insetBy(dx: inset, dy: inset)
                view.accessibilityElements = [element]
                return view
            }
            let text = model.computers.count == 1
                ? String(localized: .Quotas.quotasNotOffered(computer: model.computers.first?.name))
                : String(localized: .Quotas.quotasNotOfferedAny)
            rows = [icon, .text(text, .systemFont(ofSize: 15), PaperPalette.inkSoft, width: width, alignment: .center)]
        } else if model.readOnce {
            rows = [.text(String(localized: .Quotas.quotasUnread), .systemFont(ofSize: 15), PaperPalette.inkSoft, width: width),
                    MenuBox.text(String(localized: .Quotas.tryAgain), MenuFurnitureLayout.rounded(15, .semibold), PaperPalette.ink, width: width)
                        .action(String(localized: .Quotas.tryAgain)) { [model] in Task { await model.refresh() } }]
        } else {
            rows = [.spinner(category: category),
                    .text(String(localized: .Quotas.quotasReading), MenuFurnitureLayout.meta, PaperPalette.inkSoft, width: width)]
        }
        return MenuBox.column(rows, gap: 12, centered: true, width: width).inset(top: 120)
    }

    private func jump(to id: Data) {
        guard let y = providerOffsets[id] else { return }
        let maxY = max(0, scroll.contentSize.height + scroll.adjustedContentInset.bottom - scroll.bounds.height)
        UIView.animate(withDuration: 0.3, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) {
            self.scroll.contentOffset.y = min(y, maxY)
        }
    }

    private func open(_ account: QuotaAccounts.Account) {
        guard presentedViewController == nil else { return }
        var last = account
        let current: () -> QuotaAccounts.Account = { [model] in
            for provider in model.accounts {
                if let updated = provider.accounts.first(where: { $0.id == account.id }) {
                    last = updated
                    break
                }
            }
            return last
        }
        let display: () -> QuotaAccountSheet.Display = { [model] in
            let account = current()
            let names = model.displayNames
            let target = model.savedResetTarget(for: account)
            return .init(entry: account.entry, computers: account.computerIDs.compactMap { names[$0] },
                         resetComputer: names[target.computerID], offersHold: target.offersHold,
                         hasReplyToCheck: target.hasReplyToCheck, resetInFlight: target.inFlight,
                         openKind: target.openKind, allowedKinds: target.allowedKinds, openRequestID: target.openRequestID,
                         readingComputer: names[account.readingComputerID])
        }
        let result: (QuotasModel.SavedResetReply) -> QuotaAccountSheet.ResetResult = { [model] reply in
            .init(outcome: reply.outcome, computer: model.displayNames[reply.computerID], kind: reply.kind, requestID: reply.requestID,
                  causes: reply.causes)
        }
        let sheet = QuotaAccountSheet(display: display, clock: clock,
            useSavedReset: { [model] in result(await model.useSavedReset(for: current())) },
            checkSavedReset: { [model] in await model.checkSavedReset(for: current()).map(result) },
            useClaudeSavedReset: { [model] kind in result(await model.useSavedReset(for: current(), kind: kind)) })
        if openPlace != nil {
            sheet.openPlace = { [weak self] place in
                self?.dismiss(animated: true) { self?.openPlace?(place) }
            }
        }
        sheet.modalPresentationStyle = .pageSheet
        sheet.sheetPresentationController?.detents = [.medium(), .large()]
        sheet.sheetPresentationController?.prefersGrabberVisible = true
        present(sheet, animated: true)
    }
}

extension QuotasPresentation.Tone {
    var fill: UIColor {
        switch self {
        case .plenty: PaperPalette.moss
        case .tight: PaperPalette.amber
        case .usedUp: PaperPalette.brick
        case .unknown: PaperPalette.inkFaint
        }
    }

    var text: UIColor {
        switch self {
        case .usedUp: PaperPalette.brick
        case .tight: PaperPalette.amber
        case .plenty, .unknown: PaperPalette.inkSoft
        }
    }
}
