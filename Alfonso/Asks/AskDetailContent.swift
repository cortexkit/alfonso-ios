import SubcChatAskSupport
import UIKit

private typealias UI = AskPageUI
private typealias Pal = AskPageUI.Palette
private typealias Font = AskPageFonts

extension AskDetailView {
    func makeRows(for ask: AskRequest, isOpen: Bool, keptDraft: PreservedDraft?) -> [AskPageColumn.Row] {
        let recipient = recipientFacts(ask)
        let answerStrip = ask.isPending ? nil : photoStrip(.answer, ask.answerAttachments ?? [], requestID: ask.requestID)
        let opening = AskOpeningSections(ask: ask, model: model, project: referenceProject,
                                         mentions: .fleet(directory: referenceDirectory), now: now(),
                                         answerPhotoStrip: answerStrip, openAttachment: photoAction, linkScope: linkScope,
                                         diagrams: openingDiagrams, recipient: recipient)
        var sections: [PageSectionRow] = [(.opening, opening)]
        if isOpen {
            let bands = [ask.previous.map { openedAgainBand($0, ask: ask) }, ask.appParkMark.map { parkedBand($0, ask: ask) }].compactMap(\.self)
            if !bands.isEmpty { sections[0].view = UI.column([opening] + bands, gap: 10) }
        }
        // Under the page's title, so it's read before the question.
        if let recipient { sections.insert((.recipient, recipientSection(recipient, isPending: ask.isPending)), at: 0) }
        if let keptDraft, let card = keptDraftCard(keptDraft) { sections.append((.keptDraft, card)) }
        if Self.hasAttachments(ask) {
            sections.append((.evidence, attachmentsSection(ask)))
        } else {
            evidenceSection = nil
        }
        sections += outcomeSectionRows(ask, recipient: recipient)
        if !isOpen || !AskForm.isForm(ask) { formRows = nil }
        if isOpen {
            if AskForm.isForm(ask) {
                sections.append((.form, formSection(ask)))
            } else {
                if let options = ask.options, !options.isEmpty { sections.append((.options, optionsSection(options, ask: ask))) }
                sections.append((.freeText, freeTextSection(ask)))
            }
            // Beside options and in a form, the line stands with the answers.
            if !AskForm.isForm(ask), ask.options?.isEmpty != false, let line = notesLine() { sections.append((.notes, line)) }
        } else if recipient != nil, ask.isPending, let choices = readOnlyChoices(ask) {
            sections.append((AskForm.isForm(ask) ? .form : .options, choices))
        }
        if Self.hasClarificationThread(ask) || isOpen {
            var clarification: [UIView] = []
            if Self.hasClarificationThread(ask) { clarification.append(clarificationThreadSection(ask)) }
            if isOpen { clarification.append(clarificationComposerSection(ask)) }
            clarificationSection.setRows(UI.rows(clarification, gap: 12))
            sections.append((.clarification, clarificationSection))
        }
        if !Self.hasClarificationThread(ask) { clarificationThreadView = nil }
        for strip in photoStrips.values { strip.view.updatePreviews() }
        if isOpen { sections.append((.dismiss, dismissSection(ask))) } else if let again = openAgainSection(ask) { sections.append((.openAgain, again)) }
        pageSections = sections
        return UI.rows(sections.map(\.view), gap: 22)
    }

    private var photoAction: (OpenAskAttachment, UIView) -> Void { { [weak self] item, _ in self?.openAttachment(item, source: nil) } }

    private func photoStrip(_ slot: StripSlot, _ attachments: [AskAttachment], requestID: String) -> AskAttachedPhotoStrip? {
        guard !AskPhotos.imageFiles(in: attachments).isEmpty else {
            photoStrips[slot] = nil
            return nil
        }
        if let previous = photoStrips[slot], previous.attachments == attachments {
            previous.view.updatePreviews()
            return previous.view
        }
        let view = AskAttachedPhotoStrip(model: model, requestID: requestID, attachments: attachments, open: photoAction)
        photoStrips[slot] = (attachments, view)
        return view
    }

    func inline(_ text: String, font: UIFont = Font.body, color: UIColor = Pal.ink) -> UIView {
        let linked = TextReferenceLinks.markdown(text, project: referenceProject)
        return AskPageInlineProse(text: linked, style: ProseStyle(font: font, color: color),
                                  mentions: .fleet(directory: referenceDirectory), linkScope: linkScope)
    }

    private func attachmentsSection(_ ask: AskRequest) -> UIView {
        let attachments = ask.attachments ?? []
        let fetchStates = attachments.map { attachment in
            AskAttachmentRef(attachment).flatMap { model.attachmentFetchState(requestID: ask.requestID, ref: $0) }
        }
        let notes = attachments.map { documentNotes.rowText(for: AskAttachmentRef($0)) }
        let news = documentNotes.news
        let newLines = attachments.map { $0.artifactID.flatMap { news.documents[$0]?.text } }
        let computerName = fetchStates.contains { $0?.failure != nil } ? attachmentComputerName(for: ask.requestID) : nil
        let key = EvidenceSectionKey(requestID: ask.requestID, attachments: attachments,
                                     fetchStates: fetchStates, notes: notes, news: news, failureComputerName: computerName)
        // A send refreshes the controls without changing the evidence. Keep its
        // measured height so the page below it does not jump to estimated geometry.
        if let evidenceSection, evidenceSection.key == key { return evidenceSection.block }
        let inputs = attachments.indices.map { evidenceInput(attachments[$0], state: fetchStates[$0], notes: notes[$0], news: newLines[$0], computerName: computerName) }
        let rows = AskEvidenceRowsView(inputs: inputs, makeRow: { [weak self] index in
            guard let self else { return UIView() }
            let attachment = attachments[index]
            return attachment.kind == AskAttachment.linkKind ? self.linkRow(attachment) : self.fileRow(
                attachment, ask: ask, state: fetchStates[index], notes: notes[index], news: newLines[index], computerName: computerName)
        }, sizeDidChange: { [weak self] changed in self?.relayoutContent(from: changed) })
        let block = UI.block(String(localized: .Asks.askAttachments), [rows] + (news.gone.map { [goneRow($0, ask: ask)] } ?? []))
        evidenceSection = (key, block, rows)
        return block
    }

