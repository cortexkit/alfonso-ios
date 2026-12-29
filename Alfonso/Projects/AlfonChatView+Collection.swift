import Observation
import PhotosUI
import SubcChatAskSupport
import UIKit
import UniformTypeIdentifiers

// MARK: - Transcript collection

/// UIKit owns transcript reuse, item measurement, and scroll position. The
/// screen receives only the discrete answers it needs: whether the reader is
/// away from the newest message, and the requests to load older pages or open
/// a tool call.
@MainActor
final class TranscriptCollectionController: NSObject, UICollectionViewDelegateFlowLayout {
    private enum Section: Hashable { case transcript }
    static let footerViewKind = UICollectionView.elementKindSectionFooter
    private static let footerReuseIdentifier = "transcript-end"

    var onAtNewestChanged: ((Bool) -> Void)?
    var onLoadOlder: (@MainActor () async -> Void)?
    var onSelectCall: ((AgentToolCall) -> Void)?
    var onToggleStretch: ((String, Bool) -> Void)?
    var onSelectTemplateCall: ((AgentToolCall) -> Void)?
    /// Asks the owner to open the system prompt a folded row stands for.
    var onSelectSystemPrompt: ((AgentTranscriptMessage) -> Void)?
    var onSelectVoiceCall: ((AgentTranscriptMessage) -> Void)?
    var onSelectImage: ((TranscriptImageSelection) -> Void)?
    /// Asks the owner to explain why a message hasn't got through, from the
    /// mark tapped beside it.
    var onSelectSendProblem: ((SentMessage, UIView) -> Void)?
    /// Asks the owner to drop one of this device's own records. Held as a
    /// callback because the records live with the screen, not with the list.
    var onRemoveMessage: ((SentMessage) -> Void)?
    /// What the menu calls removing a message, or nil for one that stays.
    var removalTitle: (SentMessage) -> String? = { _ in nil }
    /// What can be done with a message that waits while the Fonso works.
    var waitingActions: (SentMessage) -> WaitingMessageActions? = { _ in nil }
    var onQuoteMessage: ((String) -> Void)?
    var copyDestination = TextCopyDestination()
    var onRequestThumbnail: ((TranscriptAttachmentThumbnailReference) -> Void)?
    /// The conversation's link checks (`ChatLinkScope`), handed to every row
    /// so the files and artifacts agents link to are checked through the
    /// conversation's client.
    var linkScope: ChatLinkScope? {
        didSet {
            richReplies.projectInformation = linkScope?.projectInformation
            richStream.projectInformation = linkScope?.projectInformation
            collectionView?.reloadData()
        }
    }
    var notices: SessionNoticesStore?
    private var toolDetails: ToolContextDetailsStore?
    private var toolDetailsPage = 0
    var onToolDetailsViewport: ((Int, [String]) -> Void)?
    var uploadProgressForRecord: ((String) -> [Int: AttachmentUploadProgress])?

    private weak var collectionView: TranscriptCollectionView?
    private weak var displayedRunOutcome: TranscriptRowCell?
    private var pageVisible = false

    /// Told the call keys of the messages the person has on screen.
    var onMessagesSeen: ((Set<String>) -> Void)?

    /// Whether the person has this chat in front of them: its page is open,
    /// in view and the app is active.
    func setPageVisible(_ visible: Bool) {
        let appeared = visible && !pageVisible
        pageVisible = visible
        displayedRunOutcome?.setRetryOutcomeDisplaying(visible)
        if appeared, let collectionView {
            noteMessagesSeen(collectionView.indexPathsForVisibleItems.compactMap { dataSource?.itemIdentifier(for: $0) })
        }
    }

    private func noteMessagesSeen(_ itemIDs: [String]) {
        guard pageVisible, let onMessagesSeen else { return }
        let keys = itemIDs.compactMap { id -> String? in
            guard case let .message(_, part)? = entriesByID[id] else { return nil }
            return part.callKey
        }
        if !keys.isEmpty { onMessagesSeen(Set(keys)) }
    }
    private var dataSource: UICollectionViewDiffableDataSource<Section, String>?
    private var entriesByID: [String: AlfonChatEntry] = [:]
    private var wakeRoomTitlesByID: [String: [String: String]] = [:]
    private var wakeRoomTitleObservation: UUID?
    private var observesWakeRoomTitles = false
    private var requestedWakeRoomList = false
    private var currentEntries: [AlfonChatEntry] = [] {
        didSet { workBoxRanges = nil }
    }
    /// Each work box's rows, worked out from the entries the first time the
    /// layout asks after they change.
    private var workBoxRanges: [TranscriptExactFlowLayout.WorkBox]?

    func workBoxes() -> [TranscriptExactFlowLayout.WorkBox] {
        if let workBoxRanges { return workBoxRanges }
        var boxes: [TranscriptExactFlowLayout.WorkBox] = []
        var top: Int?
        for (index, entry) in currentEntries.enumerated() {
            guard case .fold(let line) = entry else { continue }
            if line.style == .boxTop { top = index }
            else if line.style == .boxEnd, let start = top {
                boxes.append(.init(rows: start...index))
                top = nil
            }
        }
        // A box with no end: the live reply's thinking continues it, and the
        // live row draws its end (`LiveFoldLook.boxFrame`).
        if let start = top { boxes.append(.init(rows: start...(currentEntries.count - 1), open: true)) }
        workBoxRanges = boxes
        return boxes
    }
    /// The row a jump leads to, until the list stands there.
    private(set) var pendingQuotedEntry: String?
    /// Whether the jump's scroll has begun.
    private var jumpScrolls = false
    /// Ends the jump by the clock: UIKit says nothing about a scroll that was
    /// stopped, or one that had no way to go.
    private var jumpTimer: Task<Void, Never>?
    private var expandedNoticeIDs: Set<String> = []
    private var expandedFramedNoticeKeys: [String: Set<String>] = [:]
    #if DEBUG
    var didUpdateForTesting: (() -> Void)?
    var didApplySnapshotForTesting: ((Double) -> Void)?
    var didQueryItemSizeForTesting: (() -> Void)?
    private(set) var tailSnapshotsForTesting = 0
    private(set) var headSnapshotsForTesting = 0
    var drawnEntriesForTesting: [AlfonChatEntry] { currentEntries }
    // Lets tests wait for the latest snapshot's top check and queued older reads.
    // The viewport becomes ready in that snapshot's completion, after the check.
    var isOlderPagingSettledForTesting: Bool { thumbnailViewportReady && !olderLoadIsRunning }
    var drawnHeightsForTesting: [CGFloat?] {
        currentIDs.map { heightCache.cachedHeight(for: $0, width: committedWidth) }
    }
    func isDrawingStoredTurn(messageID: String) -> Bool {
        currentEntries.contains {
            if case .turn(let message) = $0 { return message.messageID == messageID }
            return false
        }
    }
    #endif
    private var pendingVisibleSent: (id: String, visible: () -> Void)?
    /// The sent row the send effect is drawing, hidden until the effect shows it.
    private var morphingSent: MorphingSent?

    private struct MorphingSent {
        let id: String
        /// The client message id the chat's runner stores on the user's own
        /// turn. Once the transcript reads the message back, that turn takes the sent row's
        /// place under a different item id, and the effect lands on it instead.
        let echoID: () -> String?
        /// Tells the effect a cell has come on screen to draw the message, so
        /// it places that cell in the same frame rather than at its next tick.
        let rowDisplayed: () -> Void
        /// Whether the effect has shown the row. A cell that replaces a shown
        /// row, or shows it again, comes on screen shown.
        var rowShown = false
        /// The cell drawing the message from the moment it comes on screen:
        /// UIKit lists a cell among the visible ones only after that.
        weak var cell: TranscriptRowCell?
        var cellItemID: String?
        #if DEBUG
        var notedTurn = false
        #endif
    }

    func beginSendMorph(id: String, echoID: @escaping () -> String?, rowDisplayed: @escaping () -> Void) {
        morphingSent = MorphingSent(id: id, echoID: echoID, rowDisplayed: rowDisplayed)
        collectionView?.beginSendSlide()
        sentCell(id: id)?.setSendMorphHidden(true)
    }

    func sendMorphRowHeight(id: String) -> CGFloat? {
        guard let itemID = itemShowingSent(id: id) else { return nil }
        return heightCache.cachedHeight(for: itemID, width: committedWidth)
    }

    /// Shows or hides the row drawing the sent message while the effect runs.
    func setSendMorphRowShown(id: String, _ shown: Bool) {
        guard morphingSent?.id == id else { return }
        morphingSent?.rowShown = shown
        sentCell(id: id)?.setSendMorphHidden(!shown)
    }

    func endSendMorph(id: String) {
        guard morphingSent?.id == id else { return }
        let cell = sentCell(id: id)
        morphingSent = nil
        cell?.setSendMorphHidden(false)
    }

    /// The item drawing the sent message `id`: its own sent row, or, while the
    /// effect runs, the user's turn that took its place once the transcript
    /// read the message back.
    private func itemShowingSent(id: String) -> String? {
        if dataSource?.indexPath(for: id) != nil { return id }
        guard let morphingSent, morphingSent.id == id, let echo = morphingSent.echoID() else { return nil }
        let turnID = currentEntries.last { entry in
            if case .turn(let turn) = entry { return turn.isOwnMessage && turn.clientMessageID == echo }
            return false
        }?.id
        #if DEBUG
        if let turnID, self.morphingSent?.notedTurn == false {
            self.morphingSent?.notedTurn = true
            SendMorph.debugNote("the sent row \(id) is now the transcript's turn \(turnID)")
        }
        #endif
        return turnID
    }

    private func sentCell(id: String) -> TranscriptRowCell? {
        guard let itemID = itemShowingSent(id: id), let indexPath = dataSource?.indexPath(for: itemID) else { return nil }
        if let cell = collectionView?.cellForItem(at: indexPath) as? TranscriptRowCell { return cell }
        guard let morphingSent, morphingSent.id == id, morphingSent.cellItemID == itemID else { return nil }
        return morphingSent.cell
    }

    /// Whether the transcript draws the sent message `id` yet: its own row,
    /// or the user's turn that took its place.
    func drawsSentRow(id: String) -> Bool { itemShowingSent(id: id) != nil }

    /// The sent row's cell, when it is on screen and fits the viewport.
    func sendMorphCell(id: String) -> TranscriptRowCell? {
        guard let collectionView, !collectionView.isHidden, collectionView.window != nil else { return nil }
        var found = sentCell(id: id)
        if found == nil, itemShowingSent(id: id) != nil {
            // A row just put in the sent row's place has no cell until the
            // collection lays out, which it may not have done yet this frame.
            collectionView.layoutIfNeeded()
            found = sentCell(id: id)
        }
        guard let cell = found else { return nil }
        let viewport = collectionView.bounds.inset(by: collectionView.adjustedContentInset)
        guard cell.frame.height <= viewport.height, cell.frame.intersects(viewport) else {
            #if DEBUG
            SendMorph.debugNote("the row's cell \(cell.frame) is outside the viewport \(viewport)")
            #endif
            return nil
        }
        return cell
    }

    func waitForVisibleSentEntry(id: String, visible: @escaping () -> Void) {
        pendingVisibleSent = (id, visible)
    }

    func updateVisibleUploadProgress(for recordID: String) {
        let itemID = AlfonChatEntry.sentID(recordID)
        guard let uploadProgressForRecord, let collectionView, !collectionView.isHidden,
              collectionView.window != nil, let path = dataSource?.indexPath(for: itemID),
              collectionView.indexPathsForVisibleItems.contains(path),
              let cell = collectionView.cellForItem(at: path) as? TranscriptRowCell else { return }
        cell.applyAttachmentProgress(uploadProgressForRecord(recordID), for: itemID)
    }

    private func entryWithLatestProgress(_ entry: AlfonChatEntry) -> AlfonChatEntry {
        guard let uploadProgressForRecord else { return entry }
        func updated(_ record: SentMessage) -> SentMessage {
            let progress = uploadProgressForRecord(record.id)
            var record = record
            if record.outboxStanding == nil, !progress.isEmpty {
                record.outboxStanding = .init(problem: nil, provablyUnsent: false)
            }
            record.outboxStanding?.uploadProgress = progress
            return record
        }
        switch entry {
        case .sent(let record): return .sent(updated(record))
        case .heldSend(let record, let status): return .heldSend(updated(record), status)
        default: return entry
        }
    }

    private func reportVisibleSentIfNeeded() {
        guard let pending = pendingVisibleSent, let collectionView,
              !collectionView.isHidden, collectionView.window != nil,
              let path = dataSource?.indexPath(for: pending.id)
        else { return }
        collectionView.layoutIfNeeded()
        guard collectionView.indexPathsForVisibleItems.contains(path),
              collectionView.cellForItem(at: path) != nil
        else { return }
        pendingVisibleSent = nil
        pending.visible()
    }
    private var currentIDs: [String] = []
    private var currentVersion: ChatDrawVersion?
    private var committedWidth: CGFloat = 0
    private var committedToolDesign: Int?
    private var committedToolGeneration: Int?
    private var committedNoticeTextSize: String?
    private var retainedNoticeGeometryChanged = false
    private var wakeRoomRowCount = 0
    private var unresolvedWakeRoomRows: Set<String> = []
    private var preparedToolCellIDs: Set<String> = []
    private var handledScrollRequest: Int?
    /// Other rows came in sight.
    var onSightChanged: (() -> Void)?
    private var sightOffset: CGFloat = 0
    private var lastReportedAtNewest: Bool?
    /// The content an older-page request was last issued for while the list sat
    /// at its top, or nil once the list has left the top. While the list stays at
    /// the top, one request is owed per distinct content, so a short conversation
    /// that still fits on screen keeps walking back page by page, and a request
    /// that brought nothing new is not repeated.
    private var olderRequestedAtTopFor: ChatDrawVersion??
    private var olderLoadIsRunning = false
    /// Measures the next block of older rows ahead of their growth
    /// (`warmHeights(ahead:width:)`).
    private var warmTask: Task<Void, Never>?
    /// Called while a reader who left the newest is within
    /// `TranscriptCollectionMetrics.olderRowsWarmLead` of the top of the
    /// drawn rows, so the rows above can be measured before they are drawn.
    var onApproachOlder: (@MainActor () -> Void)?
    private let heightCache = TranscriptRowHeightCache()
    private var toolRows = ToolRowStore()
    private let noticeRows = NoticeRowMeasurements()
    private var toolDisplay: ToolDisplayStore?
    private var toolViewHalves: [String: ToolViewHalf] = [:]
    private var toolSummaries: [String: String] = [:]
    private var onToolRowsChanged: (() -> Void)?
    private enum ToolPreparationScope: Equatable {
        case allCalls
        case undrawnCalls(AlfonChatEntry)

        var drawnEntry: AlfonChatEntry? {
            if case let .undrawnCalls(entry) = self { return entry }
            return nil
        }
    }
    private var stagedToolRows: [String: (entry: AlfonChatEntry, scope: ToolPreparationScope,
                                        presentation: ToolRowStore.Presentation)] = [:]
    private var refilledToolIDs: Set<String> = []
    private var displayedToolIDs: Set<String> = []
    private var toolWidth: CGFloat = 0
    private var hiddenToolDesign: (store: ObjectIdentifier, revision: Int, width: CGFloat)?
    private var toolPresentationEpoch = 0
    private var toolRecordRevision = 0
    private var checkedToolDesign: Int?
    private var toolEntriesByCallKey: [String: Set<String>] = [:]
    private var uncheckedToolEntryIDs: Set<String> = []
    private struct ToolPreparationInputs: Equatable {
        let rows: ObjectIdentifier
        let design: ToolDisplayStore.RowPreparationDesign
        let epoch: Int
        let noticeTextSize: String
    }
    private struct ToolPreparationCheck: Equatable {
        let entry: AlfonChatEntry
        let scope: ToolPreparationScope
        let firstViewReadRevision: Int?
    }
    private var toolPreparationInputs: ToolPreparationInputs?
    private var checkedToolPreparationRows: [String: ToolPreparationCheck] = [:]
    private var readyToolWindow: (version: ChatDrawVersion, firstViewReadRevision: Int)?

    private var toolWidthChangedIDs: Set<String> = []
    private var interimToolPresentations: [String: ToolRowStore.Presentation] = [:]
    private var settlingToolWidth = false
    private var toolRecordCheck: Task<Void, Never>?
    private var toolRecordsChanged = false
    #if DEBUG
    var didMeasureToolTranscriptEntryForTesting: ((String) -> Void)?
    /// Called with each row the list asks a cell for.
    var didMakeCellForTesting: ((String) -> Void)?
    var didReconfigureTranscriptEntriesForTesting: ((Set<String>) -> Void)?
    var didReloadTranscriptEntriesForTesting: ((Set<String>) -> Void)?
    #endif
    private let mentionSnapshots = TranscriptMentionSnapshots()
    private let mediaLayout = TranscriptMediaLayout()
    private var thumbnailViewportReady = false
    private var thumbnailSnapshotGeneration = 0
    /// The prepared rich rows of this chat: heights and drawing models for
    /// stamped assistant turns, with a Markdown fallback per turn that
    /// misses its budget or fails. One store per open chat, freed with it.
    let richReplies = RichReplyStore()
    let richStream = RichReplyStream()

