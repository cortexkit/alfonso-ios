import Observation
import SignedKit
import UIKit

@MainActor enum ElicitationUnverifiedLine {
    static let message = "The last approval couldn't be verified. Nothing was changed."

    static func view(_ record: ElicitationRecord) -> UIView? {
        record.unverified.map { _ in ApprovalUI.text(message, AskPageFonts.meta, ApprovalUI.Palette.inkSoft) }
    }
}

/// Consent options are answered only through the store. Disclosures, picks and
/// the one-use secure input belong to this particular instance of the card.
final class ElicitationCardView: ApprovalCardBody {
    private typealias Palette = AgentPagePalette.UIColors
    private let store: ElicitationStore
    private let clock: (() -> Date)?
    private let sealedText: SealedTextEntry
    private let directory: AgentCreatureDirectory
    private var spendingNames: Task<Void, Never>?
    private let fixtureComputerNames: [String]
    private var computerNames: [String] { store.displayComputerNames(fixtureNames: fixtureComputerNames) }
    private var picks: ElicitationPicksSelection
    var factsExpanded: Bool
    private var previewExpanded = false
    private var explanationExpanded = false
    private var sourceExpanded = false
    private var dangerExpanded = false
    private var displayedArm: ElicitationStore.ArmedChoice?
    private var armObservation = 0
    private var inputExpired = false
    private var inputExpiry: Task<Void, Never>?
    private var presenceTap: Task<Void, Never>?
    private let structured = ElicitationStructuredSections()
    private let submitting = UIActivityIndicatorView(style: .medium)
    private let grants = NSHashTable<AskPageButton>.weakObjects()
    private let sealedCheckBadges = NSMapTable<AskPageButton, UIView>.weakToWeakObjects()
    private var sealedBlock: AskPageColumn?
    private var lengthWarning: UILabel?
    private var headerColumn: AskPageColumn?
    private var savedHeader: (HeaderState, AskPageCard)?
    private var headerBodyCount = 0
    private var headerCountdown: Countdown?
    private var lastCountdown: Countdown?
    /// The media card's typed facts as last drawn, to bring back into view
    /// when the same card is re-served with other terms.
    private weak var mediaFactsBlock: UIView?
    /// Where the app's moves between foreground and background are announced.
    private let notifications: NotificationCenter
    private var sceneObservers: [NSObjectProtocol] = []
    /// Set while the app is inactive or in the background. iOS saves a picture
    /// of the screen for the app switcher as the app leaves, so a temporary
    /// preview's box shows its opening state instead of the text until the
    /// app is active again.
    private var previewCovered = false
    /// The computer said the card changed since its preview was opened. The
    /// line saying so stays above the box until the page closes.
    private var previewChanged = false
    /// An open started on its own after the card changed. If that one is
    /// refused as changed too, the box offers "Try again" instead of opening
    /// again without end.
    private var previewReopened = false
    private var previewOpen: Task<Void, Never>?
    private var previewOpens = 0
    /// What stands behind the ticks, and which lists of permissions are open.
    private var review = ChoiceReview()
    private var ticksRead: Task<Void, Never>?
    private let ticksPause: @Sendable (Duration) async throws -> Void
    /// The time after the last tick before the computer is asked about them.
    static let ticksDelay = Duration.milliseconds(300)
    /// Asked for when the page or the app comes to the front.
    private var hasPasscode = true

    private var local: ElicitationLocalState { store.localState(id: record.id) }
    private var answerable: Bool {
        !record.options.isEmpty && store.canAnswer(record) && !store.isSettledElsewhere(record.id)
    }

    private var isAbilityTurnOn: Bool { record.target?.kind == "ability" && record.supportedPicks != nil }
    override var rowSpacing: CGFloat { isAbilityTurnOn ? 14 : super.rowSpacing }