    /// Answers to notes on a document that the question doesn't have any more, so no document's row can say it.
    private func goneRow(_ gone: AskReviewNews.Lines.Gone, ask: AskRequest) -> UIView {
        let line = UI.caption(gone.line.text, symbol: "text.bubble", font: .preferredFont(forTextStyle: .body), color: Pal.amber)
        guard gone.opens else { return line }
        let row = AskPageLine(leading: nil, body: line,
                              trailing: UI.symbol("chevron.right", font: .preferredFont(forTextStyle: .caption1), color: .secondaryLabel), gap: 10)
        return AskPageButton(gone.line.text, content: row) { [weak self] in
            guard let self else { return }
            let client = model.attachmentClient(for: ask.requestID)
            guard let computer = client.computerID else { return }
            Task { [weak self] in
                do {
                    let opened = try await ReviewOpening.resolve(
                        reviewID: gone.review, computerID: computer, client: client, services: self?.model.reviews ?? .shared,
                        agentName: { AgentCreatureDirectory.shared.entry(agentID: $0)?.name })
                    guard let self, view.window != nil, presentedViewController == nil else { return }
                    ChatDocumentReaderController.open(opened.document, scope: opened.scope, from: nil, over: self)
                } catch {
                    self?.model.showNotice(ReviewOpening.sentence(for: error, computerName: self?.attachmentComputerName(for: ask.requestID)), on: ask.requestID)
                }
            }
        }
    }

    private static let missingAttachmentIdentity = String(localized: .Asks.attachmentNoPlace)

    /// The line under a file's title: its type and size, then its unsent notes.
    private static func rowLine(_ attachment: AskAttachment, notes: String?) -> String {
        [digestLine(attachment), notes].compactMap { $0 }.joined(separator: " • ")
    }

