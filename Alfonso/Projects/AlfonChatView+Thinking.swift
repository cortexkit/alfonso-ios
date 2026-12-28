import PhotosUI
import SubcChatAskSupport
import UIKit
import UniformTypeIdentifiers

extension AlfonChatViewController {
    func refreshThinkingConnection() async {
        guard !chatNotReadable else { return }
        let kind = await ThinkingConnection.kind(of: client)
        guard routeIsActive, !Task.isCancelled else { return }
        thinkingConnection = kind ?? "unknown"
    }

    func updateThinkingVisibility() {
        let waiting = waitingEntries.filter { $0.value.state == .waiting }
        let queuedIDs = Set(waiting.keys).union(sentMessages.filter {
            waiting[$0.clientMessageID ?? $0.id] != nil
        }.map(\.id))
        let visible = thinkingPageVisible && isInView && isForeground() && routeIsActive
        if !visible { composerContainer.receiveThinking(.visibility(false)) }
        // The computer can take a message and give it back without a reply, such as when its account is at the limit. Then the Fonso
        // has nothing to think about.
        if let wait = thinkingTracker.wait, let record = sentMessages.first(where: { $0.id == wait.id }),
           let entry = waitingEntries[record.clientMessageID ?? record.id], [.refused, .unknown].contains(entry.state) {
            thinkingTracker.fail(id: wait.id)
        }
        thinkingTracker.reconcile(queuedIDs: queuedIDs, agentIsWorking: isWorking)
        if visible {
            if composerContainer.thinkingMotion.state.phase == .idle, let wait = thinkingTracker.wait {
                composerContainer.receiveThinking(.resume(id: wait.id, acceptedAt: wait.acceptedAt))
            }
            composerContainer.receiveThinking(.visibility(true))
        }
    }

    /// Folds the cloud once the chat has something to show of the reply it
    /// waits for, or once the run has ended without anything. The reply's rows
    /// come when the cloud is gone (`rowsUnderTheCloud`), and its room stays
    /// for them until then (`takeRoomOfTheCloud`).
    func foldCloudForReply() {
        updateThinkingVisibility()
        guard let wait = thinkingTracker.replyWait else { return }
        if isWorking { thinkingBusyWaitID = wait.id }
        guard firstRowOfReply(to: wait.id, in: list.drawing.rows) != nil || runEndedWithoutAWord(to: wait) else { return }
        messageBehindCloud = wait.id
        thinkingTracker.firstWords(id: wait.id)
    }

    /// Whether the cloud still folds in front of a reply.
    var cloudHidesReply: Bool {
        guard messageBehindCloud != nil else { return false }
        let state = composerContainer.thinkingMotion.state
        return state.presentation == .fold && !state.reducesMotion
    }

    /// The rows without those of the reply that the cloud still folds for. The
    /// working line speaks again together with the reply.
    func rowsUnderTheCloud(_ rows: [AlfonChatEntry]) -> [AlfonChatEntry] {
        guard cloudHidesReply, let message = messageBehindCloud else { return rows }
        let first = firstRowOfReply(to: message, in: rows) ?? rows.endIndex
        return rows.enumerated().compactMap { index, row in
            switch row {
            case .fold(var line) where line.style == .now:
                line.title = ""
                return .fold(line)
            case .sent, .heldSend:
                return row
            case .turn(let turn) where turn.isOwnMessage:
                return row
            default:
                return index < first ? row : nil
            }
        }
    }

    /// The cloud's room, which this drawing hands to the reply, or zero.
    func takeRoomOfTheCloud(for rows: [AlfonChatEntry]) -> CGFloat {
        guard messageBehindCloud != nil, !cloudHidesReply else { return 0 }
        messageBehindCloud = nil
        // The next message was sent meanwhile, and its cloud has the room now.
        guard thinkingTracker.wait == nil else { return 0 }
        guard rows.count > drawnRows.count else {
            // Nothing came that could fill it.
            animateThinkingRoom(to: 0, animated: true)
            return 0
        }
        defer { thinkingClearance = 0 }
        return thinkingClearance
    }

    /// The first row that shows something the Fonso wrote or did below the
    /// message `id`. What reached the Fonso meanwhile isn't its reply.
    private func firstRowOfReply(to id: String, in rows: [AlfonChatEntry]) -> Int? {
        guard let sent = rows.lastIndex(where: { $0.id == AlfonChatEntry.sentID(id) }) else { return nil }
        return rows[(sent + 1)...].firstIndex { row in
            switch row {
            case .turn(let turn): turn.role == "assistant"
            case .message, .ask, .display: true
            case .fold(let line):
                switch line.style {
                case .call, .ask, .reasoning, .commentary: true
                // A stretch can be nothing but arrivals.
                case .stretch: hasEntryOfReply(to: id)
                case .arrival, .caption, .now, .ride, .boxTop, .boxEnd: false
                }
            case .sent, .heldSend, .loadingOlder, .runOutcome, .modelNow: false
            }
        }
    }

    private func hasEntryOfReply(to id: String) -> Bool {
        let entries = list.drawing.entries
        guard let sent = entries.lastIndex(where: { $0.id == AlfonChatEntry.sentID(id) }) else { return false }
        return entries[(sent + 1)...].contains { $0.kind.isOfAReply }
    }

    /// The run is over and the chat's level shows nothing of it. An idle Fonso
    /// alone proves nothing: it can be idle before it has taken the message.
    private func runEndedWithoutAWord(to wait: ThinkingSendTracker.Wait) -> Bool {
        // Words that come with the run's end are shown a moment later.
        guard wait.acceptedAt != nil, let state = seenState, state.activity == .idle, !list.drawing.hasMoreToShow
        else { return false }
        if thinkingBusyWaitID == wait.id || hasEntryOfReply(to: wait.id) { return true }
        // A run can fail before anybody has seen it work.
        guard let before = thinkingRunAtSend, before.message == wait.id else { return false }
        return state.lastRun?.runID != before.run
    }

    /// Changing room follows the reader's newest latch, never its accidental
    /// position after an inset change. Programmatic slides cannot summon Jump.
    ///
    /// The list moves to its new place at once and only its drawing slides
    /// there (`TranscriptCollectionView.slideDrawing`). A slide of the scroll position
    /// itself would be cut short by the next redraw that pins the newest
    /// message, such as the stored copy of the sent message landing a moment
    /// later, and the conversation would leap the rest of the way.
    func animateThinkingRoom(to room: CGFloat, animated: Bool) {
        guard room != thinkingClearance, let list = collectionView else { return }
        thinkingClearance = room
        thinkingSlideGeneration += 1
        let generation = thinkingSlideGeneration
        let followsNewest = list.sticksToBottom
        let before = list.contentOffset.y
        thinkingSliding = true
        if room > 0 {
            // A new wait starts with its own room; whatever the last reply
            // left unfilled of the previous one goes with it.
            (list.collectionViewLayout as? TranscriptExactFlowLayout)?.replyFloorHeight = 0
        }
        UIView.performWithoutAnimation {
            list.contentInset.bottom = self.transcriptBottomInset + TranscriptCollectionMetrics.edgePadding
            list.verticalScrollIndicatorInsets.bottom = list.contentInset.bottom
            if followsNewest { list.positionAtNewest() }
        }
        let duration = room > 0 ? 0.32 : 0.28
        if animated {
            list.slideDrawing(by: list.contentOffset.y - before, duration: duration)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + (animated ? duration : 0)) { [weak self] in
            guard let self, self.thinkingSlideGeneration == generation else { return }
            self.thinkingSliding = false
        }
    }
}
