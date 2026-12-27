import PhotosUI
import SubcChatAskSupport
import UIKit
import UniformTypeIdentifiers

extension AlfonChatViewController {
    func buildTranscript() {
        let layout = TranscriptExactFlowLayout()
        layout.scrollDirection = .vertical
        layout.minimumLineSpacing = 0
        layout.minimumInteritemSpacing = 0
        layout.sectionInset = .zero
        // No estimated size exists in this layout. Every item receives the height
        // its renderer computed synchronously before the snapshot is applied.
        layout.estimatedItemSize = .zero

        let collectionView = TranscriptCollectionView(
            frame: .zero, collectionViewLayout: layout)
        // Opaque rather than clear, because the message bar above it is glass and
        // glass shows what is behind it. A transparent list leaves the bar
        // refracting whatever lies further back — the window's own fill — which
        // reads as a grey slab under the composer instead of the page it sits on.
        collectionView.backgroundColor = AgentPagePalette.UIColors.paper
        // The empty state owns the transcript area until a snapshot can draw it.
        collectionView.isHidden = true
        collectionView.alwaysBounceVertical = true
        // A drag takes the keyboard down with the finger, and the bar with it:
        // the bar stands on the keyboard layout guide, whose dismiss padding
        // starts the dismissal at the bar's top edge (`ComposerPagePlacement`).
        collectionView.keyboardDismissMode = .interactive
        collectionView.contentInsetAdjustmentBehavior = .never
        collectionView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(collectionView)
        NSLayoutConstraint.activate([
            collectionView.topAnchor.constraint(equalTo: view.topAnchor),
            collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            collectionView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])

        let controller = TranscriptCollectionController()
        collectionView.delegate = controller
        controller.install(on: collectionView)
        controller.onToolDetailsViewport = { [weak self] page, messageIDs in
            self?.readVisibleToolDetails(page: page, messageIDs: messageIDs)
        }
        // The hint sits over the conversation's top edge, below whatever the
        // page keeps above it, and comes in only during a long pull.
        controller.timeReveal.makeHint = { [weak self] in
            let detailsHint = TranscriptDetailsHint()
            guard let self, let collectionView = self.collectionView else { return detailsHint }
            detailsHint.translatesAutoresizingMaskIntoConstraints = false
            view.insertSubview(detailsHint, aboveSubview: collectionView)
            let top = detailsHint.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: bannerHeight + 12)
            detailsHintTop = top
            NSLayoutConstraint.activate([
                detailsHint.centerXAnchor.constraint(equalTo: view.centerXAnchor),
                top,
            ])
            return detailsHint
        }
        controller.timeReveal.openDetails = openAgentDetails
        collectionView.prepareHeightsForWidth = { [weak controller, weak self] width in
            controller?.prepareHeights(for: width)
            // A new width re-prepares the rich rows measured for the old
            // one; until it lands, they keep their last committed heights.
            self?.reprepareRichRows(width: width)
        }
        collectionView.onRestedAtNewest = { [weak self] in
            self?.trimWindowAtNewest()
        }
        controller.onApproachOlder = { [weak self] in
            self?.warmRowsAboveWindow()
        }
        controller.onAtNewestChanged = { [weak self] atNewest in
            self?.setAwayFromNewest(!atNewest)
        }
        controller.onLoadOlder = { [weak self] in
            guard let self else { return }
            // The list asks the computer for older messages by itself, while
            // held rows still remain above the reader.
            let grown = renderWindow.grown(in: list.drawing.rows, olderMayArrive: list.drawing.missesAbove)
            guard grown.window != renderWindow else { return }
            renderWindow = grown.window
            self.refreshScreen()
            self.warmRowsAboveWindow()
        }
        controller.onSightChanged = { [weak self] in self?.tellListWhatIsInSight() }
        controller.removalTitle = { [weak self] record in
            guard let self else { return nil }
            if canTakeBack(record) { return isReadOnly ? nil : String(localized: .Projects.chatDelete) }
            // A message the computer has is a part of the chat.
            return listedSends.contains(record.clientMessageID ?? record.id) ? nil : String(localized: .Projects.chatRemoveHere)
        }
        controller.waitingActions = { [weak self] in self?.waitingActions(for: $0) }
        controller.onQuoteMessage = { [weak self] in self?.linkScope.quoteSelection?($0) }
        controller.onRemoveMessage = { [weak self] record in
            Task { await self?.deleteUnsent(record) }
        }
        controller.onSelectCall = { [weak self] call in
            self?.selectToolCall(call)
        }
        controller.onSelectSystemPrompt = { [weak self] message in
            self?.presentSystemPrompt(message)
        }
        controller.onSelectVoiceCall = { [weak self] in self?.openVoiceCall($0) }
        controller.onSelectImage = { [weak self] selection in
            self?.presentImageViewer(selection)
        }
        controller.onMessagesSeen = { SeenInApp.shared.note(messages: $0) }
        controller.onSelectSendProblem = { [weak self] record, mark in
            self?.presentSendProblem(for: record, from: mark)
        }
        controller.onRequestThumbnail = { [weak self] reference in
            self?.requestThumbnail(reference)
        }
        controller.linkScope = linkScope
        self.collectionView = collectionView
        self.collectionController = controller
        installTranscriptToolDisplay()
    }

    func installTranscriptToolDisplay() {
        linkScope.transcriptToolDisplay = toolDisplay
        collectionController.installToolDisplay(toolDisplay) { [weak self] in
            // A maker's word for its calls can change a line of the chat.
            self?.list.settingsChanged()
            self?.refreshScreen()
        }
    }

    /// A reader who scrolled up through older messages and came back leaves
    /// every row they passed drawn, and each later change to the list (a new
    /// message, a call, a step of live words) walks all of them. Once the list
    /// rests at the newest, the window starts again from the newest rows, as it
    /// does when the reader picks another chat detail level. Not during a send's
    /// flight, which moves the landed row, nor while a jump to a quoted row
    /// needs the rows it widened.
    func trimWindowAtNewest() {
        guard let list = collectionView, list.sticksToBottom, list.isAtNewest, sendMorphFlight == nil,
              collectionController.pendingQuotedEntry == nil else { return }
        let folded = self.list.drawing.rows
        guard folded.count - renderWindow.startIndex(in: folded) > TranscriptRenderWindow.followingCount else { return }
        let trimmed = renderWindow.resolved(for: folded, followingNewest: true)
        guard trimmed != renderWindow else { return }
        renderWindow = trimmed
        refreshScreen()
    }

    /// Starts measuring the block of held rows the window's next growth will
    /// draw, once per window, so the growth itself only inserts them.
    func warmRowsAboveWindow() {
        guard warmedAboveWindow != renderWindow, let width = collectionView?.bounds.width, width > 0 else { return }
        warmedAboveWindow = renderWindow
        let folded = list.drawing.rows
        let start = renderWindow.startIndex(in: folded)
        guard start > 0 else { return }
        let block = Array(folded[max(0, start - TranscriptRenderWindow.growthCount)..<start])
        collectionController.warmHeights(ahead: block, width: width)
    }

    func buildEmptyState() {
        emptyStateView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(emptyStateView)
        let bottom = emptyStateView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        emptyStateBottomConstraint = bottom
        NSLayoutConstraint.activate([
            emptyStateView.topAnchor.constraint(equalTo: view.topAnchor),
            emptyStateView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            emptyStateView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            bottom,
        ])
        emptyStateView.configure(state: .opening, agentLabel: agentLabel)
    }

    /// Keeps the empty state's centre inside the part of the screen the reader
    /// can see. It occupies the conversation's place, so it takes the
    /// conversation's clearance: the composer, and the keyboard when one is
    /// up. Centred in the full view instead, its spinner sat under the keyboard
    /// while the first page loaded — the one moment the reader is looking for
    /// it.
    func updateEmptyStateClearance() {
        let clearance = transcriptBottomInset
        guard emptyStateBottomConstraint?.constant != -clearance else { return }
        emptyStateBottomConstraint?.constant = -clearance
    }

    func installBanner(_ banner: TranscriptUnreadableBannerView) {
        banner.translatesAutoresizingMaskIntoConstraints = false
        banner.isHidden = true
        // Under the edge fade and the message bar, as when it was built with
        // the screen.
        if edgeScrim.superview === view {
            view.insertSubview(banner, belowSubview: edgeScrim)
        } else {
            view.addSubview(banner)
        }
        NSLayoutConstraint.activate([
            banner.topAnchor.constraint(equalTo: view.topAnchor),
            banner.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            banner.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
    }

    func configureJumpBand() {
        jumpButton.translatesAutoresizingMaskIntoConstraints = false
        jumpButton.addTarget(self, action: #selector(jumpTapped), for: .touchUpInside)
        jumpBand.control = jumpButton
        jumpBand.addSubview(jumpButton)
        NSLayoutConstraint.activate([
            jumpBand.heightAnchor.constraint(
                equalToConstant: ComposerMetrics.jumpControlBandHeight),
            jumpButton.centerXAnchor.constraint(equalTo: jumpBand.centerXAnchor),
            jumpButton.centerYAnchor.constraint(equalTo: jumpBand.centerYAnchor),
            jumpButton.widthAnchor.constraint(equalToConstant: ComposerControlStyle.jumpButtonDiameter),
            jumpButton.heightAnchor.constraint(equalToConstant: ComposerControlStyle.jumpButtonDiameter),
        ])
    }
}

extension AlfonChatViewController {
    /// The fade that carries the conversation into the screen's bottom edge.
    ///
    /// Added before the message bar so the bar draws over it, and after the
    /// conversation so it draws over that: it belongs between the two. Its top
    /// is tied to the bar once the bar exists (`buildComposerOverlay`).
    func buildEdgeScrim() {
        edgeScrim.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(edgeScrim)
        NSLayoutConstraint.activate([
            edgeScrim.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            edgeScrim.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            edgeScrim.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
    }

    /// Runs the fade from the uppermost painted composer surface to the
    /// screen's bottom.
    ///
    /// With no banner that surface is the capsule's top, so lines passing beside
    /// the capsule have begun to recede before reaching the bar. A visible banner
    /// moves both the fade and transcript clearance to the banner's top, keeping
    /// their geometry identical.
    func updateEdgeScrimTop() {
        guard let toCapsule = edgeScrimToCapsule, let toBanner = edgeScrimToBanner else { return }
        let bannerShown = !composerBanner.isHidden
        // The one going off is let go first, so the two never hold the
        // fade's top in two places at once.
        if bannerShown {
            toCapsule.isActive = false
            toBanner.isActive = true
        } else {
            toBanner.isActive = false
            toCapsule.isActive = true
        }
    }
}

extension AlfonChatViewController {
    private func setAwayFromNewest(_ away: Bool) {
        if thinkingSliding, !collectionView.isTracking, !collectionView.isDecelerating { return }
        guard away != isAwayFromNewest else { return }
        isAwayFromNewest = away
        showJumpButton(away, at: .scroll)
        // The cloud and its words would float over the messages the reader
        // scrolled to; the jump control says more is below instead.
        composerContainer.receiveThinking(.away(away))
    }

    enum JumpButtonChange { case scroll, flightChanged }

    /// A send's flight holds the bar's glass tall over the chat while its
    /// words and photos fly up, but the arrow's band sits on the bar's
    /// one-line top, inside that glass, and the landing ends at the newest
    /// message anyway. So the arrow goes at once when a flight starts, with
    /// no fade, and comes back after it only if the reader is still away.
    func showJumpButton(_ away: Bool, at change: JumpButtonChange) {
        guard sendMorphFlight == nil else {
            jumpButton.layer.removeAllAnimations()
            jumpButton.alpha = 0
            jumpButton.transform = CGAffineTransform(scaleX: 0.5, y: 0.5)
            jumpButton.isHidden = true
            jumpButton.isUserInteractionEnabled = false
            return
        }
        if change == .flightChanged, !away { return }
        ComposerControlStyle.setJumpButton(jumpButton, shown: away)
    }

    // MARK: Actions

    @objc func jumpTapped() {
        returnToEnd()
        scrollToNewestRequest &+= 1
        collectionController.requestScrollToNewest()
    }
}
