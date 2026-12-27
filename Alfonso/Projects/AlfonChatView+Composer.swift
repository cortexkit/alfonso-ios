import PhotosUI
import SubcChatAskSupport
import UIKit
import UniformTypeIdentifiers

extension AlfonChatViewController {
    override var keyCommands: [UIKeyCommand]? {
        guard !isReadOnly else { return nil }
        return [
            UIKeyCommand(
                input: "\r", modifierFlags: .command, action: #selector(sendFromKeyboard),
                discoverabilityTitle: String(localized: .Projects.shareSend)),
            UIKeyCommand(
                input: "f", modifierFlags: .command, action: #selector(searchFromKeyboard),
                discoverabilityTitle: String(localized: .Projects.chatSearchCommand)),
        ]
    }

    /// Return without Command still belongs to the text view and inserts a
    /// newline. Only this explicit command reaches the ordinary submit path.
    @objc private func sendFromKeyboard() {
        submit(startedAt: CACurrentMediaTime())
    }

    @objc private func searchFromKeyboard() { openHistorySearch() }

    /// The bar stands in this page on the keyboard layout guide
    /// (`ComposerPagePlacement`). The banner and the jump control stand in
    /// one stack just above it; the control has its own fixed band, so
    /// appearing never moves the bar and no tappable view extends beyond its
    /// parent's bounds. The fade under the bar reaches up to the capsule's
    /// top, or to the banner's top while a banner shows. All three are tied
    /// to the bar by constraints, so they move in the same layout pass as
    /// the bar does.
    func buildComposerOverlay() {
        composer.barHeight = ComposerPagePlacement.install(
            composerContainer, in: view, height: composerBandHeight)

        composerStack.axis = .vertical
        composerStack.alignment = .fill
        composerStack.spacing = ComposerMetrics.overlaySpacing

        configureJumpBand()
        composerStack.addArrangedSubview(jumpBand)
        composerStack.addArrangedSubview(composerBanner)
        if !isReadOnly {
            buildMentionList()
        }

        composerStack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(composerStack)
        // With no bar, the jump-to-newest control stands on the home
        // indicator's inset, where the bar would have started.
        let stackBottom = isReadOnly
            ? composerStack.bottomAnchor.constraint(
                equalTo: view.safeAreaLayoutGuide.bottomAnchor,
                constant: -ComposerMetrics.jumpControlSpacing)
            : composerStack.bottomAnchor.constraint(
                equalTo: composerContainer.topAnchor,
                constant: -ComposerMetrics.jumpControlSpacing)
        composer.stackBottom = stackBottom
        NSLayoutConstraint.activate([
            composerStack.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            composerStack.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            stackBottom,
        ])
        composerContainer.isHidden = isReadOnly
        // The fade carries the conversation under the bar; with no bar the
        // conversation runs to the edge.
        edgeScrim.isHidden = isReadOnly

        edgeScrimToCapsule = edgeScrim.topAnchor.constraint(
            equalTo: composerContainer.topAnchor, constant: ComposerMetrics.topGap)
        edgeScrimToBanner = edgeScrim.topAnchor.constraint(equalTo: composerBanner.topAnchor)
        updateComposerOverlayHeight()
        updateEdgeScrimTop()
    }
}

