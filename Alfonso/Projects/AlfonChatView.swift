import AvatarKit
import PhotosUI
import SubcChatAskSupport
import UIKit
import UniformTypeIdentifiers

/// Everything the screen's message bar works with, in one object: the
/// sender, the draft and its staged attachments, and the bar.
@MainActor
final class AlfonComposerCapability {
    let sender: any AlfonChatSender
    var draft: String
    var quoteDocument: [ChatComposerPart]?
    var stagedAttachments: [StagedComposerAttachment]
    var photoPreparationTasks: [UUID: Task<Void, Never>] = [:]
    let photoPreparation: PhotoAttachmentPreparation
    var isSending = false
    var sendError: String?
    var availability: AlfonChatAvailability = .unknown
    var shouldRestoreFocusAfterAttachmentFlow = false
    /// How far above the page's bottom edge the bar stands, as the page's
    /// keyboard layout guide places it (`ComposerPagePlacement.bottomInset`).
    var keyboardBottomInset: CGFloat = 0
    var contentHeight: CGFloat = ComposerMetrics.capsuleBandHeight(
        textHeight: ComposerMetrics.lineHeight, editing: false, stacked: false)
    var isUpdatingHeight = false
    var isClearingForSubmit = false
    #if DEBUG
    var updatesForTesting = 0
    #endif
    /// Set between the field's begin- and end-editing callbacks.
    var isEditing = false
    var textHeight = ComposerMetrics.lineHeight

    let field = ComposerTextField()
    lazy var container = ScreenComposerContainer(field: field)
    /// Holds the bar's height in the page (`ComposerPagePlacement`).
    var barHeight: NSLayoutConstraint?
    /// The banner and jump control, which stand just above the bar.
    let stack = PassthroughStackView()
    /// The overlay's gap above the bar: the notice's spacing while it shows,
    /// otherwise the jump control's ordinary spacing.
    var stackBottom: NSLayoutConstraint?
    let banner = ComposerBannerView()

    init(
        composition: ChatCompositionCache.Composition,
        sender: any AlfonChatSender,
        photoPreparation: @escaping PhotoAttachmentPreparation
    ) {
        self.sender = sender
        self.photoPreparation = photoPreparation
        draft = composition.draft
        quoteDocument = composition.quoteDocument
        stagedAttachments = composition.stagedAttachments ?? composition.attachments.map {
            StagedComposerAttachment(attachment: $0)
        }
    }
}

/// One full-screen conversation, newest at the bottom, with a message bar for
/// writing to it.
///
/// Reads the transcript stream for the chat's current level and folds it before
/// measuring or drawing rows.
///
/// The screen is a UIViewController rather than a SwiftUI view. The rows are
/// UIKit views that answer their own exact height BEFORE insertion, so the
/// collection's layout is the only owner of row positions and a width change is
/// arithmetic over cached measurements rather than a rebuild of one hosted
/// SwiftUI hierarchy per loaded row.
@MainActor
final class AlfonChatViewController: UIViewController {
    func setReferenceProject(_ project: ProjectInformation?) {
        guard linkScope.projectInformation != project else { return }
        linkScope.projectInformation = project
        collectionController?.linkScope = linkScope
    }

    /// Whether the person has this chat in front of them, as `showPage` was told last.
    private(set) var isInFront = false
    var onShown: (() -> Void)?

    private(set) var chatStartStatus: AgentChatStartStatus?

    func setChatStartStatus(_ status: AgentChatStartStatus?) {
        guard chatStartStatus != status else { return }
        chatStartStatus = status
        if isViewLoaded, !emptyStateView.isHidden { configureEmptyTranscript() }
    }

    let agentLabel: String
    private(set) var chatApprovals: [ChatApproval] = []
    var openChatApproval: ((ChatApproval) -> Void)?
    var approvalOpen: Task<Void, Never>?

    func setChatApprovals(_ rows: [ChatApproval]) {
        guard rows != chatApprovals else { return }
        approvalOpen?.cancel()
        chatApprovals = rows
        guard isViewLoaded else { return }
        refreshScreen()
    }
    let levelWiring: ChatLevelWiring
    var agentInteractions = AppStores.current.reachesOutside ? AgentInteractions()
        : AgentInteractions(picture: { _ in nil }, donate: { _ in }, deleteAll: {})
    /// Whether a message may take in a recording, a photo or a file.
    var takesFromPhone = AppStores.current.reachesOutside
    let computerName: String?
    let session: String
    let harness: String
    /// Whether the screen only shows its conversation, with no message bar:
    /// a worker's transcript, which nobody writes to from the phone. The bar
    /// stays installed but hidden, so the rest of the screen keeps one layout,
    /// and the conversation and the jump-to-newest control sit on the home
    /// indicator's inset instead of on the bar.
    let isReadOnly: Bool
    let composer: AlfonComposerCapability
    let store: SentMessageStore
    /// Sends what the reader writes here and keeps trying what hasn't got
    /// through, whether or not this screen stays open.
    let outbox: MessageOutbox
    /// What is written here and not sent yet.
    let compositions: ChatCompositionCache
    /// The open send-problem card's delegate, held here because a popover holds
    /// its delegate weakly.
    var sendProblemPopoverDelegate: SendProblemPopoverDelegate?
    /// Set while the card of a message is open whose chat needs a program that its computer lacks.
    var missingProgramWatch: MissingProgramWatch?
    var movedSendDestination: (() -> (canSend: Bool, computerName: String?))?
    var openComputerMove: (() -> AgentComputerMove?)?
    /// The chats kept on this phone.
    let copies: ChatListCopies
    /// How tools want their calls drawn.
    let designs: ToolDesignCopies
    let client: any ManagementClient
    let searchAvailability = ChatSearchAvailability()
    var onSearchAvailabilityChanged: (() -> Void)?
    var sessionRunner: String? {
        didSet { if sessionRunner != oldValue { updateSummarizerVisibility() } }
    }
    var summarizerState: SummarizerState?
    var summarizerReference: MagicContextReads.SessionReference?
    lazy var summarizerReads = SummarizerReads(client: client) { [weak self] value in
        guard let self else { return }
        summarizerState = value
        commandPalette.updateSummarizer(value)
        if commandPalette.showsSummarizer { commandPalette.conversationChanged() }
        updateSummarizerLine()
    }
    let toolContextDetails = ToolContextDetailsStore()
    var toolDetailsPageVisible = false

