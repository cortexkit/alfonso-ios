import PhotosUI
import SignedKit
import SubcChatAskSupport
import UIKit
import UniformTypeIdentifiers

extension AlfonChatViewController {
    #if DEBUG
    var isReadyForSubmitTesting: Bool { list.hasAnswered && availability == .available }

    @discardableResult
    func submitForTesting() -> Task<Void, Never>? { submit(startedAt: CACurrentMediaTime()) }
    #endif

    @discardableResult
    func submit(startedAt: TimeInterval) -> Task<Void, Never>? {
        #if DEBUG
        let submitStarted = CACurrentMediaTime()
        #endif
        guard canSend else { return nil }
        let message = ChatQuotes.message(parts: composer.quoteDocument ?? [.text(draft)])
        let stages = stagedAttachments
        let capability = composerAttachmentCapability
        // Ready files can be refused synchronously. Preparing photos are checked
        // again after their bytes arrive, before any transport can begin.
        if let offending = stages.compactMap(\.preparedAttachment).lazy.compactMap({ attachment in
            AttachmentPolicy.refusal(
                for: attachment, capability: capability,
                staged: stages.compactMap(\.preparedAttachment).filter { $0.id != attachment.id },
                limits: self.composerAttachmentLimits)
                .map { (attachment, $0) }
        }).first {
            sendError = offending.1.message
            updateComposer()
            updateComposerBanner()
            Task {
                await AttachmentRefusalLog.shared.record(
                    offending.1, mime: offending.0.mime,
                    acceptedTypes: capability.acceptedMimeTypes)
            }
            return nil
        }

        isSending = true
        sendError = nil
        submittingAttachmentStages = stages
        // Spoken only while some transcribed words are still in what is sent.
        // Read against the field's own text, where a chip is one character,
        // because that is what the spans' positions count.
        let spoken = voiceSpans.holdsSpokenWords(in: composerField.textStorage.string)
        let optimistic = SentMessage(text: message,
            attachments: stages.map { stage in
            var record = SentAttachment(
                filename: stage.filename, mime: stage.preparedAttachment?.mime ?? "image/selected",
                encodedByteCount: stage.preparedAttachment?.encodedByteCount ?? 0,
                thumbnail: stage.transcriptThumbnail ?? stage.preview)
            record.displayImage = stage.displayImage
            record.libraryVideo = stage.libraryVideo
            return record
        }, fromRecording: spoken)
        voiceSpans.reset()
        sentPhotoReadiness[optimistic.id] = SentPhotoReadiness()
        sendBubbleDiagnostic.begin(id: optimistic.id)
        let diagnostic = sendBubbleDiagnostic
        collectionController.waitForVisibleSentEntry(id: AlfonChatEntry.sent(optimistic).id) {
            diagnostic.bubbleBecameVisible(
                id: optimistic.id, milliseconds: (CACurrentMediaTime() - startedAt) * 1000)
        }
        own.show(optimistic)
        refreshLibraryVideoAvailability()
        // Show the cleared field, optimistic send and start of the thinking
        // bubble together, on the frame that would first show the spinner.
        CATransaction.begin()
        let morph = beginSendMorph(id: AlfonChatEntry.sent(optimistic).id, messageID: optimistic.id, startedAt: startedAt)
        let offsetBeforeClear = morph.map { _ in collectionView.contentOffset.y }
        compositions.holdSending(message, id: optimistic.id, with: stages, for: session, on: client.computerID)
        draft = ""
        compositions.setQuoteDocument(nil, for: session, on: client.computerID)
        stagedAttachments = []
        compositions.setDraft(draft, for: session, on: client.computerID)
        synchronizePreparedAttachmentCache()
        composer.isClearingForSubmit = true
        updateComposer()
        composer.isClearingForSubmit = false
        scrollToNewestRequest &+= 1
        view.layoutIfNeeded()
        let offsetBeforeThinking = collectionView.contentOffset.y
        thinkingRunAtSend = (optimistic.id, seenState?.lastRun?.runID)
        thinkingTracker.tapped(
            id: optimistic.id, at: startedAt, connection: thinkingConnection,
            busy: isWorking,
            receiptConnection: { [client] in await ThinkingConnection.kind(of: client) })
        // The thinking bubble slides the transcript for its own room.
        let thinkingOffset = collectionView.contentOffset.y - offsetBeforeThinking
        Haptics.play(.light)
        returnToEnd()
        refreshScreen(.optimisticSend)
        if let morph, let offsetBeforeClear {
            // The slide starts in the frame the transcript moves. The row is
            // found once this turn's layout has placed it, off the tap's path.
            let id = AlfonChatEntry.sent(optimistic).id
            collectionView.slideMovesForSend(
                initialOffset: collectionView.contentOffset.y - (offsetBeforeClear + thinkingOffset),
                rowHeight: collectionController.sendMorphRowHeight(id: id) ?? 0,
                duration: SendMorph.transcriptSlideDuration, timing: SendMorph.transcriptSlideTiming, within: 0.15)
            morph.placeAfterLayout()
            let land: () -> Void = { [weak self] in self?.landSendMorph(morph, id: id) }
            #if DEBUG
            if SendMorph.holdsLandingForTesting {
                SendMorph.heldLandingForTesting = land
            } else {
                DispatchQueue.main.async(execute: land)
            }
            #else
            DispatchQueue.main.async(execute: land)
            #endif
        }
        CATransaction.commit()
        #if DEBUG
        SendMorph.lastSubmitDuration = CACurrentMediaTime() - submitStarted
        #endif

        // Creating the task only after the redraw also removes task-start latency
        // from the tap. Preparation and persistence cannot gate the first bubble.
        return Task { await completeSubmission(message: message, optimistic: optimistic) }
    }