    /// Prepares the row whose words are still coming, if it can be done at
    /// once. False when the reply's next component has to be evaluated first.
    func readies(_ row: AlfonChatEntry, width: CGFloat) -> Bool {
        guard case .display(_, let display) = row, let collectionView else { return true }
        if richStream.needsPreparation(display, width: width) {
            let cell = currentIDs.lastIndex(of: row.id)
                .flatMap { collectionView.cellForItem(at: IndexPath(item: $0, section: 0)) as? TranscriptRowCell }
            let textWidth = RichReplyStream.width(of: display, rowWidth: width) - 2 * TranscriptRowView.horizontalPadding
            var isReady = false
            collectionView.traitCollection.performAsCurrent {
                isReady = richStream.grow(display, width: width) { cell?.proseTextView(segment: $0, part: $1, width: textWidth) }
            }
            guard isReady else { return false }
        }
        if let rich = richStream.prepared(for: display, width: width) { richReplies.adopt(rich, for: row) }
        return true
    }

    private var summarizerLine: SummarizerProgress?
    private var summarizerLayout: SummarizerProgressView.Layout?
    var onChatApproval: ((ChatApproval) -> Void)?
    private var approvalLayout: ChatApprovalSectionView.Layout?
    private var footerHeight: CGFloat {
        (approvalLayout?.height ?? 0) + (summarizerLayout?.height ?? 0)
    }
    /// Shows each message's time while the reader drags the conversation
    /// left.
    let timeReveal = TranscriptTimeReveal()