    let sessionRoute: SessionRoute?
    let routeLifetime: SessionRouteLifetime?
    private let routeLookupPending: Bool
    lazy var sessionStop: SessionStop = {
        let stop = SessionStop(client: client, route: sessionRoute, session: session, harness: harness)
        stop.onChange = { [weak self] in self?.updateComposer() }
        // The same details reply names the session for the commands a person
        // can run on it; a chat whose details carry no subject offers none.
        stop.onCommandSubject = { [weak self] subject in self?.commandPalette.setSubject(subject) }
        stop.onMessageTool = { [weak self] tool in
            guard let self, usesSay != (tool == "say") else { return }
            usesSay.toggle()
            onCallOfferChange?()
        }
        return stop
    }()
    /// The commands a person can run on this chat's session from the bar.
    private(set) lazy var commandPalette: CommandPalette = {
        let palette = CommandPalette(client: client, computerName: computerName)
        palette.onChange = { [weak self] in self?.updateCommandUI() }
        palette.onSummarizerScheduled = { [weak self] in
            guard let self else { return }
            view.endEditing(true)
            updateSummarizerVisibility()
            summarizerReads.readNow()
        }
        return palette
    }()
    private(set) lazy var commandRow: CommandComposerRow = {
        let row = CommandComposerRow()
        row.onRemove = { [weak self] in self?.commandPalette.unpick() }
        row.onHoldHint = { [weak self] in self?.commandPalette.showHoldHint() }
        row.onRun = { [weak self] held, snapshot in
            guard let self else { return }
            Task { await self.commandPalette.run(held: held, snapshot: snapshot) }
        }
        return row
    }()
    var commandOverlay: CommandOverlayView?
    var commandOverlayHeight: NSLayoutConstraint?
    var lastPickedCommandID: String?
    private var commandOverlayWidth: CGFloat = 0
    /// The names offered after an "@", standing where the command
    /// suggestions stand. Only one of the two lists shows at a time.
    let mentionList = MentionSuggestionListView()
    var mentionListHeight: NSLayoutConstraint?
    /// The mention being typed, while the names to pick from show.
    var mentionQuery: MentionQuery?
    /// Which names the bar offers after an "@": every agent the fleet lists.
    /// Tests set their own names here.
    var mentionSource: MentionSuggestionSource = AgentCreatureDirectory.shared.mentionSource
    /// Whether the reply running now could be stopped from the bar.
    private var runIsStoppable: Bool {
        !isReadOnly && routeIsActive && sessionStop.offered && draft.isEmpty && stagedAttachments.isEmpty
    }
    /// What the control in the send button's place shows (`ComposerSlot.rule`).
    var composerSlot: ComposerSlot {
        ComposerSlot.rule(canSend: canSend, runStoppable: runIsStoppable)
    }
    var showsStop: Bool { composerSlot == .holdToStop }
    var hasComposerControl: Bool { composerSlot != .none }
    var stopHoldHint: String?
    /// Why the recording in the message bar couldn't be turned into text. It comes and goes with the strip that says so.
    var voiceReason: RefusalReason? {
        didSet { if voiceReason != oldValue { updateComposerBanner() } }
    }
    var stopHoldHintTask: Task<Void, Never>?

    // MARK: Voice messages

    /// Holding the creature button records a voice message; its text lands in
    /// the field for the person to check (`VoiceMessageSession`). Made at the
    /// first hold, not when the chat opens: most chats never record, and a
    /// session costs about 2 ms of the open.
    var voiceSession: VoiceMessageSession {
        get {
            if let madeVoiceSession { return madeVoiceSession }
            let session = makeVoiceSession()
            madeVoiceSession = session
            wireVoiceSession(session)
            return session
        }
        set {
            madeVoiceSession = newValue
            wireVoiceSession(newValue)
        }
    }
    /// The voice session once a hold made it, else nil.
    private(set) var madeVoiceSession: VoiceMessageSession?

    /// Which parts of the field's text came from recordings.
    var voiceSpans = VoiceDraftSpans()
    /// Whether the agent's computer offers the key a voice call needs.
    var computerOffersCallToken = false
    var callOfferTask: Task<Void, Never>?
    var onCallOfferChange: (() -> Void)?
    var callAvatar: ResolvedAgentAvatar?
    var callMood: Mood = .neutral