    /// Starts the send effect and mounts its first frame in the send's transaction.
    /// Returns nil for a draft it can't draw, Reduce Motion, or when the effect
    /// is off in Diagnostics. The message then appears directly in its row.
    private func beginSendMorph(id: String, messageID: String, startedAt: TimeInterval) -> SendMorph.Flight? {
        sendMorphFlight?.finish("another send")
        guard composerContainer.runsSendEffect else { return nil }
        #if DEBUG
        let began = CACurrentMediaTime()
        defer { SendMorph.lastEffectDurations.mount = CACurrentMediaTime() - began }
        #endif
        // A quote block in the draft is a view the field's picture can't draw.
        guard composer.quoteDocument == nil,
              let source = composerContainer.sendMorphSource(in: view) else {
            #if DEBUG
            SendMorph.debugNote("no effect: " + (composer.quoteDocument != nil ? "a quote block" : "no composer to start from"))
            #endif
            return nil
        }
        #if DEBUG
        let inkBegan = CACurrentMediaTime()
        #endif
        let ink = composerContainer.sendInk(in: view)
        #if DEBUG
        SendMorph.lastEffectDurations.ink = CACurrentMediaTime() - inkBegan
        #endif
        guard ink.words != nil || ink.row != nil || ink.tray != nil else {
            #if DEBUG
            SendMorph.debugNote("no effect: no picture of the draft to fly")
            #endif
            return nil
        }
        let flight = SendMorph.Flight(
            page: view, stage: composerContainer, source: source, ink: ink,
            heldExtra: composerContainer.heightAboveResting, startedAt: startedAt
        ) { [weak self] in
            guard let self else { return }
            collectionController.endSendMorph(id: id)
            sendMorphFlight = nil
            if sendMorphHoldsComposerWidth {
                sendMorphHoldsComposerWidth = false
                updateComposer()
            }
        }
        collectionController.beginSendMorph(id: id, echoID: { messageID },
                                            rowDisplayed: { [weak flight] in flight?.rowRedisplayed() })
        sendMorphFlight = flight
        // Keep the composer capsule aligned with the flying words, then let
        // the unfocused empty bar narrow after landing.
        sendMorphHoldsComposerWidth = !composerIsFocused && composerHasDraftText
        flight.mount()
        return flight
    }