    init(store: ElicitationStore, record: ElicitationRecord, clock: (() -> Date)? = nil,
         factsExpanded: Bool = false, sealedText: SealedTextEntry = SealedTextEntry(), computerNames: [String] = [],
         directory: AgentCreatureDirectory = .shared, notifications: NotificationCenter = .default,
         ticksPause: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.store = store
        self.ticksPause = ticksPause
        self.clock = clock
        self.notifications = notifications
        self.sealedText = sealedText
        self.directory = directory
        fixtureComputerNames = computerNames
        self.factsExpanded = factsExpanded
        picks = ElicitationPicksSelection(opening: record)
        super.init(record: record)
        submitting.isAccessibilityElement = false
        submitting.isUserInteractionEnabled = false
        addSubview(submitting)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used") }

    override func appeared() {
        readSpendingNames()
        store.bindSealedText(sealedText, to: record)
        if record.options.isEmpty { factsExpanded = true }
        sealedText.update(record)
        scheduleInputExpiry()
        observeScene()
        if window?.windowScene?.activationState != .foregroundActive { previewCovered = true }
        openTransientPreview()
        if record.hasSignedChoices {
            hasPasscode = store.hasPasscode()
            readTicks()
            readTapKeyOffer()
        }
    }

    override func disappeared() {
        ticksRead?.cancel()
        ticksRead = nil
        spendingNames?.cancel()
        spendingNames = nil
        inputExpiry?.cancel()
        inputExpiry = nil
        if store.submittingID != record.id { presenceTap?.cancel() }
        store.releaseSealedText(sealedText, for: record.id)
        for observer in sceneObservers { notifications.removeObserver(observer) }
        sceneObservers = []
        previewOpen?.cancel()
        previewOpen = nil
        previewOpens += 1
        // A dismissed page can live on in a navigation transition. Clearing
        // the store alone leaves the text and VoiceOver label on the page.
        coverPreview()
        previewCovered = false
        previewChanged = false
        previewReopened = false
        store.closeTransientPreview(record)
    }

    override func recordDidChange(from previous: ElicitationRecord) {
        if previous.spendingScope != record.spendingScope || previous.spendingMedia != record.spendingMedia { readSpendingNames() }
        if record.isPending, record.round == previous.round {
            picks.retainOptions(from: record, previous: previous)
        } else {
            picks = ElicitationPicksSelection(opening: record)
        }
        sealedText.wipe()
        store.disarm()
        sealedText.update(record)
        scheduleInputExpiry()
        // The store dropped the preview opened for the card as it was. Open
        // the card as it is now, once more on its own if it changes again.
        previewReopened = false
        if store.transientPreview.phase(for: record.id) == .failed(.refused(.cardChanged)) { previewChanged = true }
        if record.transientPreview != nil, isPresentingCard { openTransientPreview() }
        if isPresentingCard, record.hasSignedChoices || previous.hasSignedChoices {
            readTicks()
            readTapKeyOffer()
        }
    }

    override func update(_ record: ElicitationRecord) {
        let previous = self.record
        super.update(record)
        // New terms on the same media card (another price, model, owner or
        // owner check) must not stay off-screen above the buttons. An
        // identical read never reaches here, and a countdown doesn't change
        // the record, so neither moves the page.
        let media = previous.spendingMedia != nil || record.spendingMedia != nil
        guard media, previous.id == record.id, previous.spendingMedia != record.spendingMedia
                || previous.requirePresence != record.requirePresence else { return }
        revealMediaFacts()
    }

    /// Scrolls so the top of the media facts shows, when it isn't already
    /// in view with the rows below it.
    private func revealMediaFacts() {
        layoutIfNeeded()
        guard let facts = mediaFactsBlock, facts.isDescendant(of: self) else { return }
        let frame = facts.convert(facts.bounds, to: self)
        let visibleTop = contentOffset.y + adjustedContentInset.top
        let visibleBottom = contentOffset.y + bounds.height - adjustedContentInset.bottom
        let needed = min(frame.height, visibleBottom - visibleTop)
        guard frame.minY < visibleTop || frame.minY + needed > visibleBottom else { return }
        let highest = -adjustedContentInset.top
        let lowest = max(highest, contentSize.height + adjustedContentInset.bottom - bounds.height)
        let target = min(max(frame.minY - adjustedContentInset.top - 12, highest), lowest)
        setContentOffset(CGPoint(x: contentOffset.x, y: target), animated: false)
    }

    private func readSpendingNames() {
        spendingNames?.cancel()
        if let media = record.spendingMedia {
            spendingNames = Task { [store] in await store.readSpendingNames(media) }
            return
        }
        guard let scope = record.spendingScope else { return }
        spendingNames = Task { [store] in await store.readSpendingNames(scope) }
    }

    /// The media card's words, or nil for any other card.
    private var mediaWords: SpendingMediaCardWords? {
        record.spendingMedia.map { SpendingMediaCardWords(card: $0, names: store.budgetNames ?? BudgetNames(), directory: directory) }
    }

    private func scheduleInputExpiry() {
        inputExpiry?.cancel()
        inputExpired = false
        guard record.isPending, record.sealedTextInput != nil || record.transientPreview != nil,
              let expiry = record.expiresAtMs else { return }
        let delay = millisUntil(expiry)
        inputExpiry = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
            guard let self else { return }
            // A later reply can correct the computer's time while this
            // sleeps. The phone's own clock can be set by hand, so without
            // the computer's time the sleep alone decides.
            if store.servesTime(record.computer), millisUntil(expiry) > 0 { return scheduleInputExpiry() }
            expireInput()
        }
    }

    private func millisUntil(_ expiry: Int64) -> Int64 {
        // The computer names the deadline, and an absurd one mustn't end the app.
        let (left, overflow) = expiry.subtractingReportingOverflow(Int64((clock?() ?? Date()).timeIntervalSince1970 * 1_000))
        return overflow ? (expiry < 0 ? 0 : .max) : max(0, left)
    }

    private func expireInput() {
        sealedText.wipe()
        inputExpired = true
        if record.transientPreview != nil { store.closeTransientPreview(record) }
        refreshContent()
    }

    override func secondDidChange() {
        if !inputExpired, record.transientPreview != nil, store.previewExpired(record) {
            expireInput()
            return
        }
        if record.isPending, lastCountdown != countdown() { refreshContent() }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        submitting.center = CGPoint(x: bounds.midX, y: bounds.midY - contentInset.bottom / 2)
        bringSubviewToFront(submitting)
    }

    override func prepareRows() { observeArm() }