    /// The agent's word list, fetched when the chat opens.
    var voiceWordList: VoiceWordList?
    var voiceWordListTask: Task<Void, Never>?
    var sentReadTask: Task<Void, Never>?
    var agentMessageRouteTask: Task<Void, Never>?
    var routeIsActive: Bool { routeLifetime?.isActive != false }
    var chatNotReadable: Bool { routeLifetime?.chatNotReadable == true }
    var routeIsRetrying: Bool { sessionRoute == nil && routeLookupPending }
    var routeIsUnavailable: Bool { sessionRoute == nil && !routeLookupPending }
    static let unavailableChatBody = String(localized: .Projects.chatNotFromPhone)
    /// The checks of the files and artifacts this conversation's replies link
    /// to, made through `client`, which reaches the paired computer running
    /// the conversation; a link opens only once its check confirms it.
    /// Readable so tests can find the scope the rows were given.
    private(set) lazy var linkScope: ChatLinkScope = {
        let scope = ChatLinkScope(client: client)
        scope.computerName = computerName
        scope.transcriptSession = session
        scope.openReplyError = { [weak self] error in
            guard let self else { return }
            self.letKeyboardGoForCoveringScreen()
            self.present(ReplyErrorDetailViewController(error: error), animated: true)
        }
        scope.openWaitingMessage = { [weak self] message, title in
            guard let self else { return }
            self.letKeyboardGoForCoveringScreen()
            self.present(ReplyErrorDetailViewController(waitingMessage: message, title: title), animated: true)
        }
        scope.openDocument = { [weak self] document, source in
            self?.presentDocument(document, from: source)
        }
        scope.openSentVideo = { [weak self] in self?.openSentVideo($0) }
        scope.openTranscriptVideo = { [weak self] in self?.openTranscriptVideo($0, from: $1) }
        scope.scrollToQuotedMessage = { [weak self] id in self?.scrollToQuotedMessage(id) }
        scope.openSpokenDiff = { [weak self] diff, artifact in
            guard let self, presentedViewController == nil else { return }
            let page = TranscriptSpokenDiffPage(diff: diff, artifact: artifact, client: client)
            present(UINavigationController(rootViewController: page), animated: true)
        }
        scope.openPeerThread = { [weak self] received in self?.openPeerThread(received) }
        scope.openNoticePage = { [weak self] source in self?.selectNoticeCard(source) }
        if !isReadOnly {
            scope.quoteSelection = { [weak self] text in self?.appendQuote(text) }
        }
        scope.reportWords = { [weak self] words in
            guard let self else { return }
            WordsReportSheet.present(words, from: self)
        }
        return scope
    }()

    /// Opens this conversation's session details page, when the reader pulls
    /// the conversation left past the message times and lets go. Nil leaves
    /// the drag showing the times only.
    var openAgentDetails: (() -> Void)? {
        didSet { collectionController?.timeReveal.openDetails = openAgentDetails }
    }
    var openAgentContext: (() -> Void)? {
        didSet { fallbackBadge?.openContext = openAgentContext }
    }

    var pushPeerThread: ((PeerThreadRoute) -> Void)?
    var pushVoiceCall: ((VoiceCallRoute) -> Void)?

    /// The chat: opens it, keeps it up to date and hands over finished rows.
    private(set) lazy var list = ChatListReader(
        client: client, session: session, harness: harness, copies: copies, table: levelWiring.table,
        templates: { [toolDisplay] records in await toolDisplay.noticeTemplates(for: records) },
        pictures: { [store, session, photos = photoStore] messages in
            await PromptStoredPhotos.messages(messages, session: session, photos: photos, sent: store)
        })
    /// What the makers of tools and notices say about how to draw them.
    private(set) lazy var toolDisplay = ToolDisplayStore(
        client: client, harness: harness, session: session, designs: designs)
    var look = ChatRowLook()
    /// The name of an entry in sight, or the one a jump leads to. Nil at the
    /// chat's end.
    var standsAt: String?
    /// Counts the ways taken through the chat: a jump, and the way back to its
    /// end. Only the last one still moves the screen.
    var ways = 0
    /// A jump is under way, so what is in sight isn't yet where it leads.
    var isGoing = false
    /// What the collection was last given.
    var drawnRows: [AlfonChatEntry] = []
    var drawnVersion = ChatDrawVersion()
    /// Which row of the list the drawn rows began with, and will begin with.
    var drawnStart = 0
    var proposedStart = 0
    /// The rows of the list before this one are the drawn ones.
    var rowsChangedFrom = 0
    /// Some rows are being prepared; they are drawn when that's done.
    var isPreparingRows = false
    var hasMeasuredFirstPage = false
    var richPrepGeneration = 0
    /// What was last taken from the list.
    var seenState: ChatListState?
    var seenOpenings = 0
    /// `ChatListDrawer.Drawing.calls` as the tools' views were last told.
    var seenCalls = 0
    var listed: (number: Int, ids: Set<String>) = (-1, [])
    var waiting: (number: Int, entries: [String: ChatListEntry]) = (-1, [:])
    /// The list, its opening and the records that the outbox was last told of.
    var settledSends: (list: Int, opening: Int, records: Int) = (-1, -1, -1)
    var entryPlaces: (number: Int, places: [String: Int]) = (-1, [:])
    /// Messages written on this screen, or that the computer took while it was
    /// open, until the list has them.
    var sentHere: Set<String> = []
    /// Takes back messages of the person's, on every device.
    private(set) lazy var takeBack: ChatTakeBack = {
        let takeBack = ChatTakeBack(client: client, session: session, harness: harness)
        takeBack.onChange = { [weak self] in self?.refreshScreen() }
        return takeBack
    }()
    /// Tells the person something for a moment, beside the chat.
    var onShortNote: ((String) -> Void)?
    /// The Fonso moved, so this chat isn't read any more.
    var readsHaveMoved = false
    var movedReadDestination: String?
    var chatIsAppearing = false
    var leavingList: Task<Void, Never>?
    /// Whether the Fonso writes to the person with a message of its own, which
    /// a call needs.
    var usesSay = false
    /// Whether the Fonso works, by the chat's own word.
    var isWorking: Bool { seenState?.activity == .busy }