    /// The draft's words as the sent row will lay them out: a sent row is the
    /// transcript's width, less the row's padding on both sides.
    func predictSentRowWords() -> SendMorph.RowWords? {
        guard composer.quoteDocument == nil else { return nil }
        let text = ChatQuotes.message(parts: [.text(draft)])
        let rowWidth = collectionView.visibleCells.first?.contentView.bounds.width ?? collectionView.bounds.width
        return SendMorph.predictRowWords(
            text: text, width: rowWidth - TranscriptRowView.horizontalPadding * 2, in: view)
    }

    /// Sends the effect toward the laid-out row.
    private func landSendMorph(_ flight: SendMorph.Flight, id: String) {
        guard sendMorphFlight === flight else { return }
        #if DEBUG
        let began = CACurrentMediaTime()
        defer { SendMorph.lastEffectDurations.land = CACurrentMediaTime() - began }
        #endif
        collectionView.layoutIfNeeded()
        guard let controller = collectionController,
              let cell = controller.sendMorphCell(id: id) else {
            // A send that couldn't be drawn in the tap's frame, because other
            // rows were still being prepared, gets its row a few frames later,
            // and the effect waits for it. A row drawn outside the viewport
            // has nowhere to land.
            if collectionController?.drawsSentRow(id: id) == false {
                flight.awaitRow { [weak self, weak flight] in
                    guard let self, let flight else { return }
                    landSendMorph(flight, id: id)
                }
            } else {
                flight.settleWithoutLanding()
            }
            return
        }
        cell.layoutIfNeeded()
        let page: UIView = view
        let laidOutBubble: () -> (view: UserMessageBubbleView, frame: CGRect)? = { [weak self, weak page] in
            guard let list = self?.collectionView, let page else { return nil }
            list.layoutIfNeeded()
            guard let cell = controller.sendMorphCell(id: id), cell.isDescendant(of: list),
                  let bubble = cell.sendMorphBubble else { return nil }
            cell.layoutIfNeeded()
            // A cell's presentation tree can still show its old origin even
            // though the layout that will be drawn has already put it in place.
            let frame = SendMorph.untransformedFrame(of: bubble.capsule, in: page)
                .offsetBy(dx: 0, dy: list.sendLandingDrawingOffset)
            return (bubble, frame)
        }
        flight.land(on: SendMorph.Landing(
            bubble: { laidOutBubble()?.frame },
            restingBubble: cell.sendMorphBubble.map { $0.capsule.convert($0.capsule.bounds, to: page) },
            words: { controller.sendMorphCell(id: id)?.sendMorphBubble?.sendMorphWords() },
            wordsLines: { controller.sendMorphCell(id: id)?.sendMorphBubble?.sendMorphLines() },
            text: { controller.sendMorphCell(id: id)?.sendMorphBubble?.sendMorphText().picture },
            textFrame: {
                guard let (bubble, frame) = laidOutBubble() else { return nil }
                let capsule = bubble.capsule
                let text = bubble.sendMorphTextView
                return text.convert(text.bounds, to: capsule)
                    .offsetBy(dx: frame.minX - capsule.bounds.minX, dy: frame.minY - capsule.bounds.minY)
            },
            rowBubble: { controller.sendMorphCell(id: id)?.sendMorphBubble?.capsule },
            showRow: { shown in controller.setSendMorphRowShown(id: id, shown) },
            rowAttachments: { controller.sendMorphCell(id: id)?.sendMorphAttachments ?? [] },
            reveal: { controller.endSendMorph(id: id) }))
    }

    private func restoreUnsentSubmission(
        _ optimistic: SentMessage, message: String, stages: [StagedComposerAttachment]
    ) {
        thinkingTracker.fail(id: optimistic.id)
        own.takeAway(optimistic.id)
        stagedAttachments = stages + stagedAttachments
        synchronizePreparedAttachmentCache()
        putBackUnsentWords(message)
        compositions.finishSending(optimistic.id)
        updateComposer()
        refreshScreen()
    }