    func install(on collectionView: TranscriptCollectionView) {
        timeReveal.install(on: collectionView)
        collectionView.register(
            TranscriptEndFooter.self,
            forSupplementaryViewOfKind: Self.footerViewKind,
            withReuseIdentifier: Self.footerReuseIdentifier)
        let configure: (TranscriptRowCell, IndexPath, String) -> Void = { [weak self] cell, _, itemID in
            self?.render(itemID, in: cell)
        }
        let registration = UICollectionView.CellRegistration<TranscriptRowCell, String>(handler: configure)
        let toolRegistration = UICollectionView.CellRegistration<TranscriptRowCell, String>(handler: configure)
        let textRegistrations = Dictionary(uniqueKeysWithValues: TranscriptRowView.TextShape.allCases.map {
            ($0, UICollectionView.CellRegistration<TranscriptRowCell, String>(handler: configure))
        })
        let pagingRegistration = UICollectionView.CellRegistration<TranscriptPagingIndicatorCell, String> { _, _, _ in }
        let dataSource = UICollectionViewDiffableDataSource<Section, String>(
            collectionView: collectionView
        ) { [weak self] collectionView, indexPath, itemID in
            #if DEBUG
            self?.didMakeCellForTesting?(itemID)
            #endif
            if itemID == AlfonChatEntry.loadingOlder.id {
                return collectionView.dequeueConfiguredReusableCell(
                    using: pagingRegistration, for: indexPath, item: itemID)
            }
            if self?.preparedToolCellIDs.contains(itemID) == true {
                return collectionView.dequeueConfiguredReusableCell(using: toolRegistration, for: indexPath, item: itemID)
            }
            if let self, let entry = entriesByID[itemID],
               let shape = TranscriptRowView.textShape(of: entry),
               let registration = textRegistrations[shape] {
                return collectionView.dequeueConfiguredReusableCell(using: registration, for: indexPath, item: itemID)
            }
            return collectionView.dequeueConfiguredReusableCell(using: registration, for: indexPath, item: itemID)
        }
        dataSource.supplementaryViewProvider = { [weak self] collectionView, kind, indexPath in
            guard let self, kind == Self.footerViewKind else { return nil }
            let footer = collectionView.dequeueReusableSupplementaryView(
                ofKind: kind,
                withReuseIdentifier: Self.footerReuseIdentifier,
                for: indexPath)
            guard let footer = footer as? TranscriptEndFooter else { return nil }
            footer.renderSummarizer(self.summarizerLayout)
            footer.renderApprovals(self.approvalLayout, open: self.onChatApproval)
            return footer
        }
        self.dataSource = dataSource
        collectionView.itemIndexPath = { [weak dataSource] itemID in
            dataSource?.indexPath(for: itemID)
        }
        collectionView.topRow = { [weak self, weak collectionView] in
            guard let self, let collectionView else { return nil }
            return self.firstVisibleItem(in: collectionView, committedItemCount: self.currentIDs.count,
                                         topShown: true, isRetained: { _ in true })
                .map { ($0.id, $0.distanceFromTop) }
        }
        (collectionView.collectionViewLayout as? TranscriptExactFlowLayout)?.workBoxes = { [weak self] in
            self?.workBoxes() ?? []
        }
        self.collectionView = collectionView
        collectionView.registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) {
            [weak self] (view: TranscriptCollectionView, _) in
            self?.remeasureRetryOutcome(in: view)
        }
    }

    private func remeasureRetryOutcome(in collectionView: TranscriptCollectionView) {
        let width = collectionView.bounds.width
        guard width > 0, let entry = currentEntries.last(where: {
            if case .runOutcome(let outcome) = $0 { return outcome.retryWait != nil }
            return false
        }) else { return }
        heightCache.invalidate(ids: [entry.id])
        prepareHeights(for: width, appending: [entry])
        collectionView.collectionViewLayout.invalidateLayout()
    }

    private func render(_ itemID: String, in cell: TranscriptRowCell) {
        guard let collectionView, let cachedEntry = entriesByID[itemID] else { return }
        let entry = entryWithLatestProgress(cachedEntry)
        cell.hiddenImageIdentity = hiddenImageIdentity
        cell.onToggleNotice = { [weak self] partKey in
            if case .fold(let row) = entry, let open = row.expanded {
                self?.onToggleStretch?(row.id, !open)
            } else {
                self?.toggleNotice(itemID: itemID, partKey: partKey)
            }
        }
        cell.mentionSnapshot = mentionSnapshots.snapshot(for: entry, width: collectionView.bounds.width)
        cell.render(entry: entry, linkScope: linkScope, notices: notices, toolDetails: toolDetails,
            allowsTextReuse: true,
            rich: richPrepared(for: entry, width: collectionView.bounds.width),
            toolRows: preparedTools(for: entry, width: collectionView.bounds.width),
            onRequestThumbnail: { [weak self] reference in
                self?.forwardThumbnail(reference, itemID: itemID)
            },
            onSelectImage: { [weak self] source, _ in
                self?.selectImage(source)
            },
            onSelectSendProblem: { [weak self] record, mark in
                self?.onSelectSendProblem?(record, mark)
            },
            onSelectSystemPrompt: { [weak self] message in
                self?.onSelectSystemPrompt?(message)
            },
            onSelectVoiceCall: { [weak self] message in
                self?.onSelectVoiceCall?(message)
            },
            onSelectTemplateCall: { [weak self] call in
                if let open = self?.onSelectTemplateCall { open(call) }
                else { self?.onSelectCall?(call) }
            }
        ) { [weak self] call in
            self?.onSelectCall?(call)
        }
    }

    func installToolDisplay(_ display: ToolDisplayStore, rows: ToolRowStore = ToolRowStore(), onChange: @escaping () -> Void) {
        if toolDisplay != nil, toolDisplay !== display {
            // The old snapshot may still be visible while the new stream readies
            // its rows. Keep those frames, but prepare from the new store only.
            for id in preparedToolCellIDs {
                if let held = heightCache.toolPresentation(for: id, width: toolWidth) {
                    interimToolPresentations[id] = held
                }
            }
            toolWidthChangedIDs.formUnion(heightCache.clearToolPresentations())
            stagedToolRows.removeAll()
            displayedToolIDs.removeAll()
            refilledToolIDs.removeAll()
            settlingToolWidth = true
            toolPresentationEpoch &+= 1
            toolRecordCheck?.cancel()
            toolRecordCheck = nil
            toolRecordsChanged = false
            checkedToolDesign = nil
            uncheckedToolEntryIDs.removeAll()
        }
        toolRows = rows
        toolDisplay = display
        toolViewHalves = display.viewHalves
        toolSummaries = display.callSummaries
        onToolRowsChanged = onChange
        observeToolDisplay(display)
    }

    private func observeToolDisplay(_ display: ToolDisplayStore) {
        toolRows.observeChanges(display: display) { [weak self, weak display] in
            guard let self, let display, toolDisplay === display else { return }
            observeToolDisplay(display)
            queueToolRecordCheck()
        }
    }

    private func queueToolRecordCheck() {
        guard let display = toolDisplay else { return }
        toolRecordsChanged = true
        guard toolRecordCheck == nil else { return }
        toolRecordCheck = Task { [weak self, weak display] in
            guard !Task.isCancelled, let self, let display else { return }
            repeat {
                toolRecordsChanged = false
                await checkToolRecords(display)
            } while !Task.isCancelled && toolRecordsChanged
            if !Task.isCancelled { toolRecordCheck = nil }
        }
    }

    func checkToolRecords(_ display: ToolDisplayStore) async {
        let viewHalves = display.viewHalves
        let pairingChanged = viewHalves != toolViewHalves
        toolViewHalves = viewHalves
        // A line that sums up calls has no tool rows of its own, and takes its
        // words from here.
        let summaries = display.callSummaries
        let wordsChanged = summaries != toolSummaries
        toolSummaries = summaries
        let changedKeys = display.changedRecordKeys(since: toolRecordRevision)
        let broad = changedKeys == nil || checkedToolDesign != display.designRevision || pairingChanged
        checkedToolDesign = display.designRevision
        toolRecordRevision = display.recordRevision
        var affected = uncheckedToolEntryIDs
        uncheckedToolEntryIDs.removeAll()
        if let changedKeys {
            for key in changedKeys {
                if let ids = toolEntriesByCallKey[key] { affected.formUnion(ids) }
            }
        }
        let entries = broad ? currentEntries : affected.compactMap { entriesByID[$0] }
        let width = toolWidth
        let epoch = toolPresentationEpoch
        let cache = display.cache
        for entry in entries {
            guard !Task.isCancelled else { return }
            guard let previous = heightCache.toolPresentation(for: entry.id, width: width),
                   let filled = await toolRows.refillEntry(entry, width: toolContentWidth(width), previous: previous,
                       records: cache.recordsReply(for: toolRows.transcriptCallKeys(entry)), display: display),
                   !Task.isCancelled, toolPresentationEpoch == epoch, entriesByID[entry.id] == entry,
                  heightCache.toolPresentation(for: entry.id, width: width)?.rows == previous.rows else { continue }
            heightCache.setToolPresentation(filled, for: entry.id, width: width)
            refilledToolIDs.insert(entry.id)
        }
        guard !Task.isCancelled else { return }
        if pairingChanged || wordsChanged || !refilledToolIDs.isEmpty || (broad && needsToolRowPreparation(currentEntries, width: toolWidth)) {
            onToolRowsChanged?()
        }
    }

    private func indexToolEntries(_ entries: [AlfonChatEntry], previous: [String: AlfonChatEntry] = [:]) {
        for entry in entries where entry.hasToolChips {
            let id = entry.id
            for key in toolRows.transcriptCallKeys(entry) { toolEntriesByCallKey[key, default: []].insert(id) }
            // A retained presentation can predate insertion or have timing
            // from an older transcript turn, even if no record keys changed.
            if previous[id] != entry { uncheckedToolEntryIDs.insert(id) }
        }
    }

    private func unindexToolEntry(_ entry: AlfonChatEntry, id: String) {
        uncheckedToolEntryIDs.remove(id)
        guard entry.hasToolChips else { return }
        for key in toolRows.transcriptCallKeys(entry) {
            toolEntriesByCallKey[key]?.remove(id)
            if toolEntriesByCallKey[key]?.isEmpty == true { toolEntriesByCallKey.removeValue(forKey: key) }
        }
    }

    private func toolContentWidth(_ width: CGFloat) -> CGFloat {
        max(width - 2 * TranscriptRowView.horizontalPadding, 1)
    }

    private func preparedTools(for entry: AlfonChatEntry, width: CGFloat) -> [Int: ToolRowPrepared] {
        guard let presentation = heightCache.toolPresentation(for: entry.id, width: width)
                ?? interimToolPresentations[entry.id] else { return [:] }
        return toolRows.rows(for: entry, presentation: presentation)
    }

    private func noteToolWidth(_ width: CGFloat) {
        guard width > 0, toolWidth != width else { return }
        // A synchronous width-layout pass can precede the worker. Keep the
        // current template frames until the new-width choice can be measured.
        for entry in currentEntries {
            if let held = heightCache.toolPresentation(for: entry.id, width: toolWidth), !held.rows.isEmpty {
                interimToolPresentations[entry.id] = held
                toolWidthChangedIDs.insert(entry.id)
            }
        }
        displayedToolIDs.removeAll()
        stagedToolRows.removeAll()
        settlingToolWidth = !currentEntries.isEmpty && toolDisplay != nil
        toolWidth = width
        toolPresentationEpoch &+= 1
    }

    func rememberToolRowsBeforeHiding() {
        hiddenToolDesign = toolDisplay.map { (ObjectIdentifier($0), $0.designRevision, toolWidth) }
    }

    func reopenToolRows() -> Bool {
        guard let toolDisplay else { return false }
        // A reveal at the same width can keep both the measurements and the
        // choices already drawn unless a design changed while the page was away.
        if let hiddenToolDesign, hiddenToolDesign.store == ObjectIdentifier(toolDisplay),
           hiddenToolDesign.revision == toolDisplay.designRevision, hiddenToolDesign.width == toolWidth {
            return false
        }
        guard currentEntries.contains(where: {
            $0.hasToolChips || noticeRows.needsPreparation($0, width: toolContentWidth(toolWidth))
        }) else { return false }
        for entry in currentEntries where !preparedTools(for: entry, width: toolWidth).isEmpty {
            toolWidthChangedIDs.insert(entry.id)
        }
        toolWidthChangedIDs.formUnion(heightCache.clearToolPresentations())
        displayedToolIDs.removeAll()
        stagedToolRows.removeAll()
        settlingToolWidth = true
        toolPresentationEpoch &+= 1
        return true
    }

    private func noteDisplayedToolRows() {
        guard !settlingToolWidth, thumbnailViewportReady, let collectionView else { return }
        for indexPath in collectionView.indexPathsForVisibleItems {
            if let id = dataSource?.itemIdentifier(for: indexPath) { displayedToolIDs.insert(id) }
        }
    }

    private func toolPreparationScope(for entry: AlfonChatEntry) -> ToolPreparationScope? {
        guard displayedToolIDs.contains(entry.id) else { return .allCalls }
        // Only the newest row can grow after it has been drawn. Its existing
        // calls (including chips) keep their presentation as new calls arrive.
        guard let drawn = currentEntries.last, drawn.id == entry.id, drawn != entry else { return nil }
        return .undrawnCalls(drawn)
    }

    /// Only a whole render window can certify a timeline version. An append
    /// checks its suffix without recording the older rows as checked.
    /// The last of `entries` is taken as the chat's newest row, whose tool rows
    /// wait for the tool views they name to be read from the computer
    /// (`ToolDisplayStore.firstViewReadRevision`), unless `endsAtNewest` is
    /// false, as for rows drawn above the drawn ones.
    func needsToolRowPreparation(_ entries: [AlfonChatEntry], width: CGFloat, version: ChatDrawVersion? = nil,
                                 endsAtNewest: Bool = true) -> Bool {
        guard width > 0, let display = toolDisplay else { return false }
        noteToolWidth(width)
        noteDisplayedToolRows()
        updateToolPreparationInputs(display)
        if let version, readyToolWindow?.version == version,
           readyToolWindow?.firstViewReadRevision == display.firstViewReadRevision { return false }

        let newestID = endsAtNewest ? entries.last?.id : nil
        let contentWidth = toolContentWidth(width)
        for entry in entries {
            if noticeRows.needsPreparation(entry, width: contentWidth) { return true }
            guard entry.hasToolChips, let scope = toolPreparationScope(for: entry) else { continue }
            if needsToolEntryPreparation(entry, width: width, scope: scope,
                                         waitForNewPins: entry.id == newestID, display: display) { return true }
        }
        if let version { readyToolWindow = (version, display.firstViewReadRevision) }
        return false
    }

    private func updateToolPreparationInputs(_ display: ToolDisplayStore) {
        // Presentation choices depend on design, not result bytes. Record
        // revisions are consumed separately by checkToolRecords using call keys.
        let inputs = ToolPreparationInputs(rows: ObjectIdentifier(toolRows), design: display.rowPreparationDesign,
            epoch: toolPresentationEpoch, noticeTextSize: RichTextStyleTable.contentSizeCategory)
        guard toolPreparationInputs != inputs else { return }
        toolPreparationInputs = inputs
        checkedToolPreparationRows.removeAll(keepingCapacity: true)
        readyToolWindow = nil
    }

    private func needsToolEntryPreparation(_ entry: AlfonChatEntry, width: CGFloat, scope: ToolPreparationScope,
                                           waitForNewPins: Bool, display: ToolDisplayStore) -> Bool {
        let id = entry.id
        let check = ToolPreparationCheck(entry: entry, scope: scope,
                                        firstViewReadRevision: waitForNewPins ? display.firstViewReadRevision : nil)
        guard checkedToolPreparationRows[id] != check else { return false }
        let previous = toolPreparation(for: entry, width: width, scope: scope)
        let needsPreparation = toolRows.needsEntryPreparation(entry, previous: previous, preservingCallsIn: scope.drawnEntry,
                                                              waitForNewPins: waitForNewPins, display: display)
        if !needsPreparation { checkedToolPreparationRows[id] = check }
        return needsPreparation
    }

    private func invalidateToolPreparationCheck(for id: String) {
        checkedToolPreparationRows.removeValue(forKey: id)
        readyToolWindow = nil
    }

    private func toolPreparation(for entry: AlfonChatEntry, width: CGFloat, scope: ToolPreparationScope) -> ToolRowStore.Presentation? {
        if let staged = stagedToolRows[entry.id], staged.entry == entry, staged.scope == scope { return staged.presentation }
        return heightCache.toolPresentation(for: entry.id, width: width)
    }

    func prepareToolRows(_ entries: [AlfonChatEntry], width: CGFloat) async {
        guard width > 0, collectionView?.bounds.width == width, let display = toolDisplay else { return }
        noteToolWidth(width)
        updateToolPreparationInputs(display)
        let generation = display.drawGeneration
        let epoch = toolPresentationEpoch
        let newestID = entries.last?.id
        for entry in entries {
            if noticeRows.needsPreparation(entry, width: toolContentWidth(width)) {
                await noticeRows.prepare(entry, width: toolContentWidth(width)) {
                    collectionView?.bounds.width == width && toolPresentationEpoch == epoch
                }
                guard collectionView?.bounds.width == width, toolPresentationEpoch == epoch, !Task.isCancelled else { return }
                updateToolPreparationInputs(display)
                if case .turn(let published)? = entriesByID[entry.id],
                   published.noticeMeasurement != noticeRows.measurement(for: entry) {
                    retainedNoticeGeometryChanged = true
                }
            }
            guard entry.hasToolChips, let scope = toolPreparationScope(for: entry) else { continue }
            let waitForNewPins = entry.id == newestID
            guard needsToolEntryPreparation(entry, width: width, scope: scope,
                                            waitForNewPins: waitForNewPins, display: display) else { continue }
            let previous = toolPreparation(for: entry, width: width, scope: scope)
            let prepared = await toolRows.prepareEntry(entry, width: toolContentWidth(width), previous: previous,
                                                       preservingCallsIn: scope.drawnEntry,
                                                       waitForNewPins: waitForNewPins, display: display)
            guard collectionView?.bounds.width == width, toolPresentationEpoch == epoch,
                   display.drawGeneration == generation, !Task.isCancelled else { return }
            updateToolPreparationInputs(display)
            noteDisplayedToolRows()
            guard toolPreparationScope(for: entry) == scope else { continue }
            invalidateToolPreparationCheck(for: entry.id)
            stagedToolRows[entry.id] = (entry, scope, prepared)
        }
    }

    func prepareToolRowsAfterWidthChange(width: CGFloat) async -> Bool {
        guard width == toolWidth, settlingToolWidth else { return false }
        await prepareToolRows(currentEntries, width: width)
        return true
    }

    private func commitToolPresentations(for entries: [AlfonChatEntry], width: CGFloat) -> Set<String> {
        noteToolWidth(width)
        noteDisplayedToolRows()
        guard !stagedToolRows.isEmpty || settlingToolWidth else { return [] }
        var changed: Set<String> = []
        for entry in entries {
            guard let staged = stagedToolRows.removeValue(forKey: entry.id) else { continue }
            guard staged.entry == entry, toolPreparationScope(for: entry) == staged.scope else {
                invalidateToolPreparationCheck(for: entry.id)
                continue
            }
            let previous = preparedTools(for: entry, width: width)
            let current = heightCache.toolPresentation(for: entry.id, width: width)
            heightCache.setToolPresentation(toolRows.keepingCurrentFills(in: staged.presentation, current: current),
                                            for: entry.id, width: width)
            if previous != preparedTools(for: entry, width: width), entriesByID[entry.id] != nil { changed.insert(entry.id) }
            uncheckedToolEntryIDs.insert(entry.id)
            queueToolRecordCheck()
        }
        if settlingToolWidth {
            settlingToolWidth = false
            interimToolPresentations.removeAll()
            noteDisplayedToolRows()
        }
        return changed
    }

    /// Only a tap changes this state. Incoming text can never open a folded row.
    func toggleNotice(itemID: String, partKey: String? = nil) {
        guard case let .turn(previous) = entriesByID[itemID],
              let collectionView, let dataSource else { return }
        var message = previous
        if let partKey {
            guard message.hasFramedNotice(partKey: partKey) else { return }
            if !message.expandedFramedNoticeKeys.insert(partKey).inserted {
                message.expandedFramedNoticeKeys.remove(partKey)
            }
            expandedFramedNoticeKeys[itemID] = message.expandedFramedNoticeKeys.isEmpty ? nil : message.expandedFramedNoticeKeys
        } else {
            guard message.notice != nil else { return }
            message.noticeExpanded.toggle()
            if message.noticeExpanded { expandedNoticeIDs.insert(itemID) }
            else { expandedNoticeIDs.remove(itemID) }
        }
        let entry = AlfonChatEntry.turn(message)
        entriesByID[itemID] = entry
        currentEntries = currentEntries.map { $0.id == itemID ? entry : $0 }
        heightCache.invalidate(ids: [itemID])
        prepareHeights(for: collectionView.bounds.width, entries: [entry])
        var snapshot = dataSource.snapshot()
        snapshot.reconfigureItems([itemID])
        dataSource.apply(snapshot, animatingDifferences: false)
        collectionView.collectionViewLayout.invalidateLayout()
    }

    func collectionView(
        _ collectionView: UICollectionView, willDisplay cell: UICollectionViewCell,
        forItemAt indexPath: IndexPath
    ) {
        timeReveal.prepare(cell)
        if let pagingCell = cell as? TranscriptPagingIndicatorCell {
            (collectionView as? TranscriptCollectionView)?.displayedPagingCell = pagingCell
            pagingCell.setDisplaying(true)
        }
        if let itemID = dataSource?.itemIdentifier(for: indexPath) {
            if let row = cell as? TranscriptRowCell {
                if let morphing = morphingSent, itemShowingSent(id: morphing.id) == itemID {
                    // A cell coming on screen to draw the message the effect
                    // is drawing: shown only once the effect has shown the
                    // row, and placed by the effect in this same frame.
                    row.setSendMorphHidden(!morphing.rowShown)
                    morphingSent?.cell = row
                    morphingSent?.cellItemID = itemID
                    row.layoutIfNeeded()
                    morphing.rowDisplayed()
                } else {
                    row.setSendMorphHidden(false)
                }
            }
            if case .runOutcome = entriesByID[itemID], let cell = cell as? TranscriptRowCell {
                if displayedRunOutcome !== cell { displayedRunOutcome?.setRetryOutcomeDisplaying(false) }
                displayedRunOutcome = cell
                cell.setRetryOutcomeDisplaying(pageVisible)
            }
            // UIKit can prepare a cell before it becomes visible. Read again
            // in case the upload advanced without a visible cell to update.
            if let uploadProgressForRecord, let cell = cell as? TranscriptRowCell {
                switch entriesByID[itemID] {
                case .sent(let record), .heldSend(let record, _):
                    cell.applyAttachmentProgress(uploadProgressForRecord(record.id), for: itemID)
                default: break
                }
            }
            if thumbnailViewportReady, !settlingToolWidth { displayedToolIDs.insert(itemID) }
            requestMediaThumbnails(for: itemID)
            noteMessagesSeen([itemID])
        }
    }

    func collectionView(
        _ collectionView: UICollectionView, didEndDisplaying cell: UICollectionViewCell,
        forItemAt indexPath: IndexPath
    ) {
        if cell === displayedRunOutcome {
            displayedRunOutcome?.setRetryOutcomeDisplaying(false)
            displayedRunOutcome = nil
        }
        if let morphing = morphingSent, morphing.cell === cell {
            morphingSent?.cell = nil
            morphingSent?.cellItemID = nil
        }
        guard let pagingCell = cell as? TranscriptPagingIndicatorCell else { return }
        pagingCell.setDisplaying(false)
        if let list = collectionView as? TranscriptCollectionView, list.displayedPagingCell === pagingCell {
            list.displayedPagingCell = nil
        }
    }

    private func forwardThumbnail(_ reference: TranscriptAttachmentThumbnailReference, itemID: String) {
        guard thumbnailViewportReady, let collectionView,
              let indexPath = dataSource?.indexPath(for: itemID),
              let attributes = collectionView.layoutAttributesForItem(at: indexPath),
              attributes.frame.intersects(collectionView.bounds.insetBy(dx: 0, dy: -collectionView.bounds.height)) else { return }
        onRequestThumbnail?(reference)
    }

    private func requestMediaThumbnails(for itemID: String) {
        guard thumbnailViewportReady else { return }
        let demands: [TranscriptAttachmentThumbnailReference]
        switch entriesByID[itemID] {
        case .turn(let message): demands = TranscriptRowView.thumbnailDemands(for: message)
        case .message(let turn, let part): demands = part.videoThumbnailDemands(messageID: turn.messageID)
        default: return
        }
        for reference in demands {
            forwardThumbnail(reference, itemID: itemID)
        }
    }

    private func requestNearbyMediaThumbnails() {
        guard let collectionView else { return }
        let nearby = collectionView.bounds.insetBy(dx: 0, dy: -collectionView.bounds.height)
        for attributes in collectionView.collectionViewLayout.layoutAttributesForElements(in: nearby) ?? []
        where attributes.representedElementCategory == .cell {
            if let itemID = dataSource?.itemIdentifier(for: attributes.indexPath) { requestMediaThumbnails(for: itemID) }
        }
    }

    func collectionView(
        _ collectionView: UICollectionView,
        willDisplaySupplementaryView view: UICollectionReusableView,
        forElementKind elementKind: String, at indexPath: IndexPath
    ) {
        timeReveal.prepare(view)
    }

    /// Moves only the conversation's clearance, as `update` does when the
    /// rows and the live reply are unchanged. A draft's line change uses it:
    /// the bar moves, and nothing in the conversation is rebuilt. The insets
    /// apply even before the first snapshot, but the method returns false then
    /// because there is no scroll position to preserve yet.
    func updateInsets(topInset: CGFloat, bottomInset: CGFloat) -> Bool {
        guard let collectionView else { return false }
        let layout = collectionView.collectionViewLayout as? TranscriptExactFlowLayout
        let wasAtNewest = collectionView.sticksToBottom
        let insetChanged = collectionView.contentInset.bottom
            != bottomInset + TranscriptCollectionMetrics.edgePadding
            || collectionView.contentInset.top != topInset
        if insetChanged {
            let inset = UIEdgeInsets(
                top: topInset,
                left: 0,
                bottom: bottomInset + TranscriptCollectionMetrics.edgePadding,
                right: 0)
            collectionView.contentInset = inset
            collectionView.scrollIndicatorInsets = inset
        }
        guard currentVersion != nil else { return false }
        collectionView.holdVisibleBottom()
        if insetChanged && wasAtNewest {
            collectionView.clearPreservedAnchor()
            collectionView.sticksToBottom = true
            collectionView.positionAtNewest()
        }
        reportAtNewest(for: collectionView)
        layout?.releaseReplyFloorIfFilled()
        if insetChanged { reportToolDetailsViewport() }
        return true
    }

    private func wakeRoomTitles(for id: String, roomIDs: [String]) -> [String: String] {
        guard !roomIDs.isEmpty else { return [:] }
        var titles = wakeRoomTitlesByID[id] ?? [:]
        for roomID in Set(roomIDs) where titles[roomID] == nil {
            if let title = linkScope?.wakeRoomTitle?(roomID), !title.isEmpty { titles[roomID] = title }
        }
        if !titles.isEmpty { wakeRoomTitlesByID[id] = titles }
        return titles
    }

    func setWakeRoomTitleObservationActive(_ active: Bool) {
        guard observesWakeRoomTitles != active else { return }
        observesWakeRoomTitles = active
        if active {
            observeMissingWakeRoomTitles()
        } else {
            wakeRoomTitleObservation = nil
            requestedWakeRoomList = false
        }
    }

    private func observeMissingWakeRoomTitles() {
        guard observesWakeRoomTitles, wakeRoomTitleObservation == nil,
              let resolve = linkScope?.wakeRoomTitle, let dataSource else { return }
        let pending = currentEntries.indices.compactMap { index -> (Int, Set<String>)? in
            let missing = currentEntries[index].missingWakeRoomIDs
            return missing.isEmpty ? nil : (index, missing)
        }
        guard !pending.isEmpty else { return }

        let roomIDs = pending.reduce(into: Set<String>()) { $0.formUnion($1.1) }
        let observation = UUID()
        wakeRoomTitleObservation = observation
        let titles = withObservationTracking {
            Dictionary(uniqueKeysWithValues: roomIDs.compactMap { roomID -> (String, String)? in
                guard let title = resolve(roomID), !title.isEmpty else { return nil }
                return (roomID, title)
            })
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, wakeRoomTitleObservation == observation else { return }
                wakeRoomTitleObservation = nil
                observeMissingWakeRoomTitles()
            }
        }

        let changed = pending.compactMap { index, missing -> String? in
            let found = titles.filter { missing.contains($0.key) }
            guard !found.isEmpty else { return nil }
            let id = currentEntries[index].id
            let entry = currentEntries[index].withWakeRoomTitles(found)
            wakeRoomTitlesByID[id, default: [:]].merge(found) { known, _ in known }
            currentEntries[index] = entry
            entriesByID[id] = entry
            if entry.missingWakeRoomIDs.isEmpty { unresolvedWakeRoomRows.remove(id) }
            return id
        }
        if !changed.isEmpty, let collectionView {
            // The room's name takes its placeholder's line, so the height
            // shouldn't change. The renamed rows are measured again anyway,
            // like every row a snapshot applies, so none is drawn at a height
            // taken from different text. Rows that kept their entry stay cached.
            heightCache.invalidate(ids: changed)
            prepareHeights(for: collectionView.bounds.width, entries: currentEntries)
            var snapshot = dataSource.snapshot()
            snapshot.reconfigureItems(changed)
            dataSource.apply(snapshot, animatingDifferences: false)
        }
        if titles.count == roomIDs.count {
            wakeRoomTitleObservation = nil
        } else if !requestedWakeRoomList, let request = linkScope?.requestWakeRoomList {
            requestedWakeRoomList = true
            request()
        }
    }

    func update(
        entries incomingEntries: [AlfonChatEntry],
        version newVersion: ChatDrawVersion,
        topInset: CGFloat,
        bottomInset: CGFloat,
        scrollToNewestRequest: Int,
        roomHandover: CGFloat = 0,
        toolDetails newToolDetails: ToolContextDetailsStore? = nil,
        transcriptPage: Int = 0,
        tail: ChatTailChange? = nil,
        preferVisibleAnchor: Bool = false,
        anchorEvenAtNewest: Bool = false
    ) {
        guard let collectionView else { return }
        if morphingSent != nil, let currentVersion,
           currentVersion.epoch != newVersion.epoch {
            // Replacing the held history can move the offset by the height of
            // the old transcript, not just the height of the sent row.
            collectionView.cancelSendSlide()
        }
        let scrollRequested = handledScrollRequest.map {
            $0 != scrollToNewestRequest
        } ?? false
        // A chat showing call details numbers its pages by transcript
        // revision, so every arrival is a new page. The append below still
        // fits it: applying the snapshot suspends the details' viewport and
        // reports it again for the new page, as a full update does.
        if !preferVisibleAnchor, roomHandover == 0,
           let appended = appendedEntries(incomingEntries, version: newVersion, tail: tail,
                                           width: collectionView.bounds.width, toolDetails: newToolDetails),
           let tail {
            let inset = UIEdgeInsets(top: topInset, left: 0,
                bottom: bottomInset + TranscriptCollectionMetrics.edgePadding, right: 0)
            let unchangedViewport = handledScrollRequest == scrollToNewestRequest && collectionView.contentInset == inset
            // A send goes straight to newest with the cleared composer's inset.
            // That needs no measurement or reconfiguration of retained rows. A
            // level's closing lines come off the end and go back, unchanged,
            // below the sent row.
            var sendViewport: (request: Int, inset: UIEdgeInsets)?
            if scrollRequested, case .sent? = appended.first,
               appended.dropFirst().map(\.id) == tail.removed.map(\.id),
               appended.dropFirst().allSatisfy({ entriesByID[$0.id] == $0 }) {
                sendViewport = (scrollToNewestRequest, inset)
            }
            if unchangedViewport || sendViewport != nil {
                let page = toolDetailsPage
                toolDetailsPage = transcriptPage
                if applyAppendedEntries(appended, removing: tail.removed, version: newVersion,
                                        sendViewport: sendViewport, to: collectionView) { return }
                toolDetailsPage = page
            }
        }
        // Older rows drawn above the reader, with nothing else changed.
        if !preferVisibleAnchor, !scrollRequested, roomHandover == 0,
           toolDetailsPage == transcriptPage,
           collectionView.contentInset == UIEdgeInsets(top: topInset, left: 0,
               bottom: bottomInset + TranscriptCollectionMetrics.edgePadding, right: 0),
           let prepended = prependedEntries(incomingEntries, version: newVersion,
                                            width: collectionView.bounds.width, toolDetails: newToolDetails),
           applyPrependedEntries(prepended, version: newVersion, to: collectionView) {
            return
        }
        let toolDetailsChanged = toolDetails !== newToolDetails
        let toolDetailsPageChanged = toolDetailsPage != transcriptPage
        if toolDetailsPageChanged || toolDetailsChanged { toolDetails?.suspendViewport() }
        toolDetails = newToolDetails
        toolDetailsPage = transcriptPage
        var noticeGeometryChanged = false
        let newEntries = mediaLayout.applying(to: incomingEntries).map { entry -> AlfonChatEntry in
            let measured = collectionEntry(entry)
            if case .turn(let message) = measured, message.mayHaveWakeRecord,
               case .turn(let previous)? = entriesByID[entry.id], previous.noticeMeasurement != message.noticeMeasurement {
                noticeGeometryChanged = true
            }
            return measured
        }
        retainedNoticeGeometryChanged = false
        #if DEBUG
        defer { didUpdateForTesting?() }
        #endif
        let layout = collectionView.collectionViewLayout as? TranscriptExactFlowLayout
        // `roomHandover` is the room the thinking bubble held above the message
        // bar, which `bottomInset` no longer includes. The reply takes it: the
        // content keeps at least its old height plus that room, so a first
        // chunk shorter than the room fills it without moving anything, and
        // only text beyond it pushes the conversation up, as streamed text
        // always does. Nothing moves down.
        if roomHandover > 0, let layout {
            layout.replyFloorHeight = layout.collectionViewContentSize.height + roomHandover
            // Publish the taller content before reducing the inset. Otherwise
            // the scroll view clamps its offset and briefly reports leaving newest.
            collectionView.layoutIfNeeded()
        }
        let finishRoomHandover: () -> Void = { layout?.releaseReplyFloorIfFilled() }
        let forceNewest = scrollRequested
        // Only the reader's own latch counts, not where the view happens to
        // sit. Content getting shorter can leave a reader who scrolled up at
        // its end without their doing; counting that as being at the newest
        // would pin the view to the bottom on the next change, a jump by the
        // live text's whole height.
        let wasAtNewest = collectionView.sticksToBottom
        let insetChanged = collectionView.contentInset.bottom
            != bottomInset + TranscriptCollectionMetrics.edgePadding
            || collectionView.contentInset.top != topInset
        let width = collectionView.bounds.width
        let remeasuredTools = commitToolPresentations(for: incomingEntries, width: width)
        let widthChangedTools = toolWidthChangedIDs
        let reconfiguredTools = remeasuredTools.union(refilledToolIDs).union(widthChangedTools)
        refilledToolIDs.removeAll()
        toolWidthChangedIDs.removeAll()
        let contentChanged = currentVersion != newVersion || toolDetailsChanged
            || !reconfiguredTools.isEmpty || noticeGeometryChanged
        let previousFooterHeight = footerHeight
        prepareApprovals(newVersion.approvals, width: width)
        prepareSummarizerHeight(width: width)

        handledScrollRequest = scrollToNewestRequest

        if insetChanged {
            let inset = UIEdgeInsets(
                top: topInset,
                left: 0,
                bottom: bottomInset + TranscriptCollectionMetrics.edgePadding,
                right: 0)
            collectionView.contentInset = inset
            collectionView.scrollIndicatorInsets = inset
        }
        // Before any row or the live text changes, so nothing below can make
        // the content shorter than what a reader scrolled up has on screen.
        collectionView.holdVisibleBottom()

        guard contentChanged else {
            let footerChanged = layout?.setLiveFooterHeight(footerHeight) ?? (previousFooterHeight != footerHeight)
            if footerChanged {
                refreshFooter()
                if layout == nil { collectionView.collectionViewLayout.invalidateLayout() }
                collectionView.setNeedsLayout()
            }
            if forceNewest || ((footerChanged || insetChanged) && wasAtNewest) {
                collectionView.clearPreservedAnchor()
                collectionView.sticksToBottom = true
                collectionView.positionAtNewest()
            }
            reportAtNewest(for: collectionView)
            finishRoomHandover()
            if toolDetailsPageChanged || footerChanged || insetChanged { reportToolDetailsViewport() }
            return
        }

        let newIDs = newEntries.map(\.id)
        let previousEntries = entriesByID
        let newPreparedToolCellIDs = Set(newEntries.lazy.filter {
            $0.hasToolChips && !self.preparedTools(for: $0, width: width).isEmpty
        }.map(\.id))
        var reloadedIDs: [String] = []
        let changedIDs = newEntries.compactMap { entry -> String? in
            let id = entry.id
            guard let previous = previousEntries[id] else {
                heightCache.invalidateIfEntryChanged(for: entry, width: width)
                return nil
            }
            let foldTextSizeChanged = currentVersion?.textSize != newVersion.textSize
            let entryChanged: Bool
            if case .fold = entry { entryChanged = previous != entry || foldTextSizeChanged }
            else { entryChanged = previous != entry }
            // Reconfiguration retains the existing cell. A change in its
            // registration requires a replacement, even if the words match.
            let toolShapeChanged = preparedToolCellIDs.contains(id) != newPreparedToolCellIDs.contains(id)
            let textShapeChanged = entryChanged
                && TranscriptRowView.textShape(of: previous) != TranscriptRowView.textShape(of: entry)
            if entryChanged, case .fold(let next) = entry {
                // A rekey changes the call's context lookup, not its cell or layout.
                guard !foldTextSizeChanged, case .fold(let old) = previous,
                      next.changesOnlyItsMessage(from: old) else {
                    reloadedIDs.append(id)
                    return nil
                }
            }
            if toolShapeChanged || textShapeChanged || previous.drawsReplyBubble != entry.drawsReplyBubble {
                reloadedIDs.append(id)
                return nil
            }
            return entryChanged || (toolDetailsChanged && entry.hasToolChips) ? id : nil
        }
        let insertsPagingIndicator = newEntries.first == .loadingOlder
            && currentEntries.first != .loadingOlder
        let isPrepending = !insertsPagingIndicator
            && TranscriptCollectionMetrics.isPurePrepend(oldIDs: currentIDs, newIDs: newIDs)

        let stationary = firstVisibleItem(
            in: collectionView,
            committedItemCount: currentIDs.count,
            isRetained: Set(newIDs).contains)
        // A level or text-size change redraws every row; a reader following the
        // newest keeps following it, so the newest row stays above the message
        // box. Only a row the reader acted on holds its place over the newest.
        let keepAtNewest = forceNewest || (wasAtNewest && !isPrepending && (!preferVisibleAnchor || !anchorEvenAtNewest || stationary == nil))
        // A reader who isn't following the newest keeps the first row they can
        // see where it is, whatever else changed: rows inserted, removed or
        // re-measured above it, a prepended page, a filter change, live text
        // replaced by its saved turn. The row is put back by identity once the
        // snapshot applies, because UIKit moves the offset itself while applying
        // a snapshot that inserts or removes rows above the visible ones, and
        // adding up the height changes above the row can't see that move.
        if !keepAtNewest, let stationary {
            collectionView.preserve(
                itemID: stationary.id,
                distanceFromTop: stationary.distanceFromTop)
        } else {
            collectionView.clearPreservedAnchor()
        }

        // First-paint height warmup precedes the first snapshot and can have
        // measured tool entries before the details preference was installed.
        let premeasuredWithoutDetails = toolDetailsChanged ? newEntries.filter {
            $0.hasToolChips && previousEntries[$0.id] == nil
        }.map(\.id) : []
        let richSettled = takeSettledReplies()
        heightCache.invalidate(ids: Array(Set(changedIDs).union(reloadedIDs).union(remeasuredTools)
            .union(widthChangedTools).union(premeasuredWithoutDetails)))
        // Drops preparations whose words changed out from under them; the
        // preparation itself checks the words again before it answers, so a
        // changed turn never draws stale geometry.
        richReplies.noteApplied(newEntries)
        prepareHeights(for: width, entries: newEntries)

        entriesByID = Dictionary(
            uniqueKeysWithValues: newEntries.map { ($0.id, $0) })
        preparedToolCellIDs = newPreparedToolCellIDs

        var snapshot = NSDiffableDataSourceSnapshot<Section, String>()
        snapshot.appendSections([.transcript])
        snapshot.appendItems(newIDs)
        // Rows a rich preparation settled since the last snapshot render
        // again, so they pick up their prepared model; the row skips the
        // rebuild when nothing about it changed.
        // A preparation can settle for a row this snapshot no longer holds
        // (another agent's chat, a filtered or replaced row); reconfiguring
        // an id the snapshot lacks raises UIKit's inconsistency exception.
        let richReconfigured = richSettled.intersection(newIDs).intersection(previousEntries.keys)
        let reconfiguredIDs = Set(changedIDs).union(richReconfigured)
            .union(reconfiguredTools.intersection(newIDs).intersection(previousEntries.keys)).subtracting(reloadedIDs)
        if !reloadedIDs.isEmpty { snapshot.reloadItems(reloadedIDs) }
        if !reconfiguredIDs.isEmpty { snapshot.reconfigureItems(Array(reconfiguredIDs)) }
        #if DEBUG
        didReloadTranscriptEntriesForTesting?(Set(snapshot.reloadedItemIdentifiers))
        didReconfigureTranscriptEntriesForTesting?(Set(snapshot.reconfiguredItemIdentifiers))
        #endif

        let firstSnapshot = currentVersion == nil
        currentEntries = newEntries
        toolEntriesByCallKey.removeAll(keepingCapacity: true)
        indexToolEntries(newEntries, previous: previousEntries)
        checkedToolPreparationRows = checkedToolPreparationRows.filter { entriesByID[$0.key] != nil }
        if readyToolWindow?.version != newVersion { readyToolWindow = nil }
        currentIDs = newIDs
        currentVersion = newVersion
        committedWidth = width
        committedToolDesign = toolDisplay?.designRevision
        committedToolGeneration = toolDisplay?.drawGeneration
        committedNoticeTextSize = RichTextStyleTable.contentSizeCategory
        wakeRoomRowCount = newEntries.reduce(0) { $0 + (Self.hasWakeRooms($1) ? 1 : 0) }
        unresolvedWakeRoomRows = Set(newEntries.compactMap { entry -> String? in
            entry.missingWakeRoomIDs.isEmpty ? nil : entry.id
        })
        layout?.setLiveFooterHeight(footerHeight)
        refreshFooter()
        collectionView.collectionViewLayout.invalidateLayout()
        let completion = willApplyTranscriptSnapshot(in: collectionView, keepAtNewest: keepAtNewest,
                                                     finishRoomHandover: finishRoomHandover)
        guard let dataSource else { return }
        let applyStart = snapshotApplyStart()
        // Applying a diff makes cells for the rows at the old offset before
        // the completion moves the list; when most rows are new, as after a
        // level change, those are a screen of rows thrown away. A reload makes
        // the cells in the next layout pass, after the move.
        let inserted = newIDs.reduce(0) { previousEntries[$1] == nil ? $0 + 1 : $0 }
        let mostlyNew = inserted * 2 > newIDs.count
        if firstSnapshot || mostlyNew {
            collectionView.movesBeforeMakingCells = true
            dataSource.applySnapshotUsingReloadData(snapshot, completion: completion)
        } else {
            dataSource.apply(snapshot, animatingDifferences: false, completion: completion)
        }
        noteSnapshotApply(since: applyStart)
        if !uncheckedToolEntryIDs.isEmpty || newEntries.contains(where: { previousEntries[$0.id] == nil }) {
            queueToolRecordCheck()
        }
    }

    func appendedEntries(
        _ entries: [AlfonChatEntry], version: ChatDrawVersion, tail: ChatTailChange?, width: CGFloat,
        toolDetails: ToolContextDetailsStore?
    ) -> [AlfonChatEntry]? {
        guard let tail, let previous = currentVersion, previous.number == tail.predecessor,
              previous.epoch == version.epoch, previous.textSize == version.textSize,
              previous.approvals == nil, version.approvals == nil,
              previous.renderWindow == version.renderWindow,
              tail.firstChanged == currentIDs.count, tail.removed.count <= currentIDs.count,
              tail.firstChanged - tail.removed.count <= entries.count,
              tail.removed.allSatisfy({ currentIDs.indices.contains($0.index) && currentIDs[$0.index] == $0.id }),
              width > 0, width == committedWidth, width == toolWidth, self.toolDetails === toolDetails,
              committedToolDesign == toolDisplay?.designRevision, committedToolGeneration == toolDisplay?.drawGeneration,
              committedNoticeTextSize == RichTextStyleTable.contentSizeCategory, !retainedNoticeGeometryChanged,
              unresolvedWakeRoomRows.isEmpty,
              !settlingToolWidth, refilledToolIDs.isEmpty, toolWidthChangedIDs.isEmpty
        else { return nil }
        let appended = Array(entries[(tail.firstChanged - tail.removed.count)...])
        let ids = Set(appended.map(\.id))
        let removedIDs = Set(tail.removed.map(\.id))
        guard ids.count == appended.count, ids.allSatisfy({ entriesByID[$0] == nil || removedIDs.contains($0) }),
              stagedToolRows.keys.allSatisfy(ids.contains) else { return nil }
        return appended
    }

    /// The rows the window drew above the drawn ones, when that is the only
    /// change: the rows below them are the drawn ones. Nil sends the change
    /// through the full update.
    func prependedEntries(
        _ entries: [AlfonChatEntry], version: ChatDrawVersion, width: CGFloat,
        toolDetails: ToolContextDetailsStore?
    ) -> [AlfonChatEntry]? {
        let added = entries.count - currentIDs.count
        guard added > 0, let previous = currentVersion, previous.number == version.number,
              previous.renderWindow != version.renderWindow,
              previous.epoch == version.epoch, previous.textSize == version.textSize, previous.approvals == version.approvals,
              !currentIDs.isEmpty,
              width > 0, width == committedWidth, width == toolWidth, self.toolDetails === toolDetails,
              committedToolDesign == toolDisplay?.designRevision, committedToolGeneration == toolDisplay?.drawGeneration,
              committedNoticeTextSize == RichTextStyleTable.contentSizeCategory, !retainedNoticeGeometryChanged,
              unresolvedWakeRoomRows.isEmpty, stagedToolRows.isEmpty,
              !settlingToolWidth, refilledToolIDs.isEmpty, toolWidthChangedIDs.isEmpty
        else { return nil }
        return Array(entries[..<added])
    }

    private func collectionEntry(_ entry: AlfonChatEntry) -> AlfonChatEntry {
        // A room post's arrival names its room by the title the room list has.
        if case .fold = entry, !entry.wakeRoomIDs.isEmpty {
            return entry.withWakeRoomTitles(wakeRoomTitles(for: entry.id, roomIDs: entry.wakeRoomIDs))
        }
        guard case var .turn(message) = entry else { return entry }
        if let keys = expandedFramedNoticeKeys[entry.id] { message.expandedFramedNoticeKeys = keys }
        guard message.mayHaveWakeRecord else { return .turn(message) }
        if message.notice != nil { message.noticeExpanded = expandedNoticeIDs.contains(entry.id) }
        message.noticeMeasurement = noticeRows.measurement(for: entry)
        message.wakeRoomTitles = wakeRoomTitles(for: entry.id, roomIDs: message.wakeRoomIDs)
        return .turn(message)
    }

    private static func hasWakeRooms(_ entry: AlfonChatEntry) -> Bool {
        !entry.wakeRoomIDs.isEmpty
    }

    private func applyAppendedEntries(
        _ incoming: [AlfonChatEntry], removing removed: [ChatTailChange.Row],
        version: ChatDrawVersion, sendViewport: (request: Int, inset: UIEdgeInsets)?,
        to collectionView: TranscriptCollectionView
    ) -> Bool {
        guard let dataSource else { return false }
        #if DEBUG
        defer { didUpdateForTesting?() }
        #endif
        let width = collectionView.bounds.width
        let entries = mediaLayout.applying(to: incoming).map(collectionEntry)
        let ids = entries.map(\.id)
        let incomingIDs = Set(ids)
        let removedIDs = Set(removed.map(\.id))
        let richSettled = takeSettledReplies()
        let richReconfigured = richSettled.filter { entriesByID[$0] != nil && !removedIDs.contains($0) }
        currentVersion = version
        if readyToolWindow?.version != version { readyToolWindow = nil }
        guard !ids.isEmpty || !removed.isEmpty || !richReconfigured.isEmpty else { return true }
        let keepAtNewest = sendViewport != nil || collectionView.sticksToBottom
        if let sendViewport {
            handledScrollRequest = sendViewport.request
            if collectionView.contentInset != sendViewport.inset {
                collectionView.contentInset = sendViewport.inset
                collectionView.scrollIndicatorInsets = sendViewport.inset
            }
        }
        collectionView.holdVisibleBottom()
        if !keepAtNewest, let stationary = firstVisibleItem(in: collectionView,
            committedItemCount: currentIDs.count, isRetained: { !removedIDs.contains($0) || incomingIDs.contains($0) }) {
            collectionView.preserve(itemID: stationary.id, distanceFromTop: stationary.distanceFromTop)
        } else {
            collectionView.clearPreservedAnchor()
        }
        _ = commitToolPresentations(for: incoming, width: width)
        // The change takes the tail's rows off and puts them back after the
        // new ones. A row that comes back with the same entry, such as the
        // empty line that ends the chat, keeps its cell; only a row whose
        // entry or tool preparation changed is drawn again.
        let unchangedReplaced = Set(entries.lazy.filter { entry in
            removedIDs.contains(entry.id) && !entry.hasToolChips && !richSettled.contains(entry.id)
                && !self.preparedToolCellIDs.contains(entry.id) && self.entriesByID[entry.id] == entry
        }.map(\.id))
        for entry in entries {
            heightCache.invalidateIfEntryChanged(for: entry, width: width)
            if entry.hasToolChips, !preparedTools(for: entry, width: width).isEmpty {
                preparedToolCellIDs.insert(entry.id)
            }
        }
        prepareHeights(for: width, appending: entries)
        for row in removed.sorted(by: { $0.index > $1.index }) {
            let entry = currentEntries.remove(at: row.index)
            unindexToolEntry(entry, id: row.id)
            invalidateToolPreparationCheck(for: row.id)
            currentIDs.remove(at: row.index)
            entriesByID.removeValue(forKey: row.id)
            unresolvedWakeRoomRows.remove(row.id)
            preparedToolCellIDs.remove(row.id)
            displayedToolIDs.remove(row.id)
            if Self.hasWakeRooms(entry) { wakeRoomRowCount -= 1 }
        }
        for entry in entries {
            entriesByID[entry.id] = entry
            if Self.hasWakeRooms(entry) { wakeRoomRowCount += 1 }
            if !entry.missingWakeRoomIDs.isEmpty { unresolvedWakeRoomRows.insert(entry.id) }
        }
        currentEntries.append(contentsOf: entries)
        indexToolEntries(entries)
        if !uncheckedToolEntryIDs.isEmpty { queueToolRecordCheck() }
        currentIDs.append(contentsOf: ids)

        var snapshot = dataSource.snapshot()
        if !removed.isEmpty { snapshot.deleteItems(removed.map(\.id)) }
        snapshot.appendItems(ids)
        let replaced = incomingIDs.intersection(removedIDs).subtracting(unchangedReplaced)
        if !replaced.isEmpty { snapshot.reloadItems(Array(replaced)) }
        if !richReconfigured.isEmpty { snapshot.reconfigureItems(Array(richReconfigured)) }
        #if DEBUG
        tailSnapshotsForTesting += 1
        didReloadTranscriptEntriesForTesting?(replaced)
        didReconfigureTranscriptEntriesForTesting?(Set(richReconfigured))
        #endif
        let replyLayout = sendViewport == nil ? nil : collectionView.collectionViewLayout as? TranscriptExactFlowLayout
        let completion = willApplyTranscriptSnapshot(in: collectionView, keepAtNewest: keepAtNewest,
                                                      keepsExistingPin: sendViewport == nil) {
            replyLayout?.releaseReplyFloorIfFilled()
        }
        let applyStart = snapshotApplyStart()
        dataSource.apply(snapshot, animatingDifferences: false, completion: completion)
        noteSnapshotApply(since: applyStart)
        return true
    }

    /// Inserts rows the window drew above the drawn ones and leaves the rest.
    /// The full update walks, compares and re-registers every drawn row, so a
    /// block of older rows cost more the longer the reader had scrolled up;
    /// here it costs the new rows only.
    private func applyPrependedEntries(
        _ incoming: [AlfonChatEntry], version: ChatDrawVersion, to collectionView: TranscriptCollectionView
    ) -> Bool {
        guard let dataSource, let firstHeld = currentIDs.first else { return false }
        let width = collectionView.bounds.width
        let entries = mediaLayout.applying(to: incoming).map(collectionEntry)
        let ids = entries.map(\.id)
        guard Set(ids).count == ids.count, ids.allSatisfy({ entriesByID[$0] == nil }) else { return false }
        #if DEBUG
        defer { didUpdateForTesting?() }
        #endif
        let richReconfigured = takeSettledReplies().filter { entriesByID[$0] != nil }
        currentVersion = version
        if readyToolWindow?.version != version { readyToolWindow = nil }
        collectionView.holdVisibleBottom()
        let keepAtNewest = collectionView.sticksToBottom
        if !keepAtNewest, let stationary = firstVisibleItem(in: collectionView,
            committedItemCount: currentIDs.count, isRetained: { _ in true }) {
            collectionView.preserve(itemID: stationary.id, distanceFromTop: stationary.distanceFromTop)
        } else {
            collectionView.clearPreservedAnchor()
        }
        _ = commitToolPresentations(for: incoming, width: width)
        for entry in entries {
            heightCache.invalidateIfEntryChanged(for: entry, width: width)
            if entry.hasToolChips, !preparedTools(for: entry, width: width).isEmpty {
                preparedToolCellIDs.insert(entry.id)
            }
        }
        prepareHeights(for: width, appending: entries)
        for entry in entries {
            entriesByID[entry.id] = entry
            if Self.hasWakeRooms(entry) { wakeRoomRowCount += 1 }
            if !entry.missingWakeRoomIDs.isEmpty { unresolvedWakeRoomRows.insert(entry.id) }
        }
        currentEntries.insert(contentsOf: entries, at: 0)
        currentIDs.insert(contentsOf: ids, at: 0)
        indexToolEntries(entries)
        if !uncheckedToolEntryIDs.isEmpty { queueToolRecordCheck() }

        var snapshot = dataSource.snapshot()
        snapshot.insertItems(ids, beforeItem: firstHeld)
        if !richReconfigured.isEmpty { snapshot.reconfigureItems(Array(richReconfigured)) }
        #if DEBUG
        headSnapshotsForTesting += 1
        didReconfigureTranscriptEntriesForTesting?(Set(richReconfigured))
        #endif
        let completion = willApplyTranscriptSnapshot(in: collectionView, keepAtNewest: keepAtNewest) {}
        let applyStart = snapshotApplyStart()
        dataSource.apply(snapshot, animatingDifferences: false, completion: completion)
        noteSnapshotApply(since: applyStart)
        return true
    }

    private func snapshotApplyStart() -> UInt64? {
        #if DEBUG
        if didApplySnapshotForTesting != nil { return clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) }
        #endif
        return nil
    }

    private func noteSnapshotApply(since start: UInt64?) {
        #if DEBUG
        if let start {
            didApplySnapshotForTesting?(Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start) / 1e6)
        }
        #endif
    }

    private func willApplyTranscriptSnapshot(
        in collectionView: TranscriptCollectionView, keepAtNewest: Bool, keepsExistingPin: Bool = false,
        finishRoomHandover: @escaping () -> Void
    ) -> () -> Void {
        collectionView.allowsEndReporting = false
        collectionView.allowsOlderLoading = false

        // Initial snapshot layout briefly realizes rows at the old offset. Wait
        // for the viewport's final position so those temporary rows do not start
        // photo downloads.
        thumbnailViewportReady = false
        toolDetails?.suspendViewport()
        thumbnailSnapshotGeneration &+= 1
        let thumbnailGeneration = thumbnailSnapshotGeneration

        return { [weak self, weak collectionView] in
            guard let self, let collectionView else { return }
            collectionView.allowsOlderLoading = true
            if keepAtNewest {
                collectionView.clearPreservedAnchor()
                collectionView.sticksToBottom = true
                if keepsExistingPin { collectionView.finishFollowingNewest() }
                else { collectionView.positionAtNewest() }
            } else {
                collectionView.setNeedsLayout()
                collectionView.layoutIfNeeded()
                collectionView.clearPreservedAnchor()
            }
            collectionView.allowsEndReporting = true
            goOnWithJump()
            self.reportAtNewest(for: collectionView)
            self.reportVisibleSentIfNeeded()
            self.observeTop(of: collectionView)
            if self.wakeRoomRowCount > 0 { self.observeMissingWakeRoomTitles() }
            finishRoomHandover()
            if self.thumbnailSnapshotGeneration == thumbnailGeneration {
                self.thumbnailViewportReady = true
                self.noteDisplayedToolRows()
                self.requestNearbyMediaThumbnails()
                self.reportToolDetailsViewport()
            }
        }

    }

    /// Scrolls to a row, and answers whether it is drawn already. One that
    /// isn't yet is scrolled to by the update that draws it.
    @discardableResult
    func jump(to entryID: String) -> Bool {
        endJump()
        pendingQuotedEntry = entryID
        afterJump(.seconds(5)) { $0.endJump() }
        return goOnWithJump()
    }

    /// The person or something newer decides where the list goes.
    func endJump() {
        pendingQuotedEntry = nil
        jumpScrolls = false
        jumpTimer?.cancel()
        jumpTimer = nil
    }

    private func afterJump(_ wait: Duration, _ act: @escaping @MainActor (TranscriptCollectionController) -> Void) {
        jumpTimer?.cancel()
        jumpTimer = Task { [weak self] in
            try? await Task.sleep(for: wait)
            if !Task.isCancelled, let self { act(self) }
        }
    }

    /// Begins to scroll as soon as the row is drawn. An update keeps the rows in
    /// sight where they are, which stops a scroll on its way. The next step of
    /// the jump then goes straight to the row: updates can come one after
    /// another for as long as the chat reads, and no scroll would ever arrive.
    @discardableResult
    private func goOnWithJump() -> Bool {
        guard let pendingQuotedEntry, let collectionView,
              let indexPath = dataSource?.indexPath(for: pendingQuotedEntry) else { return false }
        guard !jumpScrolls else {
            arrive()
            return true
        }
        collectionView.clearPreservedAnchor()
        collectionView.sticksToBottom = false
        toolDetails?.suspendViewport()
        jumpScrolls = true
        // UIKit doesn't say when a scroll was stopped, or had nowhere to go.
        afterJump(.seconds(1)) { $0.arrive() }
        collectionView.scrollToItem(at: indexPath, at: .centeredVertically, animated: true)
        return true
    }

    /// Ends a jump at its row, wherever the scroll has got to.
    private func arrive() {
        guard jumpScrolls else { return }
        if let pendingQuotedEntry, let collectionView, let indexPath = dataSource?.indexPath(for: pendingQuotedEntry) {
            collectionView.clearPreservedAnchor()
            collectionView.sticksToBottom = false
            collectionView.scrollToItem(at: indexPath, at: .centeredVertically, animated: false)
        }
        endJump()
        // On the way, only the row it leads to counted as in sight.
        onSightChanged?()
    }

    private func selectImage(_ source: TranscriptImageSource) {
        guard let collectionView, let window = collectionView.window else { return }
        let identity = source.identity
        onSelectImage?(TranscriptImageSelection(
            source: source,
            sourceView: { [weak self, weak window] in
                guard let self, let window else { return nil }
                return self.liveThumbnail(for: identity, in: window)
            }))
    }

    /// The thumbnail of the image `identity` as the transcript draws it now,
    /// or nil when none is on screen. Layout runs first, so rows that arrived
    /// or moved since the last pass are where they will be drawn. A thumbnail
    /// counts as on screen when part of it shows between the navigation bar
    /// and the message bar.
    func liveThumbnail(
        for identity: TranscriptImageSource.Identity,
        in window: UIWindow
    ) -> UIView? {
        guard let collectionView else { return nil }
        collectionView.layoutIfNeeded()
        let visible = collectionView.bounds.inset(by: collectionView.adjustedContentInset)
        for case let cell as TranscriptRowCell in collectionView.visibleCells {
            guard let thumbnail = cell.thumbnail(for: identity, in: window) else { continue }
            let frame = thumbnail.convert(thumbnail.bounds, to: collectionView)
            return frame.intersects(visible) ? thumbnail : nil
        }
        return nil
    }

    /// The image the full-screen viewer shows. Its thumbnail isn't drawn
    /// while the viewer is open, so the image is never on screen twice. It is
    /// held by identity rather than by view, so a row rebuilt or a cell reused
    /// for that image while the viewer is open leaves it undrawn too.
    var hiddenImageIdentity: TranscriptImageSource.Identity? {
        didSet {
            guard hiddenImageIdentity != oldValue, let collectionView else { return }
            for case let cell as TranscriptRowCell in collectionView.subviews {
                cell.hiddenImageIdentity = hiddenImageIdentity
            }
        }
    }

    /// A deliberate jump to the end, issued directly rather than waiting for a
    /// content update that may never come.
    func requestScrollToNewest() {
        guard let collectionView else { return }
        collectionView.clearPreservedAnchor()
        collectionView.sticksToBottom = true
        toolDetails?.suspendViewport()
        collectionView.positionAtNewest(animated: true)
        reportAtNewest(for: collectionView)
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        guard let collectionView = scrollView as? TranscriptCollectionView else { return }
        collectionView.clearPreservedAnchor()
        collectionView.sticksToBottom = false
        collectionView.noteDragBegan()
        endJump()
        toolDetails?.suspendViewport()
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard let collectionView = scrollView as? TranscriptCollectionView else { return }
        if collectionView.isTracking || collectionView.isDragging
            || collectionView.isDecelerating {
            collectionView.noteMomentum()
        }
        reportAtNewest(for: collectionView)
        observeTop(of: collectionView)
        noteSight(of: collectionView)
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate: Bool) {
        guard !willDecelerate,
              let collectionView = scrollView as? TranscriptCollectionView else { return }
        collectionView.sticksToBottom = collectionView.isAtNewest
        reportAtNewest(for: collectionView)
        reportToolDetailsViewport()
        collectionView.reportRestIfAtNewest()
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        guard let collectionView = scrollView as? TranscriptCollectionView else { return }
        collectionView.sticksToBottom = collectionView.isAtNewest
        reportAtNewest(for: collectionView)
        reportToolDetailsViewport()
        collectionView.reportRestIfAtNewest()
    }

    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
        arrive()
        reportToolDetailsViewport()
    }

    func reportToolDetailsViewport() {
        guard toolDetails != nil, thumbnailViewportReady, let collectionView,
              !collectionView.isHidden, collectionView.window != nil,
              !collectionView.isDragging, !collectionView.isDecelerating,
              let onToolDetailsViewport else { return }
        let viewport = collectionView.bounds.inset(by: collectionView.adjustedContentInset)
        guard !viewport.isEmpty else { return }
        let ids = collectionView.indexPathsForVisibleItems.sorted().flatMap { indexPath -> [String] in
            guard let cell = collectionView.cellForItem(at: indexPath) as? TranscriptRowCell else { return [] }
            cell.layoutIfNeeded()
            return cell.visibleToolMessageIDs(in: viewport, relativeTo: collectionView)
        }
        onToolDetailsViewport(toolDetailsPage, ids)
    }

    private struct StationaryItem {
        let id: String
        let distanceFromTop: CGFloat
    }

    /// `topShown` picks the first row whose top edge the reader sees, when
    /// one is: a row cut off at the top that changes height moves every row
    /// under it with its top kept.
    private func firstVisibleItem(
        in collectionView: TranscriptCollectionView,
        committedItemCount: Int,
        topShown: Bool = false,
        isRetained: (String) -> Bool
    ) -> StationaryItem? {
        guard let dataSource else { return nil }
        let visibleTop = collectionView.contentOffset.y + collectionView.adjustedContentInset.top
        // The loading row is never kept in place: kept at the top while a
        // page landed under it, it held the list at the top, where the next
        // check of the top (`observeTop`) asked for another page, and the
        // chat read page after page by itself while the reader lost their
        // place.
        return collectionView.indexPathsForVisibleItems.compactMap { indexPath
            -> (String, UICollectionViewLayoutAttributes)? in
            guard indexPath.item < committedItemCount,
                  let itemID = dataSource.itemIdentifier(for: indexPath),
                  itemID != AlfonChatEntry.loadingOlder.id, isRetained(itemID),
                  let attributes = collectionView.layoutAttributesForItem(at: indexPath)
            else { return nil }
            return (itemID, attributes)
        }
        .min { first, second in
            if topShown {
                let firstShown = first.1.frame.minY >= visibleTop - 0.5, secondShown = second.1.frame.minY >= visibleTop - 0.5
                if firstShown != secondShown { return firstShown }
            }
            return first.1.frame.minY < second.1.frame.minY
        }
        .map { anchor in
            StationaryItem(
                id: anchor.0,
                distanceFromTop: anchor.1.frame.minY - collectionView.contentOffset.y)
        }
    }

    /// Materializes every row height before a snapshot can ask the layout to
    /// insert it. A width change clears the cache because it changes wrapping.
    func prepareHeights(for width: CGFloat) {
        noteToolWidth(width)
        prepareApprovals(currentVersion?.approvals, width: width)
        prepareSummarizerHeight(width: width)
        (collectionView?.collectionViewLayout as? TranscriptExactFlowLayout)?.setLiveFooterHeight(footerHeight)
        if summarizerLine != nil || approvalLayout != nil { refreshFooter() }
        prepareHeights(for: width, entries: currentEntries)
    }

    /// The rows whose reply has got its layout since the last snapshot. One that was measured before that has the height of the Markdown
    /// body, which can be another one: a gap would stay below the words, or their end would be cut off. So it's measured again, from the
    /// layout that it draws now. A reply that stays Markdown keeps its height.
    private func takeSettledReplies() -> Set<String> {
        let settled = richReplies.takeUnreported()
        heightCache.invalidate(ids: Array(settled.filter { !richReplies.isLegacy(id: $0) }))
        return settled
    }

    private func prepareHeights(for width: CGFloat, entries: [AlfonChatEntry]) {
        guard width > 0 else { return }
        heightCache.prepare(entries: mediaLayout.applying(to: entries), width: width) { entry, width in
            measureHeight(of: entry, width: width)
        }
        mentionSnapshots.retain(ids: Set(entries.map(\.id)))
    }

    private func prepareHeights(for width: CGFloat, appending entries: [AlfonChatEntry]) {
        heightCache.prepare(entries: entries, width: width, measure: measureHeight)
    }

    /// Measures rows that aren't drawn yet, the way the update that draws
    /// them would, without dropping what is kept for the drawn rows.
    private func prepareHeights(for width: CGFloat, ahead entries: [AlfonChatEntry]) {
        guard width > 0 else { return }
        heightCache.prepare(entries: mediaLayout.applying(to: entries), width: width, measure: measureHeight)
    }

    private func measureHeight(of entry: AlfonChatEntry, width: CGFloat) -> CGFloat {
        #if DEBUG
        didMeasureToolTranscriptEntryForTesting?(entry.id)
        #endif
        return MentionDisplay.$snapshot.withValue(mentionSnapshots.snapshot(for: entry, width: width)) {
            TranscriptRowView.height(entry: entry, width: width, store: richReplies, notices: notices, project: linkScope?.projectInformation, runOutcomeContext: linkScope?.runOutcomeContext, showsToolDetails: toolDetails != nil, toolRows: preparedTools(for: entry, width: width), runOutcomeSize: collectionView?.traitCollection.preferredContentSizeCategory ?? .large)
        }
    }

    /// How many rows `prepareHeightsGradually` measures between pauses: a few
    /// milliseconds of work, well under a frame.
    static let gradualMeasureStep = 6
    /// The pause between those steps, long enough for a frame to be drawn
    /// and a touch to be handled in it.
    static let gradualMeasurePause: Duration = .milliseconds(10)
    /// Waits out a pause. Tests replace it to count the pauses.
    var gradualPause: @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) }

    /// Measures rows a few at a time with a pause between steps, so the
    /// update that later draws them finds their heights already measured.
    func prepareHeightsGradually(for entries: [AlfonChatEntry], width: CGFloat) async {
        guard width > 0 else { return }
        var start = entries.startIndex
        while start < entries.endIndex, !Task.isCancelled {
            let end = min(start + Self.gradualMeasureStep, entries.endIndex)
            let batch = Array(entries[start..<end])
            // First the layout that such a reply draws, so that its words aren't measured as Markdown for nothing.
            if needsRichRows(batch, width: width) { _ = await prepareRichRows(batch, width: width) }
            if needsToolRowPreparation(batch, width: width) {
                await prepareToolRows(batch, width: width)
                _ = commitToolPresentations(for: batch, width: width)
            }
            prepareHeights(for: width, ahead: batch)
            start = end
            if start < entries.endIndex {
                await gradualPause(Self.gradualMeasurePause)
            }
        }
    }

    /// Measures, a few rows at a time, the held rows the next growth of the
    /// window will draw (`prepareHeightsGradually`). Growth then finds their
    /// heights ready: measuring a block of rows when it was drawn took up to
    /// 20 ms mid-scroll at the Everything level, which draws a row for every
    /// call. A newer block replaces one still being measured.
    func warmHeights(ahead entries: [AlfonChatEntry], width: CGFloat) {
        warmTask?.cancel()
        guard !entries.isEmpty, width > 0 else { return }
        warmTask = Task { [weak self] in
            await self?.prepareHeightsGradually(for: entries, width: width)
        }
    }

    /// The prepared rich row for an entry at the collection's width, or
    /// nil when the turn stays Markdown. Read where the row is built and
    /// where its height is answered, so both see the same model.
    func richPrepared(for entry: AlfonChatEntry, width: CGFloat) -> RichReplyPrepared? {
        richReplies.preparedForRow(entry, width: width)
    }

    /// Re-prepares rich rows lacking preparation at `width` (after the
    /// width changed out from under them). False when nothing needs it,
    /// so the caller only refreshes for work that happened.
    func prepareRichRows(width: CGFloat) async -> Bool {
        await prepareRichRows(currentEntries, width: width)
    }

    func needsRichRows(_ entries: [AlfonChatEntry], width: CGFloat) -> Bool {
        richWidths(entries, width: width).contains { !richReplies.unpreparedTurns(in: $0.0, width: $0.1).isEmpty }
    }

    func prepareRichRows(_ entries: [AlfonChatEntry], width: CGFloat) async -> Bool {
        var changed = false
        for (rows, width) in richWidths(entries, width: width) {
            if !(await richReplies.prepare(rows, width: width)).isEmpty { changed = true }
        }
        return changed
    }

    private func richWidths(_ entries: [AlfonChatEntry], width: CGFloat) -> [([AlfonChatEntry], CGFloat)] {
        guard entries.contains(where: \.drawsReplyBubble) else { return [(entries, width)] }
        var plain: [AlfonChatEntry] = []
        var bubbles: [AlfonChatEntry] = []
        for entry in entries {
            if entry.drawsReplyBubble { bubbles.append(entry) } else { plain.append(entry) }
        }
        // The widths `RichReplyStore.preparationWidth(for:rowWidth:)` files them under.
        return [(plain, width), (bubbles, ChatReplyBubble.preparationWidth(width))]
    }

    /// Whether a row's height at a width is already measured.
    func hasMeasuredHeight(of entry: AlfonChatEntry, width: CGFloat) -> Bool {
        heightCache.cachedHeight(for: entry.id, width: width) != nil
    }

    /// Long-press on a message that didn't get through offers to remove it.
    ///
    /// Removing one that the computer refused removes it on every device. One
    /// that only this device has goes from here. Never one that is a part of the chat: it
    /// would go from this screen and stay everywhere else, which is a lie
    /// about what was said.
    ///
    /// It exists because a local record can outlive its usefulness in ways the app
    /// cannot always detect. It is written before the network is touched and taken
    /// back when a send is refused, but a send that neither confirms nor refuses —
    /// the app killed mid-flight, or a failure path that never reached its own
    /// cleanup — leaves one with no landed turn to retire it. Nothing distinguishes
    /// that from a record still waiting, so the reader is the one who can say.
    func collectionView(
        _ collectionView: UICollectionView,
        contextMenuConfigurationForItemsAt indexPaths: [IndexPath],
        point: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard let indexPath = indexPaths.first, indexPath.item < currentEntries.count,
              let menu = messageMenu(for: currentEntries[indexPath.item]) else { return nil }
        return UIContextMenuConfiguration(
            identifier: currentEntries[indexPath.item].id as NSString, previewProvider: nil) { _ in menu }
    }

    /// The menu of a message of the person's that isn't in the chat yet. Its
    /// words can't be selected one by one, so holding it lifts the message.
    func messageMenu(for entry: AlfonChatEntry) -> UIMenu? {
        guard let record = entry.sentRecord else { return nil }
        var words: [UIMenuElement] = []
        if !record.text.isEmpty {
            words = [
                UIAction(title: String(localized: .Projects.chatCopy), image: UIImage(systemName: "doc.on.doc")) { [weak self] _ in
                    self?.copyDestination.copy(record.text)
                },
                UIAction(title: String(localized: .Projects.writtenQuote), image: UIImage(systemName: "text.quote")) { [weak self] _ in
                    self?.onQuoteMessage?(record.text)
                },
            ]
        }
        var changes: [UIMenuElement] = []
        func delete(_ title: String, _ action: @escaping () -> Void) -> UIAction {
            UIAction(title: title, image: UIImage(systemName: "trash"), attributes: .destructive) { _ in action() }
        }
        if let waiting = waitingActions(record) {
            if let edit = waiting.edit {
                changes.append(UIAction(title: String(localized: .Projects.chatEdit), image: UIImage(systemName: "pencil")) { _ in edit() })
            }
            changes.append(delete(String(localized: .Projects.chatDelete), waiting.delete))
        } else if let title = removalTitle(record) {
            changes.append(delete(title) { [weak self] in self?.onRemoveMessage?(record) })
        }
        guard !words.isEmpty || !changes.isEmpty else { return nil }
        return UIMenu(children: [UIMenu(options: .displayInline, children: words), UIMenu(options: .displayInline, children: changes)])
    }

    func collectionView(
        _ collectionView: UICollectionView, contextMenuConfiguration configuration: UIContextMenuConfiguration,
        highlightPreviewForItemAt indexPath: IndexPath
    ) -> UITargetedPreview? {
        bubblePreview(at: indexPath, in: collectionView, configuration: configuration)
    }

    func collectionView(
        _ collectionView: UICollectionView, contextMenuConfiguration configuration: UIContextMenuConfiguration,
        dismissalPreviewForItemAt indexPath: IndexPath
    ) -> UITargetedPreview? {
        bubblePreview(at: indexPath, in: collectionView, configuration: configuration)
    }

    /// Only the bubble lifts, not its whole row. Nil once another row stands
    /// in its place.
    private func bubblePreview(
        at indexPath: IndexPath, in collectionView: UICollectionView, configuration: UIContextMenuConfiguration
    ) -> UITargetedPreview? {
        guard indexPath.item < currentEntries.count,
              configuration.identifier as? String == currentEntries[indexPath.item].id,
              let cell = collectionView.cellForItem(at: indexPath) as? TranscriptRowCell,
              let bubble = cell.sendMorphBubble?.capsule else { return nil }
        let parameters = UIPreviewParameters()
        // The lifted copy takes this colour in place of the bubble's own.
        parameters.backgroundColor = bubble.backgroundColor
        parameters.visiblePath = UIBezierPath(
            roundedRect: bubble.bounds, cornerRadius: min(UserMessageBubbleView.cornerRadius, bubble.bounds.height / 2))
        return UITargetedPreview(view: bubble, parameters: parameters)
    }

    func collectionView(
        _ collectionView: UICollectionView,
        layout collectionViewLayout: UICollectionViewLayout,
        sizeForItemAt indexPath: IndexPath
    ) -> CGSize {
        #if DEBUG
        didQueryItemSizeForTesting?()
        #endif
        let width = collectionView.bounds.width
        guard width > 0, let itemID = dataSource?.itemIdentifier(for: indexPath)
        else { return CGSize(width: max(0, width), height: 0) }
        // The flow layout asks every row on each update; a measured row is
        // answered without copying its entry out of the table.
        if let height = heightCache.measuredHeight(forID: itemID, width: width) {
            return CGSize(width: width, height: height)
        }
        guard let entry = entriesByID[itemID] else { return CGSize(width: width, height: 0) }
        let height = heightCache.height(for: entry, width: width) {
            measureHeight(of: entry, width: width)
        }
        return CGSize(width: width, height: height)
    }

    func collectionView(
        _ collectionView: UICollectionView,
        layout collectionViewLayout: UICollectionViewLayout,
        referenceSizeForFooterInSection section: Int
    ) -> CGSize {
        CGSize(width: collectionView.bounds.width, height: footerHeight)
    }

    private func refreshFooter() {
        guard let collectionView else { return }
        for case let footer as TranscriptEndFooter
            in collectionView.visibleSupplementaryViews(ofKind: Self.footerViewKind) {
            footer.renderSummarizer(summarizerLayout)
            footer.renderApprovals(approvalLayout, open: onChatApproval)
            footer.layoutIfNeeded()
        }
    }

    private func prepareApprovals(_ section: ChatApprovalSection?, width: CGFloat) {
        guard let section, width > 0 else { approvalLayout = nil; return }
        let category = collectionView?.traitCollection.preferredContentSizeCategory ?? .large
        guard approvalLayout?.width != width || approvalLayout?.category != category
                || approvalLayout?.content != section else { return }
        approvalLayout = .init(section, width: width, category: category)
    }

    func setSummarizerLine(_ progress: SummarizerProgress?) {
        guard summarizerLine != progress, let collectionView else { return }
        let oldHeight = footerHeight
        let followsNewest = collectionView.sticksToBottom
        summarizerLine = progress
        prepareSummarizerHeight(width: collectionView.bounds.width)
        if oldHeight != footerHeight {
            collectionView.holdVisibleBottom()
            if let layout = collectionView.collectionViewLayout as? TranscriptExactFlowLayout {
                layout.setLiveFooterHeight(footerHeight)
            } else {
                collectionView.collectionViewLayout.invalidateLayout()
            }
            collectionView.layoutIfNeeded()
            if followsNewest {
                collectionView.clearPreservedAnchor()
                collectionView.positionAtNewest()
            }
        }
        refreshFooter()
        reportAtNewest(for: collectionView)
    }

    private func prepareSummarizerHeight(width: CGFloat) {
        guard let summarizerLine, width > 0 else { summarizerLayout = nil; return }
        if summarizerLayout?.width != width || summarizerLayout?.progress != summarizerLine {
            summarizerLayout = .init(summarizerLine, style: .chat, width: width)
        }
    }

    /// Draws the words that have come to a row since, without a snapshot and
    /// without looking at the rows around it: this runs up to sixty times a
    /// second. False when it isn't the same row with more or fewer words, or
    /// something else changed as well.
    func grow(_ row: AlfonChatEntry, version: ChatDrawVersion, topInset: CGFloat, bottomInset: CGFloat,
              scrollToNewestRequest: Int) -> Bool {
        guard let collectionView, let index = currentIDs.lastIndex(of: row.id), let old = entriesByID[row.id],
              Self.isTheSameRow(old, withOtherWords: row) else { return false }
        let width = collectionView.bounds.width
        let inset = UIEdgeInsets(top: topInset, left: 0, bottom: bottomInset + TranscriptCollectionMetrics.edgePadding, right: 0)
        guard width > 0, width == committedWidth, collectionView.contentInset == inset,
              handledScrollRequest == scrollToNewestRequest else { return false }
        let oldHeight = heightCache.cachedHeight(for: row.id, width: width)
        heightCache.invalidate(ids: [row.id])
        let height = heightCache.height(for: row, width: width) { measureHeight(of: row, width: width) }
        currentEntries[index] = row
        entriesByID[row.id] = row
        currentVersion = version
        if let cell = collectionView.cellForItem(at: IndexPath(item: index, section: 0)) as? TranscriptRowCell {
            render(row.id, in: cell)
        }
        if oldHeight != height {
            let followsNewest = collectionView.sticksToBottom
            collectionView.holdVisibleBottom()
            collectionView.collectionViewLayout.invalidateLayout()
            collectionView.layoutIfNeeded()
            if followsNewest {
                collectionView.clearPreservedAnchor()
                collectionView.finishFollowingNewest()
            }
            (collectionView.collectionViewLayout as? TranscriptExactFlowLayout)?.releaseReplyFloorIfFilled()
        }
        reportAtNewest(for: collectionView)
        return true
    }

    private static func isTheSameRow(_ old: AlfonChatEntry, withOtherWords new: AlfonChatEntry) -> Bool {
        switch (old, new) {
        case (.display(_, var old), .display(_, let new)):
            old.text = new.text
            return old == new
        case (.fold(var old), .fold(let new)) where old.growing && new.growing:
            old.title = new.title
            return old == new
        case (.message(let turn, var old), .message(let newTurn, let new)):
            old.text = new.text
            return turn == newTurn && old == new
        default:
            return false
        }
    }

    /// The rows in sight, by their place among the drawn ones.
    func rowsInSight() -> ClosedRange<Int>? {
        guard let collectionView, !collectionView.isHidden else { return nil }
        let items = collectionView.indexPathsForVisibleItems.lazy.map(\.item).filter(currentEntries.indices.contains)
        guard let first = items.min(), let last = items.max() else { return nil }
        return first...last
    }

    /// Tells about other rows in sight, once in half a screen of scrolling.
    private func noteSight(of collectionView: TranscriptCollectionView) {
        let offset = collectionView.contentOffset.y
        guard abs(offset - sightOffset) > collectionView.bounds.height / 2 else { return }
        sightOffset = offset
        onSightChanged?()
    }

    private func reportAtNewest(for collectionView: TranscriptCollectionView) {
        guard collectionView.allowsEndReporting else { return }
        let atNewest = collectionView.isAtNewest
        guard atNewest != lastReportedAtNewest else { return }
        lastReportedAtNewest = atNewest
        DispatchQueue.main.async { [weak self] in
            self?.onAtNewestChanged?(atNewest)
        }
    }

    private func observeTop(of collectionView: TranscriptCollectionView) {
        guard collectionView.allowsOlderLoading, !collectionView.isHidden else { return }
        // A reader who left the newest gets older rows two screens before the
        // top, so a fast scroll never runs into an empty top. A list following
        // the newest asks only at the top itself: a chat that fits on screen
        // still walks back, and opening a chat draws nothing extra.
        let lead = collectionView.sticksToBottom
            ? TranscriptCollectionMetrics.topLoadThreshold
            : TranscriptCollectionMetrics.olderRowsLead(viewportHeight: collectionView.bounds.height)
        let top = -collectionView.adjustedContentInset.top
        if !collectionView.sticksToBottom, collectionView.contentOffset.y
            <= top + TranscriptCollectionMetrics.olderRowsWarmLead(viewportHeight: collectionView.bounds.height) {
            onApproachOlder?()
        }
        let nearTop = collectionView.contentOffset.y <= top + lead
        guard nearTop else {
            olderRequestedAtTopFor = nil
            return
        }
        // A load already in flight suppresses the request WITHOUT recording it.
        // Recording it would spend the arrival at the top on a request that never
        // happened, and a list short enough to fit on screen can never leave the
        // top to arrive again. The finished load looks once more instead.
        guard !olderLoadIsRunning else { return }
        // The "loading older" row a request shows is gone again before the
        // request finishes, so a request that brought nothing back ends on the
        // same content it was issued for and does not ask again.
        let content = currentVersion
        if let requested = olderRequestedAtTopFor, requested == content { return }
        olderRequestedAtTopFor = content
        olderLoadIsRunning = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            await onLoadOlder?()
            olderLoadIsRunning = false
            // The page may have landed while this load was still running, when
            // its own look at the top was suppressed. A list still at the top
            // over content it has not asked about asks now; one whose content did
            // not change (the walk is finished, or the request failed) does not.
            if let collectionView = self.collectionView {
                observeTop(of: collectionView)
            }
        }
    }
}