    /// What VoiceOver says after a file row's name.
    nonisolated static func rowValue(news: String? = nil, notes: String?, failure: String?) -> String? {
        let parts = [news, notes, failure].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: ". ")
    }

    private func evidenceInput(_ attachment: AskAttachment, state: AskAttachmentFetchState?, notes: String?, news: String?,
                               computerName: String?) -> AskEvidenceRowsView.Input {
        if attachment.kind == AskAttachment.linkKind {
            if let url = Self.linkDestination(attachment) {
                return .init(kind: .link(title: attachment.title, address: Self.linkLine(url)))
            }
            return .init(kind: .missingLink(title: attachment.title, explanation: Self.unopenableLinkText))
        }
        let ref = AskAttachmentRef(attachment)
        let failure = state?.failure
        return .init(kind: .file(title: attachment.title, digest: Self.rowLine(attachment, notes: notes), enabled: ref != nil && !Self.isRefused(state),
            explanation: ref == nil ? Self.missingAttachmentIdentity : nil, failure: failure?.rowLine(computerName: computerName),
            label: failure?.rowLabel(title: attachment.title) ?? String(localized: .Asks.attachmentOpen(title: attachment.title)), notes: notes, news: news))
    }

    private func linkRow(_ attachment: AskAttachment) -> UIView {
        if let url = Self.linkDestination(attachment) {
            let line = Self.linkLine(url)
            let subtitle = UI.text(line, .preferredFont(forTextStyle: .caption1), .secondaryLabel)
            subtitle.adjustsFontForContentSizeCategory = true
            subtitle.numberOfLines = 2
            let text = UI.column([UI.text(attachment.title, .preferredFont(forTextStyle: .body), .label), subtitle], gap: 2)
            let view = AskPageLine(leading: UI.symbol("link", font: .preferredFont(forTextStyle: .body), color: .secondaryLabel),
                body: text, trailing: UI.symbol("arrow.up.right", font: .preferredFont(forTextStyle: .caption1), color: .secondaryLabel), gap: 10)
            let button = AskPageButton(String(localized: .Asks.attachmentOpenBrowser(title: attachment.title)), content: view, traits: .link) {
                ChatLinks.shared.openPage(url, words: attachment.title)
            }
            button.accessibilityHint = line
            return button
        }
        let title = UI.caption(attachment.title, symbol: "link", font: .preferredFont(forTextStyle: .body), color: .secondaryLabel)
        let text = UI.text(Self.unopenableLinkText, .preferredFont(forTextStyle: .caption1), .secondaryLabel)
        return AskPageColumn(UI.rows([title, text], gap: 4), padding: UIEdgeInsets(top: 2, left: 0, bottom: 2, right: 0))
    }

    private func fileRow(_ attachment: AskAttachment, ask: AskRequest, state: AskAttachmentFetchState?, notes: String?, news: String?,
                         computerName: String?) -> UIView {
        let ref = AskAttachmentRef(attachment)
        let digest = Self.digestLine(attachment)
        let failure = state?.failure
        let failureLine = failure?.rowLine(computerName: computerName)
        var labels = [UI.text(attachment.title, .preferredFont(forTextStyle: .body), .label),
                      UI.text(Self.rowLine(attachment, notes: notes), .preferredFont(forTextStyle: .caption1), .secondaryLabel)]
        if let news { labels.append(UI.text(news, .preferredFont(forTextStyle: .caption1), Pal.amber)) }
        if let failureLine { labels.append(UI.text(failureLine, .preferredFont(forTextStyle: .caption1), Pal.warning)) }
        let lines = UI.column(labels, gap: 2)
        let icon = UI.symbol(Self.attachmentIcon(for: attachment.mime, title: attachment.title),
                             font: .preferredFont(forTextStyle: .body), color: .secondaryLabel)
        let affordance: UIView?
        switch state {
        case .loading:
            let spinner = UIActivityIndicatorView(style: .medium)
            spinner.startAnimating()
            affordance = AskPageFixedView(spinner, width: 20, height: 20)
        case .failed:
            affordance = UI.symbol("arrow.clockwise", font: .preferredFont(forTextStyle: .caption1), color: Pal.inkSoft)
        case .refused:
            affordance = nil
        case .loaded, nil:
            affordance = UI.symbol("chevron.right", font: .preferredFont(forTextStyle: .caption1), color: .secondaryLabel)
        }
        let line = AskPageLine(leading: icon, body: lines, trailing: affordance, gap: 10)
        let label = failure?.rowLabel(title: attachment.title) ?? String(localized: .Asks.attachmentOpen(title: attachment.title))
        let button = AskPageButton(label, content: line, enabled: ref != nil && !Self.isRefused(state),
                                    disabledOpacity: failure == nil ? 0.5 : 1) { [weak self, weak line] in
            guard let self, let ref, let source = line?.superview else { return }
            openAttachment(OpenAskAttachment(ref: ref, title: attachment.title, mime: attachment.mime, digest: digest), source: source)
        }
        button.accessibilityValue = Self.rowValue(news: news, notes: notes, failure: failureLine)
        if let ref { registerSource(button, for: ref) }
        var rows: [UIView] = [button]
        if ref == nil {
            rows.append(UI.text(Self.missingAttachmentIdentity,
                                .preferredFont(forTextStyle: .caption1), .secondaryLabel))
        }
        return AskPageColumn(UI.rows(rows, gap: 8), padding: UIEdgeInsets(top: 2, left: 0, bottom: 2, right: 0))
    }

    func outcomeSections(_ ask: AskRequest) -> [UIView] {
        outcomeSectionRows(ask, recipient: recipientFacts(ask)).map(\.view)
    }

    private func outcomeSectionRows(_ ask: AskRequest, recipient: AskRecipientFacts?) -> [PageSectionRow] {
        var sections: [PageSectionRow] = []
        let silence: LocalizedStringResource = recipient.map { .Asks.askSilenceRecipient(name: $0.name) } ?? .Asks.askSilence
        let unanswered = String(localized: silence)
        if ask.previous != nil {
            // A question that was opened again waits until it's answered, whatever it said before.
        } else if ask.isPending, let fallback = ask.defaultDecision, !fallback.isEmpty {
            sections.append((.defaultDecision, UI.block(unanswered, [UI.text(fallback, Font.body, Pal.inkSoft)] + silenceDeadlineRow(ask, recipient: recipient))))
        } else if ask.isPending, AskForm.isForm(ask), ask.materialDamage == true || (ask.silencePolicy?.waitUntil ?? 0) > 0 {
            let description: [UIView] = ask.materialDamage == true ? [] :
                [UI.text(String(localized: .Asks.askSilenceForm), Font.body, Pal.inkSoft)]
            sections.append((.defaultDecision, UI.block(unanswered, description + silenceDeadlineRow(ask, recipient: recipient))))
        }
        if let notice = Self.noticeText(for: ask.requestID, notice: model.actionNotice) {
            sections.append((.notice, AskPageColumn([.init(view: UI.caption(notice, symbol: "info.circle", font: Font.body, color: Pal.ink), inset: 4, fillsWidth: false)])))
        }
        let status = model.status(for: ask.requestID)
        if let message = status.message {
            let failure = status.isFailure
            let line = UI.caption(message, symbol: failure ? "exclamationmark.triangle" : "clock.arrow.circlepath",
                                  font: Font.body, color: failure ? Pal.brick : Pal.amber)
            sections.append((.status, AskPageColumn(UI.rows([line], gap: 6, inset: 4))))
        }
        return sections
    }

    fileprivate static func deadlinePassedCaption() -> UIView {
        UI.caption(String(localized: .Asks.askAheadAnyTime), symbol: "clock.badge.exclamationmark", color: Pal.amber)
    }

    private func silenceDeadlineRow(_ ask: AskRequest, recipient: AskRecipientFacts?) -> [UIView] {
        if ask.materialDamage == true {
            let waits: LocalizedStringResource = recipient.map { .Asks.askNeverAheadRecipient(name: $0.name) } ?? .Asks.askNeverAhead
            return [UI.caption(String(localized: waits), symbol: "hand.raised")]
        }
        guard let waitUntil = ask.silencePolicy?.waitUntil, waitUntil > 0 else { return [] }
        let deadline = Date(timeIntervalSince1970: TimeInterval(waitUntil) / 1_000)
        if deadline > now() {
            return [AskSilenceCountdown(deadline: deadline, now: now, locale: locale) { [weak self] in self?.relayoutRows() }]
        }
        return [Self.deadlinePassedCaption()]
    }
}

/// The remaining time changes while the page is open, even when the record
/// has not changed. Keep the clock in the caption rather than rebuilding the page.
/// At the deadline the caption becomes the one that a page opened later shows,
/// and the clock stops: the Fonso can go ahead from then on.
private final class AskSilenceCountdown: UIView {
    private let deadline: Date
    private let now: () -> Date
    private let formatter: DateComponentsFormatter
    private let relayout: () -> Void
    private var ticker: Task<Void, Never>?
    private var caption = UIView()
    private var displayed: String?
    private var passed = false

