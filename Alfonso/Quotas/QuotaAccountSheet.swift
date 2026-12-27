import UIKit

/// Keeps local hold and recovery state while the account's reading refreshes underneath it.
final class QuotaAccountSheet: MenuScrollPage {
    struct Display: Equatable {
        let entry: QuotaEntry
        let computers: [String]
        let resetComputer: String?
        let offersHold: Bool
        let hasReplyToCheck: Bool
        let resetInFlight: Bool
        let openKind: String?
        let allowedKinds: Set<String>
        var openRequestID: String? = nil
        /// The name of the computer that has sent ``entry``.
        var readingComputer: String? = nil
    }

    struct ResetResult: Equatable {
        let outcome: SavedResetOutcome
        let computer: String?
        var kind: String? = nil
        var requestID: String? = nil
        /// The computer's reason for ``outcome``, only to say it.
        var causes: Trouble.Causes? = nil

        /// Usage Limits knows an open request by its id for a day and never uses a second saved reset for it.
        var trouble: Trouble? {
            Trouble(causes, module: Trouble.usageLimits, on: computer, changes: true, sameAgain: requestID != nil && !outcome.settlesRequest)
        }

        func isVisible(in display: Display) -> Bool {
            // A pending result describes a safe repeat only while that same request is open.
            outcome.settlesRequest || (requestID != nil && requestID == display.openRequestID && computer == display.resetComputer)
        }
    }

    /// Opens a place where the person can do something about a trouble. It has to close this sheet first.
    var openPlace: ((TroublePlace) -> Void)?
    private let display: () -> Display
    let useSavedReset: (() async -> ResetResult)?
    let useClaudeSavedReset: ((String) async -> ResetResult)?
    private let checkSavedReset: (() async -> ResetResult?)?
    private var savedResetOutcome: ResetResult?
    private var claudeResetOutcomes: [String: ResetResult]
    private var checking: Bool
    private var working = false
    private var workingKind: String?
    private var checkTask: Task<Void, Never>?
    override var sides: CGFloat { 20 }
    override var topPadding: CGFloat { 20 }
    override var bottomPadding: CGFloat { 20 }

    convenience init(entry: QuotaEntry, computer: String, useSavedReset: (() async -> SavedResetOutcome)? = nil,
         hasSavedResetToCheck: Bool = false, checkSavedReset: (() async -> SavedResetOutcome?)? = nil,
         useClaudeSavedReset: ((String) async -> SavedResetOutcome)? = nil,
         canUseClaudeSavedReset: @escaping (String) -> Bool = { _ in false },
         openClaudeSavedResetKind: String? = nil,
         initialClaudeResetOutcomes: [String: SavedResetOutcome] = [:], initialSavedResetOutcome: SavedResetOutcome? = nil,
         initialResetCauses: Trouble.Causes? = nil, clock: MenuPageClock = MenuPageClock()) {
        let requestID = "preview"
        self.init(display: {
            let kinds = entry.savedResets?.availableKinds.map(\.kind).filter(canUseClaudeSavedReset) ?? []
            return Display(entry: entry, computers: [computer], resetComputer: computer, offersHold: true,
                           hasReplyToCheck: hasSavedResetToCheck, resetInFlight: false,
                           openKind: openClaudeSavedResetKind, allowedKinds: Set(kinds), openRequestID: requestID,
                           readingComputer: computer)
        }, clock: clock, useSavedReset: useSavedReset.map { use in {
               .init(outcome: await use(), computer: computer, requestID: requestID)
           } },
           checkSavedReset: checkSavedReset.map { check in { await check().map {
               .init(outcome: $0, computer: computer, kind: openClaudeSavedResetKind, requestID: requestID)
           } } }, useClaudeSavedReset: useClaudeSavedReset.map { use in { kind in
               .init(outcome: await use(kind), computer: computer, kind: kind, requestID: requestID)
           } }, initialClaudeResetOutcomes: initialClaudeResetOutcomes,
           initialSavedResetOutcome: initialSavedResetOutcome, initialResetCauses: initialResetCauses)
    }

    init(display: @escaping () -> Display, clock: MenuPageClock,
         useSavedReset: (() async -> ResetResult)?, checkSavedReset: (() async -> ResetResult?)?,
         useClaudeSavedReset: ((String) async -> ResetResult)?,
         initialClaudeResetOutcomes: [String: SavedResetOutcome] = [:], initialSavedResetOutcome: SavedResetOutcome? = nil,
         initialResetCauses: Trouble.Causes? = nil) {
        self.display = display
        self.useSavedReset = useSavedReset
        self.checkSavedReset = checkSavedReset
        self.useClaudeSavedReset = useClaudeSavedReset
        let initial = display()
        checking = initial.hasReplyToCheck && !initial.resetInFlight
        savedResetOutcome = initialSavedResetOutcome.map {
            ResetResult(outcome: $0, computer: initial.resetComputer, requestID: initial.openRequestID, causes: initialResetCauses)
        }
        claudeResetOutcomes = initialClaudeResetOutcomes.mapValues {
            ResetResult(outcome: $0, computer: initial.resetComputer, requestID: initial.openRequestID, causes: initialResetCauses)
        }
        super.init(clock: clock, cadence: .periodic(60))
    }
    required init?(coder: NSCoder) { nil }
    deinit { checkTask?.cancel() }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        let current = display()
        guard checkTask == nil else { return }
        guard current.hasReplyToCheck, !current.resetInFlight else {
            if checking { checking = false; refresh() }
            return
        }
        checking = true
        refresh()
        checkTask = Task { [weak self, checkSavedReset] in
            let result = await checkSavedReset?()
            guard !Task.isCancelled, let self else { return }
            if let kind = result?.kind { claudeResetOutcomes[kind] = result }
            else if display().entry.provider != "claude" { savedResetOutcome = result }
            checking = false
            checkTask = nil
            refresh()
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        checkTask?.cancel()
        checkTask = nil
    }