/// A flow layout whose delegate supplies final heights, with self-sizing disabled.
@MainActor
final class TranscriptExactFlowLayout: UICollectionViewFlowLayout {
    private static let footerKind = UICollectionView.elementKindSectionFooter
    private static let footerIndex = IndexPath(item: 0, section: 0)
    private var liveFooterHeight: CGFloat?
    /// A work box's rows, from its `boxTop` row to its `boxEnd` row, or to
    /// the last row when the live reply's thinking continues the box below
    /// them (`open`).
    struct WorkBox: Equatable {
        let rows: ClosedRange<Int>
        var open = false
    }

    /// The work boxes, in row order. Each is drawn behind its rows
    /// (`TranscriptWorkBoxView`).
    var workBoxes: () -> [WorkBox] = { [] }

    override init() {
        super.init()
        register(TranscriptWorkBoxView.self, forDecorationViewOfKind: TranscriptWorkBoxView.kind)
    }

    required init?(coder: NSCoder) { nil }

    @discardableResult
    func setLiveFooterHeight(_ height: CGFloat) -> Bool {
        guard liveFooterHeight != height else { return false }
        let before = collectionViewContentSize.height
        liveFooterHeight = height
        invalidateFooter(heightChange: collectionViewContentSize.height - before)
        return true
    }

