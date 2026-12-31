import UIKit

extension AlfonChatViewController {
    enum RefreshCause { case structural, optimisticSend }

    /// Draws what the chat's list and this phone's own messages come to.
    ///
    /// A row's height is known before the row is there. So a rich reply or a
    /// tool's own row is prepared first, and the chat stands as it was until
    /// that is done.
    ///
    /// While another scroll view follows a finger or decelerates, the redraw
    /// waits until it stops (`ScrollQuiet`). The home screen keeps this page
    /// beside the board, out of view, while the reader scrubs the dock, and
    /// redrawing a busy agent's chat then made the dock stutter. The
    /// transcript's own scrolling still redraws as it goes, so the bar follows
    /// the keyboard through a drag.
    func refreshScreen(_ cause: RefreshCause = .structural) {
        #if DEBUG
        defer { onTranscriptRedrawForTesting?() }
        #endif
        guard isViewLoaded else { return }
        if ScrollQuiet.isScrolling, !collectionView.isTracking, !collectionView.isDecelerating {
            guard !redrawWaitsForScroll else { return }
            redrawWaitsForScroll = true
            Task { [weak self] in
                await ScrollQuiet.wait()
                guard let self else { return }
                self.redrawWaitsForScroll = false
                self.refreshScreen()
            }
            return
        }
        ChatRowViewPool.noteDrawing()
        if chatNotReadable {
            renderChatNotReadable()
            noteFirstPaint()
            return
        }
        guard routeIsActive || readsHaveMoved else { return }
        // The tap already cleared the field and sized the bar before starting
        // the thinking motion.
        if cause != .optimisticSend { updateComposer() }
        foldCloudForReply()
        let (rows, version, tail) = rowsToDraw()
        let look = drawnLook
        guard !prepares(rows, version: version, tail: tail) else { return }

        let handedOver = takeRoomOfTheCloud(for: rows)
        if rows.isEmpty, version.approvals == nil {
            showNoRows()
        } else {
            showBannerIfNeeded()
            // Only when they change: UIKit's setter does work even for the
            // value a view already has, and this runs on every update.
            if !emptyStateView.isHidden { emptyStateView.isHidden = true }
            if collectionView.isHidden { collectionView.isHidden = false }
            collectionView.goesOnBelow = standsAt != nil && list.drawing.missesBelow
            if handedOver > 0 || !grows(rows, version: version) {
                collectionController.update(
                    entries: rows, version: version,
                    topInset: transcriptTopInset, bottomInset: transcriptBottomInset,
                    scrollToNewestRequest: scrollToNewestRequest, roomHandover: handedOver,
                    toolDetails: showsToolDetails ? toolContextDetails : nil,
                    transcriptPage: showsToolDetails ? version.number : 0,
                    tail: tail, preferVisibleAnchor: look.keepsPlace, anchorEvenAtNewest: look.anchorsAtNewest)
            }
            drawnRows = rows
            drawnVersion = version
            drawnStart = proposedStart
            rowsChangedFrom = .max
            // These rows may not fill the screen. Which ones are in sight is
            // known only after the collection has laid them out.
            if list.drawing.missesAbove { DispatchQueue.main.async { [weak self] in self?.tellListWhatIsInSight() } }
            if list.drawing.look == self.look.number {
                self.look.keepsPlace = false
                self.look.anchorsAtNewest = false
            }
        }
        noteFirstPaint()
        updateEdgeScrimTop()
    }

    /// Under a navigation controller the bar provides the clearance; hosted
    /// full-bleed in the home pager there is no bar, and the transcript's own
    /// top must clear the status region and floating chrome.
    var transcriptTopInset: CGFloat {
        bannerHeight + TranscriptCollectionMetrics.edgePadding + view.safeAreaInsets.top
    }

