import SignedKit
import UIKit

/// How the rows are drawn, apart from what the chat holds.
struct ChatRowLook {
    /// Rises with every choice of the person's, so that the rows made with it
    /// are known when they come.
    var number = 0
    var level: String?
    var values: ChatLevelsTable.Values?
    /// The stretches of work the person opened or shut.
    var chosen: [String: Bool] = [:]
    /// The next drawing keeps the first row in sight where it is. Somebody who
    /// follows the newest stays there instead, unless `anchorsAtNewest`.
    var keepsPlace = false
    /// The person opened or shut a stretch: the row they touched stays under
    /// their finger also at the chat's end.
    var anchorsAtNewest = false
}

/// Names what the collection was given, so that nothing is laid out twice.
struct ChatDrawVersion: Equatable, Sendable {
    /// Rises with every change of the rows, except when older ones only come
    /// above them: then `renderWindow` alone is different.
    var number = 0
    /// Rises when all rows were made anew.
    var epoch = 0
    var renderWindow = TranscriptRenderWindow()
    var textSize: String?
    var approvals: ChatApprovalSection?
}

/// What changed at the end of the rows since the version `predecessor`.
struct ChatTailChange: Sendable {
    struct Row: Sendable {
        let index: Int
        let id: String
    }

    let predecessor: Int
    /// How many rows there were.
    let firstChanged: Int
    var removed: [Row] = []
}

/// What stands in place of a chat without rows.
enum ChatReadState: Equatable {
    /// The computer hasn't answered yet.
    case opening
    /// There is nothing in it yet, at least at this level.
    case empty
    case failed(String)
}

extension AlfonChatViewController {
    // MARK: Following the chat

    func openList() {
        list.settings = { [weak self] in self?.listSettings ?? .init() }
        list.isBusy = { [weak self] in self?.isPreparingRows ?? true }
        list.isPaused = { [weak self] in self.map { $0.redrawWaitsForScroll || $0.cloudHidesReply } ?? true }
        list.onDrawing = { [weak self] in self?.listChanged() }
        list.open()
        followList()
    }

    /// Whether the person can see the chat now, or will as soon as it slides in.
    private var isMounted: Bool { isViewLoaded && (view.window != nil || chatIsAppearing) && isForeground() }

    /// Watches the chat while its page stands on the screen. A chat that was
    /// left keeps its watch for a minute: people swipe to the board and back.
    func followList() {
        let mayRead = routeIsActive && sessionRoute != nil && !chatNotReadable && !readsHaveMoved
        guard mayRead else {
            list.watches(false)
            return
        }
        if isMounted {
            leavingList?.cancel()
            leavingList = nil
            tellListWhatIsInSight()
            list.watches(true)
            list.settingsChanged()
        } else if leavingList == nil {
            list.leaves()
            list.settingsChanged()
            leavingList = Task { [weak self] in
                try? await Task.sleep(for: .seconds(60))
                guard !Task.isCancelled, let self, !self.isMounted else { return }
                self.list.watches(false)
            }
        }
    }

    /// Tells the list which entries are in sight, so that what comes next
    /// above and below them is there in time.
    func tellListWhatIsInSight() {
        guard isMounted else { return }
        // A jump that hasn't arrived stands where it leads. What it passes on
        // its way isn't worth reading.
        if isGoing || collectionController?.pendingQuotedEntry != nil {
            if let standsAt { list.shows(listView, between: .init(first: standsAt, last: standsAt)) }
            return
        }
        let inSight = entriesInSight()
        // The list lets go of what is far from the screen, which can be what
        // lay between here and the chat's end.
        if let inSight, !standsAtEnd { standsAt = inSight.first } else if collectionView?.sticksToBottom == true { standsAt = nil }
        list.shows(listView, atEnd: standsAtEnd, between: inSight)
    }

    /// How much of the chat the computer has to send. Without the table of
    /// levels only messages are drawn.
    private var listView: ChatListFollower.View { levelWiring.values.map { $0.showsNoWork ? .simple : .full } ?? .simple }

    /// Whether the screen goes along with what comes at the chat's end. The
    /// end of a part further up isn't the chat's.
    private var standsAtEnd: Bool {
        collectionView?.sticksToBottom == true && !(standsAt != nil && list.drawing.missesBelow)
    }