    init(deadline: Date, now: @escaping () -> Date, locale: Locale, relayout: @escaping () -> Void) {
        self.deadline = deadline
        self.now = now
        self.relayout = relayout
        var calendar = Calendar.autoupdatingCurrent
        calendar.locale = locale
        let formatter = DateComponentsFormatter()
        formatter.calendar = calendar
        formatter.unitsStyle = .full
        formatter.allowedUnits = [.year, .month, .weekOfMonth, .day, .hour, .minute, .second]
        formatter.maximumUnitCount = 2
        self.formatter = formatter
        super.init(frame: .zero)
        updateCaption()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used") }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        ticker?.cancel()
        ticker = nil
        guard window != nil, !passed else { return }
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                guard let self, self.window != nil else { return }
                self.updateCaption()
                if self.passed { return }
            }
        }
    }

    private func updateCaption() {
        let left = deadline.timeIntervalSince(now())
        passed = left <= 0
        let duration: String? = passed ? nil : (formatter.string(from: left) ?? "")
        let first = displayed == nil
        guard passed || displayed != duration else { return }
        displayed = duration ?? ""
        caption.removeFromSuperview()
        caption = duration.map { UI.caption(String(localized: .Asks.askAheadIn(time: $0)), symbol: "clock", color: Pal.amber) }
            ?? AskDetailView.deadlinePassedCaption()
        addSubview(caption)
        if !first { relayout() }
    }

    override func sizeThatFits(_ size: CGSize) -> CGSize { caption.sizeThatFits(size) }

    override func layoutSubviews() {
        super.layoutSubviews()
        let preferred = caption.sizeThatFits(bounds.size)
        caption.frame = CGRect(origin: .zero, size: preferred)
    }
}


extension AskDetailView {
    /// What becomes of the notes written on the question's documents, or nil
    /// when none wait.
    func notesLine() -> UIView? {
        let notes = documentNotes
        let bubble = "text.bubble"
        var lines: [UIView] = []
        switch notes.phase {
        case .sending:
            lines.append(UI.caption(AskDocumentNotes.sendingText, symbol: bubble, font: Font.body, sending: true))
        case .unreachable:
            lines.append(UI.caption(AskDocumentNotes.unreachableText, symbol: "exclamationmark.triangle", font: Font.body, color: Pal.brick))
        case .answerMissing:
            lines.append(UI.caption(AskDocumentNotes.answerMissingText, symbol: bubble, font: Font.body))
        case .waiting, .answering:
            if notes.going > 0 { lines.append(UI.caption(notes.goingText, symbol: bubble, font: Font.body)) }
        }
        if !notes.refusals.isEmpty || notes.leftOut {
            lines += notes.refusals.map { UI.caption($0, symbol: "exclamationmark.triangle", font: Font.body, color: Pal.brick) }
            lines.append(UI.caption(AskDocumentNotes.withoutText, symbol: bubble, font: Font.body))
        }
        guard !lines.isEmpty else { return nil }
        var rows = UI.rows(lines, gap: 6, inset: 4)
        if notes.phase == .unreachable, !model.isSubmitting, !model.isAwaitingOutcome(current.requestID) {
            rows.insert(.init(view: leaveNotesOutLink(), inset: 4, fillsWidth: false), at: 1)
        }
        return AskPageColumn(rows)
    }

    private func leaveNotesOutLink() -> AskPageButton {
        let text = UI.text(AskDocumentNotes.leaveOutTitle, Font.action, Pal.amber)
        let size = text.sizeThatFits(CGSize(width: 480, height: 100))
        // The words are small; the space above and below them takes the tap too.
        return AskPageButton(AskDocumentNotes.leaveOutTitle, content: text, size: CGSize(width: size.width, height: size.height + 20)) { [weak self] in
            guard let self else { return }
            model.leaveNotesOut(of: current.requestID)
        }
    }

    private func optionsSection(_ options: [AskOption], ask: AskRequest) -> UIView {
        var rows: [AskPageColumn.Row] = [.init(view: UI.section(String(localized: .Asks.askYourAnswer)), inset: 2, fillsWidth: false)]
        rows += options.map { option in
            let control = SendControl.option(option.id)
            let sending = isSending(control)
            let armed = sending || model.isArmed(option.label, requestID: ask.requestID, expectedRevision: ask.revision ?? 1)
            let confirmation = documentNotes.confirmation(String(localized: .Asks.askArmedOption), leavingText: hasOwnAnswer)
            let recommended = option.recommended == true
            let title = UI.text(option.label, Font.option)
            let recommendation = recommended ? UI.text(String(localized: .Asks.askRecommended), Font.meta, Pal.amber) : nil
            var lines: [UIView] = [AskPageLine(body: title, trailing: recommendation, topAligned: true, alignsTextBaseline: true)]
            if let description = option.description, !description.isEmpty { lines.append(inline(description, color: Pal.inkSoft)) }
            if let tradeoff = option.tradeoff, !tradeoff.isEmpty { lines.append(UI.text(tradeoff, Font.meta, Pal.inkFaint)) }
            var groups: [UIView] = [UI.column(lines, gap: 4)]
            if armed {
                groups.append(UI.caption(confirmation, symbol: "paperplane.fill", color: Pal.amber,
                    sending: sending, sendingText: sending ? String(localized: .Asks.askSending) : nil))
            }
            let card = AskPageCard(UI.column(groups, gap: 8), radius: 16,
                fill: armed ? Pal.amberWash : Pal.card, stroke: armed || recommended ? Pal.amberLine : Pal.hairline)
            let label = [option.label, recommended ? String(localized: .Asks.askRecommended) : nil, option.description, option.tradeoff,
                         armed ? confirmation : nil]
                .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
            let button = AskPageButton(sending ? String(localized: .Asks.answerSendingAccessibility) : label, content: card, enabled: canSend,
                disabledOpacity: model.isSubmitting && !sending ? 0.35 : 1) { [weak self] in
                guard let self else { return }
                send(control) {
                    if let updated = await self.model.submitAnswer(option.label, requestID: ask.requestID,
                                                                   expectedRevision: ask.revision ?? 1) {
                        self.didUpdateRecord(updated)
                    }
                }
            }
            return AskPageColumn.Row(view: button, before: 8)
        }
        if let line = notesLine() { rows.append(.init(view: line, before: 12)) }
        return AskPageColumn(rows)
    }