    private func invalidateFooter(heightChange: CGFloat) {
        guard collectionView?.numberOfSections == 1 else { return }
        let context = UICollectionViewFlowLayoutInvalidationContext()
        context.invalidateFlowLayoutAttributes = false
        context.invalidateFlowLayoutDelegateMetrics = false
        // UIKit otherwise keeps the scroll view's cached content size when
        // neither the layout's item attributes nor its metrics were invalidated.
        context.contentSizeAdjustment = CGSize(width: 0, height: heightChange)
        context.invalidateSupplementaryElements(ofKind: Self.footerKind, at: [Self.footerIndex])
        invalidateLayout(with: context)
    }

    // Flow layout keeps the row positions and the footer's start. A live
    // measurement replaces only the height it used when it last laid out rows.
    private func flowFooter() -> UICollectionViewLayoutAttributes? {
        guard collectionView?.numberOfSections == 1 else { return nil }
        return super.layoutAttributesForSupplementaryView(ofKind: Self.footerKind, at: Self.footerIndex)
    }

    private var naturalContentSize: CGSize {
        var size = super.collectionViewContentSize
        if let liveFooterHeight, collectionView?.numberOfSections == 1 {
            size.height += liveFooterHeight - (flowFooter()?.frame.height ?? 0)
        }
        return size
    }