    // Tool-page dependencies live on the chat so its tests can hold reads and
    // verify that evaluation finishes before any presentation begins.
    var toolPageOpenTask: Task<Void, Never>?
    var toolPageDirectory: AgentCreatureDirectory = .shared
    var toolPageLinks: ChatLinks = .shared
    var toolShellsAction: (() -> Void)?
    weak var toolShellsModel: ShellsTabModel?
    var toolShellTaskAction: ((String) -> Void)?
    /// The agent's move to another harness. While one is open, its line takes
    /// the summarizer line's place at the end of the chat.
    weak var harnessMove: HarnessMoveModel? {
        didSet { if harnessMove !== oldValue { followHarnessMove() } }
    }
    var harnessMoveObservation = 0
    /// The agent's waiting plan, which the creature panel offers as its New
    /// plan row (`AlfonChatView+CreaturePanel`).
    weak var nextPlan: NextPlanModel? {
        didSet { if nextPlan !== oldValue { followNextPlan() } }
    }
    lazy var toolPageWholeCall: ToolPageWholeCallLoader = { [weak self] call in
        guard let self else { return nil }
        return await self.wholeCall(for: call)
    }
    lazy var toolPageThumbnailStore = OccipitalThumbnailStore.shared

    var toolPagePrepare: ToolPagePrepare = { template, input, width, textSize, page in
        await ToolRowPreparer.shared.preparePage(
            template: template, input: input, width: width, textSize: textSize, page: page)
    }
    /// The shared library's page for a call, as JSON. Nil if it can't be asked.
    lazy var callViewShown: @MainActor (CallViewInput) async -> String? = { await CallViewReader.shared.shown($0) }
    lazy var toolPagePresent: (ToolPagePresentation) -> Void = { [weak self] presentation in
        guard let self else { return }
        switch presentation {
        case .sheet(let page):
            guard self.presentedViewController == nil else { return }
            self.presentToolDetail(page)
        case .page(let page):
            guard self.presentedViewController == nil else { return }
            self.letKeyboardGoForCoveringScreen()
            self.present(UINavigationController(rootViewController: page), animated: true)
        case .route(_, let action):
            action()
        }
    }

    /// Whether the app is in the foreground, asked whenever a poll cadence is
    /// about to start.
    ///
    /// Injectable for the same reason the poll cadences inject their clocks:
    /// the real answer lives on `UIApplication`, which is process-global, and
    /// a test that reads it is coupled to the whole process — including the
    /// lifecycle notifications other tests post. The default asks the real
    /// state; a fixture supplies its own.
    let isForeground: @MainActor () -> Bool
    /// Messages sent from this device to this alfonso.
    ///
    /// A sent message becomes a user turn in the alfonso's session and comes
    /// back in the transcript — but not instantly, so this record covers the
    /// window in between. Without it, a message that provably landed leaves no
    /// trace on the screen that sent it.
    ///
    /// Drawn optimistically on the tap, then persisted before dispatch and marked
    /// confirmed only after the daemon accepts delivery.
    var sentMessages: [SentMessage] = []
    /// The undelivered messages for which the outbox was asked whether they are this phone's.
    var soughtUndelivered: Set<String> = []
    /// Screen content version for optimistic edits and adopted store mutations.
    /// Count and newest ID cannot reveal an in-place delivery-state change.
    var sentStoreRevision = 0
    var availableLibraryVideos: Set<String> = []
    var memoryOnlySent: [String: SentMessage] = [:]
    lazy var thinkingTracker = ThinkingSendTracker.session(session, computer: client.computerID, outbox: outbox)
    var thinkingClearance: CGFloat = 0
    var thinkingSliding = false
    var thinkingSlideGeneration = 0
    /// The message whose reply waits until the cloud is gone.
    var messageBehindCloud: String?
    /// The last run at the moment a message was sent.
    var thinkingRunAtSend: (message: String, run: String?)?
    var thinkingPageVisible = false
    var hasShownOptimisticSend = false
    var sendBubbleDiagnostic = SendBubbleDiagnostics.shared
    /// The placeholder stays out of the cleared field until its flight ends,
    /// and the jump arrow stays off (`showJumpButton`).
    var sendMorphFlight: SendMorph.Flight? {
        didSet {
            composerContainer.holdPlaceholderBack(sendMorphFlight != nil)
            if (sendMorphFlight != nil) != (oldValue != nil) { showJumpButton(isAwayFromNewest, at: .flightChanged) }
        }
    }
    var sendMorphHoldsComposerWidth = false
    var submittingAttachmentStages: [StagedComposerAttachment]?

    // Preparation can finish after Send took its chip out of the tray, and the
    // reader can add an image for the next message meanwhile. So a callback
    // finds its chip by id, among the ones being sent and the ones in the tray.
    // A callback for a chip the user removed finds none and does nothing.
    func preparationStages(holding id: UUID) -> [StagedComposerAttachment]? {
        [submittingAttachmentStages ?? [], stagedAttachments].first { $0.contains { $0.id == id } }
    }

    /// Changes the chip `id` in the list that holds it, and says whether one did.
    @discardableResult
    func updatePreparationStage(id: UUID, _ change: (inout StagedComposerAttachment) -> Void) -> Bool {
        if let index = submittingAttachmentStages?.firstIndex(where: { $0.id == id }) {
            change(&submittingAttachmentStages![index])
        } else if let index = stagedAttachments.firstIndex(where: { $0.id == id }) {
            change(&stagedAttachments[index])
        } else {
            return false
        }
        return true
    }