    func editor(key: String, placeholder: String, text: String, lines: ClosedRange<Int> = 1...4,
                identifier: String) -> MentionTextBoxView {
        let editor = mentionEditors[key] ?? MentionTextBoxView(placeholder: placeholder, text: text,
            font: Font.body, lines: lines, accessibilityIdentifier: identifier, source: mentionSource)
        registerEditor(editor, key: key)
        editor.text = text
        voiceInputs[key]?.fieldDidChange()
        editor.onHeightChange = { [weak self, weak editor] in
            guard let editor, editor.bounds.width > 0,
                  editor.sizeThatFits(editor.bounds.size).height != editor.bounds.height else { return }
            self?.relayoutContent(from: editor)
        }
        return editor
    }

    func voiceInput(for editor: MentionTextBoxView, key: String, ask: AskRequest, enabled: Bool = true) -> VoiceInputButton {
        if let voice = voiceInputs[key] {
            voice.setCanSend(enabled, busy: !canSend)
            return voice
        }
        let agentID = ask.askerAgentID.flatMap { $0.isEmpty ? nil : $0 }
            ?? referenceDirectory.entry(session: ask.askerSessionID)?.agentID
        let transport = model.linkComputer(for: ask.requestID) == nil ? nil : model.attachmentClient(for: ask.requestID).voiceTransport
        let voice = VoiceInputButton(field: editor.editor, transport: transport, agentID: agentID)
        voice.acceptsTranscription = { [weak self] in self?.acceptsTranscription == true }
        voice.visibleWords = { ask.visibleWords }
        voice.onVisibilityChange = { [weak self, weak voice] in
            voice?.superview?.setNeedsLayout()
            if let voice { self?.relayoutContent(from: voice) }
        }
        voice.onHoldEnded = { [weak self] in self?.refreshContent() }
        voiceInputs[key] = voice
        voice.setCanSend(enabled, busy: !canSend)
        return voice
    }

    func formVoiceTextSent(_ ask: AskRequest) {
        let prefix = "form-\(ask.requestID)-\(ask.round ?? 0)-"
        for (key, voice) in voiceInputs where key.hasPrefix(prefix) { voice.textSent() }
    }

    func freeTextSection(_ ask: AskRequest) -> UIView {
        let editor = editor(key: "free-answer", placeholder: String(localized: .Asks.askTypeAnswer), text: freeText,
                            identifier: "ask-free-answer-field")
        let voice = voiceInput(for: editor, key: "free-answer", ask: ask)
        let sendSlot = AskPageControlSlot()
        var displayedArmed: Bool?
        var sendButton: AskPageButton?
        let updateSend = { [weak self, weak editor, weak sendSlot] in
            guard let self, let sendSlot else { return }
            let sending = isSending(.freeText)
            let armed = sending || model.isArmed(freeText, requestID: ask.requestID, expectedRevision: ask.revision ?? 1)
            let enabled = canSend && hasOwnAnswer
            if displayedArmed == armed {
                sendButton?.setEnabled(enabled)
                return
            }
            let label = armed ? documentNotes.confirmation(String(localized: .Asks.askArmed)) : documentNotes.sendTitle(multiple: false)
            let send = UI.capsule(label, armed: armed,
                                  enabled: enabled, sending: sending) { [weak self, weak editor] in
                guard let self else { return }
                let text = freeText
                self.send(.freeText) {
                    if let updated = await self.model.submitAnswer(text, requestID: ask.requestID,
                                                                   expectedRevision: ask.revision ?? 1) {
                        if updated.answer == text.trimmingCharacters(in: .whitespacesAndNewlines) {
                            self.voiceInputs["free-answer"]?.textSent()
                            if self.freeText == text {
                                self.freeText = ""
                                self.model.clearDraftField(\.answer, requestID: ask.requestID)
                            }
                        }
                        editor?.editor.resignFirstResponder()
                        self.didUpdateRecord(updated)
                    }
                }
            }
            displayedArmed = armed
            sendButton = send
            sendSlot.show(send)
            relayoutContent(from: sendSlot)
        }
        updateSend()
        editor.onChange = { [weak self] text in
            self?.voiceInputs["free-answer"]?.fieldDidChange()
            self?.editFreeText(text)
            updateSend()
        }
        let row: UIView
        if documentNotes.going > 0 {
            // The longer words need a line of their own on a phone, also before
            // the first tap, so the button doesn't move under the second one.
            row = AskPageColumn([.init(view: answerPhotos.row(for: ask, send: voice)),
                                 .init(view: sendSlot, before: 10, alignment: .right, fillsWidth: false)])
        } else {
            row = answerPhotos.row(for: ask, send: AskPageLine(leading: voice, body: sendSlot, gap: 0, fitsContent: true))
        }
        // Keep the card and the editor mounted while rebuilding just the actions below it.
        if let composer = freeTextComposer {
            composer.actions.show(row)
            relayoutContent(from: composer.actions)
            return composer.block
        }
        let actions = AskPageControlSlot()
        actions.show(row)
        let card = UI.block(String(localized: .Asks.askOwnWords), [editor, actions])
        freeTextComposer = (card, actions)
        editor.onFocus = { [weak self, weak card] focused in
            if focused, let card { self?.revealCard(card) }
        }
        return card
    }