extension AlfonChatViewController {
    func wireComposer() {
        composerContainer.thinkingMotion.onRoomChange = { [weak self] room, animated in
            guard let self else { return }
            // The drawing that shows the reply takes the room over, so the
            // chat doesn't move in between.
            guard room > 0 || self.messageBehindCloud == nil else { return }
            self.animateThinkingRoom(to: room, animated: animated)
        }
        composerContainer.thinkingMotion.onFolded = { [weak self] in
            guard let self, self.messageBehindCloud != nil else { return }
            self.refreshScreen()
        }
        thinkingTracker.observe(owner: self) { [weak self] event in
            guard let self else { return }
            self.composerContainer.receiveThinking(event, expected: self.thinkingTracker.expected(connection: self.thinkingConnection))
            switch event {
            case let .send(id, _) where self.sentMessages.last?.id == id:
                // This screen already redraws the new wait with its optimistic send.
                break
            case .send, .resume, .firstWords, .failed, .timeout:
                // The working line stays silent while the cloud waits for the
                // first words (`ChatFoldApplier.Inputs.waitsForFirstWords`), so
                // a wait that starts or ends redraws it. These events can come
                // from inside a redraw, so the next one runs after it.
                Task { @MainActor [weak self] in
                    self?.list.settingsChanged()
                    self?.refreshScreen()
                }
            default:
                break
            }
        }
        composerField.delegate = self
        if !isReadOnly {
            // The bar is the chat's only attachment drop target. A text-only
            // session is declined by the delegate below, leaving UIKit's own
            // text-field drop behavior untouched.
            composerContainer.addInteraction(UIDropInteraction(delegate: self))
        }
        composerField.canPasteImage = { [weak self] type in
            self?.canPasteImage(of: type) == true
        }
        composerField.onPasteImage = { [weak self] data, type in
            self?.stagePastedImage(data, type: type)
        }
        composerField.onDeleteBackwardWhenEmpty = { [weak self] in
            guard let self, commandPalette.picked != nil else { return false }
            commandPalette.unpick()
            return true
        }
        composerContainer.onChooseAttachmentSource = { [weak self] source in
            self?.openAttachmentSource(source)
        }
        composerContainer.onSend = { [weak self] in
            self?.submit(startedAt: CACurrentMediaTime())
        }
        composerContainer.predictSentRowWords = { [weak self] in self?.predictSentRowWords() }
        composerContainer.offersSendEffect = true
        wireVoiceMessages()
        composerContainer.onStop = { [weak self] in
            guard let self else { return }
            guard showsStop, !sessionStop.isStopping else { return }
            clearStopHoldHint()
            sessionStop.stop()
        }
        composerContainer.onStopHint = { [weak self] in self?.showStopHoldHint() }
        composerContainer.onConfirmStop = { [weak self] confirm in
            guard let self, presentedViewController == nil else { return }
            let sheet = PaperConfirmationController(.init(title: String(localized: .Projects.chatStopQuestion), confirmTitle: String(localized: .Projects.chatStop)), onConfirm: confirm)
            sheet.present(from: self)
        }
        composerContainer.onRemoveAttachment = { [weak self] attachment in
            self?.removeStagedAttachment(id: attachment.id)
        }
        composerContainer.onOpenPhoto = { [weak self] attachment in
            self?.presentComposerPhoto(attachment)
        }
        // Applied in the same turn as the text change that caused it, never on a
        // later hop. The field reflows its text at once; a height applied a turn
        // later let the screen draw one frame with the new lines inside the old
        // capsule and the old transcript clearance, and another with the new
        // capsule, so every new line arrived as a stutter of separate steps.
        // The flag keeps the refresh below from re-entering this handler.
        composerContainer.onHeightChange = { [weak self] height in
            guard let self, !isUpdatingHeight,
                  composerContentHeight != height else { return }
            isUpdatingHeight = true
            defer { isUpdatingHeight = false }
            composerContentHeight = height
            updateComposerOverlayHeight()
            applyComposerHeight()
        }
        updateComposer()
    }

    /// A draft's line change moves the bar and the conversation's clearance,
    /// on the same frame, and nothing else. Redrawing the whole conversation
    /// for it made every line wrap while typing pay for a transcript update.
    /// When a redraw would wait for a scroll, would not draw the conversation
    /// yet, or shows the empty state instead, the redraw decides as before.
    private func applyComposerHeight() {
        guard !(ScrollQuiet.isScrolling && !collectionView.isTracking && !collectionView.isDecelerating),
              routeIsActive, !isPreparingRows, !collectionView.isHidden
        else {
            // The send draws the cleared bar and the new row together.
            if !composer.isClearingForSubmit { refreshScreen() }
            return
        }
        if !composer.isClearingForSubmit { updateComposer() }
        // The same insets `refreshScreen` hands the collection.
        guard collectionController.updateInsets(
            topInset: transcriptTopInset,
            bottomInset: transcriptBottomInset)
        else {
            if !composer.isClearingForSubmit { refreshScreen() }
            return
        }
        updateEdgeScrimTop()
    }
}

extension AlfonChatViewController {
    // MARK: Geometry the screen derives, never measures

    /// How much of the conversation the bar covers.
    ///
    /// The bar reports the height of its capsule above the safe area, which IS
    /// the part that covers the conversation — the transparent strip above it
    /// does not, and the conversation shows through it.
    ///
    /// Note what this deliberately does NOT do: measure the conversation. An
    /// earlier version took the conversation's own bottom edge and subtracted the
    /// bar's top from it, which reads as more precise and is a feedback loop —
    /// the measurement feeds an inset applied to the very view being measured, so
    /// insetting moves the edge, which changes the inset. That settles while the
    /// geometry is still and never settles during a screen transition, where the
    /// frame moves every frame: the app spins until iOS kills it. The reported
    /// height follows from the DRAFT, so nothing downstream of it can change it.
    private var composerBandHeight: CGFloat {
        // The attachment choice is absent from this deliberately: it is presented
        // as a popover, in its own window above the screen, so it occupies none of
        // the bar and displaces neither the keyboard nor the conversation.
        composerContentHeight
            + ComposerMetrics.attachmentRowHeight(for: ComposerAttachmentRow(stagedAttachments))
    }