    /// Puts an unsent message's words back in the field, their only copy now
    /// that its bubble is gone. The field stays editable while photos prepare,
    /// so it can hold a newer draft: the old words go in front of it, with a
    /// blank line between.
    private func putBackUnsentWords(_ message: String) {
        guard !message.isEmpty else { return }
        guard composerHasDraftText else {
            draft = message
            compositions.setDraft(draft, for: session, on: client.computerID)
            return
        }
        // An unfinished input-method word is kept by its place in the field,
        // which is about to move.
        composerField.unmarkText()
        let start = NSRange(location: 0, length: 0)
        let caret = composerField.selectedRange
        let added: Int
        if let parts = composer.quoteDocument, case .quote? = parts.first {
            // A quote stands on its own line, and sending puts the blank line
            // before it, so the words bring only the quote's line break.
            added = (message as NSString).length + 1
            voiceSpans.edited(range: start, replacementLength: added)
            composerField.restoreQuoteParts([.text(message)] + parts)
        } else {
            // Inserted rather than set as new text, which would turn the
            // newer draft's mention chips into plain words.
            let words = message + "\n\n"
            added = (words as NSString).length
            voiceSpans.edited(range: start, replacementLength: added)
            composerField.textStorage.insert(
                NSAttributedString(string: words, attributes: composerField.typingAttributes), at: 0)
        }
        let length = composerField.textStorage.length
        let location = min(caret.location + added, length)
        composerField.selectedRange = NSRange(location: location, length: min(caret.length, length - location))
        textViewDidChange(composerField)
    }

    private func completeSubmission(message: String, optimistic: SentMessage) async {
        defer { sentPhotoReadiness.removeValue(forKey: optimistic.id)?.resolve() }
        // The flag is not the state the reader sees — the FIELD is, and it takes its
        // editability from this flag when the composer is next drawn. Clearing the
        // flag redraws here, at the one exit shared by every path.
        defer {
            isSending = false
            updateComposer()
        }
        // A visible chip promises that its file belongs to this send. Preparation
        // must finish before dispatch; a failure restores the captured chips and
        // words instead of silently sending a partial attachment list.
        guard let sending = await attachmentsReadyForSend() else {
            let stages = submittingAttachmentStages ?? []
            submittingAttachmentStages = nil
            restoreUnsentSubmission(optimistic, message: message, stages: stages)
            return
        }
        let sendingStages = submittingAttachmentStages ?? []
        submittingAttachmentStages = nil
        let capability = composerAttachmentCapability
        // Re-checked against the LATEST reported attachment capability, not the one
        // that held when the file was staged. It refreshes on every poll, so a
        // session that switches to a model without vision mid-compose hides the add
        // button while leaving an already-staged file behind — and the daemon refuses
        // the whole message, costing the words as well as the file.
        //
        // Refused here rather than silently dropping the attachment: the reader chose
        // it, and a message that quietly sends without it is worse than one that does
        // not send.
        if let offending = sending.lazy.compactMap({ attachment -> (MessageAttachment, AttachmentRefusal)? in
            AttachmentPolicy.refusal(
                for: attachment, capability: capability,
                staged: sending.filter { $0.id != attachment.id }, limits: self.composerAttachmentLimits)
                .map { (attachment, $0) }
        }).first {
            await AttachmentRefusalLog.shared.record(
                offending.1, mime: offending.0.mime,
                acceptedTypes: capability.acceptedMimeTypes)
            sendError = offending.1.message
            restoreUnsentSubmission(optimistic, message: message, stages: sendingStages)
            updateComposerBanner()
            return
        }
        // Register the original before exposing a sent preview. Otherwise a
        // viewer opened immediately can miss a background write and stay blurry.
        let photoStore = photoStore
        for (index, attachment) in sending.enumerated() where attachment.isChatPhoto {
            await photoStore.keep(attachment.data, message: optimistic.id, index: index,
                                  libraryReference: attachment.libraryReference)
        }
        var optimistic = optimistic
        let prepared = await sentAttachmentRecords(for: sendingStages)
        // A text-only send is already complete on screen. Refolding it here
        // can occupy the same run-loop turn as the tap, before any pixels draw.
        if prepared != optimistic.attachments {
            optimistic.attachments = prepared
            own.redraw(optimistic)
        }
        // From here the message belongs to the outbox, which brings it to the
        // Fonso even if this screen closes or the app ends. The field is free
        // again at once.
        guard await own.send(optimistic, with: sending) else {
            sendError = String(localized: .Projects.chatNotStored)
            restoreUnsentSubmission(optimistic, message: message, stages: sendingStages)
            updateComposerBanner()
            return
        }
        if let agent = linkScope.reviewTarget, let name = agent.agentName {
            agentInteractions.messageSent(toAgent: agent.agentID, name: name)
        }
        // The outbox has the text now, so the recording it came from goes.
        if optimistic.fromRecording { voiceSession.textSent() }
        updateComposerBanner()
    }