    private func observeArm() {
        // Hiding a dangerous choice clears its confirmation without changing any visible option.
        // Track the arm separately so other store updates can still refresh the card normally.
        armObservation += 1
        let version = armObservation
        displayedArm = withObservationTracking { store.armed } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.isPresentingCard, self.armObservation == version else { return }
                self.refreshContent()
            }
        }
    }

    override func rows() -> [UIView] {
        let canAnswer = answerable && !(record.transientPreview != nil && inputExpired)
        if !canAnswer, sealedText.field != nil { sealedText.wipe() }
        grants.removeAllObjects()
        sealedCheckBadges.removeAllObjects()
        let seconds = countdown()
        lastCountdown = seconds
        if store.submittingID == record.id { submitting.startAnimating() } else { submitting.stopAnimating() }
        var rows: [UIView] = []
        // The header has room for only one line. Keep the whole target
        // readable even with a long worker or computer name.
        if record.changesEveryComputer {
            rows.append(ApprovalUI.text("On every computer", AskPageFonts.meta, Palette.inkSoft))
        } else if let target = ElicitationCardPresentation.targetComputer(
            record, names: computerNames, includesModuleByline: record.hasStructuredSections
        ) {
            rows.append(ApprovalUI.text("On \(target)", AskPageFonts.meta, Palette.inkSoft))
        }
        if let scope = record.spendingScope,
           let spenders = SpendingCardScope.view(scope.lines(names: store.budgetNames, directory: directory)) {
            rows.append(spenders)
        }
        if !record.hasStructuredSections {
            rows.append(isAbilityTurnOn ? abilityHeading(seconds) : headerSection(seconds, canAnswer: canAnswer))
            if let unverified = ElicitationUnverifiedLine.view(record) { rows.append(unverified) }
            if let changes = record.changes { rows.append(ElicitationAuthorTextBlock.views(changes)) }
            if let explanation = record.explanation {
                rows.append(ElicitationAuthorTextBlock.explanation(explanation, expanded: explanationExpanded,
                    didToggle: { [weak self] in self?.explanationExpanded = $0 },
                    relayout: { [weak self] in self?.layoutDisclosure($0) }))
            }
            if let outcome = outcomeSection() { rows.append(outcome) }
            if let preview = record.preview { rows.append(previewSection(preview)) }
            if let dryRun = record.dryRun { rows.append(dryRunSection(dryRun)) }
            if let code = record.sourceCode { rows.append(sourceSection(code)) }
            if let media = mediaWords {
                rows += mediaFactRows(media)
            } else if !record.facts.isEmpty { rows.append(factsSection()) }
            if let signIn = signInSection() { rows.append(signIn) }
            if let marker = record.transientPreview, canShowPreview { rows.append(transientPreviewBox(marker)) }
        } else {
            rows += structured.rows(record, traits: traitCollection, computerNames: computerNames) { [weak self] in
                self?.layoutDisclosure($0)
            }
            if let unverified = ElicitationUnverifiedLine.view(record) { rows.append(unverified) }
            if let outcome = outcomeSection() { rows.append(outcome) }
            if let marker = record.transientPreview, canShowPreview { rows.append(transientPreviewBox(marker)) }
            let safety = safetyRows(seconds)
            if !safety.isEmpty { rows.append(ApprovalUI.column(safety, gap: 6)) }
        }
        let failure = store.failure.flatMap { $0.cardKey == record.id ? $0 : nil }
        if let failure, failure.pickSection == nil {
            let line = failure.picksChanged
                ? AskPageUI.caption(failure.text, symbol: "exclamationmark.triangle", font: AskPageFonts.meta, color: Palette.amber)
                : ApprovalUI.warning(failure.text)
            rows.append(ApprovalUI.padded(line, horizontally: 4))
        }
        if record.isPending, record.asksForPicks {
            if let sections = record.supportedPicks?.sections {
                rows += sections.map { section in
                    ElicitationPicksUI.section(section, selection: picks,
                        enabled: canAnswer && store.checkingPresenceID == nil && store.signingGrantID == nil, flagged: failure?.pickSection == section.key,
                        traits: traitCollection) { [weak self] id in
                            guard let self, answerable, store.checkingPresenceID == nil, store.signingGrantID == nil,
                                  record.supportedPicks?.sections.contains(section) == true else { return }
                            picks.toggle(id, in: section)
                            store.disarm()
                            readTicks(after: Self.ticksDelay)
                            refreshContent()
                        }
                }
            } else {
                rows.append(ApprovalUI.padded(ApprovalUI.text("This version of Alfonso can’t show all the choices.",
                    AskPageFonts.meta, Palette.inkSoft), horizontally: 4))
            }
            if canAnswer, let allowed = ticksSection() { rows.append(allowed) }
        }
        // A marked media card with nothing it can offer draws no empty answer group.
        if canAnswer, !record.spendingMediaUnanswerable {
            rows.append(optionsSection())
            if !record.inputsUnreadable && !ElicitationCardPresentation.optionGroups(record).danger.isEmpty {
                rows.append(dangerZoneSection())
            }
        }
        if record.supportedPicks != nil || record.hasSignedChoices, record.isPending,
           store.checkingPresenceID == record.id || store.submittingID == record.id || store.signingGrantID == record.id {
            let computer = computerNames.indices.contains(record.computer) ? computerNames[record.computer] : "the computer"
            let line = store.checkingPresenceID == record.id
                ? VerificationWords.waiting : "Waiting for \(computer)…"
            rows.append(ApprovalUI.padded(ApprovalUI.text(line, AskPageFonts.meta, Palette.inkSoft), horizontally: 4))
        }
        return rows
    }

    private func abilityHeading(_ countdown: Countdown) -> UIView {
        let title = record.title.map { [ApprovalUI.text($0, AskPageFonts.question)] } ?? []
        let explains = record.title == nil || record.ownTitle != nil
        let prompt = !explains ? [] : record.prompt.components(separatedBy: "\n").map { ApprovalUI.text($0, AskPageFonts.body, Palette.inkSoft) }
        let safety = safetyRows(Countdown(block: countdown.block, expiry: nil))
        return ApprovalUI.padded(ApprovalUI.column(title + prompt + safety, gap: 5), horizontally: 2)
    }

    private struct HeaderState: Equatable {
        let record: ElicitationRecord
        let canAnswer: Bool
        let inputExpired: Bool
        let type: UIContentSizeCategory
        let mediaTitle: String?

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.record.hasSameTerms(as: rhs.record) && lhs.canAnswer == rhs.canAnswer
                && lhs.inputExpired == rhs.inputExpired && lhs.type == rhs.type && lhs.mediaTitle == rhs.mediaTitle
        }
    }

    private struct Countdown: Equatable {
        let block: String?
        let expiry: String?
    }

    private func countdown() -> Countdown {
        let nowMs = Int64((clock?() ?? Date()).timeIntervalSince1970 * 1_000)
        return Countdown(block: record.isPending ? ElicitationCardPresentation.blockLine(blockUntilMs: record.blockUntilMs, nowMs: nowMs) : nil,
            expiry: record.isPending ? ElicitationCardPresentation.expiryLine(expiresAtMs: record.expiresAtMs, nowMs: nowMs) : nil)
    }

    private func headerSection(_ countdown: Countdown, canAnswer: Bool) -> UIView {
        let mediaTitle = mediaWords?.title
        let state = HeaderState(record: record, canAnswer: canAnswer, inputExpired: inputExpired,
                                type: traitCollection.preferredContentSizeCategory, mediaTitle: mediaTitle)
        if let savedHeader, savedHeader.0 == state {
            if headerCountdown != countdown {
                // A countdown changes only the rows after the secure field.
                // Keeping the field in its original parent preserves focus.
                let safety = safetyRows(countdown)
                headerColumn?.replaceTrailingRows(after: headerBodyCount, with: safety.isEmpty ? [] : [
                    .init(view: ApprovalUI.column(safety, gap: 6), before: 12),
                ])
                headerCountdown = countdown
            }
            return savedHeader.1
        }
        var rows: [UIView] = []
        if let mediaTitle {
            // The media card's headline comes from the typed request, not the served prompt.
            rows.append(ApprovalUI.text(mediaTitle, ApprovalQuestion.font(traitCollection)))
        } else if record.sealedTextInput != nil, let title = record.ownTitle {
            rows.append(ApprovalUI.text(title, AskPageFonts.question))
            rows.append(ApprovalUI.text(record.prompt, AskPageFonts.body))
        } else {
            rows.append(ApprovalPrompt(record, traits: traitCollection))
        }
        if let target = record.target { rows.append(ApprovalUI.target(target)) }
        if record.spendingMediaUnanswerable {
            rows.append(ApprovalUI.text(SpendingMediaCardWords.unanswerable, AskPageFonts.body, Palette.inkSoft))
        } else if record.inputsUnreadable {
            rows.append(ApprovalUI.text(ConfigPlanCard.unreadable, AskPageFonts.body, Palette.inkSoft))
        } else if let input = record.sealedTextInput, canAnswer, !inputExpired {
            rows.append(makeSealedBlock(input))
        }
        if record.inputSupplied, !record.isPending, let requester = record.requesterName {
            rows.append(ApprovalUI.text("Sent sealed to \(requester).", AskPageFonts.meta, Palette.inkSoft))
        }
        if let module = ElicitationCardPresentation.moduleLine(record) {
            rows.append(ApprovalUI.text(module, AskPageFonts.meta, Palette.inkSoft))
        }
        headerBodyCount = rows.count
        headerCountdown = countdown
        let safety = safetyRows(countdown)
        if !safety.isEmpty { rows.append(ApprovalUI.column(safety, gap: 6)) }
        let content = ApprovalUI.column(rows, gap: 12)
        let header = AskPageCard(content, radius: 22, fill: Palette.amberWash, stroke: Palette.amberLine, inset: ApprovalUI.headerInset)
        savedHeader = (state, header)
        headerColumn = content
        return header
    }

    private func safetyRows(_ countdown: Countdown) -> [UIView] {
        var rows: [UIView] = []
        if let notice = ElicitationCardPresentation.consoleNotice(record) {
            rows.append(AskPageUI.caption(notice, symbol: "desktopcomputer", font: AskPageFonts.action, color: Palette.ink))
        } else if record.isPending, record.options.isEmpty {
            rows.append(AskPageUI.caption("Nothing to answer here. The details below say what to do.",
                                         symbol: "info.circle", font: AskPageFonts.body, color: Palette.inkSoft))
        }
        if let block = countdown.block {
            rows.append(AskPageUI.caption(block, symbol: "pause.circle.fill", font: AskPageFonts.action, color: Palette.brick))
        }
        if let expiry = countdown.expiry {
            let line = ApprovalUI.expiry(expiry)
            rows.append(countdown.block == nil && record.target?.kind == "flow" ? ApprovalOffsetRow(line, top: 0.67) : line)
        }
        return rows
    }

    private func makeSealedBlock(_ input: SealedTextInput) -> UIView {
        let field = SealedTextSecureField(title: input.label, entry: sealedText)
        field.valueDidChange = { [weak self] in self?.updateSealedControls() }
        let pad = AskPageColumn([.init(view: field)], padding: .init(top: 12, left: 14, bottom: 12, right: 14))
        let styled = AskPageCard(pad, radius: 16, inset: 0)
        let title = ApprovalUI.text(input.label, AskPageFonts.action)
        let warning = ApprovalUI.text("Too long for this request.", AskPageFonts.meta, Palette.inkSoft)
        let overLimit = (field.text?.utf8.count ?? 0) > input.maxBytes
        let block = ApprovalUI.column(overLimit ? [title, styled, warning] : [title, styled], gap: 6)
        sealedBlock = block
        lengthWarning = warning
        return block
    }

    private func updateSealedControls() {
        guard let input = record.sealedTextInput, let block = sealedBlock, let warning = lengthWarning else { return }
        let value = sealedText.field?.text ?? ""
        let enabled = store.submittingID == nil && store.checkingPresenceID == nil
            && !record.asksForPicks && !inputExpired && input.accepts(value) && previewAllowsApproval
        for button in grants.allObjects {
            button.setEnabled(enabled)
            sealedCheckBadges.object(forKey: button)?.isHidden = !enabled
        }
        let tooLong = value.utf8.count > input.maxBytes
        guard tooLong != (warning.superview === block) else { return }
        // Change only the trailing hint so key presses never detach the field.
        block.replaceTrailingRows(after: 2, with: tooLong ? [.init(view: warning, before: 6, fillsWidth: false)] : [])
        headerColumn?.invalidateMeasurements()
        invalidateRowMeasurements()
    }

    private func previewSection(_ preview: ElicitationRecord.Preview) -> UIView {
        let excerpt = ElicitationCardPresentation.previewExcerpt(preview.text)
        let contents = { (previewExpanded: Bool) in
            ApprovalUI.selectable(previewExpanded ? preview.text : excerpt.text)
        }
        if excerpt.truncated {
            let disclosure = ApprovalUI.textDisclosure(expanded: previewExpanded, color: Palette.amber,
                makeBody: { contents($0) }, didToggle: { [weak self] in self?.previewExpanded = $0 },
                relayout: { [weak self] in self?.layoutDisclosure($0) })
            return ApprovalUI.block(preview.label, [disclosure])
        }
        return ApprovalUI.block(preview.label, [contents(previewExpanded)])
    }

    private func dryRunSection(_ dryRun: ElicitationRecord.DryRun) -> UIView {
        var rows: [UIView] = [ApprovalUI.text(dryRun.summary)]
        if !dryRun.would.isEmpty {
            rows.append(ApprovalUI.column(dryRun.would.map {
                AskPageUI.caption($0, symbol: "arrow.turn.down.right", font: AskPageFonts.body, color: Palette.inkSoft)
            }, gap: 4))
        }
        rows += dryRun.problems.map {
            AskPageUI.caption($0, symbol: "exclamationmark.triangle.fill", font: AskPageFonts.body, color: Palette.amber)
        }
        return ApprovalUI.block("Dry run", rows)
    }

    private func sourceSection(_ code: ElicitationRecord.SourceCode) -> UIView {
        let toggle = ApprovalUI.disclosure(ElicitationCardPresentation.sourceTitle(code), expanded: sourceExpanded, gap: 8,
            makeBody: { $0 ? ApprovalHorizontalSource(code.text) : nil }, didToggle: { [weak self] in self?.sourceExpanded = $0 },
            relayout: { [weak self] in self?.layoutDisclosure($0) })
        return ApprovalUI.block(nil, [toggle])
    }

    private func factsSection() -> UIView {
        let facts = record.facts
        let toggle = ApprovalUI.disclosure("Details", expanded: factsExpanded, gap: 8,
            makeBody: { $0 ? ApprovalUI.column(facts.map(ElicitationStructuredSections.factRow)) : nil },
            didToggle: { [weak self] in self?.factsExpanded = $0 }, relayout: { [weak self] in self?.layoutDisclosure($0) })
        return ApprovalUI.block(nil, [toggle])
    }

    /// Says where the card's sign-in button is. It leaves with the answers
    /// when the card ends, also when the phone knows only that it ended.
    private func signInSection() -> UIView? {
        guard record.signIn != nil, record.isPending, local != .gone, !store.isSettledElsewhere(record.id) else { return nil }
        let place = ElicitationCardPresentation.signInPlace(computer: RecordOpenProblem.name(record.computer, in: computerNames))
        let note = ElicitationCardPresentation.signInButtonNote
        let icon = AskPageUI.symbol("desktopcomputer", font: mediaValueFont, color: Palette.ink)
        let words = ApprovalUI.column([ApprovalUI.text(place, mediaValueFont), ApprovalUI.text(note, noteFont, Palette.inkSoft)], gap: 2)
        let row = ApprovalIconRow(icon, content: words, width: icon.image?.size.width ?? mediaValueFont.pointSize, gap: 8,
                                  iconHeight: mediaValueFont.lineHeight)
        let group = ApprovalAXGroup(row, spoken: "\(place). \(note)")
        group.accessibilityTraits = .staticText
        return ApprovalUI.block(nil, [group])
    }

    // MARK: Temporary preview

    private var canShowPreview: Bool {
        !inputExpired && store.canShowPreview(record)
    }

    /// The card's temporary preview, drawn from where its open stands. While
    /// the app is inactive the box shows its opening state whatever the
    /// phase, so the text is never in the app switcher's picture.
    private func transientPreviewBox(_ marker: TransientPreviewMarker) -> UIView {
        let retry: () -> Void = { [weak self] in self?.openTransientPreview() }
        let body: TransientPreviewSection.Body
        switch previewCovered ? .opening : store.transientPreview.phase(for: record.id) {
        case let .open(content):
            previewReopened = false
            body = .text(content.text)
        case .failed(.refused(.cardChanged)):
            // Nothing was approved; the text must be opened again before an
            // approve. Open it once on its own, keeping the line above the box.
            previewChanged = true
            if previewReopened {
                body = .failed(retry: retry)
            } else {
                previewReopened = true
                openTransientPreview()
                body = .opening
            }
        case .failed:
            body = .failed(retry: retry)
        case .opening:
            body = .opening
        case nil:
            // The preview was dropped, as when the connection was lost or an
            // approve used its challenge, and has to be opened again.
            if previewOpen == nil { openTransientPreview() }
            body = .opening
        }
        return TransientPreviewSection(label: marker.label, changed: previewChanged, body: body, traits: traitCollection)
    }

    /// Approve is possible only while the preview's text is on screen. Decline
    /// never waits for it.
    private var previewAllowsApproval: Bool {
        guard record.transientPreview != nil else { return true }
        guard !previewCovered, case .open = store.transientPreview.phase(for: record.id) else { return false }
        return true
    }

    /// Starts an open of the card as shown now. The task checks again when it
    /// runs: the page may have closed or been covered, or another open may
    /// have replaced this one, before it starts, and starting it then would
    /// fetch the text for a page that no longer shows it.
    private func openTransientPreview() {
        guard isPresentingCard, !previewCovered, canShowPreview else { return }
        previewOpen?.cancel()
        previewOpens += 1
        let attempt = previewOpens
        let record = record
        previewOpen = Task { [weak self, store] in
            guard let self, previewOpens == attempt, isPresentingCard, !previewCovered, !Task.isCancelled else { return }
            await store.openTransientPreview(record)
            guard previewOpens == attempt else { return }
            previewOpen = nil
        }
    }

    func setPreviewSceneState(_ state: UIScene.ActivationState) {
        if !isPresentingCard {
            previewCovered = state != .foregroundActive
        } else if state == .foregroundActive {
            uncoverPreview()
        } else {
            coverPreview()
            if state == .background || state == .unattached { store.closeTransientPreview(record) }
        }
    }

    /// Covers the preview as the app becomes inactive or leaves for the
    /// background, and opens it again once the app is active.
    private func observeScene() {
        guard sceneObservers.isEmpty else { return }
        observe([UIScene.willDeactivateNotification, UIScene.didEnterBackgroundNotification,
                 UIApplication.willResignActiveNotification, UIApplication.didEnterBackgroundNotification]) { $0.coverPreview() }
        // A page lives in one scene, so its scene's activation brings it back.
        // Nothing is fetched before then: covering twice does nothing more.
        observe([UIScene.didActivateNotification]) { $0.uncoverPreview() }
    }

    private func observe(_ names: [Notification.Name], _ handle: @escaping @MainActor @Sendable (ElicitationCardView) -> Void) {
        for name in names {
            // No queue: the handler runs during the post, before iOS takes
            // the app switcher's picture.
            sceneObservers.append(notifications.addObserver(forName: name, object: nil, queue: nil) { [weak self] note in
                let scene = note.object as? UIScene
                MainActor.assumeIsolated {
                    guard let self else { return }
                    // Another window's scene on iPad says nothing about this page.
                    if let scene, let own = self.window?.windowScene, scene !== own { return }
                    handle(self)
                }
            })
        }
    }

    /// Replaces the text with the opening state and lays the page out before
    /// returning, without waiting for observation to redraw.
    private func coverPreview() {
        guard !previewCovered else { return }
        previewCovered = true
        // An open not yet started never starts, since its attempt is no
        // longer the latest. One already on its way isn't cancelled: if the
        // app only became inactive its reply is still used, while the move to
        // the background drops it in the store. On return, a dropped preview
        // is opened afresh.
        previewOpen = nil
        previewOpens += 1
        guard record.transientPreview != nil else { return }
        refreshContent()
        layoutIfNeeded()
    }

    private func uncoverPreview() {
        guard previewCovered else { return }
        previewCovered = false
        if record.hasSignedChoices {
            // A passcode can have been set in the meantime.
            hasPasscode = store.hasPasscode()
            refreshContent()
        }
        guard record.transientPreview != nil else { return }
        if store.transientPreview.phase(for: record.id) == nil, previewOpen == nil { openTransientPreview() }
        refreshContent()
    }

    private func outcomeSection() -> UIView? {
        let outcome = ElicitationCardPresentation.outcomeLine(record, local: local)
        let execution = ElicitationCardPresentation.executionLine(record)
        guard outcome != nil || execution != nil else { return nil }
        var rows: [UIView] = outcome.map { [ApprovalUI.text($0, AskPageFonts.option)] } ?? []
        if let execution {
            let line = AskPageUI.caption(execution, symbol: ElicitationCardPresentation.executionSymbol(record),
                                         font: AskPageFonts.body, color: Palette.ink)
            rows.append(record.execution == ElicitationWireKeys.executionExecuted ? ApprovalOffsetRow(line, top: 0.62, bottom: 0.71) : line)
        } else if ElicitationCardPresentation.awaitsExecution(record) {
            rows.append(ApprovalUI.text("Waiting for the Fonso to act on it.", AskPageFonts.meta, Palette.inkSoft))
        }
        return ApprovalUI.block("Outcome", rows)
    }

    private func optionsSection() -> UIView {
        var rows: [UIView] = [ApprovalUI.padded(AskPageUI.section("YOUR ANSWER"), horizontally: 2)]
        let words = mediaWords
        let media = words != nil
        if let warning = words?.priceWarning {
            rows.append(ApprovalUI.padded(ApprovalUI.text(warning, mediaValueFont, Palette.ink), horizontally: 4))
        }
        rows += ElicitationCardPresentation.optionGroups(record).regular.compactMap(media ? mediaOptionButton : optionButton)
        if media {
            rows.append(ApprovalUI.padded(ApprovalUI.text(SpendingMediaCardWords.footnote, noteFont, Palette.inkSoft), horizontally: 4))
        }
        if let line = picks.incompleteLine(for: record) {
            rows.append(ApprovalUI.padded(ApprovalUI.text(line, AskPageFonts.meta, Palette.inkSoft), horizontally: 4))
        }
        if !record.inputsUnreadable, let line = ElicitationCardPresentation.defaultLine(record) {
            rows.append(ApprovalUI.padded(ApprovalUI.text(line, noteFont, Palette.inkFaint), horizontally: 4))
        }
        return ApprovalUI.column(rows, gap: isAbilityTurnOn ? 7 : 8)
    }

    private func dangerZoneSection() -> UIView {
        let danger = ElicitationCardPresentation.optionGroups(record).danger
        let disclosure = ApprovalUI.disclosure(ElicitationCardPresentation.dangerZoneTitle, expanded: dangerExpanded,
            gap: 8, color: Palette.brick, symbol: "exclamationmark.triangle.fill", makeBody: { [weak self] open in
                guard let self, open else { return nil }
                let choices = danger.compactMap(optionButton)
                return choices.isEmpty ? nil : ApprovalUI.column(choices, gap: 8)
            }, didToggle: { [weak self] open in
                guard let self else { return }
                dangerExpanded = open
                if !open, danger.contains(where: { store.isArmed(choiceID: $0.id, cardKey: record.id) }) {
                    store.disarm()
                    observeArm()
                }
            }, relayout: { [weak self] in self?.layoutDisclosure($0) })
        var rows = [ApprovalUI.padded(disclosure, horizontally: 4)]
        rows.append(ApprovalUI.padded(ApprovalUI.text(ElicitationCardPresentation.dangerZoneFooter, AskPageFonts.meta, Palette.inkFaint), horizontally: 4))
        return ApprovalUI.column(rows, gap: 8)
    }

    private func optionButton(_ option: ElicitationRecord.Option) -> UIView? {
        guard !record.inputsUnreadable || store.offersUnreadableDecline(option, on: record) else { return nil }
        let armed = displayedArm == .init(cardKey: record.id, choiceID: option.id)
        let choice = choiceState(option)
        let style = ElicitationCardPresentation.optionStyle(option.effect)
        let ink = option.isDanger || style == .decline ? Palette.brick : Palette.ink
        let regular = UIFont.systemFont(ofSize: 16)
        let rounded = regular.fontDescriptor.withDesign(.rounded).map { UIFont(descriptor: $0, size: 16) } ?? regular
        let asksOwner = switch choice {
        case let .signs(_, key): key != .tap
        case .plain, .ticksNotRead, .pale: record.requiresPresence(for: option)
        }
        let ownerCheck = asksOwner ? DeviceOwnerCheck.current() : nil
        let inlineCheck = isAbilityTurnOn ? ownerCheck : nil
        let accessibleTitle = ApprovalUI.choiceLabel(option.label, check: ownerCheck, inline: inlineCheck != nil)
        let symbol: String
        if let inlineCheck { symbol = inlineCheck.symbol }
        else if option.isDanger { symbol = "exclamationmark.triangle" }
        else {
            symbol = switch style {
            case .grant: "checkmark.shield"
            case .decline: "xmark.circle"
            case .neutral: "circle"
            }
        }
        let font = choiceFont(isAbilityTurnOn || (style == .grant && !option.isDanger) ? AskPageFonts.option : rounded)
        let visibleTitle = ApprovalUI.breakingLongAddresses(inlineCheck == nil ? option.label : accessibleTitle, traits: traitCollection)
        let label: UIView
        if traitCollection.preferredContentSizeCategory.isAccessibilityCategory {
            let symbolFont = ApprovalUI.scaledFont(.body, traitCollection)
            let image = AskPageUI.symbol(symbol, font: symbolFont, color: ink)
            let width = image.image?.size.width ?? symbolFont.pointSize
            label = ApprovalIconRow(image, content: ApprovalUI.text(visibleTitle, font, ink), width: width, gap: 8,
                                    iconHeight: max(0, symbolFont.lineHeight + 0.5), centered: true)
        } else {
            label = AskPageUI.caption(visibleTitle, symbol: symbol, font: font, color: ink)
        }
        let input = record.sealedTextInput
        let picked = option.effect.isDecline ? nil : picks.answer(for: record)
        let enabled = store.submittingID == nil && store.checkingPresenceID == nil && store.signingGrantID == nil
            && allowsPress(choice)
            && (option.effect.isDecline || record.acceptsPicks(picked))
            && (option.effect.isDecline || previewAllowsApproval)
            && (!option.effect.isGrant || (!inputExpired && input?.accepts(sealedText.field?.text ?? "") != false))
            // A marked media card's decline ends with the card's deadline.
            && !(record.spendingMediaMarked && mediaExpired)
        // Keep a sealed-input choice laid out while typing so its badge can
        // appear without moving the focused field or rebuilding the choice.
        let checked = ownerCheck.flatMap { check in
            inlineCheck == nil && (enabled || input != nil)
                ? ApprovalUI.checkedChoice(label, check: check, ink: ink, traits: traitCollection) : nil
        }
        checked?.badge.isHidden = !enabled
        var rows: [UIView] = [checked?.view ?? label]
        // What gets signed says what this choice allows. The filer's explanation isn't signed and could say something else.
        let detail = !option.carriesPermission ? option.detail : nil
        if let detail { rows.append(ApprovalUI.text(detail, noteFont, Palette.inkSoft)) }
        let own = choice.own
        let limit = review.isOpen(own) ? nil : ChoicePermissionLines.limitOnButton
        rows += permissionLines.views(own, limit: limit)
        let hint = armed ? ElicitationCardPresentation.armedHint(option) : nil
        if let hint { rows.append(ApprovalOffsetRow(AskPageUI.caption(hint, symbol: "hand.tap.fill", font: noteFont, color: Palette.amber), top: 1, bottom: 1.33)) }
        let card = AskPageCard(ApprovalUI.column(rows, gap: 6), radius: 16, fill: armed ? Palette.amberWash : Palette.card,
            stroke: armed ? Palette.amberLine : option.isDanger ? Palette.brick.withAlphaComponent(0.45) : Palette.hairline)
        let signed = own.isEmpty ? nil : permissionLines.spoken(own, limit: limit)
        let action = switch choice {
        case let .signs(choice, key): choiceAction(choice, key: key, armed: armed, entry: sealedText)
        case .plain, .ticksNotRead, .pale: optionAction(option, armed: armed, entry: sealedText, selections: picked)
        }
        let button = AskPageButton([accessibleTitle, detail, signed, hint].compactMap { $0 }.joined(separator: ", "),
            content: card, enabled: enabled, disabledOpacity: 0.5, action: action)
        if option.effect.isGrant && input != nil && allowsPress(choice) {
            grants.add(button)
            if let checked { sealedCheckBadges.setObject(checked.badge, forKey: button) }
        }
        let below = belowChoice(choice)
        return below.isEmpty ? button : ApprovalUI.column([button] + below.map { ApprovalUI.padded($0, horizontally: 4) }, gap: 6)
    }

    // MARK: Permissions behind the choices

    /// What a choice signs, as the page stands now.
    private enum ChoiceState {
        /// Nothing stands behind it.
        case plain
        /// Nobody has said yet what its ticks allow.
        case ticksNotRead
        case signs(ChoiceToSign, ChoiceKey)
        /// It can't be signed here. What stands behind it is there if it could be read.
        case pale(ChoiceToSign?, ChoiceBlocker)

        /// What stands behind the option itself, for its button. What stands behind the ticks has its own list.
        var own: [ChoiceGrants.Grant] {
            switch self {
            case let .signs(choice, _), let .pale(.some(choice), _): [choice.own].compactMap(\.self)
            case .plain, .ticksNotRead, .pale: []
            }
        }
    }

    private var permissionLines: ChoicePermissionLines { .init(traits: traitCollection, names: store.pairedDisplayNames?(), directory: directory) }

    private func choiceState(_ option: ElicitationRecord.Option) -> ChoiceState {
        switch ChoiceToSign.read(option, on: record, picks: picks.answer(for: record), picked: review.picked) {
        case .nothing: return .plain
        case .ticksNotRead: return .ticksNotRead
        case .unreadable: return .pale(nil, .unreadable)
        case let .signs(choice):
            if let blocker = store.choiceBlocker(choice, on: record, hasPasscode: hasPasscode) { return .pale(choice, blocker) }
            return .signs(choice, store.choiceKey(choice, on: record))
        }
    }

    /// Whether the button works, as far as its permissions go: they can be signed here, and all of them are on the page.
    private func allowsPress(_ choice: ChoiceState) -> Bool {
        switch choice {
        case .plain: true
        case let .signs(choice, _): review.showsAll(of: choice)
        case .ticksNotRead, .pale: false
        }
    }

    /// What stands below a choice's button: the way to all of its sentences, and why it can't be pressed.
    private func belowChoice(_ choice: ChoiceState) -> [UIView] {
        var below: [UIView] = []
        let own = choice.own
        if !review.shows(own, limit: ChoicePermissionLines.limitOnButton) { below.append(showAll(own)) }
        switch choice {
        case .plain, .ticksNotRead: break
        case let .signs(_, key):
            if key == .check(makesTapKey: true) { below.append(permissionLines.text(ChoiceKey.tapFromThenOn, .footnote, soft: true)) }
        case let .pale(_, blocker):
            let computer = store.displayComputerName(at: record.computer, fixtureName: RecordOpenProblem.name(record.computer, in: computerNames))
            below.append(permissionLines.text(blocker.line(computer: computer), .footnote, soft: true))
            if blocker.canTryAgain {
                below.append(permissionLines.link("Try again") { [weak self, store, record] in
                    Task {
                        await store.registerKeys(for: record)
                        if let self, self.isPresentingCard { self.refreshContent() }
                    }
                })
            }
        }
        return below
    }

    private func showAll(_ grants: [ChoiceGrants.Grant]) -> UIView {
        permissionLines.link(ChoicePermissionLines.showAll(grants)) { [weak self] in
            self?.review.open(grants)
            self?.refreshContent()
        }
    }

    /// "What you allow", under the lists: what the ticks give for good.
    private func ticksSection() -> UIView? {
        permissionLines.ticks(review, unreadable: ChoiceBlocker.unreadableLine) { [weak self] in
            self?.readTicks()
            self?.refreshContent()
        } open: { [weak self] grants in
            self?.review.open(grants)
            self?.refreshContent()
        }.map { ApprovalUI.block("What you allow", $0) }
    }

    /// Asks the computer what the ticks allow. Until it has answered for exactly these, no yes that depends on them can be
    /// pressed. The caller draws the page anew.
    private func readTicks(after pause: Duration? = nil) {
        ticksRead?.cancel()
        ticksRead = nil
        guard record.isPending, let answer = picks.answer(for: record), record.ticksCanSign(answer) else {
            review.ticks = .nothing
            return
        }
        review.ticks = .reading
        ticksRead = Task { [weak self, store, record, ticksPause] in
            if let pause { do { try await ticksPause(pause) } catch { return } }
            guard !Task.isCancelled else { return }
            let reading = await store.readPickedGrants(record, picks: answer)
            // Another tick has started another task. A card that changed meanwhile has asked for itself.
            guard let self, !Task.isCancelled, self.record.hasSameTerms(as: record), picks.answer(for: record) == answer else { return }
            review.ticks = switch reading {
            case let .read(picked): .read(picked)
            case .failed: .failed
            case .unreadable: .unreadable
            }
            refreshContent()
        }
    }

    private func readTapKeyOffer() {
        Task { [weak self, store, record] in
            await store.readTapKeyOffer(record)
            if let self, isPresentingCard { refreshContent() }
        }
    }

    /// Whether this page still offers exactly this choice with this key, all of it is on the page, and the app is active.
    private func isInFront(_ choice: ChoiceToSign, key: ChoiceKey, on record: ElicitationRecord) -> Bool {
        guard isPresentingCard, window != nil, !previewCovered, self.record.hasSameTerms(as: record), !inputExpired,
              case .signs(choice, key) = choiceState(choice.option) else { return false }
        return review.showsAll(of: choice)
    }

    /// The one place that makes a `ChoicePress`: the action of the button that shows this choice.
    private func choiceAction(_ choice: ChoiceToSign, key: ChoiceKey, armed: Bool, entry: SealedTextEntry?) -> () -> Void {
        { [weak self, record] in
            guard let self, presenceTap == nil, isInFront(choice, key: key, on: record),
                  store.isArmed(choiceID: choice.option.id, cardKey: record.id) == armed else { return }
            // Where nobody is asked, a choice from the danger zone keeps its second tap.
            if choice.option.isDanger, key == .tap, !armed {
                store.arm(choice, on: record)
                return
            }
            let press = ChoicePress(choice) { [weak self] in self?.isInFront(choice, key: key, on: record) == true }
            presenceTap = Task { [weak self, store] in
                await store.approveChoice(press, on: record, sealedText: entry)
                self?.presenceTap = nil
            }
        }
    }

    /// The media card's facts and notes, and the line saying where to sign in,
    /// keep the ordinary card's sizes at the default text size and grow with
    /// the reader's text size.
    private var mediaValueFont: UIFont {
        UIFontMetrics(forTextStyle: .subheadline).scaledFont(for: AskPageFonts.body, compatibleWith: traitCollection)
    }

    /// The media card's notes, the note under the line saying where to sign in,
    /// and on every card each choice's explanation and armed hint and the line
    /// saying what happens without an answer. These
    /// keep their default size and grow with the reader's text size.
    private var noteFont: UIFont {
        UIFontMetrics(forTextStyle: .caption1).scaledFont(for: AskPageFonts.meta, compatibleWith: traitCollection)
    }

    /// A choice's words keep their size at the default text size and grow
    /// with the reader's text size, like the symbol beside them.
    private func choiceFont(_ font: UIFont) -> UIFont {
        UIFontMetrics(forTextStyle: .body).scaledFont(for: font, compatibleWith: traitCollection)
    }

    /// The typed facts of a media spending card, then every allowance and
    /// limit the request would cross, with the balances the tracker filed.
    private func mediaFactRows(_ media: SpendingMediaCardWords) -> [UIView] {
        let facts = media.facts.map { fact in
            ApprovalUI.column([ApprovalUI.text(fact.label, noteFont, Palette.inkSoft),
                               ApprovalUI.selectable(fact.value, mediaValueFont)], gap: 2)
        }
        var rows = [ApprovalUI.block(nil, facts)]
        mediaFactsBlock = rows.first
        if let line = media.crossedLine {
            rows.append(ApprovalUI.column([
                ApprovalUI.padded(ApprovalUI.text(line, mediaValueFont, Palette.amber), horizontally: 2),
                SpendingMediaRowsView(media.crossed),
            ], gap: 10))
        }
        return rows
    }

    /// Whether the card's deadline has passed by this card's clock. Neither
    /// media choice is drawn as active at or past it.
    private var mediaExpired: Bool {
        guard let expiry = record.expiresAtMs else { return false }
        return expiry <= Int64((clock?() ?? Date()).timeIntervalSince1970 * 1_000)
    }

    /// Two taps can queue before UIKit draws the confirmation. Only a tap on
    /// the button that actually offered confirmation may confirm that choice.
    private func optionAction(_ option: ElicitationRecord.Option, armed: Bool,
                              entry: SealedTextEntry? = nil, selections: ElicitationPicksAnswer? = nil) -> () -> Void {
        let picked = option.effect.isDecline ? nil : review.picked
        let checksOwner = record.requiresPresence(for: option)
        let needsPreview = record.transientPreview != nil && !option.effect.isDecline
        let displayed = needsPreview ? store.transientPreview.openedToken(for: record) : nil
        return { [weak self, record] in
            guard let self, !checksOwner || presenceTap == nil else { return }
            let task = Task { [weak self, store] in
                defer { if checksOwner { self?.presenceTap = nil } }
                guard let self, self.record.hasSameTerms(as: record), !Task.isCancelled,
                       !record.spendingMediaMarked || !mediaExpired,
                       store.isArmed(choiceID: option.id, cardKey: record.id) == armed else { return }
                if needsPreview {
                    guard let displayed, self.isPresentingCard, !self.previewCovered,
                          displayed == store.transientPreview.openedToken(for: record) else { return }
                }
                await store.tap(option, on: record, sealedText: entry, picks: selections, picked: picked)
            }
            if checksOwner { presenceTap = task }
        }
    }

    /// One of a media card's two exact choices, drawn as the approval
    /// capsules: Approve once dark, Deny plain. The tap goes through the same
    /// store path as every consent option, with its owner check or its
    /// confirming second tap.
    private func mediaOptionButton(_ option: ElicitationRecord.Option) -> UIView? {
        guard let title = SpendingMediaCard.label(for: option) else { return nil }
        let expired = mediaExpired
        let armed = !expired && displayedArm == .init(cardKey: record.id, choiceID: option.id)
        let ownerCheck = record.requiresPresence(for: option) ? DeviceOwnerCheck.current() : nil
        let enabled = !expired && store.submittingID == nil && store.checkingPresenceID == nil
        // Armed, the approval trades its dark fill for the pale armed wash, so
        // its words take the page's own ink, which reads on that wash in light
        // and dark.
        let kind: ApprovalUI.CapsuleKind = option.effect.isGrant && !armed ? .primary : .secondary
        let button = ApprovalUI.capsule(title, ownerCheck: ownerCheck, traits: traitCollection, kind: kind,
                                        enabled: enabled, armed: armed, action: optionAction(option, armed: armed))
        guard armed else { return button }
        let hint = ElicitationCardPresentation.armedHint(option)
        button.accessibilityLabel = [button.accessibilityLabel, hint].compactMap { $0 }.joined(separator: ", ")
        let line = ApprovalOffsetRow(AskPageUI.caption(hint, symbol: "hand.tap.fill", font: noteFont, color: Palette.amber), top: 1, bottom: 1.33)
        return ApprovalUI.column([button, ApprovalUI.padded(line, horizontally: 4)], gap: 6)
    }
}