    /// How far above the page's bottom edge the bar stands: the home
    /// indicator's inset at rest, the keyboard's overlap while one is up.
    private var composerBottomInset: CGFloat {
        keyboardBottomInset
    }

    var transcriptBottomInset: CGFloat {
        (isReadOnly ? composerBottomInset : paintedComposerOverlap) + thinkingClearance
    }

    private var composerOverlap: CGFloat {
        // Down to the CAPSULE's top edge, not the bar's.
        //
        // The bar reserves a gap above the capsule so the glass has room to sit
        // in; that gap is part of the bar's own height but nothing is drawn in
        // it. Counting it as clearance too left a band of empty screen that no
        // message could ever reach — the conversation stopping short of a
        // capsule it was already clear of.
        composerBandHeight - ComposerMetrics.topGap + composerBottomInset
    }

    private var composerBannerClearance: CGFloat {
        composerBanner.isHidden
            ? 0
            : composerBanner.requiredHeight + ComposerMetrics.overlaySpacing
    }

    private var composerOverlayContentHeight: CGFloat {
        composerBandHeight + composerBannerClearance
    }

    /// The total vertical overlap painted by the composer over the transcript,
    /// including the bottom inset and any visible banner content.
    private var paintedComposerOverlap: CGFloat {
        guard !composerBanner.isHidden else { return composerOverlap }
        return composerBottomInset + composerOverlayContentHeight
    }

    /// What the empty field invites the reader to do.
    ///
    /// An agent with no registered name falls back to its session identifier,
    /// which is longer than the field is wide — so a name that long is dropped
    /// rather than shown truncated, since half an identifier tells the reader
    /// nothing the generic wording does not.
    static func composerPlaceholder(for label: String) -> String {
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        let fits = !trimmed.isEmpty && trimmed.count <= 24
        return String(localized: .Projects.writingMessage(name: fits ? trimmed : nil))
    }

    var canSend: Bool {
        routeIsActive && !stagedAttachments.contains { !$0.isPhoto && $0.isPreparing } && Self.maySend(
            availability: availability, isSending: isSending,
            draft: ChatQuotes.message(parts: composer.quoteDocument ?? [.text(draft)]),
            attachmentCount: stagedAttachments.count)
    }

    /// Whether a send may proceed. Used BOTH to disable the button and to guard
    /// the send itself: a disabled control expresses the rule but does not
    /// enforce it, and a rule enforced only by a view is invisible to every
    /// test, so deleting it would leave the suite green.
    static func maySend(
        availability: AlfonChatAvailability, isSending: Bool, draft: String,
        attachmentCount: Int = 0
    ) -> Bool {
        availability.canSend
            && !isSending
            // An attachment alone is a message: a photograph sent with no words is a
            // complete thought, and requiring text to accompany it would force the
            // reader to type something meaningless.
            && (!draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || attachmentCount > 0)
    }
}

extension AlfonChatViewController {
    /// Gives the bar the height its draft and staged attachments need. Its
    /// top moves with it, and the controls above and the fade are tied to
    /// that top.
    private func updateComposerOverlayHeight() {
        composerStack.spacing = ComposerMetrics.overlaySpacing
        composer.stackBottom?.constant = composerBanner.isHidden
            ? -ComposerMetrics.jumpControlSpacing : -ComposerMetrics.overlaySpacing
        guard let barHeight = composer.barHeight else { return }
        ComposerPagePlacement.setHeight(composerBandHeight, of: barHeight, in: view)
    }
}

extension AlfonChatViewController {
    /// A send failure or quiet notice above the bar. Why this phone can't send at all is
    /// said inside the bar instead (`updateComposer`), so it never floats
    /// over the conversation.
    func updateComposerBanner() {
        let previousClearance = composerBannerClearance
        composerBanner.configure(sendError: sendError ?? sessionStop.message ?? stopHoldHint, width: view.bounds.width,
                                 tone: sendError == nil ? .neutral : .problem,
                                 reason: voiceReason?.voiceTrouble.map { .init(trouble: $0, tallest: tallestReason, open: openPlace) })
        composerContainer.voiceStripIfLoaded?.isReasonShownElsewhere = composerBanner.showsReason
        updateComposerOverlayHeight()
        // Quiet notices can arrive without a transcript refresh. Apply their
        // clearance through the same bottom anchor used for a growing draft.
        if composerBannerClearance != previousClearance {
            _ = collectionController.updateInsets(
                topInset: transcriptTopInset,
                bottomInset: transcriptBottomInset)
            updateEmptyStateClearance()
        }
        updateEdgeScrimTop()
    }