    /// The first and the last entry in sight, or nil while no row is laid out.
    /// A fold stands for all entries under it: the oldest at the top, the
    /// newest at the bottom.
    private func entriesInSight() -> ChatListFollower.ClosedNames? {
        guard collectionView != nil, let sight = collectionController?.rowsInSight(), sight.upperBound < drawnRows.count
        else { return nil }
        let entries = list.drawing.entries
        if entryPlaces.number != list.drawing.entriesNumber {
            entryPlaces = (list.drawing.entriesNumber, Dictionary(entries.indices.map { (entries[$0].id, $0) }, uniquingKeysWith: { $1 }))
        }
        var first: Int?
        for row in drawnRows[...sight.lowerBound].reversed() {
            guard let place = entryPlaces.places[row.id] else { continue }
            first = row.id == drawnRows[sight.lowerBound].id ? place : place + 1
            break
        }
        var last: Int?
        for row in drawnRows[sight.upperBound...] {
            guard let place = entryPlaces.places[row.id] else { continue }
            last = row.id == drawnRows[sight.upperBound].id ? place : place - 1
            break
        }
        let from = first ?? 0, to = last ?? entries.count - 1
        guard entries.indices.contains(from), entries.indices.contains(to), from <= to else { return nil }
        return .init(first: entries[from].name, last: entries[to].name)
    }

    /// The app came back, or the way to the computer changed.
    func reopenList() {
        guard routeIsActive, sessionRoute != nil, !chatNotReadable, !readsHaveMoved else { return }
        if !list.drawing.entries.isEmpty { freshnessOverrun.begin() }
        list.connectionMayBeBack()
        followList()
    }

    private var listSettings: ChatListDrawer.Settings {
        .init(values: look.values, chosen: look.chosen, summaries: toolDisplay.callSummaries,
              agentName: agentLabel, agentID: levelWiring.agentID,
              agentNames: AgentCreatureDirectory.shared.namesByAgentID,
              waitsForFirstWords: thinkingTracker.wait != nil, standsAt: standsAt,
              isWatched: isMounted && isInView && pacesWords && !UIAccessibility.isReduceMotionEnabled,
              look: look.number)
    }

    /// The list has something new: rows, words, its state or what is wrong.
    private func listChanged() {
        let drawing = list.drawing, isFirst = !savedCopyRead
        savedCopyRead = true
        rowsChangedFrom = min(rowsChangedFrom, drawing.changedFrom)
        toolDisplay.notices.receive(drawing.notices, number: drawing.calls)
        // Before the calls, which look at whose record is new.
        if !drawing.records.isEmpty { toolDisplay.receive(records: drawing.records) }
        if drawing.calls != seenCalls {
            seenCalls = drawing.calls
            toolDisplay.updateShownCalls(drawing.entries.flatMap(\.message.toolCalls))
        }
        if drawing.openings != seenOpenings {
            seenOpenings = drawing.openings
            freshnessOverrun.finish()
            // The maker of a tool may have changed how its calls are drawn.
            toolDisplay.refreshForFreshDraw()
        } else if readProblem != nil {
            // The banner says it now.
            freshnessOverrun.finish()
        } else if isFirst, !list.hasAnswered, !drawing.entries.isEmpty {
            freshnessOverrun.begin()
        }
        if drawing.state != seenState {
            let wasAway = seenState?.trouble != nil, isAway = drawing.state?.trouble != nil
            if isAway != wasAway { isAway ? troubleLasts.begin() : troubleLasts.finish() }
            seenState = drawing.state
            stateChanged()
        }
        // `SessionRouteClient` finds out that a chat moved or may not be read,
        // and tells the screen by itself.
        guard !chatNotReadable, !readsHaveMoved else { return }
        // Most drawings only bring the next word into sight.
        let isNews = listTold != (drawing.entriesNumber, drawing.openings)
        listTold = (drawing.entriesNumber, drawing.openings)
        own.list(.init(entries: isNews || isFirst ? drawing.entries : nil, end: drawing.end, givesBack: drawing.state?.givesBackWaiting == true,
                       retryModel: drawing.trouble == nil ? drawing.state?.retryModel : nil,
                       isSure: list.hasAnswered, opening: drawing.openings))
        refreshScreen()
        guard isNews else { return }
        toolCallTranscriptChanged()
        commandPalette.conversationChanged()
        tellListWhatIsInSight()
    }