    override func layoutAttributesForSupplementaryView(ofKind elementKind: String, at indexPath: IndexPath)
        -> UICollectionViewLayoutAttributes? {
        guard elementKind == Self.footerKind, indexPath == Self.footerIndex, let liveFooterHeight else {
            return super.layoutAttributesForSupplementaryView(ofKind: elementKind, at: indexPath)
        }
        guard liveFooterHeight > 0, let collectionView, collectionView.numberOfSections == 1 else { return nil }
        let base = flowFooter()
        let footer = base?.copy() as? UICollectionViewLayoutAttributes
            ?? UICollectionViewLayoutAttributes(forSupplementaryViewOfKind: elementKind, with: indexPath)
        footer.frame = CGRect(x: base?.frame.minX ?? 0,
            y: base?.frame.minY ?? super.collectionViewContentSize.height,
            width: collectionView.bounds.width, height: liveFooterHeight)
        return footer
    }

    override func layoutAttributesForElements(in rect: CGRect) -> [UICollectionViewLayoutAttributes]? {
        var visible = super.layoutAttributesForElements(in: rect) ?? []
        if liveFooterHeight != nil {
            visible.removeAll { $0.representedElementKind == Self.footerKind }
            if let footer = layoutAttributesForSupplementaryView(ofKind: Self.footerKind, at: Self.footerIndex),
               rect.intersects(footer.frame) { visible.append(footer) }
        }
        // The boxes behind the rows shown, including one whose ends are out
        // of the rect while some of its rows are in it.
        let boxes = workBoxes()
        guard !boxes.isEmpty else { return visible }
        var shown = Set<Int>()
        for item in visible where item.representedElementCategory == .cell {
            if let box = Self.box(containing: item.indexPath.item, in: boxes) { shown.insert(box) }
        }
        for box in shown.sorted() {
            if let attributes = workBox(boxes[box]), rect.intersects(attributes.frame) { visible.append(attributes) }
        }
        return visible
    }