    func adoptStoredSent(_ stored: [SentMessage]) {
        let storedIDs = Set(stored.map(\.id))
        sentMessages = stored + sentMessages.filter { memoryOnlySent[$0.id] != nil && !storedIDs.contains($0.id) }
        sentStoreRevision &+= 1
        refreshLibraryVideoAvailability()
    }
    /// Whether the bar wears its editing appearance: wide while the field is
    /// being edited, narrow at rest.
    ///
    /// Follows the field's own begin- and end-editing callbacks rather than
    /// asking whether it is first responder. That question has more than one
    /// answer while the keyboard leaves: an interactive drag can end editing
    /// while the field still reports itself as first responder, and a bar laid
    /// out from that answer stayed wide after the keyboard had gone, so a drag
    /// ended in a different resting layout from every other way of closing the
    /// keyboard. The callbacks are sent once per edit, whatever closed it.
    var composerIsFocused: Bool { composer.isEditing }
    var composerHasDraftText: Bool { !draft.isEmpty || composer.quoteDocument != nil }
    /// A draft keeps its writing width after the keyboard closes and while its
    /// send is flying. The wide bar also fits a picked command and its Run control.
    var composerBarIsWide: Bool {
        composerIsFocused || composerHasDraftText || sendMorphHoldsComposerWidth || commandPalette.picked != nil
    }
    /// Incremented for deliberate moves to the end, such as sending or pressing
    /// the jump control. Ordinary transcript arrivals do not issue a scroll
    /// command.
    var scrollToNewestRequest = 0
    /// Reveals freshness uncertainty only when an opening or returning read outlasts the normal
    /// fast path. Keeping this in navigation chrome leaves transcript row positions
    /// unchanged when the check appears or retires.
    lazy var freshnessOverrun = ConversationFreshnessOverrun(
        delay: Self.freshnessRevealDelay, onVisibilityChange: { [weak self] isVisible in
            self?.freshness.checkingRead = isVisible
        })
    /// The 400 ms grace clears the measured 225 ms ordinary read without a flash,
    /// while still explaining the materially slower 1–2 second relay path. This is
    /// the same reveal-only-after-an-overrun rule used for transient turn activity.
    static let freshnessRevealDelay = Duration.milliseconds(400)
    /// Shows why nothing new comes, such as a stopped program, while the chat
    /// stays open. Many restarts are over before that, and nobody has to hear
    /// of them.
    lazy var troubleLasts = ConversationFreshnessOverrun(
        delay: .seconds(10), onVisibilityChange: { [weak self] isVisible in
            if isVisible { self?.refreshScreen() } // and the list's own change redraws once it's back
        })
    static let freshnessIndicatorText = String(localized: .Projects.chatChecking)
    static let freshnessIndicatorAccessibilityID = "conversation-freshness-check"
    /// The collection reports only this discrete answer; its offsets and item
    /// measurements remain owned by UIKit.
    var isAwayFromNewest = false

    /// Which of the folded rows are drawn: the newest ones at first, more as
    /// the reader scrolls up (`TranscriptRenderWindow`).
    var renderWindow = TranscriptRenderWindow()
    /// The window whose next block of older rows was last measured ahead of
    /// its growth (`warmRowsAboveWindow`).
    var warmedAboveWindow: TranscriptRenderWindow?
    /// Caches transcript attachment thumbnails so rows that refer to the same file
    /// can reuse one daemon answer.
    let thumbnailCache = TranscriptAttachmentThumbnailCache()
    /// Where photo library permission is read and requested. Replaced by tests,
    /// which cannot answer the system's prompt.
    lazy var photoLibraryAuthorization: any PhotoLibraryAuthorizing =
        SystemPhotoLibraryAuthorization()
    /// Builds the library the photo grid shows. Replaced by tests, which
    /// supply pictures of their own.
    lazy var makePhotoGridLibrary: @MainActor () -> any PhotoGridLibrary = {
        SystemPhotoGridLibrary()
    }
    /// Coded full-image refusals are stable for this conversation screen, while
    /// successful full bytes remain owned only by the viewer that requested them.
    var fullImageRefusals = Set<TranscriptAttachmentThumbnailReference>()
    /// The full-size copies of photos this phone sent. Replaced by tests, which
    /// keep their copies in a folder of their own.
    var photoStore: SentPhotoStore = .shared
    var sentPhotoReadiness: [String: SentPhotoReadiness] = [:]
    /// New words come at a reading pace. A test that looks at a whole answer at
    /// once turns it off.
    let pacesWords: Bool
    private var lastLayoutWidth: CGFloat = 0
    var unreadableHeight: CGFloat = 0
    var fallbackBadge: ModelFallbackBadge?
    weak var detailsHintTop: NSLayoutConstraint?
    lazy var fallbackNames = ModelNamesStore.shared(client: client)
    var bannerHeight: CGFloat { unreadableHeight + (fallbackBadge?.clearance ?? 0) }
    private let sceneTokens: SceneObserverTokens

    var collectionView: TranscriptCollectionView!
    var collectionController: TranscriptCollectionController!
    let emptyStateView = TranscriptEmptyStateView()
    /// Opens a place of the app that a reason names, such as the sign-ins. Home sets it.
    var openPlace: ((TroublePlace) -> Void)? {
        didSet { emptyStateView.openPlace = openPlace }
    }
    var emptyStateBottomConstraint: NSLayoutConstraint?
    /// The line across the top while the conversation can't be read. Made
    /// the first time it shows, as most chats never show it.
    var unreadableBanner: TranscriptUnreadableBannerView {
        if let madeUnreadableBanner { return madeUnreadableBanner }
        let made = TranscriptUnreadableBannerView()
        installBanner(made)
        madeUnreadableBanner = made
        return made
    }
    private(set) var madeUnreadableBanner: TranscriptUnreadableBannerView?
    let jumpBand = ControlOnlyHitTestView()
    let freshness = ConversationFreshness()
    private let opensSessionDetailsWhenReadOnly: Bool