    private func stateChanged() {
        guard let state = seenState else { return }
        creaturePanelModel?.take(state)
        if let fonso = own.fonso, let model = state.nextSendModel { own.outbox.answers(fonso, with: model) }
        if let limits = state.attachments { own.takes(.init(limits)) }
        if let lifetime = routeLifetime, lifetime.permitsReads { lifetime.readPresentation.acceptHead(state.fallback) }
        if !isReadOnly { sessionStop.observe(state.lastRun) }
    }

    // MARK: The look

    /// Takes the chat's level, now and whenever it changes.
    func observeChatLevel() {
        let (level, values) = withObservationTracking {
            (levelWiring.level, levelWiring.values)
        } onChange: { [weak self] in
            Task { @MainActor in self?.observeChatLevel() }
        }
        // The profile can come, or the chat can get its Fonso, while the person already looks at it.
        if isInFront { levelWiring.keepLevel() }
        if values?.tokens != true && values?.seal != true { toolContextDetails.cancel() }
        guard look.level != level || look.values != values else { return }
        look.level = level
        look.values = values
        changeLook()
        tellListWhatIsInSight()
    }

    /// Opens or shuts a stretch of work or a long thought.
    func toggleChatStretch(_ id: String, open: Bool) {
        look.chosen[id] = open
        look.anchorsAtNewest = true
        changeLook()
    }

    private func changeLook() {
        look.number += 1
        look.keepsPlace = true
        list.settingsChanged()
    }

    // MARK: Going somewhere

    /// Brings the entry that `target` names onto the screen, or answers that
    /// the chat doesn't have it.
    @discardableResult
    func goTo(_ target: ChatListFollower.Target) async -> Bool {
        ways += 1
        isGoing = false
        let way = ways
        guard case .here(let name) = await list.find(target), way == ways, !Task.isCancelled else { return false }
        let before = standsAt
        standsAt = name
        isGoing = true
        defer { if way == ways { isGoing = false } }
        list.settingsChanged()
        // The rows around it come with the next drawing.
        for _ in 0..<100 where way == ways && !Task.isCancelled && row(showing: name) == nil {
            try? await Task.sleep(for: .milliseconds(20))
        }
        guard way == ways else { return false }
        guard !Task.isCancelled, let index = row(showing: name) else {
            standsAt = before
            list.settingsChanged()
            return false
        }
        if !collectionController.jump(to: list.drawing.rows[index].id) {
            renderWindow = renderWindow.including(index, in: list.drawing.rows)
            refreshScreen()
        }
        return true
    }

    /// The row that shows an entry. A message often begins with a thought or a
    /// call that the level leaves out or folds into the work above it: then
    /// it's the next one of the message that has a row, or else the nearest
    /// one above.
    private func row(showing name: String) -> Int? {
        let entries = list.drawing.entries, rows = list.drawing.rows
        guard let place = entries.firstIndex(where: { $0.name == name }) else { return nil }
        let indices = Dictionary(rows.indices.map { (rows[$0].id, $0) }, uniquingKeysWith: { first, _ in first })
        let message = entries[place].message.messageID
        let own = entries[place...].prefix { $0.message.messageID == message }
        return own.lazy.compactMap { indices[$0.id] }.first
            ?? entries[..<place].reversed().lazy.compactMap { indices[$0.id] }.first
    }

    /// The chat's end is where the person wants to be now.
    func returnToEnd() {
        ways += 1
        isGoing = false
        collectionController?.endJump()
        guard standsAt != nil else { return }
        standsAt = nil
        guard list.drawing.missesBelow else { return }
        // The end isn't connected with what is drawn, so all rows are others.
        renderWindow = TranscriptRenderWindow()
        collectionView?.goesOnBelow = false
        collectionView?.sticksToBottom = true
        list.settingsChanged()
        tellListWhatIsInSight()
    }

    // MARK: The rows