    /// A reason in the largest text size could fill the chat. The card takes less than half of the room above the message bar and
    /// scrolls, so the last message can always be brought above it.
    private var tallestReason: CGFloat {
        max(88, (view.bounds.height - view.safeAreaInsets.top - composerOverlap) * 0.45)
    }

    private func showStopHoldHint() {
        guard showsStop else { return }
        stopHoldHintTask?.cancel()
        stopHoldHint = String(localized: .Projects.chatHoldToStop)
        updateComposerBanner()
        stopHoldHintTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1500))
            guard !Task.isCancelled else { return }
            self?.stopHoldHint = nil
            self?.updateComposerBanner()
        }
    }

    private func clearStopHoldHint() {
        stopHoldHintTask?.cancel()
        stopHoldHint = nil
        updateComposerBanner()
    }

    func updateComposer() {
        #if DEBUG
        composer.updatesForTesting += 1
        #endif
        // NOT gated on a send being in flight. The words are taken out of the field
        // and put in the conversation before the network is touched, so from that
        // moment there is nothing in here to protect — and holding the field shut
        // for the round trip is exactly backwards on the one path where it lasts:
        // a photograph, whose upload is measured in seconds while its message is
        // already on screen looking sent. Worse, the flag is cleared when the send
        // FUNCTION returns, so anything slow after delivery keeps the field dead
        // with no send left to justify it.
        //
        // Sending twice is stopped where it can be stopped honestly: the send
        // button's own rule, and a guard at the client boundary that refuses a
        // second call while one is in flight.
        composerField.isEditable = availability.canSend
        composerField.font = ComposerMetrics.font
        // When this phone can't send, the field's placeholder says so beside
        // a lock, since the field is where the person looks to write. A tap
        // on the agent's avatar at the bar's leading edge shows the full
        // reason (`attachUnavailableReason` gives it first), and VoiceOver
        // reads it as the field's hint.
        composerField.placeholder = availability.canSend
            ? Self.composerPlaceholder(for: agentLabel) : Self.cannotSendPlaceholder
        composerField.placeholderSymbol = availability.canSend ? nil : "lock.fill"
        composerField.accessibilityHint = availability.explanation(computerName: computerName)
        if let parts = composer.quoteDocument {
            if composerField.quoteParts != parts { composerField.restoreQuoteParts(parts) }
        } else if MentionDraft.plainText(of: composerField) != draft {
            // Compared as plain text, since chips are saved as "@name": a
            // draft with chips that matches the field is left as drawn. A
            // restored draft shows its mentions as the plain text it holds.
            composerField.text = draft
        }
        composerField.refreshPlaceholder()
        composerContainer.setChrome(
            attachOffered: attachOffered,
            attachEnabled: !isSending && availability.canSend,
            attachmentSources: ComposerAttachmentSources(
                acceptedMimeTypes: composerAttachmentCapability.acceptedMimeTypes,
                allowsProjectFiles: true),
            attachUnavailableReason: attachUnavailableReason,
            hasSendControl: hasComposerControl,
            isSending: isSending || (showsStop && sessionStop.isStopping),
            attachments: stagedAttachments,
            showsStop: showsStop,
            stopRunID: showsStop ? sessionStop.lastRun?.runID : nil)
        composerContainer.setLayout(
            editing: composerBarIsWide,
            stacked: false,
            hasSendControl: hasComposerControl,
            attachmentRow: ComposerAttachmentRow(stagedAttachments))
        if let preview = composerPhotoPreview,
           let current = stagedAttachments.first(where: { $0.id == preview.attachment.id }),
           current != preview.attachment {
            preview.update(current)
        }
        composerContainer.setVoiceRecordingOffered(voiceRecordingOffered)
        resizeComposerField()
        updateComposerBanner()
    }

    /// What the field says when this phone can't send to this conversation.
    static let cannotSendPlaceholder = String(localized: .Projects.chatCannotSend)

    func appendQuote(_ text: String) {
        guard !isReadOnly, routeIsActive,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        composerField.becomeFirstResponder()
        composerField.appendQuoteBlock(text)
        Haptics.play(.light)
    }
}