    let edgeScrim = TranscriptEdgeScrim()
    /// Holds the fade's top to the capsule's top; active while no banner
    /// shows.
    var edgeScrimToCapsule: NSLayoutConstraint?
    /// Holds the fade's top to the banner's top; active while a banner shows.
    var edgeScrimToBanner: NSLayoutConstraint?
    let jumpButton = ComposerControlStyle.jumpToNewestButton(
        accessibilityLabel: String(localized: .Projects.chatJump))

    var sender: any AlfonChatSender { composer.sender }
    var draft: String {
        get { composer.draft }
        set {
            composer.draft = newValue
            composer.quoteDocument = nil
        }
    }
    var stagedAttachments: [StagedComposerAttachment] {
        get { composer.stagedAttachments }
        set { composer.stagedAttachments = newValue }
    }
    var photoPreparationTasks: [UUID: Task<Void, Never>] {
        get { composer.photoPreparationTasks }
        set { composer.photoPreparationTasks = newValue }
    }
    var photoPreparation: PhotoAttachmentPreparation { composer.photoPreparation }
    weak var composerPhotoPreview: ComposerPhotoPreviewViewController?
    var isSending: Bool {
        get { composer.isSending }
        set { composer.isSending = newValue }
    }
    var sendError: String? {
        get { composer.sendError }
        set { composer.sendError = newValue }
    }
    var availability: AlfonChatAvailability {
        get { routeIsUnavailable ? .notPermitted : composer.availability }
        set { composer.availability = newValue }
    }
    var shouldRestoreComposerFocusAfterAttachmentFlow: Bool {
        get { composer.shouldRestoreFocusAfterAttachmentFlow }
        set { composer.shouldRestoreFocusAfterAttachmentFlow = newValue }
    }
    var keyboardBottomInset: CGFloat {
        get { composer.keyboardBottomInset }
        set { composer.keyboardBottomInset = newValue }
    }
    var composerContentHeight: CGFloat {
        get { composer.contentHeight }
        set { composer.contentHeight = newValue }
    }
    var isUpdatingHeight: Bool {
        get { composer.isUpdatingHeight }
        set { composer.isUpdatingHeight = newValue }
    }
    var composerTextHeight: CGFloat {
        get { composer.textHeight }
        set { composer.textHeight = newValue }
    }
    var composerField: ComposerTextField { composer.field }
    var composerContainer: ScreenComposerContainer { composer.container }

    /// The Alfonso-centric home puts the focused agent's creature where the
    /// paperclip lived; other surfaces leave this nil and keep the paperclip.
    var composerIdentityAvatar: UIImage? {
        didSet {
            composerContainer.setLeadingAvatar(composerIdentityAvatar)
            creaturePanel?.replaceCreature(composerIdentityAvatar)
            guard (oldValue == nil) != (composerIdentityAvatar == nil) else { return }
            composerContainer.setVoiceRecordingOffered(voiceRecordingOffered)
            // The creature shows even when the session takes no attachments,
            // which can move where the text starts.
            resizeComposerField()
        }
    }

    /// The agent this chat belongs to, given by the home screen. With it, a
    /// tap on the creature opens the creature panel (`CreaturePanelPresenter`)
    /// in place of the attachment menu; without it, the menu stays.
    var creaturePanelAgentID: String? {
        didSet { wireCreaturePanel() }
    }
    /// The card the creature opens, made the first time it is tapped.
    var creaturePanel: CreaturePanelPresenter?
    /// The panel's reads and model changes for this chat's agent.
    var creaturePanelModel: CreaturePanelModel?

    /// The identity control while the home screen's travelling creature flies
    /// into it, from 0 as the page starts to slide in to 1 at rest, or nil
    /// when nothing travels (`ScreenComposerContainer.setLeadingControlArrival(_:)`).
    func setComposerIdentityArrival(_ progress: CGFloat?) {
        composerContainer.setLeadingControlArrival(progress)
    }
    var composerStack: PassthroughStackView { composer.stack }
    var composerBanner: ComposerBannerView { composer.banner }