    /// The rows of the list with what only this phone knows: the person's own
    /// pictures and the messages the computer doesn't have yet.
    func rowsToDraw() -> (rows: [AlfonChatEntry], version: ChatDrawVersion, tail: ChatTailChange?) {
        let folded = list.drawing.rows
        let look = drawnLook
        // All rows are laid out anew, so the ones far above can go. A level
        // whose rows the computer still has to send comes in several steps.
        let followsNewest = (look.keepsPlace || rowsChangedFrom <= drawnStart) && !look.anchorsAtNewest
            && (collectionView.map { $0.sticksToBottom && $0.isAtNewest } ?? true)
            && collectionController.pendingQuotedEntry == nil
        var version = drawnVersion
        let start: Int
        if !look.keepsPlace, renderWindow == drawnVersion.renderWindow, rowsChangedFrom > drawnStart,
           folded.count - drawnStart >= TranscriptRenderWindow.initialCount || renderWindow.drawsEverything,
           renderWindow.startsAt(drawnStart, in: folded) {
            start = drawnStart
        } else {
            renderWindow = renderWindow.resolved(for: folded, followingNewest: followsNewest)
            start = renderWindow.startIndex(in: folded)
        }
        proposedStart = start
        let hidden = own.hidden
        var rows = folded[start...].filter { row in
            guard !hidden.isEmpty, case .turn(let turn) = row, turn.isOwnMessage, let name = turn.clientMessageID else { return true }
            return !hidden.contains(name)
        }.map(withPictures)
        if !list.drawing.missesBelow {
            rows.insert(contentsOf: unsentRows(), at: Self.endAboveWorkingLine(in: rows))
        }
        rows = rowsUnderTheCloud(rows)
        version.approvals = ChatApprovalSection.take(
            chatApprovals, wait: chatStartStatus?.admissionReason == nil || readsHaveMoved ? nil : chatStartWords, from: &rows)
        if start == 0, !rows.isEmpty {
            if list.drawing.awaitsOlder {
                rows.insert(.loadingOlder, at: 0)
            } else if let missing = list.drawing.state?.olderMissing {
                rows.insert(.olderMissing(missing.sentence(computerName: linkScope.computerName)), at: 0)
            }
        }
        version.renderWindow = renderWindow
        version.textSize = traitCollection.preferredContentSizeCategory.rawValue
        if rowsChangedFrom == 0, !drawnRows.isEmpty { version.epoch += 1 }

        let same = zip(drawnRows, rows).prefix { $0 == $1 }.count
        guard same < max(drawnRows.count, rows.count) else { return (rows, version, nil) }
        let older = rows.count - drawnRows.count
        if older > 0, !drawnRows.isEmpty, version.renderWindow != drawnVersion.renderWindow, rows[older...].elementsEqual(drawnRows) {
            return (rows, version, nil)
        }
        version.number += 1
        guard drawnRows.count - same <= 24, rows.count - same <= 24, version.renderWindow == drawnVersion.renderWindow
        else { return (rows, version, nil) }
        return (rows, version, ChatTailChange(
            predecessor: drawnVersion.number, firstChanged: drawnRows.count,
            removed: drawnRows.indices.dropFirst(same).map { .init(index: $0, id: drawnRows[$0].id) }))
    }

    /// The look, without a place to keep while the rows are still the ones made
    /// with the look before.
    var drawnLook: ChatRowLook {
        var look = look
        if list.drawing.look != look.number { (look.keepsPlace, look.anchorsAtNewest) = (false, false) }
        return look
    }

    /// Where rows go that follow the chat's newest words: above the working
    /// line, which stays the last one.
    nonisolated static func endAboveWorkingLine(in rows: [AlfonChatEntry]) -> Int {
        var end = rows.endIndex
        while end > rows.startIndex, case .fold(let line) = rows[end - 1], line.style == .now { end -= 1 }
        return end
    }

    /// A message of the person's with the pictures and files this phone sent
    /// with it, and with the state in which it waits or was refused. What a
    /// Fonso sent gets the pictures that have been fetched for it.
    private func withPictures(_ row: AlfonChatEntry) -> AlfonChatEntry {
        if case .message(let turn, let spoken) = row, !spoken.media.isEmpty {
            return .message(turn, thumbnailCache.applying(to: spoken, of: turn.messageID))
        }
        guard case .turn(var turn) = row else { return row }
        guard turn.isOwnMessage else {
            return turn.files.isEmpty ? row : .turn(thumbnailCache.applying(to: [turn])[0])
        }
        let record = turn.clientMessageID.flatMap(own.look(of:)).map(withAvailableVideos)
        if let id = turn.clientMessageID, let waiting = waitingEntries[id] {
            return waitingRow(waiting, record: record)
        }
        if let record {
            turn.fromRecording = record.fromRecording
            for (index, file) in record.attachments.enumerated() {
                if file.libraryVideo != nil {
                    turn.localVideos.append(file)
                    turn.localVideoIndices.append(index)
                } else if let preview = file.thumbnail {
                    turn.localPreviews.append(preview)
                    turn.localPhotoKeys.append(SentPhotoKey(message: record.photos, index: index))
                }
            }
            turn.carrySentFiles(from: record)
        }
        if !turn.files.isEmpty, let shown = thumbnailCache.applying(to: [turn]).first { turn = shown }
        return .turn(turn.showingTypedWords())
    }