    // MARK: Messages being sent

    /// The person's messages that the chat's list doesn't have for sure.
    var sentMessages: [SentMessage] { own.messages }

    func followOwnMessages() {
        own.onChange = { [weak self] in
            guard let self, routeIsActive else { return }
            refreshLibraryVideoAvailability()
            refreshScreen()
        }
        own.onProgress = { [weak self] id in
            guard let self, routeIsActive else { return }
            collectionController.updateVisibleUploadProgress(for: id)
        }
        own.onFilesRefused = { [weak self] in self?.sessionStop.refreshDetails() }
        own.onNote = { [weak self] note in
            guard let self else { return }
            onShortNote?(note.words(agentName: agentLabel))
        }
        collectionController.uploadProgressForRecord = { [own] id in own.progress(of: id) }
        own.open()
        guard !isReadOnly else { return }
        compositions.open(session, on: client.computerID, field: self) { [weak self] words in
            guard let self else { return }
            putBack(words.text, words.files)
            if words.hasLostFiles { showLostAttachmentNotice() }
        }
    }

    func refreshAvailability() {
        // Nobody knows yet which service has this chat, so there is none to ask.
        guard sessionRoute != nil else { return }
        Task { @MainActor [weak self, client] in
            let isOffered = await client.isOperationAvailable(FedOperation.sessionEnqueueUserMessage.rawValue)
            guard let self, routeIsActive else { return }
            availability = isOffered ? .available : .notPermitted
            updateComposer()
        }
    }

    func withAvailableVideos(_ message: SentMessage) -> SentMessage {
        var message = message
        for index in message.attachments.indices {
            message.attachments[index].libraryVideoAvailable = message.attachments[index].libraryVideo?.assetIdentifier
                .map(availableLibraryVideos.contains) ?? false
        }
        return message
    }

    /// Checks in one Photos query which sent library videos still exist, before
    /// the chat's rows are built, rather than asking Photos again for every
    /// upload piece the computer acknowledges. Returning to the app checks
    /// again, so a video deleted meanwhile is noticed.
    func refreshLibraryVideoAvailability() {
        let identifiers = Set((sentMessages + own.knownLooks).flatMap { $0.attachments.compactMap { $0.libraryVideo?.assetIdentifier } })
        availableLibraryVideos = identifiers.isEmpty ? [] : findLibraryVideos(identifiers)
    }

    /// Those of the videos that are still in the person's photo library.
    static func libraryVideos(among identifiers: Set<String>) -> Set<String> {
        let fetched = PHAsset.fetchAssets(withLocalIdentifiers: Array(identifiers), options: nil)
        return Set((0..<fetched.count).map { fetched.object(at: $0).localIdentifier })
    }