    func clarificationThreadSection(_ ask: AskRequest) -> UIView {
        let titles = Dictionary((ask.attachments ?? []).compactMap { file in file.index.map { ($0, file.title) } },
                                uniquingKeysWith: { first, _ in first })
        let input = AskClarificationThreadView.Input(entries: ask.thread ?? [], attachmentTitles: titles,
                                                     project: referenceProject, mentions: .fleet(directory: referenceDirectory),
                                                     linkComputer: model.linkComputer(for: ask.requestID),
                                                     recipient: AskAsker.clarificationRecipient(ask, in: referenceDirectory),
                                                     answerer: recipientFacts(ask).map { $0.name ?? String(localized: .Asks.recipientOtherFonsoSpeaker) })
        if let clarificationThreadView, clarificationThreadView.input == input { return clarificationThreadView }
        if let clarificationThreadView {
            var displayed = clarificationThreadView.input
            displayed.entries = input.entries
            if displayed == input, clarificationThreadView.updateReceipts(to: input.entries) {
                return clarificationThreadView
            }
        }
        let thread = AskClarificationThreadView(input: input, preceding: clarificationThreadView, makeRow: { [weak self] index, input, diagrams in
            self?.clarificationRow(index, input: input, diagrams: diagrams, requestID: ask.requestID) ?? .init(view: UIView())
        }, removeRow: { [weak self] in self?.photoStrips[.thread($0)] = nil }, relayout: { [weak self] thread in
            self?.relayoutContent(from: thread)
        })
        clarificationThreadView = thread
        return thread
    }

    private func clarificationRow(_ index: Int, input: AskClarificationThreadView.Input, diagrams: AskProseDiagrams?,
                                  requestID: String) -> AskClarificationThreadView.Row {
        let entry = input.entries[index]
        let ours = entry.who == "user"
        let text: UIView
        if entry.who == "agent" {
            text = UI.markdown(entry.text, style: AskPageProse.body, project: input.project,
                               mentions: input.mentions, virtualizesParagraphs: false, linkScope: linkScope, diagrams: diagrams)
        } else {
            text = AskPageInlineProse(text: entry.text, style: AskPageProse.body, mentions: input.mentions,
                                      verbatim: true, fitsWidth: ours, linkScope: linkScope)
        }
        let speaker = ours ? input.answerer : nil
        var rows: [UIView] = [UI.text(speaker ?? Self.clarificationSpeaker(for: entry), Font.meta, Pal.inkSoft), text]
        for index in entry.attachmentIndexes ?? [] {
            let title = input.attachmentTitles[index] ?? String(localized: .Asks.attachmentNumber(index: index))
            rows.append(UI.caption(title, symbol: "paperclip", font: .preferredFont(forTextStyle: .caption1), color: .secondaryLabel))
        }
        if let strip = photoStrip(.thread(index), entry.attachments ?? [], requestID: requestID) { rows.append(strip) }
        let receipt: AskClarificationReceipt? = ours
            ? AskClarificationReceipt(atMs: entry.atMs, deliveredMs: entry.deliveredMs, recipient: input.recipient,
                                      locale: locale, now: now, presenter: self)
            : nil
        if let receipt { rows.append(receipt) }
        else {
            let date = Date(timeIntervalSince1970: TimeInterval(entry.atMs) / 1_000)
            let format = DateFormatter()
            format.locale = locale
            format.timeStyle = .short
            rows.append(UI.text(format.string(from: date), Font.meta, Pal.inkFaint))
        }
        var layout = UI.rows(rows, gap: 5, alignment: ours ? .right : .left)
        if ours { layout[1].fillsWidth = false }
        if receipt != nil { layout[layout.count - 1].fillsWidth = false }
        let card = AskPageCard(AskPageColumn(layout), radius: 16, fill: ours ? RoomStyle.mineFillUIColor : Pal.card,
            stroke: entry.who == "agent" || ours ? Pal.hairline : Pal.amberLine, inset: 12)
        receipt?.installButton(in: card)
        return .init(view: card, receipt: receipt)
    }