    /// The messages of the person's that the computer holds without a place in
    /// the chat, by the ids they were sent under.
    var waitingEntries: [String: ChatListEntry] {
        if waiting.number != list.drawing.entriesNumber {
            var entries: [String: ChatListEntry] = [:]
            for entry in list.drawing.entries.reversed() where entry.kind == .person {
                guard entry.unplaced != nil else { break }
                entries[entry.name] = entry
            }
            waiting = (list.drawing.entriesNumber, entries)
        }
        return waiting.entries
    }

    private func waitingRow(_ entry: ChatListEntry, record: SentMessage?) -> AlfonChatEntry {
        // A message from another device has no record here.
        let shown = record ?? SentMessage(standingFor: entry)
        guard !own.isTakenBack(entry.name) else { return .heldSend(shown, .takingBack) }
        guard !own.isSentAgain(entry.name) else { return .heldSend(shown, .sendingAgain) }
        return own.trouble(of: entry).map { .heldSend(shown, .init($0)) } ?? .sent(shown)
    }

    /// The messages the list doesn't have, in the order in which they were
    /// written. The words of a message whose entry is gone are only here.
    private func unsentRows() -> [AlfonChatEntry] {
        guard !sentMessages.isEmpty else { return [] }
        let listed = listedSends, hidden = own.hidden, anew = own.isListedAnew
        return sentMessages.filter { (!listed.contains($0.id) || hidden.contains($0.id)) && !anew.contains($0.id) }.map { .sent(withAvailableVideos($0)) }
    }

    /// The ids under which the list holds messages of the person's.
    var listedSends: Set<String> {
        if listed.number != list.drawing.entriesNumber {
            listed = (list.drawing.entriesNumber, Set(list.drawing.entries.lazy.compactMap { entry in
                entry.kind == .person ? entry.message.clientMessageID : nil
            }))
        }
        return listed.ids
    }

    /// What the menu of a message offers that waits or that didn't go.
    func menuCommands(for message: SentMessage) -> [MessageTrouble.Button] {
        isReadOnly ? [] : own.buttons(of: message.id).filter { $0.command == .edit || $0.command == .delete }
    }

    /// The messages with calls. Who observes this hears of each change of them.
    var heldCallMessages: [AgentTranscriptMessage] {
        _ = toolDisplay.notices.number
        return list.drawing.entries.lazy.filter { $0.kind == .call }.map(\.message)
    }

    /// The messages the chat holds, for the pages that look one up.
    var heldMessages: [AgentTranscriptMessage] { list.drawing.entries.map(\.message) }

    /// What stands in place of a chat without rows.
    var readState: ChatReadState {
        if routeIsRetrying { return lookupLasts.isVisible ? .failed(SessionRoutePending().localizedDescription) : .opening }
        if routeIsUnavailable { return .failed(Self.unavailableChatBody) }
        if let problem = readProblem { return .failed(problem) }
        return list.hasAnswered && !list.drawing.awaitsOlder ? .empty : .opening
    }

    /// Why the chat can't be read, in words, or nil.
    var readProblem: String? {
        if readsHaveMoved { return ChatLoadProblem.moved(agentLabel, to: movedReadDestination) }
        let problem = (list.drawing.refused ?? list.drawing.trouble).map { ChatLoadProblem($0) }
            ?? (troubleLasts.isVisible ? seenState?.trouble : nil)
        return problem?.onceKnown(computerID: client.computerID, ended: EndedPairings.computers()).sentence(computerName: computerName, hasMessages: !list.drawing.entries.isEmpty)
    }