extension AlfonChatViewController {
    func resizeComposerField() {
        let usesChatTextWidth = composerHasDraftText
        composerContainer.usesChatTextWidth = usesChatTextWidth
        // Measured against the composer's own placement, so the fit and the
        // field on screen start at the same x.
        let leading = ComposerMetrics.textLeading(
            editing: composerBarIsWide, stacked: false,
            attachOffered: composerContainer.showsLeadingControl)
        let trailing = ComposerMetrics.textTrailing(
            editing: composerBarIsWide,
            stacked: false,
            hasSendControl: hasComposerControl)
        // The bar spans this page, so the page's width is the bar's.
        let width = usesChatTextWidth ? ComposerMetrics.chatTextWidth(pageWidth: view.bounds.width)
            : view.bounds.width - leading - trailing
        guard width > 0 else { return }
        // Measuring lays the whole draft out again. The height depends only on
        // the draft with its attributes and the width, so when neither moved
        // since the last measurement (a keystroke resizes twice, before and
        // after the controls beside the field settle) the answer is the same.
        let drafted = composerField.textStorage.copy() as? NSAttributedString
        if let measured = measuredComposerDraft, measured.width == width,
           let drafted, measured.draft.isEqual(to: drafted) {
            return
        }
        let needed = composerField.heightThatFits(width: width)
        composerFieldMeasurements += 1
        measuredComposerDraft = drafted.map { (draft: $0, width: width) }
        guard needed != composerTextHeight else { return }
        composerTextHeight = needed
        composerContainer.setTextHeight(needed)
    }
}

extension AlfonChatViewController: UITextViewDelegate {
    func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
        // While a command is picked the bar holds the command, not text.
        guard commandPalette.picked == nil else { return false }
        let allowed = composerField.allowsQuoteEdit(in: range, replacementText: text)
        if allowed { voiceSpans.edited(range: range, replacementLength: (text as NSString).length) }
        return allowed
    }

    func textViewDidChangeSelection(_ textView: UITextView) {
        composerField.resetQuoteTypingAttributes()
        updateMentions()
    }

    func textViewDidChange(_ textView: UITextView) {
        composerField.pruneQuoteBoundaries()
        // Chips are sent and saved as the "@name" text they stand for.
        draft = MentionDraft.plainText(of: textView)
        voiceTextChanged()
        compositions.setDraft(draft, for: session, on: client.computerID)
        composer.quoteDocument = composerField.hasQuoteBlocks ? composerField.quoteParts : nil
        compositions.setQuoteDocument(composer.quoteDocument, for: session, on: client.computerID)
        commandPalette.draftChanged(
            draft, hasOtherContent: composer.quoteDocument != nil || !stagedAttachments.isEmpty)
        composerField.resetQuoteTypingAttributes()
        composerField.refreshPlaceholder()
        resizeComposerField()
        composerContainer.scheduleSendInkPreparation()
        // Whether the send control shows follows from the draft, so a change to
        // it can move the control and the field's trailing inset together.
        composerContainer.setChrome(
            attachOffered: attachOffered,
            attachEnabled: !isSending && availability.canSend,
            attachmentSources: ComposerAttachmentSources(
                acceptedMimeTypes: composerAttachmentCapability.acceptedMimeTypes,
                allowsProjectFiles: true),
            attachUnavailableReason: attachUnavailableReason,
            hasSendControl: hasComposerControl,
            isSending: isSending || (showsStop && sessionStop.isStopping),
            attachments: stagedAttachments,
            showsStop: showsStop,
            stopRunID: showsStop ? sessionStop.lastRun?.runID : nil)
        composerContainer.setLayout(
            editing: composerBarIsWide,
            stacked: false,
            hasSendControl: hasComposerControl,
            attachmentRow: ComposerAttachmentRow(stagedAttachments))
        resizeComposerField()
        updateMentions()
    }

    func textViewDidBeginEditing(_ textView: UITextView) {
        composer.isEditing = true
        composerContainer.setLayout(
            editing: composerBarIsWide,
            stacked: false,
            hasSendControl: hasComposerControl,
            attachmentRow: ComposerAttachmentRow(stagedAttachments))
        resizeComposerField()
        updateMentions()
    }

    func textViewDidEndEditing(_ textView: UITextView) {
        composer.isEditing = false
        composerContainer.setLayout(
            editing: composerBarIsWide,
            stacked: false,
            hasSendControl: hasComposerControl,
            attachmentRow: ComposerAttachmentRow(stagedAttachments))
        resizeComposerField()
        updateMentions()
    }
}