    func clarificationComposerSection(_ ask: AskRequest) -> UIView {
        if model.clarificationAvailability == .notPermitted {
            return AskPageColumn([.init(view: UI.text(AskListViewModel.clarificationRefusalText, Font.meta, Pal.inkSoft), inset: 2, fillsWidth: false)])
        }
        let editor = editor(key: "clarification", placeholder: String(localized: .Asks.talkField), text: clarificationText,
                            identifier: "ask-clarification-field")
        let voice = voiceInput(for: editor, key: "clarification", ask: ask)
        let send = UI.capsule(String(localized: .Asks.talkSend), enabled: canSend && !clarificationText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                              sending: isSending(.question), showsSendingLabel: true) { [weak self, weak editor] in
            guard let self else { return }
            let question = clarificationText
            self.send(.question) {
                if let thread = await self.model.requestClarification(requestID: ask.requestID, requestText: question) {
                    var updated = self.current
                    updated.thread = thread
                    self.voiceInputs["clarification"]?.textSent()
                    self.clearClarification(sent: question.trimmingCharacters(in: .whitespacesAndNewlines))
                    self.didUpdateRecord(updated)
                    if let block = self.clarificationComposer?.block { self.revealCard(block, afterKeyboardCloses: true) }
                    editor?.editor.resignFirstResponder()
                }
            }
        }
        let row = questionPhotos.row(for: ask, send: AskPageLine(leading: voice, body: send, gap: 0, fitsContent: true))
        // Updating the action row must not detach the editor or interrupt its keyboard session.
        if let composer = clarificationComposer {
            composer.actions.show(row)
            clarificationComposer?.send = send
            relayoutContent(from: composer.actions)
            return composer.block
        }
        let explanation = UI.text(String(localized: .Asks.talkPurpose), Font.meta, Pal.inkFaint)
        editor.onChange = { [weak self] text in
            guard let self else { return }
            voiceInputs["clarification"]?.fieldDidChange()
            editClarification(text)
            clarificationComposer?.send.setEnabled(canSend && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        let actions = AskPageControlSlot()
        actions.show(row)
        let card = UI.block(String(localized: .Asks.talkComposerHeading), [editor, explanation, actions])
        clarificationComposer = (card, actions, send)
        editor.onFocus = { [weak self, weak card] focused in
            if focused, let card { self?.revealCard(card) }
        }
        return card
    }

    private func dismissSection(_ ask: AskRequest) -> UIView {
        let showParking = model.canChangeParking(requestID: ask.requestID)
        let mark = ask.appParkMark
        let useCard = showParking || mark != nil
        if model.dismissNeedsUpdate(requestID: ask.requestID) {
            return dismissNeedingUpdate(ask, useCard: useCard, canPark: showParking && mark == nil)
        }
        let revision = ask.revision ?? 1
        let sending = isSending(.dismiss)
        let armed = sending || model.isDismissalArmed(requestID: ask.requestID, expectedRevision: revision)
        let title = UI.caption(String(localized: .Asks.askDismissAction), symbol: "xmark.circle", font: Font.action, color: Pal.brick, gap: 6.5, sending: sending)
        let confirm = String(localized: .Asks.askArmedDismiss)
        let meaning = String(localized: .Asks.dismissExplained)
        let body = useCard
            ? actionRow(symbol: "xmark.circle", title: String(localized: .Asks.askDismissAction),
                detail: armed ? confirm : meaning,
                color: Pal.brick, detailColor: armed ? Pal.amber : Pal.inkFaint, sending: sending)
            : armed ? UI.column([title, UI.text(confirm, Font.meta, Pal.amber)], gap: 6) : title
        let label = String(localized: sending ? .Asks.askDismissing : armed ? .Asks.askDismissArmedAccessibility : .Asks.askDismissAction)
        let dismiss = AskPageButton(label, content: body, enabled: canSend,
            disabledOpacity: model.isSubmitting && !sending ? 0.35 : 1) { [weak self] in
            guard let self else { return }
            self.send(.dismiss) {
                if await self.model.dismissAsk(requestID: ask.requestID, askerSessionID: ask.askerSessionID,
                                               expectedRevision: revision),
                   let record = await self.model.loadDetail(requestID: ask.requestID) { self.didUpdateRecord(record) }
            }
        }
        if useCard {
            if !armed { dismiss.accessibilityHint = meaning }
            return actionCard(ask, canPark: showParking && mark == nil, dismiss: dismiss)
        }
        let explanation = UI.text(String(localized: .Asks.askDismissExplanation), Font.meta, Pal.inkFaint)
        return AskPageColumn([.init(view: dismiss, inset: 4, fillsWidth: false),
                              .init(view: explanation, before: 6, inset: 4, fillsWidth: false)],
                             padding: UIEdgeInsets(top: 6, left: 0, bottom: 0, right: 0))
    }

    /// Dismiss, disabled, on a computer that can't yet dismiss at the revision
    /// shown. The phone never falls back to the unchecked dismissal, which
    /// could close a question the agent changed after it was shown.
    private func dismissNeedingUpdate(_ ask: AskRequest, useCard: Bool, canPark: Bool) -> UIView {
        let computer = model.computerName(for: ask.requestID, in: computerNames)
        let note = AskListViewModel.dismissNeedsUpdateText(computer: computer)
        let body = useCard
            ? actionRow(symbol: "xmark.circle", title: String(localized: .Asks.askDismissAction), detail: note,
                        color: Pal.inkFaint, detailColor: Pal.inkSoft)
            : UI.caption(String(localized: .Asks.askDismissAction), symbol: "xmark.circle", font: Font.action, color: Pal.inkFaint, gap: 6.5)
        let dismiss = AskPageButton(String(localized: .Asks.askDismissAction), content: body, enabled: false) {}
        dismiss.accessibilityHint = note
        if useCard { return actionCard(ask, canPark: canPark, dismiss: dismiss) }
        return AskPageColumn([.init(view: dismiss, inset: 4, fillsWidth: false),
                              .init(view: UI.text(note, Font.meta, Pal.inkSoft), before: 6, inset: 4, fillsWidth: false)],
                             padding: UIEdgeInsets(top: 6, left: 0, bottom: 0, right: 0))
    }
}


/// The question and facts supplied by the record, before the answer controls.
final class AskOpeningSections: UIView {
    private let content: AskPageColumn
    let settledSection: UIView

    init(ask: AskRequest, model: AskListViewModel? = nil, project: ProjectInformation? = nil,
         mentions: MentionDisplaySnapshot = .fleet(), now: Date = .now,
         answerPhotoStrip: AskAttachedPhotoStrip? = nil,
         openAttachment: ((OpenAskAttachment, UIView) -> Void)? = nil, linkScope: ChatLinkScope? = nil,
         diagrams: [String: AskProseDiagrams] = [:], recipient: AskRecipientFacts? = nil) {
        settledSection = Self.outcome(ask, model: model, mentions: mentions, project: project,
            answerPhotoStrip: answerPhotoStrip, openAttachment: openAttachment, linkScope: linkScope, recipient: recipient)
        let question = Self.question(ask, project: project, mentions: mentions, now: now, linkScope: linkScope, recipient: recipient)
        var sections: [UIView] = [question]
        if !ask.isPending { sections.append(settledSection) }
        let notes: [(String, String?)] = [(String(localized: .Asks.askContext), ask.context), (String(localized: .Asks.askWhy), ask.whyItMatters),
                                           (String(localized: .Asks.askScope), AskDetailView.scopeText(ask))]
        for (title, text) in notes {
            guard let text, !text.isEmpty else { continue }
            sections.append(UI.block(title, [Self.markdown(text, style: AskPageProse.explainer, project: project,
                                                           mentions: mentions, linkScope: linkScope, diagrams: diagrams[text])]))
        }
        content = UI.column(sections, gap: 22)
        super.init(frame: .zero)
        addSubview(content)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used") }

    private static func markdown(_ text: String, style: ProseStyle, project: ProjectInformation?, mentions: MentionDisplaySnapshot,
                                 linkScope: ChatLinkScope?, diagrams: AskProseDiagrams? = nil) -> UIView {
        UI.markdown(text, style: style, project: project, mentions: mentions, linkScope: linkScope, diagrams: diagrams)
    }

    /// A level that this version doesn't know is shown as the computer sent it, with a capital.
    static func urgency(_ level: String) -> String {
        switch level.lowercased() {
        case "low": String(localized: .Asks.askUrgencyLow)
        case "high": String(localized: .Asks.askUrgencyHigh)
        case "urgent": String(localized: .Asks.askUrgencyUrgent)
        default: level.prefix(1).uppercased() + level.dropFirst()
        }
    }

    private static func question(_ ask: AskRequest, project: ProjectInformation?, mentions: MentionDisplaySnapshot, now: Date,
                                 linkScope: ChatLinkScope?, recipient: AskRecipientFacts?) -> UIView {
        var children: [UIView] = [markdown(ask.question, style: AskPageProse.question, project: project,
                                           mentions: mentions, linkScope: linkScope)]
        if AskDetailView.isBlocking(ask) {
            let stopped: LocalizedStringResource = recipient.map { .Asks.askStopsRecipient(name: $0.name) } ?? .Asks.askStops
            children.append(UI.caption(String(localized: stopped), symbol: "pause.circle.fill", font: Font.action, color: Pal.brick))
        }
        var tags: [UIView] = []
        if let urgency = ask.urgency, !urgency.isEmpty, urgency.lowercased() != "normal" {
            tags.append(tag(Self.urgency(urgency), color: Pal.amber))
        }
        if ask.materialDamage == true { tags.append(tag(String(localized: .Asks.askDamage), color: Pal.brick)) }
        if AskDetailView.isHardToUndo(ask) { tags.append(tag(String(localized: .Asks.bellHardToUndo), color: Pal.amber)) }
        let age = AgentPagePresentation.compactAge(Int64(ask.askedDate.timeIntervalSince1970 * 1_000), now: now)
        let ageLabel = UI.text(age, Font.meta, Pal.amber.withAlphaComponent(0.8))
        let badges = tags.reduce(nil as UIView?) { row, tag in
            guard let row else { return tag }
            return AskPageLine(leading: row, body: tag, gap: 6, fitsContent: true)
        }
        children.append(AskPageLine(body: badges ?? UIView(), trailing: ageLabel, gap: 6))
        return AskPageCard(UI.column(children, gap: 12), radius: 22, fill: Pal.amberWash, stroke: Pal.amberLine, inset: 18)
    }

    private static func tag(_ value: String, color: UIColor) -> UIView {
        let label = UI.text(value, Font.meta, color)
        label.textAlignment = .center
        let size = label.sizeThatFits(CGSize(width: 200, height: 100))
        let inset = AskPageColumn([.init(view: label, inset: 8, fillsWidth: false)],
                                  padding: UIEdgeInsets(top: 3, left: 0, bottom: 3, right: 0))
        let card = AskPageCard(inset, radius: (size.height + 6) / 2, fill: color.withAlphaComponent(0.1), stroke: .clear, inset: 0, castsShadow: false)
        return AskPageFixedView(card, width: size.width + 16, height: size.height + 6)
    }

    private static func outcome(_ ask: AskRequest, model: AskListViewModel?, mentions: MentionDisplaySnapshot,
                                project: ProjectInformation?, answerPhotoStrip: AskAttachedPhotoStrip?,
                                openAttachment: ((OpenAskAttachment, UIView) -> Void)?, linkScope: ChatLinkScope?,
                                recipient: AskRecipientFacts?) -> UIView {
        var children: [UIView] = [UI.caption(recipient?.outcome(ask) ?? AskDetailView.outcomeState(ask), symbol: AskDetailView.outcomeSymbol(ask),
                                            font: Font.option, color: Pal.ink)]
        let rounds = AskDetailView.outcomeFormRounds(ask)
        if !rounds.isEmpty {
            children.append(AskFormAnswerList(rounds: rounds, project: project, mentions: mentions, linkScope: linkScope,
                                              ownAnswer: recipient == nil ? String(localized: .Asks.ownWordsAnswer) : String(localized: .Asks.ownAnswerHeading)))
        } else if let label = AskDetailView.outcomeNoteLabel(ask), let answer = ask.answer {
            let text = AskPageInlineProse(text: answer, style: AskPageProse.body, mentions: .init(), verbatim: true, linkScope: linkScope)
            children.append(UI.column([UI.text(label, Font.meta, Pal.inkSoft), text], gap: 3))
        }
        let attachments = ask.answerAttachments ?? []
        if let answerPhotoStrip { children.append(answerPhotoStrip) }
        else if let model, !AskPhotos.imageFiles(in: attachments).isEmpty {
            children.append(AskAttachedPhotoStrip(model: model, requestID: ask.requestID, attachments: attachments) { item, source in
                openAttachment?(item, source)
            })
        }
        if let line = AskDetailView.outcomeExtraLine(ask, recipient: recipient) { children.append(UI.text(line, Font.meta, Pal.inkSoft)) }
        return UI.block(String(localized: .Asks.askOutcome), children)
    }

    override func sizeThatFits(_ size: CGSize) -> CGSize { content.sizeThatFits(size) }

    override func layoutSubviews() {
        super.layoutSubviews()
        content.frame = bounds
    }
}