    init(
        agentLabel: String,
        session: String,
        sender: any AlfonChatSender,
        client: any ManagementClient,
        harness: String,
        levelWiring: ChatLevelWiring,
        computerName: String? = nil,
        store: SentMessageStore = .shared,
        outbox: MessageOutbox = .shared,
        compositions: ChatCompositionCache = .shared,
        copies: ChatListCopies = AppStores.current.chatCopies,
        designs: ToolDesignCopies = AppStores.current.toolDesigns,
        photoPreparation: @escaping PhotoAttachmentPreparation = { data, filename, capability in
            await Task.detached(priority: .userInitiated) {
                AttachmentPreparer.prepare(
                    data: data, filename: filename, capability: capability)
            }.value
        },
        isForeground: @escaping @MainActor () -> Bool = {
            UIApplication.shared.applicationState == .active
        },
        // Where the app's become-active and resign-active announcements are
        // heard. UIKit posts them on the default center for the whole process,
        // so a test that plays the app leaving and returning takes its own
        // center rather than posting to every screen other tests have open.
        lifecycleNotifications: NotificationCenter = .default,
        readOnly: Bool = false,
        opensSessionDetailsWhenReadOnly: Bool = false,
        sessionRoute: SessionRoute? = .occipital,
        sessionRunner: String? = nil,
        routeLifetime: SessionRouteLifetime? = nil,
        routeLookupPending: Bool = false,
        pacesWords: Bool = true
    ) {
        self.agentLabel = agentLabel
        self.levelWiring = levelWiring
        self.computerName = computerName
        self.session = session
        self.harness = harness
        self.isReadOnly = readOnly
        self.opensSessionDetailsWhenReadOnly = opensSessionDetailsWhenReadOnly
        let composer = AlfonComposerCapability(
            composition: compositions.composition(for: session, on: client.computerID),
            sender: sender, photoPreparation: photoPreparation)
        self.composer = composer
        self.store = store
        self.outbox = outbox
        self.compositions = compositions
        self.copies = copies
        self.designs = designs
        let routed = client as? SessionRouteClient ?? SessionRouteClient(
            base: client, lifetime: routeLifetime ?? SessionRouteLifetime(), computerID: client.computerID)
        self.client = routed
        self.sessionRoute = sessionRoute
        self.routeLookupPending = routeLookupPending
        self.sessionRunner = sessionRunner
        self.routeLifetime = routed.lifetime
        self.isForeground = isForeground
        self.pacesWords = pacesWords
        self.sceneTokens = SceneObserverTokens(center: lifecycleNotifications)
        super.init(nibName: nil, bundle: nil)
        routed.lifetime.onChatNotReadable = { [weak self] in self?.showChatNotReadable() }
        routed.lifetime.onWatchesResumed = { [weak self] in self?.reopenList() }
        if let sessionRoute {
            outbox.register(sender: sender, session: session, computer: client.computerID, route: sessionRoute)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    // MARK: Screen construction

    override func viewDidLoad() {
        super.viewDidLoad()
        // The app's paper, as every other page has, not the system's white.
        view.backgroundColor = AgentPagePalette.UIColors.paper
        // The caret, selected text and anything else drawn in the screen's tint
        // take the app's ink rather than the system's blue.
        view.tintColor = AgentPagePalette.UIColors.ink
        buildTranscript()
        collectionView.pagingAnimationAllowed = isInView && isForeground()
        buildEmptyState()
        buildEdgeScrim()
        buildComposerOverlay()
        if !isReadOnly { showLostAttachmentNotice() }
        wireComposer()
        loadRestoredThumbnails()
        if !isReadOnly { observeModelFallback() }
        if !isReadOnly || opensSessionDetailsWhenReadOnly { sessionStop.open() }
        observeScenePhase()
        observeOutbox()
        observeChatLevel()
        collectionController.onToggleStretch = { [weak self] in self?.toggleChatStretch($0, open: $1) }
        collectionController.onChatApproval = { [weak self] in self?.openChatApproval?($0) }
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self, UITraitHorizontalSizeClass.self]) {
            (chat: AlfonChatViewController, _) in
            chat.look.keepsPlace = true
            chat.refreshScreen()
        }
        readSentMessages()
        openList()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        chatIsAppearing = true
        followList()
        refreshScreen()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        chatIsAppearing = false
        sendMorphFlight?.finish("the chat closed")
        chatPageAppeared = false
        approvalOpen?.cancel()
        updateSummarizerVisibility()
        updatePageVisibility()
        collectionController.setWakeRoomTitleObservationActive(false)
        collectionView?.pagingAnimationAllowed = false
        thinkingPageVisible = false
        toolDetailsPageVisible = false
        toolContextDetails.cancel()
        composerContainer.receiveThinking(.visibility(false))
        // A presented picker or sheet does not remove this screen.
        if isMovingFromParent || isBeingDismissed { madeVoiceSession?.close() }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        followList()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        thinkingPageVisible = true
        updateThinkingVisibility()
        if isInView { readSearchAvailability() }
        followList()
        chatPageAppeared = true
        updateSummarizerVisibility()
        updatePageVisibility()
        collectionController.setWakeRoomTitleObservationActive(isInView)
        collectionView.pagingAnimationAllowed = isInView && isForeground()
        toolDetailsPageVisible = true
        updateToolDetailsVisibility()
        updateToolDisplayVisibility()
        refreshVoiceWordList()
        refreshCallOffer()
        // Once per process: the first change to a level that draws calls
        // then finds their lines made.
        ChatLineViewPool.warmAhead(textSize: traitCollection.preferredContentSizeCategory,
                                   width: collectionView.bounds.width)
        // The next chat to open, and the next message, find their bubbles and
        // reply text views made.
        ChatRowViewPool.fill()
        #if DEBUG
        if let window = view.window { TouchLineIndicator.installIfRequested(in: window) }
        #endif
    }

    // MARK: The page the bar stands in

    /// Whether the reader can see this chat page. The home screen builds a
    /// chat page before showing it, beside the board, and covers it with
    /// drawers and other sections. When the page goes out of view the
    /// keyboard goes with it, rather than staying up over whatever took the
    /// page's place.
    var isInView = true {
        didSet {
            if isViewLoaded {
                updateSummarizerVisibility()
                collectionController.setWakeRoomTitleObservationActive(chatPageAppeared && isInView)
                updatePageVisibility()
                collectionView.pagingAnimationAllowed = isInView && isForeground()
                updateThinkingVisibility()
            }
            updateToolDisplayVisibility()
            updateToolDetailsVisibility()
            if isInView { readSearchAvailability() }
            if isInView && !oldValue && isViewLoaded {
                followList()
                _ = collectionController.reopenToolRows()
                refreshScreen()
            }
            guard isInView != oldValue, !isInView, isViewLoaded else { return }
            approvalOpen?.cancel()
            collectionController.rememberToolRowsBeforeHiding()
            list.settingsChanged()
            view.endEditing(true)
        }
    }

    private(set) var chatPageAppeared = false

    private func updatePageVisibility() {
        showPage(chatPageAppeared && isInView && isForeground() && routeIsActive)
    }