    override func layoutAttributesForDecorationView(ofKind elementKind: String, at indexPath: IndexPath)
        -> UICollectionViewLayoutAttributes? {
        guard elementKind == TranscriptWorkBoxView.kind else {
            return super.layoutAttributesForDecorationView(ofKind: elementKind, at: indexPath)
        }
        let boxes = workBoxes()
        guard let box = Self.box(containing: indexPath.item, in: boxes), boxes[box].rows.lowerBound == indexPath.item
        else { return nil }
        return workBox(boxes[box])
    }

    /// The box from the inside of its `boxTop` row's cap to the inside of its
    /// `boxEnd` row's, or to its last row's bottom when it is open, across
    /// the rows' content width. Its index is its top row's, so it keeps it
    /// while rows are added to the box.
    private func workBox(_ box: WorkBox) -> UICollectionViewLayoutAttributes? {
        let rows = box.rows
        guard let collectionView, collectionView.numberOfSections == 1,
              rows.upperBound < collectionView.numberOfItems(inSection: 0),
              let top = super.layoutAttributesForItem(at: IndexPath(item: rows.lowerBound, section: 0)),
              let end = super.layoutAttributesForItem(at: IndexPath(item: rows.upperBound, section: 0))
        else { return nil }
        let attributes = TranscriptWorkBoxAttributes(forDecorationViewOfKind: TranscriptWorkBoxView.kind,
                                                     with: IndexPath(item: rows.lowerBound, section: 0))
        let side = TranscriptRowView.horizontalPadding
        let minY = top.frame.maxY - TranscriptWorkBoxView.cap
        let maxY = box.open ? end.frame.maxY : end.frame.minY + TranscriptWorkBoxView.cap
        attributes.frame = CGRect(x: top.frame.minX + side, y: minY, width: max(0, top.frame.width - side * 2),
                                  height: max(0, maxY - minY))
        attributes.openBottom = box.open
        attributes.zIndex = -1
        return attributes
    }

    /// The box a row is in, by binary search over boxes in row order.
    static func box(containing item: Int, in boxes: [WorkBox]) -> Int? {
        var low = 0, high = boxes.count - 1
        while low <= high {
            let middle = (low + high) / 2
            if boxes[middle].rows.upperBound < item { low = middle + 1 }
            else if boxes[middle].rows.lowerBound > item { high = middle - 1 }
            else { return middle }
        }
        return nil
    }

    /// The least height the content may report. While the reader is scrolled
    /// up, `TranscriptCollectionView.holdVisibleBottom()` sets it to the
    /// bottom of their screen, so content that gets shorter below them, such
    /// as live text restarting with a reply's next part, leaves blank space
    /// under it instead of making the scroll view pull their rows down to stay
    /// inside the content. Zero leaves the content its own height.
    var minimumContentHeight: CGFloat = 0 {
        didSet {
            guard minimumContentHeight != oldValue else { return }
            let height = naturalContentSize.height
            let delta = max(height, minimumContentHeight, replyFloorHeight) - max(height, oldValue, replyFloorHeight)
            if delta != 0 { invalidateFooter(heightChange: delta) }
        }
    }

    /// The least height while a reply fills the room the thinking bubble held
    /// above the message bar (`update(...roomHandover:)` sets it). It is the
    /// content's height before the reply plus that room, and lets go once the
    /// content's own height reaches it, or when the next wait opens a room.
    var replyFloorHeight: CGFloat = 0 {
        didSet {
            guard replyFloorHeight != oldValue else { return }
            let height = naturalContentSize.height
            let delta = max(height, minimumContentHeight, replyFloorHeight) - max(height, minimumContentHeight, oldValue)
            if delta != 0 { invalidateFooter(heightChange: delta) }
        }
    }

    func releaseReplyFloorIfFilled() {
        guard replyFloorHeight > 0,
               naturalContentSize.height >= replyFloorHeight - 0.5 else { return }
        replyFloorHeight = 0
    }

    override var collectionViewContentSize: CGSize {
        let size = naturalContentSize
        return CGSize(width: size.width, height: max(size.height, minimumContentHeight, replyFloorHeight))
    }

    /// UIKit asks where the content goes when a snapshot that adds or removes
    /// rows finishes, before it makes that update's cells. With a row kept in
    /// place, that is where the row is put back, so the cells are made for
    /// the rows the reader sees. Left to UIKit, the update made a screen of
    /// cells at the old offset, the rows just added above the reader, which
    /// the kept row's move threw away a moment later.
    override func targetContentOffset(forProposedContentOffset proposedContentOffset: CGPoint) -> CGPoint {
        guard let y = (collectionView as? TranscriptCollectionView)?.preservedAnchorOffsetY(in: self) else {
            return super.targetContentOffset(forProposedContentOffset: proposedContentOffset)
        }
        return CGPoint(x: proposedContentOffset.x, y: y)
    }

    override func shouldInvalidateLayout(forBoundsChange newBounds: CGRect) -> Bool {
        guard let collectionView else { return false }
        return abs(collectionView.bounds.width - newBounds.width) > 0.5
    }

    override func invalidationContext(forBoundsChange newBounds: CGRect) -> UICollectionViewLayoutInvalidationContext {
        if shouldInvalidateLayout(forBoundsChange: newBounds) {
            (collectionView as? TranscriptCollectionView)?.keepTopRowThroughWidthChange()
        }
        let context = super.invalidationContext(forBoundsChange: newBounds)
        if shouldInvalidateLayout(forBoundsChange: newBounds),
           let flow = context as? UICollectionViewFlowLayoutInvalidationContext {
            // Ask the delegate for new row sizes when wrapping changes, not when the keyboard moves.
            flow.invalidateFlowLayoutDelegateMetrics = true
        }
        return context
    }
}

/// A collection view keeps bottom pinning and the reader's anchored row inside
/// UIKit, where item sizes and offsets are part of one layout transaction.
@MainActor
final class TranscriptCollectionView: UICollectionView {
    weak var displayedPagingCell: TranscriptPagingIndicatorCell?
    var pagingAnimationAllowed = true {
        didSet { if pagingAnimationAllowed != oldValue { displayedPagingCell?.updateAnimation() } }
    }

    override var isHidden: Bool {
        didSet { if isHidden != oldValue { displayedPagingCell?.updateAnimation() } }
    }

    /// Whether the view follows the newest content: true until the reader
    /// drags, and true again when their own scroll ends at the bottom or they
    /// jump to the newest. Apart from an explicit request to jump there, new
    /// content pins the view to the bottom only while this is set
    /// (`TranscriptCollectionController.update`).
    var sticksToBottom = true {
        didSet {
            // Following the newest needs no space held below the end.
            if sticksToBottom { releaseHeldBottom() }
        }
    }
    /// Whether the chat goes on below the rows this view has. Their end is then
    /// no place to follow: each row that comes in below would carry the reader
    /// further down, to the chat's real end.
    var goesOnBelow = false {
        didSet { if goesOnBelow { sticksToBottom = false } }
    }
    var allowsEndReporting = false
    var allowsOlderLoading = false
    var itemIndexPath: ((String) -> IndexPath?)?
    var prepareHeightsForWidth: ((CGFloat) -> Void)?
    /// The first row whose top the reader sees, and how far below the top
    /// of the list it is.
    var topRow: (() -> (id: String, distanceFromTop: CGFloat)?)?
    /// The row to keep in place through a width change, taken before the
    /// change and kept once the rows are measured at the new width.
    private var widthRow: (id: String, distanceFromTop: CGFloat)?
    /// Whether the kept row is the one a width change kept, for this layout only.
    private var widthKeptRow = false
    /// Called when the list comes to rest at the newest row: a drag or its
    /// momentum ended there, or a jump to the newest finished.
    var onRestedAtNewest: (() -> Void)?
    /// Set while a deliberate jump is being applied, so momentum left over from a
    /// just-ended drag cannot immediately un-pin the bottom. A fresh drag clears
    /// it; until then the residual deceleration is not allowed to release the pin.
    private var pinning = false
    private var jumpAnimationIsRunning = false
    private var suspendsBottomPinningForLayout = false

    private var preservedItemID: String?
    private var preservedDistanceFromTop: CGFloat = 0
    private var preparedWidth: CGFloat = 0

