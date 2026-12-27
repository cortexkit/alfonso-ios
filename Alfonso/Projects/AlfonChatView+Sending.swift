import PhotosUI
import SubcChatAskSupport
import UIKit
import UniformTypeIdentifiers

extension AlfonChatViewController {
    #if DEBUG
    var sentStoreForTesting: SentMessageStore { store }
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
        memoryOnlySent[optimistic.id] = optimistic
        sentHere.insert(optimistic.id)
        hasShownOptimisticSend = true
        sentMessages.append(optimistic)
        sentStoreRevision &+= 1
        refreshLibraryVideoAvailability()
        // Show the cleared field, optimistic send and start of the thinking
        // bubble together, on the frame that would first show the spinner.
        CATransaction.begin()
        let morph = beginSendMorph(id: AlfonChatEntry.sent(optimistic).id, recordID: optimistic.id, startedAt: startedAt)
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
    private func beginSendMorph(id: String, recordID: String, startedAt: TimeInterval) -> SendMorph.Flight? {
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
        // The client id is read when it is needed: the outbox may give the
        // record one after this.
        collectionController.beginSendMorph(id: id, echoID: { [weak self] in
            self?.sentMessages.first { $0.id == recordID }.map { $0.clientMessageID ?? $0.id }
        }, rowDisplayed: { [weak flight] in flight?.rowRedisplayed() })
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
            // A send the chat couldn't draw in the tap's frame
            // (`appendOptimisticSendToFold` says when) gets its row a few
            // frames later, once the chat's rows for its detail level have
            // been worked out off the main thread, and the effect waits for
            // it. A row drawn outside the viewport has nowhere to land.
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
        memoryOnlySent[optimistic.id] = nil
        sentMessages.removeAll { $0.id == optimistic.id }
        sentStoreRevision &+= 1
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
            memoryOnlySent[optimistic.id] = optimistic
            if let index = sentMessages.firstIndex(where: { $0.id == optimistic.id }) {
                sentMessages[index] = optimistic
            }
            sentStoreRevision &+= 1
            refreshScreen()
        }
        // Attempt persistence before handing the message over. Its best-effort
        // contract is unchanged: a local disk failure must not prevent messaging
        // the daemon.
        let stored = await store.append(optimistic, forSession: session)
        memoryOnlySent[optimistic.id] = nil
        adoptStoredSent(stored)
        let diagnostic = sendBubbleDiagnostic
        let store = store
        let session = session
        Task {
            diagnostic.recordStoreSize(id: optimistic.id, bytes: await store.fileSize(forSession: session))
        }
        // From here the message belongs to the outbox, which sends it even if
        // this screen closes and keeps trying while nothing reaches the computer.
        // What happens to it comes back through `handleOutbox`. The composer is
        // free again at once: the outbox sends this conversation's messages in
        // the order they were sent.
        let written = outbox.enqueue(
            record: optimistic, session: session, computer: client.computerID,
            attachments: sending, sender: sender, store: store, route: sessionRoute,
            agentID: linkScope.reviewTarget?.agentID, modelName: composerModelName)
        let compositions = compositions, sentID = optimistic.id
        Task {
            // A message that only the running app holds keeps its saved words.
            if await written.value { compositions.finishSending(sentID) }
        }
        if let agent = linkScope.reviewTarget, let name = agent.agentName {
            agentInteractions.messageSent(toAgent: agent.agentID, name: name)
        }
        // The outbox has the text now, so the recording it came from goes.
        if optimistic.fromRecording { voiceSession.textSent() }
        updateComposerBanner()
        refreshScreen()
    }

    // MARK: Messages being sent

    /// Follows this conversation's messages in the outbox, which sends them
    /// after the screen has handed them over.
    func observeOutbox() {
        outbox.observe(session: session, owner: self) { [weak self] event in
            self?.handleOutbox(event)
        }
        collectionController.uploadProgressForRecord = { [outbox] id in outbox.uploadProgress(for: id) }
        outbox.observeUploadProgress(session: session, owner: self) { [weak self] recordID in
            guard let self, routeIsActive else { return }
            collectionController.updateVisibleUploadProgress(for: recordID)
        }
    }

    private func handleOutbox(_ event: MessageOutbox.Event) {
        if !routeIsActive {
            // A superseded chat loses the local echo even if its reader closed.
            guard case .relocated = event else { return }
        }
        switch event {
        case let .replaced(records), let .relocated(records):
            adoptStoredSent(records)
            refreshScreen()
        case .changed:
            sentStoreRevision &+= 1
            refreshScreen()
        case let .delivered(recordID, records):
            compositions.finishSending(recordID)
            guard sessionRoute != nil else { return }
            // Its row stays until the list has the message.
            if !listedSends.contains(recordID) { sentHere.insert(recordID) }
            adoptStoredSent(records)
            refreshScreen()
        case .failed:
            sentStoreRevision &+= 1
            refreshScreen()
            refreshAvailability()
        case .attachmentLimitsChanged:
            sessionStop.refreshDetails()
        }
    }

    /// Re-reads whether this device may send. The computer decides that, and
    /// it can change while the screen is open, so a failed send starts a fresh
    /// read. Kept apart from the redraw, which must not wait for the network.
    private func refreshAvailability() {
        let sender = sender
        Task { @MainActor [weak self] in
            let refreshed = await sender.availability()
            guard let self else { return }
            guard routeIsActive else { return }
            availability = refreshed
            updateComposer()
        }
    }

    /// A local record with the outbox's state for it attached, when the outbox
    /// holds it.
    func withOutboxStanding(_ record: SentMessage) -> SentMessage {
        var marked = record
        marked.outboxStanding = outbox.standing(for: record.id)
        if let problem = marked.outboxStanding?.problem, problem.kind == .waitingForAgentMove {
            marked.outboxStanding?.problem = problem.namingAgent(agentLabel)
        }
        for index in marked.attachments.indices {
            marked.attachments[index].libraryVideoAvailable = marked.attachments[index].libraryVideo?.assetIdentifier
                .map(availableLibraryVideos.contains) ?? false
        }
        return marked
    }

    /// Checks in one Photos query which sent library videos still exist, before
    /// the chat's rows are built, rather than asking Photos again for every
    /// upload piece the computer acknowledges. Returning to the app checks
    /// again, so a video deleted meanwhile is noticed.
    func refreshLibraryVideoAvailability() {
        let identifiers = Set(sentMessages.flatMap { $0.attachments.compactMap { $0.libraryVideo?.assetIdentifier } })
        var available = Set<String>()
        if !identifiers.isEmpty {
            let fetched = PHAsset.fetchAssets(withLocalIdentifiers: Array(identifiers), options: nil)
            for index in 0..<fetched.count { available.insert(fetched.object(at: index).localIdentifier) }
        }
        guard availableLibraryVideos != available else { return }
        availableLibraryVideos = available
        sentStoreRevision &+= 1
    }

    /// Opens the card that says why a message hasn't got through, beside its mark.
    func presentSendProblem(for record: SentMessage, from mark: UIView) {
        if waitingPresentation(for: record)?.canSendAgain == true {
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let records = await outbox.sendHeldAgain(record: record, session: session,
                     computer: client.computerID, sender: sender, store: store, agentID: linkScope.reviewTarget?.agentID) {
                    adoptStoredSent(records)
                    refreshScreen()
                }
            }
            return
        }
        guard presentedViewController == nil, let problem = sendProblem(for: record) else { return }
        let card = SendProblemCard(
            problem: problem,
            note: problem.kind == .uncertain && outbox.allowsSendingAgain(recordID: record.id)
                ? String(localized: .Projects.chatAgainTwoCopies)
                : nil,
            actions: sendProblemActions(for: record, problem: problem))
        let delegate = SendProblemPopoverDelegate()
        // A popover holds its delegate weakly.
        sendProblemPopoverDelegate = delegate
        delegate.onDismiss = { [weak self] in self?.missingProgramWatch = nil }
        followMissingProgram(of: record, problem, on: card, mark: mark)
        letKeyboardGoForCoveringScreen()
        card.present(from: self, at: mark, delegate: delegate)
    }

    func sendProblem(for record: SentMessage) -> SendProblem? {
        let problem = outbox.visibleProblem(for: record.id)
            ?? waitingPresentation(for: record)?.problem
        // Only the popover shows the computer name; the timeline mark has a
        // fixed size and its row need not be remeasured after a location read.
        let destination = problem?.kind == .agentMoved ? movedSendDestination?().computerName : nil
        return problem?.namingAgent(agentLabel, movedTo: destination, move: openComputerMove?()).worded(on: computerName)
    }

    private func canSendAgain(_ record: SentMessage, problem: SendProblem) -> Bool {
        guard !problem.prohibitsResending else { return false }
        if problem.kind.sendsAgainAsNewMessage {
            guard problem.kind != .agentMoved || problem.isEndedMoveWait || movedSendDestination?().canSend != false
            else { return false }
            return outbox.canSendHeldAgain(record)
        }
        return outbox.allowsSendingAgain(recordID: record.id)
    }

    func sendProblemActions(
        for record: SentMessage, problem: SendProblem
    ) -> [SendProblemCard.Action] {
        let offered = isFromAnotherDevice(record) ? (isWordsAlone(record) ? [.edit] : []) + [.delete] : SendProblemCard.ActionKind.offered(
            for: problem.kind, sendingAgainAllowed: canSendAgain(record, problem: problem),
            canRetryPlacement: problem.placementRetry != nil, canTryNow: problem.waitsForNamedTime != true,
            canEditWaiting: outbox.canEditWaiting(recordID: record.id))
        return offered.map { kind in
            switch kind {
            case .tryNow:
                return SendProblemCard.Action(
                    id: "try", title: String(localized: .Projects.tryNow), role: nil, isProminent: true
                ) { [weak self] in
                    self?.closeSendProblem { self?.outbox.tryNow(recordID: record.id) }
                }
            case .edit:
                return SendProblemCard.Action(
                    id: "edit", title: String(localized: .Projects.chatEdit), role: nil, isProminent: !offered.contains(.tryNow)
                ) { [weak self] in
                    self?.closeSendProblem {
                        Task { problem.kind == .waiting ? await self?.editWaiting(record) : await self?.editUnsent(record, problem: problem) }
                    }
                }
            case .sendAgain:
                return SendProblemCard.Action(
                    id: "again", title: String(localized: .Projects.offerSendAgain), role: nil, isProminent: false
                ) { [weak self] in
                    self?.closeSendProblem {
                        guard let self else { return }
                        if problem.kind.sendsAgainAsNewMessage {
                            Task { @MainActor in
                                guard !problem.kind.isMoveRefusal ||
                                    (self.routeIsActive && self.sessionRoute != nil
                                     && self.canSendAgain(record, problem: problem)) else { return }
                                if let records = await self.outbox.sendHeldAgain(record: record, session: self.session,
                                     computer: self.client.computerID, sender: self.sender, store: self.store,
                                     agentID: self.linkScope.reviewTarget?.agentID) {
                                    self.adoptStoredSent(records)
                                    self.refreshScreen()
                                }
                            }
                        } else {
                            self.outbox.sendAgain(recordID: record.id)
                        }
                    }
                }
            case .delete:
                return SendProblemCard.Action(
                    id: "delete", title: String(localized: .Projects.chatDelete), role: .destructive, isProminent: false
                ) { [weak self] in
                    self?.closeSendProblem { Task { await self?.deleteUnsent(record) } }
                }
            }
        }
    }

    private func closeSendProblem(then action: @escaping @MainActor () -> Void) {
        missingProgramWatch = nil
        dismiss(animated: true)
        action()
    }

    /// Removes a message the reader gave up on: from the outbox, so it is
    /// never sent, from this device's records, and from the chat's list.
    func deleteUnsent(_ record: SentMessage) async {
        guard await outbox.delete(recordID: record.id) else { return }
        if canTakeBack(record) { takeBack.take([record.clientMessageID ?? record.id]) }
        compositions.finishSending(record.id)
        adoptStoredSent(await store.remove(id: record.id, forSession: session))
        refreshScreen()
    }

    /// Takes back a message that waits, then deletes it or puts it back in the
    /// composer.
    func takeBackWaiting(_ record: SentMessage, toEdit: Bool) async {
        if toEdit, await !outbox.wantBack(recordID: record.id) {
            onShortNote?(String(localized: .Projects.chatTakeBackFailed))
            return
        }
        takeBack.takeWaiting(record.clientMessageID ?? record.id) { [weak self] stay in
            guard let self else { return }
            guard let stay else {
                Task { toEdit ? await self.editUnsent(record) : await self.deleteUnsent(record) }
                return
            }
            if stay != .unknown { outbox.stopWantingBack(recordID: record.id) }
            if let words = stay.words(agentName: agentLabel) { onShortNote?(words) }
        }
    }

    /// Puts a message that waits on this phone back in the composer.
    private func editWaiting(_ record: SentMessage) async {
        switch await outbox.takeWaitingForEditing(recordID: record.id) {
        case let .taken(text, attachments): await putBackUnsent(record, text: text, attachments: attachments)
        case let .stays(stay): if let words = stay.words(agentName: agentLabel) { onShortNote?(words) }
        }
    }

    /// Puts a message that didn't go back in the composer for the reader to
    /// change, before any words already there.
    func editUnsent(_ record: SentMessage, problem: SendProblem? = nil) async {
        let heldContent = await outbox.takeForEditing(recordID: record.id)
        guard let content = heldContent
            ?? (isWordsAlone(record) || problem?.isHostRefused == true && !outbox.hasPayloadForEditing(recordID: record.id)
                ? (text: record.text, attachments: []) : nil) else { return }
        if heldContent == nil, !(await outbox.delete(recordID: record.id)) { return }
        if canTakeBack(record) { takeBack.take([record.clientMessageID ?? record.id]) }
        await putBackUnsent(record, text: content.text, attachments: content.attachments)
    }

    private func putBackUnsent(_ record: SentMessage, text: String, attachments: [MessageAttachment]) async {
        putBackUnsentWords(text)
        // Keep every refused file for editing, even when the model now takes fewer.
        stagedAttachments += attachments.enumerated().map { index, attachment in
            let preview = attachment.libraryVideo != nil && record.attachments.indices.contains(index)
                ? record.attachments[index].thumbnail : nil
            return StagedComposerAttachment(attachment: attachment, preview: preview)
        }
        compositions.finishSending(record.id)
        synchronizePreparedAttachmentCache()
        updateComposer()
        if isInView, presentedViewController == nil { composerField.becomeFirstResponder() }
        adoptStoredSent(await store.remove(id: record.id, forSession: session))
        refreshScreen()
    }
}