    /// Opens the card that says why a message hasn't got through, beside its
    /// mark, or sends it again when the tap was on that button below it.
    func presentTrouble(of message: SentMessage, from mark: UIView) {
        guard mark is SendProblemMarkButton else { return carryOut(.sendAgain, on: message) }
        guard presentedViewController == nil, let trouble = trouble(of: message) else { return }
        let card = SendProblemCard(trouble: trouble, actions: cardActions(for: message, trouble))
        let delegate = SendProblemPopoverDelegate()
        // A popover holds its delegate weakly.
        sendProblemPopoverDelegate = delegate
        delegate.onDismiss = { [weak self] in self?.missingProgramWatch = nil }
        followMissingProgram(of: message, trouble, on: card, mark: mark)
        letKeyboardGoForCoveringScreen()
        card.present(from: self, at: mark, delegate: delegate)
    }

    func trouble(of message: SentMessage) -> MessageTrouble? {
        waitingEntries[message.id].flatMap(own.trouble(of:))
            ?? sentMessages.first { $0.id == message.id }?.standing?.trouble
    }

    func cardActions(for message: SentMessage, _ trouble: MessageTrouble) -> [SendProblemCard.Action] {
        let help = trouble.help.flatMap(helpAction)
        let first = trouble.buttons.first { $0.command != .delete }?.command
        return [help].compactMap(\.self) + trouble.buttons.map { button in
            .init(id: button.command.name, title: button.title, role: button.command == .delete ? .destructive : nil,
                  isProminent: help == nil && button.command == first) { [weak self] in
                self?.closeCard { self?.carryOut(button.command, on: message) }
            }
        }
    }

    /// The place in the app where the person can do something about it. A
    /// missing program has a card of its own (`followMissingProgram`).
    private func helpAction(_ help: SendingRules.Help) -> SendProblemCard.Action? {
        switch help {
        case .step(let step):
            guard let place = step.place, let openPlace else { return nil }
            return .init(id: "help", title: place.title, role: nil, isProminent: true) { [weak self] in
                self?.closeCard { openPlace(place) }
            }
        case .models:
            guard creaturePanelModel != nil else { return nil }
            return .init(id: "help", title: String(localized: .Projects.chatChooseModel), role: nil, isProminent: true) { [weak self] in
                self?.closeCard { self?.openModelList() }
            }
        case .installProgram, .switchProgramOn, .chooseFolder, .allowProjectFiles, .other: return nil
        }
    }

    private func closeCard(then action: @escaping @MainActor () -> Void) {
        missingProgramWatch = nil
        dismiss(animated: true)
        action()
    }

    func carryOut(_ command: SendingRules.Command, on message: SentMessage) {
        Task { [own] in await own.carryOut(command, on: message.id) }
    }

    /// The words and the files of a message that didn't go are in the field
    /// again, before any that are there already.
    private func putBack(_ words: String, _ files: [StagedComposerAttachment]) {
        putBackUnsentWords(words)
        // Keep every refused file for editing, even when the model now takes fewer.
        stagedAttachments = files + stagedAttachments
        synchronizePreparedAttachmentCache()
        updateComposer()
        loadRestoredThumbnails()
        if isInView, presentedViewController == nil { composerField.becomeFirstResponder() }
    }
}

private extension SendingRules.Command {
    var name: String {
        switch self {
        case .send: "send"
        case .takeIn: "take-in"
        case .tryNow: "try"
        case .sendAgain: "again"
        case .edit: "edit"
        case .delete: "delete"
        case .agree: "agree"
        case .other(let name): name
        }
    }
}

extension ChatOwnMessages.Note {
    /// Why a message couldn't be taken back or sent again.
    func words(agentName: String) -> String {
        switch self {
        case .stays(.hasArrived): String(localized: .Chat.takeBackLate(name: agentName))
        case .stays(.stillWaits), .stays(.other): String(localized: .Chat.takeBackFailed)
        case .stays(.cannotBe): String(localized: .Chat.takeBackUnsupported(name: agentName))
        case .isIncomplete: String(localized: .Chat.retryIncomplete)
        case .notNow: String(localized: .Chat.retryUnavailable)
        }
    }
}