    /// Redraws the one row whose words grew, when nothing else changed.
    private func grows(_ rows: [AlfonChatEntry], version: ChatDrawVersion) -> Bool {
        guard version.number != drawnVersion.number, rows.count == drawnRows.count, !look.keepsPlace,
              version.epoch == drawnVersion.epoch, version.renderWindow == drawnVersion.renderWindow,
              version.textSize == drawnVersion.textSize, version.approvals == drawnVersion.approvals,
              let index = rows.indices.last(where: { rows[$0] != drawnRows[$0] }),
              rows[index].id == drawnRows[index].id, rows[..<index] == drawnRows[..<index] else { return false }
        return collectionController.grow(
            rows[index], version: version, topInset: transcriptTopInset, bottomInset: transcriptBottomInset,
            scrollToNewestRequest: scrollToNewestRequest)
    }

    /// Prepares the rows that take time to measure, and answers whether the
    /// drawing has to wait for them.
    private func prepares(_ rows: [AlfonChatEntry], version: ChatDrawVersion, tail: ChatTailChange?) -> Bool {
        guard !isPreparingRows else {
            // The rows are looked at again when the preparation is done.
            return true
        }
        let width = collectionView.bounds.width
        if paintsFirstPageGradually, !hasFirstPaint, !hasMeasuredFirstPage, !rows.isEmpty {
            hasMeasuredFirstPage = true
            prepare { await $0.prepareHeightsGradually(for: rows, width: width) }
            return true
        }
        let details = showsToolDetails ? toolContextDetails : nil
        let appended = collectionController.appendedEntries(rows, version: version, tail: tail, width: width, toolDetails: details)
        let prepended = appended != nil ? nil
            : collectionController.prependedEntries(rows, version: version, width: width, toolDetails: details)
        let new = appended ?? prepended ?? rows
        if collectionController.needsRichRows(new, width: width) {
            prepare { _ = await $0.prepareRichRows(new, width: width) }
            return true
        }
        if collectionController.needsToolRowPreparation(
            new, width: width, version: appended == nil && prepended == nil ? version : nil, endsAtNewest: prepended == nil) {
            prepare { await $0.prepareToolRows(new, width: width) }
            return true
        }
        // The last one, because the words then stand in their view already.
        if let growing = new.last(where: { if case .display = $0 { true } else { false } }),
           case .display(_, let display) = growing, !collectionController.readies(growing, width: width) {
            prepare { await $0.richStream.prepare(display, width: width) }
            return true
        }
        return false
    }

    private func prepare(_ work: @escaping @MainActor (TranscriptCollectionController) async -> Void) {
        isPreparingRows = true
        Task { [weak self, collectionController] in
            if let collectionController { await work(collectionController) }
            guard let self else { return }
            self.isPreparingRows = false
            self.refreshScreen()
        }
    }

    /// Re-prepares the rich rows after a width change, then refreshes so
    /// the snapshot measures them at the new width.
    func reprepareRichRows(width: CGFloat) {
        richPrepGeneration += 1
        let generation = richPrepGeneration
        Task { [weak self] in
            guard let self else { return }
            let richChanged = await self.collectionController.prepareRichRows(width: width)
            let toolChanged = await self.collectionController.prepareToolRowsAfterWidthChange(width: width)
            guard richChanged || toolChanged, generation == self.richPrepGeneration else { return }
            self.refreshScreen()
        }
    }

    private func showNoRows() {
        hideUnreadableBanner()
        collectionView.isHidden = true
        toolContextDetails.suspendViewport()
        configureEmptyTranscript()
        updateEmptyStateClearance()
        emptyStateView.isHidden = false
        drawnRows = []
        drawnStart = 0
    }