    var isAtNewest: Bool {
        !goesOnBelow && TranscriptCollectionMetrics.isAtNewest(
            contentOffsetY: contentOffset.y,
            newestOffsetY: newestOffsetY)
    }

    /// Set when the list reloads, so its next layout moves before it makes cells.
    var movesBeforeMakingCells = false

    override func layoutSubviews() {
        if bounds.width > 0, abs(bounds.width - preparedWidth) > 0.5 {
            preparedWidth = bounds.width
            prepareHeightsForWidth?(bounds.width)
            collectionViewLayout.invalidateLayout()
            if let row = widthRow, preservedItemID == nil, let indexPath = itemIndexPath?(row.id) {
                // The list's own question prepares the layout at the new
                // width; asked of the layout alone, the row had no place yet,
                // and the list went to its top on the way back to the row,
                // where older rows were added for a reader who never moved.
                _ = layoutAttributesForItem(at: indexPath)
                preserve(itemID: row.id, distanceFromTop: row.distanceFromTop)
                widthKeptRow = true
            }
        }
        widthRow = nil
        // UIKit makes this pass's cells for the offset it finds. Move to where
        // the pass ends first, so rows at the old offset are never made and
        // thrown away. A row kept in place goes back first: after older rows
        // were added above it, the old offset showed rows above the reader
        // (a screen of cells per block of older rows). Putting it back keeps
        // a fling going (`setVerticalOffset`). After a reload with no kept
        // row, the list moves to the newest: on a chat's first draw the old
        // offset was the top of what it draws. Asking the layout for an
        // item's attributes prepares the new layout, which the newest offset
        // needs. An append keeps the cells it has, and the update's own
        // follow moves it.
        if bounds.height > 0 {
            let reloaded = movesBeforeMakingCells
            movesBeforeMakingCells = false
            if !restorePreservedAnchor(), reloaded, !jumpAnimationIsRunning, !isTracking, !isDragging,
               !isDecelerating, sticksToBottom, !suspendsBottomPinningForLayout {
                let count = numberOfSections > 0 ? numberOfItems(inSection: 0) : 0
                if count > 0 { _ = layoutAttributesForItem(at: IndexPath(item: count - 1, section: 0)) }
                setVerticalOffset(newestOffsetY)
            }
        }
        super.layoutSubviews()
        guard bounds.height > 0 else { return }
        let restored = restorePreservedAnchor()
        // A row kept for a width change is kept for this layout only, so the
        // reader's own scrolling isn't held there.
        if widthKeptRow { clearPreservedAnchor() }
        if restored { return }
        // Layout runs on every frame of a bounce as well, so pinning must stand
        // aside while the reader is driving the scroll — finger down, momentum
        // running, or rubber-band settling. Clamping then yanks the offset back
        // mid-overscroll and removes the elasticity at both ends. Pinning still
        // applies the moment the scroll is released, and a deliberate jump or an
        // arrival of new content pins through positionAtNewest regardless.
        //
        // This is also the settling window a conversation opens inside: content
        // heights alternate for a few frames while the first rows land, and the
        // pin holds the bottom through every one of them. It closes when the
        // reader touches the list — never on the first report that the end
        // arrived, which would come mid-alternation and leave the position
        // adrift.
        if sticksToBottom, !suspendsBottomPinningForLayout, !jumpAnimationIsRunning,
           !isTracking, !isDragging, !isDecelerating {
            setVerticalOffset(newestOffsetY)
        }
    }

    /// A fresh finger-down gesture is the reader taking over: it releases the
    /// pin and ends any deliberate-jump suppression.
    func noteDragBegan() {
        pinning = false
        if jumpAnimationIsRunning {
            jumpAnimationIsRunning = false
            removeScrollAnimations()
        }
    }

    /// Momentum releases the pin only when it is the reader's own — a fresh
    /// gesture — not the residue of a drag a deliberate jump already superseded.
    func noteMomentum() {
        guard !pinning else { return }
        sticksToBottom = isAtNewest
    }

    /// Moves the drawing from where the content was, `offsetChange` points
    /// lower than it is now, to where it is. The animation is additive and
    /// separate from the scroll position, so a later pin to the newest
    /// message neither cancels it nor makes it jump.
    func slideDrawing(by offsetChange: CGFloat, duration: Double,
                      timing: CAMediaTimingFunction = CAMediaTimingFunction(name: .easeInEaseOut)) {
        animateDrawing(by: offsetChange, duration: duration, timing: timing, prefix: Self.drawingSlidePrefix)
    }

    private func animateDrawing(by offsetChange: CGFloat, duration: Double, timing: CAMediaTimingFunction,
                                prefix: String) {
        guard abs(offsetChange) > 0.5 else { return }
        let slide = CABasicAnimation(keyPath: "transform.translation.y")
        slide.preferredFrameRateRange = AppFrameRate.standard
        slide.fromValue = offsetChange
        slide.toValue = 0
        slide.isAdditive = true
        slide.duration = duration
        slide.timingFunction = timing
        layer.add(slide, forKey: prefix + UUID().uuidString)
    }

    private static let drawingSlidePrefix = "transcript-drawing-slide-"
    private static let sendDrawingSlidePrefix = "transcript-send-slide-"

    /// Stops programmatic scrolling. A drawing slide is left running: it moves
    /// only the drawing, and stopping it would make the content leap.
    private func removeScrollAnimations() {
        for key in layer.animationKeys() ?? []
            where !key.hasPrefix(Self.drawingSlidePrefix) && !key.hasPrefix(Self.sendDrawingSlidePrefix) {
            layer.removeAnimation(forKey: key)
        }
    }

    private struct SendSlide {
        let duration: Double
        let timing: CAMediaTimingFunction
        let until: CFTimeInterval
        let rowHeight: CGFloat
        var displacement: CGFloat = 0
    }

    /// For a moment after a send, the transcript's own moves to make room for
    /// the sent row are drawn sliding there instead of jumping, while the send
    /// effect's bubble rises into the row. The moves land after the send
    /// returns, in the transcript's next layout, so they are caught as they
    /// happen rather than measured in the send.
    private var sendSlide: SendSlide?
    private var sendSlideWasCancelled = false

    /// The deliberate drawing slide is independent of the row positions and
    /// content offset. Only this translation is read from the presentation
    /// layer: row and scroll geometry can still reflect an old layout there.
    var sendLandingDrawingOffset: CGFloat {
        guard !sendSlideWasCancelled, layer.animationKeys()?.contains(where: {
            $0.hasPrefix(Self.sendDrawingSlidePrefix) || $0.hasPrefix(Self.drawingSlidePrefix)
        }) == true, let presented = layer.presentation() else { return 0 }
        return presented.affineTransform().ty - layer.affineTransform().ty
    }

    func beginSendSlide() {
        cancelSendSlide()
        sendSlideWasCancelled = false
    }

    func cancelSendSlide() {
        sendSlide = nil
        sendSlideWasCancelled = true
        for key in layer.animationKeys() ?? [] where key.hasPrefix(Self.sendDrawingSlidePrefix) {
            layer.removeAnimation(forKey: key)
        }
    }

    func slideMovesForSend(initialOffset: CGFloat, rowHeight: CGFloat, duration: Double,
                           timing: CAMediaTimingFunction, within window: TimeInterval) {
        guard !sendSlideWasCancelled, rowHeight > 0, rowHeight < bounds.inset(by: adjustedContentInset).height else { return }
        // The send effect's clock: the media clock, except in a slowed
        // recording, where the window must slow with everything else.
        sendSlide = SendSlide(duration: duration, timing: timing, until: SendMorph.FrameTicker.now + window,
                              rowHeight: rowHeight)
        animateSendMove(by: initialOffset)
    }

    private func animateSendMove(by offsetChange: CGFloat) {
        guard var slide = sendSlide, abs(offsetChange) > 0.5 else { return }
        // Clearing the composer can lower the offset before pinning the new
        // row raises it. Those moves add on the layer, so bound their net
        // displacement, not the distance travelled between layout passes.
        let displacement = slide.displacement + offsetChange
        guard abs(displacement) <= slide.rowHeight + 0.5 else {
            cancelSendSlide()
            return
        }
        slide.displacement = displacement
        sendSlide = slide
        animateDrawing(by: offsetChange, duration: slide.duration, timing: slide.timing, prefix: Self.sendDrawingSlidePrefix)
    }

    override var contentOffset: CGPoint {
        didSet {
            guard let slide = sendSlide else { return }
            guard SendMorph.FrameTicker.now < slide.until else {
                sendSlide = nil
                return
            }
            animateSendMove(by: contentOffset.y - oldValue.y)
        }
    }

    /// Live growth usually pins itself during layout. Only a deliberate jump
    /// or an offset that did not settle needs to stop animations and lay out again.
    func finishFollowingNewest() {
        layoutIfNeeded()
        if abs(contentOffset.y - newestOffsetY) > 0.5 { positionAtNewest() }
    }

    func positionAtNewest(animated: Bool = false) {
        clearPreservedAnchor()
        // The newest is the content's real end, not space held below it.
        releaseHeldBottom()
        pinning = true
        if isDragging || isDecelerating {
            // A deliberate jump supersedes any in-flight gesture or momentum.
            // Toggling scroll enablement is the reliable way to halt a running
            // deceleration; assigning the offset (`setVerticalOffset`) does not
            // stop it, and the leftover momentum would keep moving the offset
            // after the pin.
            isScrollEnabled = false
            isScrollEnabled = true
        }
        // Stop any prior programmatic movement before asking layout for the one
        // final target. Competing animations make the exact settle below fight a
        // stale destination on every frame.
        setContentOffset(contentOffset, animated: false)
        jumpAnimationIsRunning = false
        removeScrollAnimations()

        // Layout must establish the final content size without bottom pinning
        // consuming the movement before the requested animation begins.
        // Layout can reenter a keyboard-driven refresh. Keep the reader's latch
        // true there; only this view's automatic layout pin needs suspending.
        let wasSuspended = suspendsBottomPinningForLayout
        suspendsBottomPinningForLayout = true
        sticksToBottom = true
        setNeedsLayout()
        layoutIfNeeded()
        suspendsBottomPinningForLayout = wasSuspended
        let target = CGPoint(x: contentOffset.x, y: newestOffsetY)

        guard animated, abs(contentOffset.y - target.y) > 0.5 else {
            setVerticalOffset(target.y)
            return
        }
        jumpAnimationIsRunning = true
        UIView.animate(
            withDuration: TranscriptCollectionMetrics.jumpAnimationDuration,
            delay: 0,
            options: [.beginFromCurrentState, .curveEaseOut, .allowUserInteraction]
        ) { [weak self] in
            self?.contentOffset = target
        } completion: { [weak self] finished in
            guard let self else { return }
            jumpAnimationIsRunning = false
            // Content can settle while the animation runs. Correct against the
            // current edge, not the target captured before those layout passes.
            guard finished, pinning else { return }
            setVerticalOffset(newestOffsetY)
            reportRestIfAtNewest()
        }
    }

    /// Tells `onRestedAtNewest` when the list is still and follows the newest.
    /// Checked on the main queue's next turn: inside the scroll view's own
    /// callback for the end of a drag it still reports dragging.
    func reportRestIfAtNewest() {
        DispatchQueue.main.async { [weak self] in
            guard let self, sticksToBottom, isAtNewest, !isTracking, !isDragging, !isDecelerating,
                  !jumpAnimationIsRunning else { return }
            onRestedAtNewest?()
        }
    }

    func preserve(itemID: String, distanceFromTop: CGFloat) {
        preservedItemID = itemID
        preservedDistanceFromTop = distanceFromTop
    }

    /// A new width rewraps every row. For a reader scrolled up, the row at
    /// the top of their screen stays where it is through the layout that
    /// measures them again: at the same offset, the rows above it growing or
    /// shrinking moved what they were reading. Called by the layout as the
    /// width changes, while it still places the rows at the old width.
    ///
    /// The row is kept only from the layout that measures the rows at the new
    /// width: UIKit also asks the layout where the content goes while the
    /// width changes (`targetContentOffset(forProposedContentOffset:)`), and
    /// rows not yet measured for it put the kept row in the wrong place.
    func keepTopRowThroughWidthChange() {
        guard preparedWidth > 0, bounds.height > 0, !sticksToBottom, preservedItemID == nil else { return }
        widthRow = topRow?()
    }

    /// While the reader is scrolled up, holds the content at least as tall as
    /// the bottom of their screen, through
    /// `TranscriptExactFlowLayout.minimumContentHeight`. A change that makes
    /// the content shorter, such as live text restarting short or being
    /// replaced by its saved turn, then can't force the offset back inside the
    /// content and move what they are reading. While the view follows the
    /// newest it holds nothing. Called before each change to the rows or the
    /// live text.
    func holdVisibleBottom() {
        guard let layout = collectionViewLayout as? TranscriptExactFlowLayout else { return }
        guard !sticksToBottom, bounds.height > 0 else {
            layout.minimumContentHeight = 0
            return
        }
        layout.minimumContentHeight = contentOffset.y + bounds.height - adjustedContentInset.bottom
    }

    /// Lets the content take its own height again.
    func releaseHeldBottom() {
        (collectionViewLayout as? TranscriptExactFlowLayout)?.minimumContentHeight = 0
    }

    func clearPreservedAnchor() {
        preservedItemID = nil
        widthKeptRow = false
    }

    var newestOffsetY: CGFloat {
        TranscriptCollectionMetrics.newestOffsetY(
            contentHeight: collectionViewLayout.collectionViewContentSize.height,
            viewportHeight: bounds.height,
            adjustedTopInset: adjustedContentInset.top,
            adjustedBottomInset: adjustedContentInset.bottom)
    }

    @discardableResult
    private func restorePreservedAnchor() -> Bool {
        guard let y = preservedAnchorOffsetY(in: collectionViewLayout) else { return false }
        setVerticalOffset(y)
        return true
    }

    /// The offset that puts the kept row back where the reader had it, under
    /// `layout`'s rows, or nil when no row is kept or it isn't drawn.
    func preservedAnchorOffsetY(in layout: UICollectionViewLayout) -> CGFloat? {
        guard let preservedItemID,
              let indexPath = itemIndexPath?(preservedItemID),
              let attributes = layout.layoutAttributesForItem(at: indexPath)
        else { return nil }
        let target = attributes.frame.minY - preservedDistanceFromTop
        let newest = TranscriptCollectionMetrics.newestOffsetY(
            contentHeight: layout.collectionViewContentSize.height,
            viewportHeight: bounds.height,
            adjustedTopInset: adjustedContentInset.top,
            adjustedBottomInset: adjustedContentInset.bottom)
        return min(max(target, -adjustedContentInset.top), newest)
    }

    /// Moves the content without stopping the reader's scroll. Assigning
    /// `contentOffset` lets a running deceleration carry on from the new
    /// offset; `setContentOffset(_:animated:)` stops it, so a kept row put
    /// back during a fling (older rows drawn above it, or any update while
    /// the reader is scrolled up) halted the scroll where it was.
    private func setVerticalOffset(_ y: CGFloat) {
        guard y.isFinite, abs(contentOffset.y - y) > 0.5 else { return }
        contentOffset = CGPoint(x: contentOffset.x, y: y)
    }
}

/// Pure scroll arithmetic is kept separate so its edge cases can be verified
/// without depending on a running collection view.
struct TranscriptCollectionMetrics {
    static let edgePadding: CGFloat = 6
    static let topLoadThreshold: CGFloat = 8

    /// How far below the top of the drawn rows a reader who left the newest
    /// may be when older rows are added: two screens.
    static func olderRowsLead(viewportHeight: CGFloat) -> CGFloat {
        2 * max(viewportHeight, 0)
    }

    /// How far below the top of the drawn rows the next block of older rows
    /// starts being measured: twice the lead, so the block is measured
    /// before it is drawn.
    static func olderRowsWarmLead(viewportHeight: CGFloat) -> CGFloat {
        2 * olderRowsLead(viewportHeight: viewportHeight)
    }
    static let newestTolerance: CGFloat = 1
    static let jumpAnimationDuration: TimeInterval = 0.18

    static func newestOffsetY(
        contentHeight: CGFloat,
        viewportHeight: CGFloat,
        adjustedTopInset: CGFloat,
        adjustedBottomInset: CGFloat
    ) -> CGFloat {
        max(
            -adjustedTopInset,
            contentHeight - viewportHeight + adjustedBottomInset)
    }

    static func isAtNewest(
        contentOffsetY: CGFloat,
        newestOffsetY: CGFloat
    ) -> Bool {
        contentOffsetY >= newestOffsetY - newestTolerance
    }

    static func isPurePrepend(oldIDs: [String], newIDs: [String]) -> Bool {
        guard !oldIDs.isEmpty, newIDs.count > oldIDs.count else { return false }
        return newIDs.suffix(oldIDs.count).elementsEqual(oldIDs)
    }


}