    /// The computer's own reason for ``readProblem``, or nil where the app's sentence stands.
    var readReason: Trouble? {
        guard !readsHaveMoved, !routeIsRetrying, !routeIsUnavailable else { return nil }
        return (list.drawing.refused ?? list.drawing.trouble).flatMap { RefusalReason($0) }?.trouble(on: computerName)
    }

    /// ``readProblem`` for the one line above messages that are already there: of a reason only its short sentence.
    var lineAboveMessages: String? { readReason.map { TroubleLine($0).text } ?? readProblem }

    /// A call with everything it was given and everything it answered. The list
    /// carries its line only.
    func wholeCall(for call: AgentToolCall) async -> AgentToolCall? {
        guard routeIsActive, !readsHaveMoved, let ordinal = call.messageOrdinal,
              let page = try? await client.wholeTranscriptMessage(harness: harness, session: session, ordinal: ordinal),
              !page.fullContentUnavailable else { return nil }
        let calls = page.messages.flatMap(\.toolCalls)
        if let key = call.callKey {
            let keyed = calls.filter { $0.callKey == key }
            if !keyed.isEmpty { return keyed.count == 1 ? keyed[0] : nil }
        }
        guard let id = call.callID else { return nil }
        let matches = calls.filter {
            (call.callKey == nil || $0.callKey == nil) && $0.callID == id && $0.messageOrdinal == ordinal
        }
        return matches.count == 1 ? matches[0] : nil
    }

    // MARK: The end of reading

    func showMovedRead(to destination: String? = nil) {
        readsHaveMoved = true
        movedReadDestination = destination
        endReading()
        if isViewLoaded { refreshScreen() }
    }

    func showChatNotReadable() {
        endReading()
        sessionStop.endDetailsReads()
        toolContextDetails.reset()
        list.forget()
        if isViewLoaded { renderChatNotReadable() }
    }

    func endReading() {
        leavingList?.cancel()
        list.watches(false)
        toolDisplay.setOnScreen(false)
    }

    /// Brings a chat that Home built but doesn't show up to date.
    func refreshWhileHidden() async {
        guard routeIsActive, sessionRoute != nil, !chatNotReadable, !readsHaveMoved, isViewLoaded, !isMounted else { return }
        await list.catchUp(at: listView)
    }

    /// Called before Home replaces a moved chat. The outbox owns what was
    /// sent; only this screen's reading and drawing end here.
    func invalidateSessionRoute() {
        // Home can retire a moved chat whose view never loaded.
        showPage(false)
        composerContainer.receiveThinking(.visibility(false))
        routeLifetime?.invalidate()
        routeLifetime?.readPresentation.acceptHead(nil)
        updateSummarizerVisibility(forceClosed: true)
        sessionStop.cancel()
        stopHoldHintTask?.cancel()
        endReading()
        list.close()
        own.close()
    }

    /// Whether the views of tools are fetched: only while the chat is seen.
    func updateToolDisplayVisibility() {
        toolDisplay.setOnScreen(routeIsActive && !chatNotReadable && !readsHaveMoved && sessionRoute != nil
            && isInView && isViewLoaded && view.window != nil && isForeground())
    }
}

private extension SentMessage {
    /// A message that was sent from another device and waits, as this phone
    /// draws its own.
    init(standingFor entry: ChatListEntry) {
        self.init(id: entry.name, text: entry.message.text,
                  sentAt: Date(timeIntervalSince1970: Double(entry.message.createdAtMs ?? 0) / 1_000),
                  attachments: entry.message.files.map {
                      SentAttachment(filename: $0.filename ?? "", mime: $0.mime ?? "", encodedByteCount: $0.byteCount ?? 0, thumbnail: nil)
                  })
    }
}

private extension RefusalReason {
    init?(_ trouble: ChatListFollower.Trouble) {
        guard case let .refused(_, message, detail) = trouble,
              let causes = Trouble.Causes(detail: detail, message: message) else { return nil }
        self.init(causes: causes, module: ChatRouting.readerModule)
    }
}

extension ChatLoadProblem {
    init(_ trouble: ChatListFollower.Trouble) {
        switch trouble {
        case .refused(let code, let message, let detail):
            self.init(ManagementCallError(message: message, code: code, detail: detail))
        case .routeDead, .other:
            self = .notReachable
        }
    }
}