    func configureEmptyTranscript() {
        let state = readState
        let hasKeptMessages = !list.drawing.entries.isEmpty
        // A start reason can explain an empty chat, but not replace held messages or work hidden by the chat level.
        if let words = chatStartWords, !hasKeptMessages, !readsHaveMoved, chatNotReadable || state != .opening {
            emptyStateView.showChatStart(words)
        } else if chatNotReadable {
            emptyStateView.showMessageOnly(ChatLoadProblem.chatNotReadable.sentence(computerName: nil),
                                           reason: routeLifetime?.readPresentation.refusal?.trouble(on: computerName))
        } else {
            // At a level without work the computer sends none. That there is some
            // shows only in the chat having had a run.
            let holdsWork = hasKeptMessages
                || (levelWiring.values?.showsNoWork == true && list.drawing.state?.lastRun != nil)
            emptyStateView.configure(state: state, agentLabel: agentLabel, hidesHeldTurns: holdsWork && state == .empty,
                                     reason: readReason)
        }
    }

    private func showBannerIfNeeded() {
        // Rows that this device holds stand also when the chat can't be read.
        // Without a word about it they'd read as a Fonso that never replied.
        if !readsHaveMoved, routeIsRetrying {
            guard lookupLasts.isVisible else { return hideUnreadableBanner() }
            showUnreadableBanner(SessionRoutePending().localizedDescription)
        } else if !readsHaveMoved, routeIsUnavailable {
            showUnreadableBanner(Self.unavailableChatBody)
        } else if let problem = readProblem {
            let showsKeptCopy = !list.hasAnswered && !readsHaveMoved && !list.drawing.entries.isEmpty
            showUnreadableBanner(showsKeptCopy ? Self.keptCopyNotice : lineAboveMessages ?? problem)
        } else {
            hideUnreadableBanner()
        }
    }

    static let keptCopyNotice = String(localized: .Projects.chatKeptCopy)

    func renderChatNotReadable() {
        updateSummarizerVisibility(forceClosed: true)
        hideUnreadableBanner()
        collectionView.isHidden = true
        drawnRows = []
        drawnStart = 0
        drawnVersion.number += 1
        collectionController.update(entries: [], version: drawnVersion,
                                    topInset: 0, bottomInset: transcriptBottomInset,
                                    scrollToNewestRequest: scrollToNewestRequest)
        configureEmptyTranscript()
        emptyStateView.isHidden = false
        updateEmptyStateClearance()
        updateComposer()
        updateEdgeScrimTop()
    }

    /// Starts the row-scoped fetch without changing the descriptor's fallback.
    /// A terminal reply is folded through the ordinary screen update, which makes
    /// the stable row compare as changed and sends it through height invalidation.
    func requestThumbnail(_ reference: TranscriptAttachmentThumbnailReference) {
        let cache = thumbnailCache
        let client = client
        let session = session
        let harness = self.harness
        Task { [weak self] in
            let stored = await cache.fetch(
                reference, harness: harness, session: session, client: client)
            guard stored else { return }
            self?.refreshScreen()
        }
    }

    /// The long edge of a thumbnail made from the phone's own copy of a photo.
    /// Kept previews use the same 512-pixel bound as served thumbnails.
    static let keptThumbnailPixelSize = 512

    private func showUnreadableBanner(_ message: String) {
        // Every redraw shows the banner again while the problem lasts. Building
        // its words and measuring them each time added to every new message.
        let width = view.bounds.width
        let textSize = traitCollection.preferredContentSizeCategory
        unreadableBanner.isHidden = false
        if let shown = unreadableBanner.shown, shown.message == message, shown.width == width,
           shown.textSize == textSize { return }
        unreadableBanner.render(message: message)
        unreadableBanner.shown = (message, width, textSize)
        unreadableHeight = TranscriptUnreadableBannerView.height(for: message, width: width)
        placeModelFallback()
    }

    private func hideUnreadableBanner() {
        guard let banner = madeUnreadableBanner, unreadableHeight > 0 || !banner.isHidden else { return }
        banner.isHidden = true
        banner.shown = nil
        unreadableHeight = 0
        placeModelFallback()
    }
}