    /// Whether the person has this chat in front of them.
    func showPage(_ visible: Bool) {
        let appeared = visible && !isInFront
        isInFront = visible
        if appeared { onShown?() }
        collectionController?.setPageVisible(visible)
        StoppedMessageAlerts.shared.show(
            visible ? .init(agentID: linkScope.reviewTarget?.agentID, session: session, computer: client.computerID) : nil, on: self)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        placeModelFallback()
        // The command cards' heights depend on the page's width.
        if view.bounds.width != commandOverlayWidth {
            commandOverlayWidth = view.bounds.width
            updateCommandUI()
        }
        // The bar stands on the keyboard layout guide, and this pass has just
        // placed it. The transcript's clearance is set from the same guide in
        // the same pass, so it moves with the bar through the keyboard's
        // animation and through a drag.
        updateKeyboardInset()
        // A width change moves the conversation's wrapping, which the collection
        // answers from its own layout. The banner's height can change with it
        // too, and feeds the transcript's insets: recomputed from the new
        // width, never from anything the transcript itself laid out.
        guard view.bounds.width != lastLayoutWidth else { return }
        lastLayoutWidth = view.bounds.width
        Task { @MainActor [weak self] in
            self?.refreshScreen()
        }
    }

    /// Takes how far above the page's bottom the bar stands from the keyboard
    /// layout guide, and redraws the conversation's clearance when it moved.
    private func updateKeyboardInset() {
        let inset = ComposerPagePlacement.bottomInset(of: view)
        guard inset != keyboardBottomInset else { return }
        keyboardBottomInset = inset
        _ = collectionController.updateInsets(
            topInset: bannerHeight + TranscriptCollectionMetrics.edgePadding + view.safeAreaInsets.top,
            bottomInset: transcriptBottomInset)
        updateEmptyStateClearance()
        // How tall the card with the reason may be depends on the room above the keyboard.
        if voiceReason != nil { updateComposerBanner() }
    }

    /// Keyed on the scene phase rather than the view's lifetime: the view stays
    /// mounted when the app goes to the background.
    private func observeScenePhase() {
        sceneTokens.foreground = sceneTokens.center.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.commandPalette.setActive(true)
                self.updateSummarizerVisibility()
                self.refreshLibraryVideoAvailability()
                guard self.view.window != nil else { return }
                self.collectionView.pagingAnimationAllowed = self.isInView
                self.updatePageVisibility()
                self.updateToolDisplayVisibility()
                self.reopenList()
                self.refreshScreen()
                self.updateToolDetailsVisibility()
                self.updateThinkingVisibility()
            }
        }
        sceneTokens.resign = sceneTokens.center.addObserver(
            forName: UIApplication.willResignActiveNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.collectionView?.pagingAnimationAllowed = false
                self.freshnessOverrun.finish()
                self.followList()
                self.toolDisplay.setOnScreen(false)
                self.showPage(false)
                self.toolContextDetails.cancel()
                self.commandPalette.setActive(false)
                self.updateSummarizerVisibility(forceClosed: true)
                self.composerContainer.receiveThinking(.visibility(false))
            }
        }
    }

    /// Whether the chat has drawn what it holds since it was built: the rows
    /// of its saved copy, or the empty, loading or unreadable state when it
    /// holds none. The home screen keeps the chat this one replaces on
    /// screen until then, so switching agents never shows an empty chat.
    private(set) var hasFirstPaint = false
    private var firstPaintActions: [() -> Void] = []
    /// Whether the first page's rows are measured a few at a time (`HomeChatPage`).
    var paintsFirstPageGradually = false
    /// Whether the kept copy has been read. A draw before it shows
    /// a chat that holds nothing yet, which is not what it holds.
    var savedCopyRead = false

    /// Calls `action` once the chat has drawn what it holds, at once if it
    /// has.
    func whenFirstPainted(_ action: @escaping () -> Void) {
        if hasFirstPaint { action() } else { firstPaintActions.append(action) }
    }

    func noteFirstPaint() {
        guard !hasFirstPaint, savedCopyRead else { return }
        hasFirstPaint = true
        let actions = firstPaintActions
        firstPaintActions = []
        for action in actions { action() }
    }

    // MARK: Screen updates

    /// Whether a redraw waits for a scroll elsewhere on screen to stop
    /// (`refreshScreen`).
    var redrawWaitsForScroll = false
    #if DEBUG
    var onTranscriptRedrawForTesting: (() -> Void)?
    #endif

    /// How many times the names offered were worked out and shown again.
    /// Tests read it.
    var mentionListUpdates = 0

    /// True while a picked name's chip goes in, before the transcribed spans
    /// have been told of the edit.
    var isPickingMention = false

    /// The draft and width the field was last measured at.
    var measuredComposerDraft: (draft: NSAttributedString, width: CGFloat)?
    /// How many times the field's draft was laid out to find its height.
    /// Tests read it.
    var composerFieldMeasurements = 0

    // MARK: Sending

    var thinkingConnection = "unknown"
    var thinkingBusyWaitID: String?
}

/// Owns the scene-phase observer tokens, removed when the screen goes. Held
/// in an object of their own so teardown doesn't cross actor isolation in a
/// deinit: a screen is main-actor, and a deinit is not.
private final class SceneObserverTokens: @unchecked Sendable {
    /// Where the app's lifecycle announcements are heard: the default center
    /// in the app, a private one in a test.
    let center: NotificationCenter
    var foreground: NSObjectProtocol?
    var resign: NSObjectProtocol?

    init(center: NotificationCenter) { self.center = center }

    deinit {
        if let foreground { center.removeObserver(foreground) }
        if let resign { center.removeObserver(resign) }
    }
}