    override func renderToken() -> MenuRenderToken? {
        MenuRenderToken([MenuRenderToken(display()),
            MenuRenderToken(savedResetOutcome), MenuRenderToken(claudeResetOutcomes), MenuRenderToken(checking),
            MenuRenderToken(working), MenuRenderToken(workingKind), MenuRenderToken(now)])
    }

    override func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        let current = display()
        let entry = current.entry
        let providerName = QuotasPresentation.providerName(entry.provider)
        let inside = width - 32
        var heading: [MenuBox] = [.section(providerName.uppercased(), width: width),
            .text(QuotasPresentation.rowName(entry), MenuFurnitureLayout.rounded(22, .semibold),
                  PaperPalette.ink, width: width, selectable: true)]
        if let org = entry.organisation, org != entry.email {
            heading.append(.text(org, .systemFont(ofSize: 14), PaperPalette.inkSoft, width: width))
        }
        var groups: [MenuBox] = [.column(heading, gap: 4, width: width)]
        let trouble = entry.trouble(on: current.readingComputer)
        if let trouble { groups.append(TroubleView.box(trouble, width: width, category: category, text: CauseText(now: now), open: openPlace)) }
        if !entry.windows.isEmpty {
            let windows = entry.windows.map { window -> MenuBox in
                let row = QuotaWindowRow.row(window, now: now, width: inside).combined
                guard let resets = window.resetsAt else { return row }
                let exact = MenuBox.text(String(localized: .Quotas.quotaStartsOver(time: SentenceValues(now: now).dayAndTime(resets, year: .always))),
                    MenuFurnitureLayout.rounded(11, .medium), PaperPalette.inkFaint, width: inside)
                return .column([row, exact], gap: 6, width: inside)
            }
            groups.append(section(String(localized: .Quotas.quotaHeadLimits), rows: windows, width: width))
        }
        if !entry.unmeteredPools.isEmpty {
            groups.append(section(String(localized: .Quotas.quotaHeadPools), rows: entry.unmeteredPools.map { QuotaUnmeteredRow.row($0, width: inside).combined },
                                  width: width))
        }
        if !entry.pools.isEmpty {
            groups.append(section(String(localized: .Quotas.quotaHeadCredit), rows: entry.pools.map { QuotaPoolRow.row($0, now: now, width: inside).combined }, width: width))
        }
        let codexResult = savedResetOutcome.flatMap { $0.isVisible(in: current) ? $0 : nil }
        let claudeResults = claudeResetOutcomes.filter { $0.value.isVisible(in: current) }
        if let saved = entry.savedResets, saved.availableCount > 0 || codexResult != nil || !claudeResults.isEmpty {
            let rows = entry.provider == "claude" ? claudeRows(saved, display: current, results: claudeResults, width: inside, category: category) :
                codexRows(saved, display: current, result: codexResult, width: inside, category: category)
            groups.append(section(String(localized: .Quotas.quotaHeadResets), rows: rows, width: width))
        }
        var facts: [MenuBox] = []
        func fact(_ title: String, _ value: String?) {
            guard let value else { return }
            let font = UIFont.systemFont(ofSize: 14)
            let name = MenuBox.text(title, font, PaperPalette.inkSoft, width: inside)
            let detail = MenuBox.text(value, font, PaperPalette.ink, width: inside - name.size.width - 8, alignment: .right)
            facts.append(MenuFurnitureLayout.trailing(name, font: font, detail, rightFont: font, width: inside))
        }
        fact(String(localized: .Quotas.quotasPlan), entry.plan.map(QuotasPresentation.plan))
        fact(String(localized: .Quotas.quotasRead), entry.fetchedAt.map { QuotasPresentation.age(of: $0, now: now) })
        // The card at the top says it better.
        if trouble == nil, let stale = entry.stale {
            fact(String(localized: .Quotas.quotasRefresh), stale.since.map { String(localized: .Quotas.quotaFailingSince(age: QuotasPresentation.age(of: $0, now: now))) } ?? String(localized: .Quotas.quotaFailing))
            fact(String(localized: .Quotas.quotasWhy), QuotasPresentation.staleReason(stale.reason))
        }
        fact(String(localized: .Quotas.quotaComputers(count: current.computers.count)),
             current.computers.isEmpty ? nil : current.computers.joined(separator: ", "))
        groups.append(section(String(localized: .Quotas.quotaHeadReading), rows: facts, width: width))
        scroll.rowGap = 22
        return groups
    }

    private func section(_ title: String, rows: [MenuBox], width: CGFloat) -> MenuBox {
        let heading = MenuBox.section(title, width: width - 4).inset(x: 2)
        let card = MenuBox.column(rows, gap: 12, width: width - 32).inset(x: 16, top: 16, bottom: 16)
            .card(.warm(radius: 18))
        return .column([heading, card], gap: 10, width: width)
    }

    private func codexRows(_ saved: QuotaSavedResets, display: Display, result: ResetResult?, width: CGFloat,
                           category: UIContentSizeCategory) -> [MenuBox] {
        var rows: [MenuBox] = [.text(String(localized: .Quotas.quotaResets(count: saved.availableCount)),
                                     .systemFont(ofSize: 15), PaperPalette.ink, width: width)]
        rows += saved.expiries.map { .text(String(localized: .Quotas.quotaExpiresFirst(day: QuotasPresentation.date($0, now: now))),
                                           MenuFurnitureLayout.meta, PaperPalette.inkSoft, width: width) }
        let controls = SavedResetControl.rows(remaining: saved.availableCount,
             computerName: result?.computer ?? display.resetComputer,
             enabled: useSavedReset != nil && display.offersHold, checking: checking, working: working,
             blocked: display.resetInFlight, outcome: result?.outcome, trouble: result?.trouble, width: width, category: category,
             open: openPlace) { [weak self] in self?.press(nil) }
        if !controls.isEmpty { rows.append(MenuBox.column(controls, gap: 10, width: width).inset(top: 4)) }
        return rows
    }

    private func claudeRows(_ saved: QuotaSavedResets, display: Display, results: [String: ResetResult], width: CGFloat,
                            category: UIContentSizeCategory) -> [MenuBox] {
        let kindChecking = checking ? display.openKind : nil
        var rows = ClaudeSavedResetRows.kinds(saved: saved, outcomes: results.mapValues(\.outcome)).map { kind -> MenuBox in
            let titleFont = UIFont.systemFont(ofSize: 15, weight: .semibold)
            let title = MenuBox.text(kind.name, titleFont, PaperPalette.ink, width: width)
            let count = MenuBox.text("\(kind.availableCount)", MenuFurnitureLayout.meta, PaperPalette.ink, width: width)
            var parts = [MenuFurnitureLayout.trailing(title, font: titleFont, count, rightFont: MenuFurnitureLayout.meta, width: width)]
            if let note = kind.explanation { parts.append(.text(note, MenuFurnitureLayout.meta, PaperPalette.inkSoft, width: width)) }
            if let expires = kind.soonestExpiresAt {
                parts.append(.text(String(localized: .Quotas.quotaExpiresFirst(day: QuotasPresentation.date(expires, now: now))), MenuFurnitureLayout.meta, PaperPalette.inkSoft, width: width))
            }
            if kind.isKnown {
                let state = ClaudeSavedResetRows.controlState(kind: kind.kind, checkingKind: kindChecking,
                     workingKind: workingKind, canUse: display.allowedKinds.contains(kind.kind) && !display.resetInFlight)
                let result = results[kind.kind]
                let controls = SavedResetControl.rows(remaining: kind.availableCount, provider: "claude", kind: kind.kind,
                     computerName: result?.computer ?? display.resetComputer,
                    enabled: useClaudeSavedReset != nil && display.offersHold, checking: state.checking,
                    working: workingKind == kind.kind, blocked: state.blocked, showsFootnote: false,
                     outcome: result?.outcome, trouble: result?.trouble, width: width, category: category,
                     open: openPlace) { [weak self] in self?.press(kind.kind) }
                if !controls.isEmpty { parts.append(.column(controls, gap: 10, width: width)) }
            }
            return MenuBox.column(parts, gap: 10, width: width).inset(top: 4, bottom: 4)
        }
        rows.append(.text(ClaudeSavedResetRows.footnote, MenuFurnitureLayout.meta, PaperPalette.inkSoft, width: width))
        return rows
    }

    private func press(_ kind: String?) {
        let current = display()
        guard !working, !checking, !current.resetInFlight, current.offersHold else { return }
        let use: () async -> ResetResult
        if let kind {
            guard current.allowedKinds.contains(kind), let useClaudeSavedReset else { return }
            use = { await useClaudeSavedReset(kind) }
        } else {
            guard let useSavedReset else { return }
            use = useSavedReset
        }
        working = true
        workingKind = kind
        refresh()
        Task { [weak self] in
            let result = await use()
            SavedResetControl.playFeedback(result.outcome)
            guard let self else { return }
            if let kind { claudeResetOutcomes[kind] = result } else { savedResetOutcome = result }
            working = false
            workingKind = nil
            refresh()
        }
    }
}
