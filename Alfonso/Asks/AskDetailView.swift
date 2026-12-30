import Observation
import SubcChatAskSupport
import UIKit

/// The open ask, including replies, evidence, and the active answer controls.
final class AskDetailView: UIViewController, UIScrollViewDelegate {
    let model: AskListViewModel
    let ask: AskRequest
    let computerNames: [String]
    private let environment: AppEnvironment?
    private let activity: UserActivityMonitor?
    private let pollSleep: (@MainActor (Duration) async -> Void)?
    private let closePage: (@MainActor () -> Void)?
    let copyDraft: (String) -> Void
    let now: () -> Date
    let locale: Locale
    let mentionSource: MentionSuggestionSource?
    var referenceDirectory: AgentCreatureDirectory = .shared
    var hireProposalPlace: HireProposalPlace? { didSet { refreshContent() } }
    var retireProposalFacts: RetireProposalFacts? { didSet { refreshContent() } }
    var changeHireProposal: ((AskRequest, HireDecision) -> Void)? { didSet { refreshContent() } }
    var hireFailureSentence: (String?) -> String = { _ in String(localized: .Asks.hireWhyOther) }
    var hireDeclining = false { didSet { refreshContent() } }
    let hireReplyKey = "hire-decline-reply"
    private var sceneState: UIScene.ActivationState
    private var refreshTask: Task<Void, Never>?
    private var startedDetailRead = false
    private var appeared = false
    private var focused = false
    private var lastThread: [AskThreadEntry]?
    var detail: AskRequest?
    var freeText: String
    var clarificationText: String
    var earlierRoundsOpen = false
    var parkDraft: String? { didSet { if (oldValue == nil) != (parkDraft == nil) { refreshContent() } } }
    var openAgainDraft: String? { didSet { if (oldValue == nil) != (openAgainDraft == nil) { refreshContent() } } }
    var mentionEditors: [String: MentionTextBoxView] = [:]
    private weak var mentioning: MentionTextBoxView?
    var voiceInputs: [String: VoiceInputButton] = [:]
    var numberEditors: [String: UITextField] = [:]
    var freeTextComposer: (block: AskPageColumn, actions: AskPageControlSlot)?
    var formRows: AskFormRows?
    var clarificationThreadView: AskClarificationThreadView?
    let clarificationSection = AskPageColumn()
    var clarificationComposer: (block: AskPageColumn, actions: AskPageControlSlot, send: AskPageButton)?
    enum PageSection: Equatable {
        case keptDraft, recipient
        case opening, evidence, defaultDecision, notice, status, form, options, freeText, notes, clarification, dismiss, openAgain
        case hireFacts, hireReason, hireNote, hireActions
    }
    typealias PageSectionRow = (id: PageSection, view: UIView)
    var pageSections: [PageSectionRow] = []
    private(set) var paragraphViews: [AskPageParagraphsView] = []
    private(set) var linkScope: ChatLinkScope?
    /// The unsent notes on the question's documents, as the page draws them.
    private(set) var documentNotes = AskDocumentNotes()
    struct EvidenceSectionKey: Equatable {
        let requestID: String
        let attachments: [AskAttachment]
        let fetchStates: [AskAttachmentFetchState?]
        let notes: [String?]
        let news: AskReviewNews.Lines
        let failureComputerName: String?
    }
    var evidenceSection: (key: EvidenceSectionKey, block: UIView, rows: AskEvidenceRowsView)?
    var evidenceRowsView: AskEvidenceRowsView? { evidenceSection?.rows }
    enum StripSlot: Hashable { case answer, thread(Int) }
    var photoStrips: [StripSlot: (attachments: [AskAttachment], view: AskAttachedPhotoStrip)] = [:]
    private var reveal: UIView?
    private var revealWhenKeyboardCloses = false
    private var keepClarificationAnchored = false
    private enum ReadingRow {
        case turn(AskThreadEntry, index: Int)
        case section(PageSection)
        case composer
    }
    private var readingPosition: (row: ReadingRow, y: CGFloat)?
    private var layingOutRows = false
    private var pageTop: CGFloat = 0
    private var pageBottom: CGFloat = 0
    private var keyboardHeight: CGFloat = 0
    private var laidOutWidth: CGFloat = 0
    private var input: RenderInput?
    private var observation = 0
    private var rendered = false
    private var dismissing = false
    private var restoredDraft = false
    private weak var reader: UIViewController?
    private var openedAttachment: AskAttachmentRef?
    private var attachmentSources: [AskAttachmentRef: WeakSource] = [:]
    private let content: AskPageColumn
    let scroll = UIScrollView()
    private(set) var viewsReconfigured = 0
    enum SendControl: Equatable {
        case question, freeText, form, option(AskOption.ID), dismiss, park, unpark, openAgain, hireDecision
    }
    private var sendingControl: SendControl?
    /// Diagrams in the ask's notes, by note text, laid out before the page is
    /// built, the way chat lays out a reply's diagrams before inserting it.
    private(set) var openingDiagrams: [String: AskProseDiagrams] = [:]
    private var diagramNotesTried: Set<String> = []
    private var diagramPreparation: Task<Void, Never>?
    private var diagramsAwaitWidth = false

    init(model: AskListViewModel, ask: AskRequest,
         environment: AppEnvironment? = nil, activity: UserActivityMonitor? = nil,
         sceneState: UIScene.ActivationState = .foregroundActive, computerNames: [String] = [],
         pollSleep: (@MainActor (Duration) async -> Void)? = nil,
         answerDraft: String = "", clarificationDraft: String = "", now: @escaping () -> Date = { .now },
         mentionSource: MentionSuggestionSource? = nil, locale: Locale = .autoupdatingCurrent,
         copyDraft: @escaping (String) -> Void = { UIPasteboard.general.string = $0 },
         close: (@MainActor () -> Void)? = nil) {
        self.model = model
        self.ask = ask
        self.environment = environment
        self.activity = activity
        self.sceneState = sceneState
        self.computerNames = computerNames
        self.pollSleep = pollSleep
        self.freeText = answerDraft
        self.clarificationText = clarificationDraft
        self.now = now
        self.locale = locale
        self.mentionSource = mentionSource
        self.closePage = close
        self.copyDraft = copyDraft
        let isProposal = HireDecision.isProposal(ask)
        content = AskPageColumn(padding: UIEdgeInsets(top: isProposal ? 0 : 6, left: 18, bottom: isProposal ? 0 : 48, right: 18))
        super.init(nibName: nil, bundle: nil)
        title = String(localized: .Asks.askTab)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used") }

    var current: AskRequest { model.currentRecord(opened: ask, detail: detail) }
    var referenceProject: ProjectInformation? {
        if let id = current.askerAgentID, !id.isEmpty { return referenceDirectory.projectsByAgentID[id] }
        return referenceDirectory.entry(session: current.askerSessionID)?.projectInformation
    }
    var canSend: Bool { !model.isSubmitting && !model.isPreparingPhotos && !model.isAwaitingOutcome(current.requestID) }

    func isSending(_ control: SendControl) -> Bool { sendingControl == control && model.isSubmitting }

    func send(_ control: SendControl, action: @escaping @MainActor () async -> Void) {
        Task {
            guard sendingControl == nil, canSend else { return }
            sendingControl = control
            defer {
                sendingControl = nil
                refreshContent()
            }
            await action()
        }
    }

    lazy var answerPhotos = AskPhotoComposer(model: model, requestID: ask.requestID, clarification: false, presenter: self)
    lazy var questionPhotos = AskPhotoComposer(model: model, requestID: ask.requestID, clarification: true, presenter: self)

    override func viewDidLoad() {
        super.viewDidLoad()
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.keyboardDismissMode = .interactive
        scroll.showsVerticalScrollIndicator = false
        scroll.delegate = self
        view.addSubview(scroll)
        scroll.addSubview(content)
        view.accessibilityElements = [scroll]
        if isHireDecision {
            registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: Self, _) in
                view.mentionEditors[view.hireReplyKey] = nil
                view.voiceInputs[view.hireReplyKey] = nil
                view.input = nil
                view.refreshContent()
            }
        }
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: Self, _) in
            guard view.input?.keptDraft != nil else { return }
            view.input = nil
            view.refreshContent()
        }
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardMoved(_:)), name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(appResigns), name: UIApplication.willResignActiveNotification, object: nil)
        model.syncFormDraft(with: current)
        model.dropSentDraft(for: current)
        refreshContent()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        appeared = true
        refreshContent()
        restartRefresh()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        clarificationThreadView?.updateViewport()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        appeared = false
        if let ask = input?.record, let computer = model.attachmentClient(for: ask.requestID).computerID {
            model.reviews.news.leftQuestion(ask, on: computer)
        }
        keepOpenDraft()
        stopRefresh()
        model.disarmAnswer()
        clearFilesWhenReaderIsClosed()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let frame = isHireDecision ? view.bounds.inset(by: .init(top: pageTop + 6, left: 0, bottom: pageBottom + 10, right: 0)) : view.bounds
        scroll.setFrameKeepingBounce(frame)
        if diagramsAwaitWidth, scroll.bounds.width > 0 {
            diagramsAwaitWidth = false
            refreshContent()
        }
        layoutRowsIfNeeded()
        revealAfterKeyboardDismissalIfReady()
        placeMentionList()
    }

    private func layoutRowsIfNeeded() {
        let width = scroll.bounds.width
        guard width > 0, width != laidOutWidth else { return }
        rememberReadingPosition()
        layingOutRows = true
        // Keep the editor at the same height on screen when rows above it change size.
        let editor = focusedEditor().flatMap { editor in
            editor.window != nil && editor.bounds.height > 0
                && !scroll.isTracking && !scroll.isDecelerating && !scroll.isScrollAnimating
                ? editor : nil
        }
        let editorY = editor.map { $0.convert($0.bounds, to: content).minY }
        let offset = scroll.contentOffset.y
        laidOutWidth = width
        let size = content.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        content.frame = CGRect(origin: .zero, size: size)
        content.layoutIfNeeded()
        AskPageUI.nameProse(in: content)
        scroll.contentSize = size
        if keepClarificationAnchored {
            readingPosition = nil
            if let block = clarificationComposer?.block, let offset = revealOffset(for: block, bottomInset: pageBottom) {
                scroll.contentOffset.y = offset
            }
            // A provisional thread can briefly shorten the scroll range. Keep
            // the old anchor until the measured rows restore the full range.
            if laidOutWidth == width && clarificationRowsAreMeasured { keepClarificationAnchored = false }
        } else if let editor, let editorY, editor.isDescendant(of: content) {
            readingPosition = nil
            let shift = editor.convert(editor.bounds, to: content).minY - editorY
            let minY = -scroll.adjustedContentInset.top
            let maxY = max(minY, size.height + scroll.adjustedContentInset.bottom - scroll.bounds.height)
            let anchored = min(maxY, max(minY, offset + shift))
            if scroll.contentOffset.y != anchored { scroll.contentOffset.y = anchored }
        } else {
            restoreReadingPosition()
        }
        layingOutRows = false
        clarificationThreadView?.updateViewport()
    }

    private var isReadingWithoutScrolling: Bool {
        !scroll.isTracking && !scroll.isDecelerating && !scroll.isScrollAnimating && !revealWhenKeyboardCloses
    }

    private func rememberReadingPosition() {
        guard !layingOutRows, isReadingWithoutScrolling else { return }
        if isAtClarificationAnchor { keepClarificationAnchored = true }
        guard readingPosition == nil, !keepClarificationAnchored, focusedEditor() == nil,
              scroll.contentOffset.y > -scroll.adjustedContentInset.top else { return }
        let viewport = scroll.bounds.inset(by: scroll.adjustedContentInset)
        func frame(_ view: UIView) -> CGRect { view.convert(view.bounds, to: scroll) }
        guard let section = pageSections.first(where: { frame($0.view).intersects(viewport) }) else { return }
        if section.id == .clarification {
            if let thread = clarificationThreadView,
               let turn = thread.firstTurn(in: thread.convert(viewport, from: scroll)) {
                readingPosition = (.turn(thread.input.entries[turn.index], index: turn.index),
                                   thread.convert(turn.frame, to: scroll).minY - scroll.contentOffset.y)
                return
            }
            if let composer = clarificationComposer?.block, composer.isDescendant(of: content),
               frame(composer).intersects(viewport) {
                readingPosition = (.composer, frame(composer).minY - scroll.contentOffset.y)
                return
            }
        }
        readingPosition = (.section(section.id), frame(section.view).minY - scroll.contentOffset.y)
    }

    private func restoreReadingPosition() {
        guard isReadingWithoutScrolling, let position = readingPosition else {
            readingPosition = nil
            return
        }
        let frame: CGRect?
        switch position.row {
        case let .turn(entry, index):
            if let thread = clarificationThreadView, let row = thread.frame(of: entry, near: index) {
                frame = thread.convert(row, to: scroll)
            } else { frame = nil }
        case let .section(id):
            frame = pageSections.first { $0.id == id }.map { $0.view.convert($0.view.bounds, to: scroll) }
        case .composer:
            if let block = clarificationComposer?.block, block.isDescendant(of: content) {
                frame = block.convert(block.bounds, to: scroll)
            } else { frame = nil }
        }
        guard let frame else { readingPosition = nil; return }
        let wanted = frame.minY - position.y
        let minY = -scroll.adjustedContentInset.top
        let maxY = max(minY, scroll.contentSize.height + scroll.adjustedContentInset.bottom - scroll.bounds.height)
        let offset = min(maxY, max(minY, wanted))
        if scroll.contentOffset.y != offset { scroll.contentOffset.y = offset }
        // A provisional layout can temporarily make the old position unreachable.
        if offset == wanted || clarificationRowsAreMeasured { readingPosition = nil }
    }

    func relayoutRows() {
        rememberReadingPosition()
        func invalidate(_ view: UIView) {
            (view as? AskPageColumn)?.invalidateMeasurements()
            view.subviews.forEach(invalidate)
        }
        invalidate(content)
        laidOutWidth = 0
        view.setNeedsLayout()
    }

    func relayoutContent(from changed: UIView) {
        guard changed.isDescendant(of: content) else { return }
        rememberReadingPosition()
        var ancestor = changed.superview
        while let parent = ancestor {
            (parent as? AskPageColumn)?.invalidateMeasurements()
            if parent === content { break }
            ancestor = parent.superview
        }
        laidOutWidth = 0
        view.setNeedsLayout()
    }

    func layoutDisclosure(_ disclosure: UIView) {
        relayoutContent(from: disclosure)
        view.layoutIfNeeded()
    }

    func updatePageInsets(top: CGFloat, bottom: CGFloat) {
        guard (pageTop, pageBottom) != (top, bottom) else { return }
        let wasAtTop = scroll.contentOffset.y <= -scroll.contentInset.top
        pageTop = top
        pageBottom = bottom
        updateScrollInset()
        if wasAtTop { scroll.contentOffset.y = -scroll.contentInset.top }
        view.setNeedsLayout()
    }

    private func updateScrollInset() {
        let bottom = isHireDecision ? max(0, keyboardHeight - pageBottom - 10) : max(pageBottom, keyboardHeight)
        scroll.contentInset = UIEdgeInsets(top: isHireDecision ? 0 : pageTop, left: 0, bottom: bottom, right: 0)
        placeMentionList()
    }

    func setSceneState(_ state: UIScene.ActivationState) {
        guard sceneState != state else { return }
        sceneState = state
        restartRefresh()
    }

    private func stopRefresh() {
        refreshTask?.cancel()
        refreshTask = nil
        if focused { environment?.liveHub.defocus(ask.requestID) }
        focused = false
    }

    private func restartRefresh() {
        stopRefresh()
        guard appeared, sceneState == .foregroundActive else { return }
        refreshTask = Task { [weak self, model, ask] in
            guard !Task.isCancelled else { return }
            let resuming = self?.startedDetailRead == true
            self?.startedDetailRead = true
            let record = await ManagementReadPriority.withBackground(if: resuming) {
                await model.loadDetail(requestID: ask.requestID)
            }
            guard !Task.isCancelled else { return }
            if let record { self?.didUpdateRecord(record) }
            await model.refreshDismissAvailability(requestID: ask.requestID)
            guard !Task.isCancelled else { return }
            await model.refreshClarificationAvailability(requestID: ask.requestID)
            guard !Task.isCancelled else { return }
            await model.refreshParkingAvailability(requestID: ask.requestID)
            guard !Task.isCancelled else { return }
            if let gone = model.goneAsk, gone.requestID == ask.requestID {
                self?.leaveGoneAsk(gone)
                return
            }
            guard let hub = self?.environment?.liveHub, let activity = self?.activity else { return }
            let pollSleep = self?.pollSleep
            self?.focused = true
            hub.focus(ask.requestID, openedPending: ask.isPending)
            await AskPollFloor.run(hub: hub, requestID: ask.requestID, idleSeconds: { activity.idleSeconds }, sleep: {
                if let pollSleep { await pollSleep($0) } else { await activity.waitForPoll($0) }
            })
        }
    }

    func didUpdateRecord(_ record: AskRequest) {
        detail = record
        model.applyLiveRecord(record)
        // A question sent just before the app closed can still be in the field.
        clearClarification(sent: model.dropSentDraft(for: current))
        refreshContent()
    }

    private func restoreDraft() {
        guard !restoredDraft, model.isOpen(current), let draft = model.preservedDraft(requestID: ask.requestID) else { return }
        restoredDraft = true
        if clarificationText.isEmpty { clarificationText = draft.clarification ?? "" }
        if freeText.isEmpty { freeText = draft.answer ?? "" }
    }

    private func leaveGoneAsk(_ gone: AskGone) {
        guard !dismissing, appeared || reader != nil else { return }
        dismissing = true
        keepEditorDraft()
        if model.preservedDraft(requestID: ask.requestID) != nil { environment?.liveHub.noteDraftPreserved(for: ask.requestID) }
        model.acknowledgeGone(requestID: ask.requestID)
        if let reader {
            reader.dismiss(animated: true) { [weak self] in
                guard let self else { return }
                self.reader = nil
                self.clearFilesWhenReaderIsClosed()
                self.finishClose()
            }
        } else { finishClose() }
    }

    private func keepEditorDraft() {
        model.preserveDraft(for: current, clarification: clarificationText, answer: freeText)
        model.dropSentDraft(for: current)
    }

    /// Keeps typed words for the next time the ask is opened, as the reader
    /// leaves the page or the app, which iOS may then close.
    private func keepOpenDraft() {
        guard !dismissing, model.isOpen(current) else { return }
        keepEditorDraft()
        // From here the saved draft follows the fields: deleting a field's
        // words deletes them there too, and they aren't put back.
        if model.preservedDraft(requestID: ask.requestID) != nil { restoredDraft = true }
    }

    @objc private func appResigns() {
        guard appeared || reader != nil else { return }
        keepOpenDraft()
    }

    /// Empties the question field once its question was sent. Words typed there
    /// since the send stay. A question is sent without the blanks around it.
    /// The saved draft goes with the field.
    func clearClarification(sent: String?) {
        guard let sent, clarificationText.trimmingCharacters(in: .whitespacesAndNewlines) == sent else { return }
        clarificationText = ""
        model.clearDraftField(\.clarification, requestID: ask.requestID)
    }

    var acceptsTranscription: Bool {
        appeared && !dismissing && model.goneAsk?.requestID != ask.requestID && model.isOpen(current)
    }

    func keptDraftCard(_ draft: PreservedDraft) -> AskDraftCard? {
        guard let key = model.draftKey(requestID: ask.requestID) else { return nil }
        return AskDraftCard(text: draft.text, traits: traitCollection, copy: { [copyDraft] in copyDraft(draft.text) },
            discard: { [weak self] in
                guard let self, model.askDrafts.discard(key) else { return }
                clarificationText = ""
                freeText = ""
                refreshContent()
            }, relayout: { [weak self] in self?.layoutDisclosure($0) })
    }

    private func clearFilesWhenReaderIsClosed() {
        if reader == nil { model.clearAttachmentFetches(requestID: current.requestID) }
    }

    func finishClose() {
        if let closePage { closePage() } else { dismiss(animated: true) }
    }

    private struct RenderInput: Equatable {
        var record: AskRequest
        let isOpen: Bool
        let submitting: Bool
        let sending: SendControl?
        let preparing: Bool
        let awaiting: Bool
        let dismissal: RoomActionAvailability
        let dismissNeedsUpdate: Bool
        let parkingAvailable: Bool
        let parked: AskParkMark?
        let editingParkNote: Bool
        let canOpenAgain: Bool
        let editingOpenAgainNote: Bool
        let clarification: RoomActionAvailability
        let armed: AskListViewModel.ArmedAnswer?
        let dismissalArmed: Bool
        var formArmed: Bool
        var draft: AskFormDraft?
        var formProblems: [String: AskForm.Problem]?
        let status: AskListViewModel.Status
        let notice: ScopedAskNotice?
        let photos: [MessageAttachment]
        let clarificationPhotos: [MessageAttachment]
        let previews: [UUID: Data]
        let filePreviews: [AskAttachmentRef: Data]
        let fileStates: [AskAttachmentRef: AskAttachmentFetchState]
        let thread: [AskThreadEntry]?
        let linkComputer: Int?
        let project: ProjectInformation?
        let mentions: MentionDisplaySnapshot
        let gone: AskGone?
        let keptDraft: PreservedDraft?
        let hire: HirePageInput?
        let recipient: AskRecipientFacts?
        let notes: AskDocumentNotes
        var freeText: String
        var clarificationText: String
    }

    var hasOwnAnswer: Bool { !freeText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    func editFreeText(_ text: String) {
        let had = hasOwnAnswer
        freeText = text
        // An option that waits for its second tap says whether these words stay behind.
        if had != hasOwnAnswer, model.armedAnswer?.requestID == ask.requestID {
            refreshContent()
        } else {
            input?.freeText = text
        }
        if restoredDraft, model.isOpen(current), text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            model.clearDraftField(\.answer, requestID: ask.requestID)
        }
    }

    func editClarification(_ text: String) {
        clarificationText = text
        input?.clarificationText = text
        if restoredDraft, model.isOpen(current), text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            model.clearDraftField(\.clarification, requestID: ask.requestID)
        }
    }

    func editFormValue(_ value: AskFormDraft.Value, question: String, requestID: String) {
        // Record only the draft change the mounted controls will handle. Leave
        // any earlier, unrendered changes for the observation callback.
        let draft = model.formDrafts[requestID]
        let problems = model.formRefusals[requestID]
        let armed = model.isFormArmed(requestID: requestID)
        model.setFormValue(value, question: question, requestID: requestID)
        guard let input, input.record.requestID == requestID, input.draft == draft,
              input.formProblems == problems, input.formArmed == armed else { return }
        self.input?.draft = model.formDrafts[requestID]
        self.input?.formProblems = model.formRefusals[requestID]
        self.input?.formArmed = model.isFormArmed(requestID: requestID)
    }

    private func renderInput() -> RenderInput {
        restoreDraft()
        let record = current, id = record.requestID
        let states = AskPhotos.readerFiles(in: record).reduce(into: [AskAttachmentRef: AskAttachmentFetchState]()) { states, file in
            states[file.ref] = model.attachmentFetchState(requestID: id, ref: file.ref)
        }
        return RenderInput(record: record, isOpen: model.isOpen(record), submitting: model.isSubmitting,
             sending: model.isSubmitting ? sendingControl : nil,
            preparing: model.isPreparingPhotos, awaiting: model.isAwaitingOutcome(id), dismissal: model.dismissAvailability,
            dismissNeedsUpdate: model.dismissNeedsUpdate(requestID: id),
            parkingAvailable: model.canChangeParking(requestID: id), parked: record.appParkMark, editingParkNote: parkDraft != nil,
            canOpenAgain: model.canOpenAgain(record), editingOpenAgainNote: openAgainDraft != nil,
            clarification: model.clarificationAvailability, armed: model.armedAnswer, dismissalArmed: model.isDismissalArmed(requestID: id, expectedRevision: record.revision ?? 1),
            formArmed: model.isFormArmed(requestID: id), draft: model.formDrafts[id], formProblems: model.formRefusals[id],
            status: model.status(for: id), notice: model.actionNotice, photos: model.answerPhotos[id] ?? [],
            clarificationPhotos: model.clarificationPhotos[id] ?? [], previews: model.photoPreviews,
            filePreviews: model.attachmentPhotoPreviews[id] ?? [:], fileStates: states,
            thread: model.sentClarificationThreads[id], linkComputer: model.linkComputer(for: id),
            project: referenceProject, mentions: .fleet(directory: referenceDirectory),
             gone: model.goneAsk, keptDraft: model.isOpen(record) ? nil : model.preservedDraft(requestID: id),
             hire: isHireDecision ? hirePageInput(record) : nil,
             recipient: recipientFacts(record),
             notes: isHireDecision ? AskDocumentNotes() : model.documentNotes(for: id),
             freeText: freeText, clarificationText: clarificationText)
    }

    func refreshContent() {
        guard isViewLoaded, !dismissing else { return }
        // A redraw builds new rows around each microphone, which takes it out
        // of the window for a moment and so stops a recording under a finger.
        // The redraw waits until the hold ends (`onHoldEnded`).
        if voiceInputs.values.contains(where: \.isHolding) { return }
        observation += 1
        let generation = observation
        let next = withObservationTracking { renderInput() } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.observation == generation else { return }
                self.refreshContent()
            }
        }
        if let gone = next.gone, gone.requestID == ask.requestID, appeared || reader != nil {
            leaveGoneAsk(gone)
            return
        }
        if input?.isOpen == true, !next.isOpen {
            // A send may be settling the ask. Let its completion clear the text
            // it actually sent before keeping whatever remains in the editors.
            guard sendingControl != .freeText, sendingControl != .question else { return }
            keepEditorDraft()
            if next.keptDraft != model.preservedDraft(requestID: ask.requestID) { refreshContent(); return }
        }
        if next.parked != nil, parkDraft != nil {
            parkDraft = nil
            return
        }
        if next.isOpen, openAgainDraft != nil {
            openAgainDraft = nil
            return
        }
        if next.record != input?.record {
            model.syncFormDraft(with: next.record)
            if model.formDrafts[next.record.requestID] != next.draft { refreshContent(); return }
        }
        if rendered, next.thread != lastThread, let thread = next.thread {
            lastThread = thread
            var updated = next.record
            updated.thread = thread
            clearClarification(sent: model.sentClarificationTexts[ask.requestID])
            didUpdateRecord(updated)
            return
        }
        lastThread = next.thread
        guard next != input else { return }
        if var previous = input, let thread = next.record.thread {
            previous.record.thread = thread
            if previous == next, clarificationThreadView?.updateReceipts(to: thread) == true {
                input = next
                return
            }
        }
        // A note's diagrams are laid out before the page draws it, so the
        // note's height never changes when they are ready.
        if next.hire == nil, waitsForNoteDiagrams(next.record) { return }
        rememberReadingPosition()
        if next.linkComputer != input?.linkComputer { updateLinkScope(for: next) }
        input = next
        documentNotes = next.notes
        rendered = true
        // Editor rows keep their identities even when adjacent sections come or go.
        if let hire = next.hire {
            content.setRows(makeHiringRows(hire, ask: next.record, isOpen: next.isOpen))
        } else {
            content.setRows(makeRows(for: next.record, isOpen: next.isOpen, keptDraft: next.keptDraft))
        }
        trackParagraphViews()
        laidOutWidth = 0
        layoutRowsIfNeeded()
        viewsReconfigured += 1
        view.setNeedsLayout()
    }

    /// Starts laying out the diagrams of any note not tried yet, and says
    /// whether the page must wait for them before it is built.
    private func waitsForNoteDiagrams(_ record: AskRequest) -> Bool {
        let notes = Set([record.context, record.whyItMatters, Self.scopeText(record)].compactMap { $0 }.filter {
            ChatDiagrams.mayContainDiagram($0) && !diagramNotesTried.contains($0)
        })
        guard !notes.isEmpty else { return false }
        if diagramPreparation != nil { return true }
        // A note's text sits inside the page's 18-point side margins and its
        // card's 14-point inset.
        let page = scroll.bounds.width > 0 ? scroll.bounds.width : view.bounds.width
        let width = page - 2 * 18 - 2 * 14
        guard width > 0 else {
            diagramsAwaitWidth = true
            return true
        }
        diagramPreparation = Task { [weak self] in
            var prepared: [String: AskProseDiagrams] = [:]
            for note in notes { prepared[note] = await AskProseDiagrams.prepare(note, width: width) }
            guard let self else { return }
            diagramPreparation = nil
            diagramNotesTried.formUnion(notes)
            openingDiagrams.merge(prepared) { $1 }
            refreshContent()
        }
        return true
    }

    private func updateLinkScope(for input: RenderInput) {
        // Evidence controls must not keep checking links on the old computer.
        evidenceSection = nil
        guard input.linkComputer != nil else { linkScope = nil; return }
        let scope = ChatLinkScope(client: model.attachmentClient(for: input.record.requestID))
        scope.openDocument = { [weak self, weak scope] document, source in
            guard let self, let scope, self.linkScope === scope else { return }
            ChatDocumentReaderController.open(document, scope: scope, from: source, over: self)
        }
        linkScope = scope
    }

    private func focusedEditor() -> UIView? {
        mentionEditors.values.first(where: { $0.editor.isFirstResponder })?.editor
            ?? numberEditors.values.first(where: \.isFirstResponder)
    }

    func revealCard(_ card: UIView, afterKeyboardCloses: Bool = false) {
        keepClarificationAnchored = false
        readingPosition = nil
        reveal = card
        revealWhenKeyboardCloses = afterKeyboardCloses
        if afterKeyboardCloses { view.setNeedsLayout() }
        else if keyboardHeight > 150 { revealIfReady() }
    }

    private static let revealMargin: CGFloat = 24

    private func revealOffset(for card: UIView, bottomInset: CGFloat) -> CGFloat? {
        guard card.isDescendant(of: content), card.bounds.height > 0 else { return nil }
        let bottom = card.convert(card.bounds, to: scroll).maxY
        let minY = -scroll.contentInset.top
        let maxY = max(minY, scroll.contentSize.height + bottomInset - scroll.bounds.height)
        return min(maxY, max(minY, bottom + Self.revealMargin + bottomInset - scroll.bounds.height))
    }

    private var isAtClarificationAnchor: Bool {
        guard keyboardHeight <= pageBottom, !revealWhenKeyboardCloses, !scroll.isTracking, !scroll.isDecelerating,
              let block = clarificationComposer?.block, block.isDescendant(of: content), block.bounds.height > 0 else { return false }
        let bottom = block.convert(block.bounds, to: view).maxY
        return abs(view.bounds.maxY - pageBottom - bottom - Self.revealMargin) <= 1
    }

    private func revealIfReady() {
        guard let reveal, let offset = revealOffset(for: reveal, bottomInset: scroll.contentInset.bottom) else { return }
        scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: offset), animated: true)
        self.reveal = nil
    }

    private var clarificationRowsAreMeasured: Bool {
        guard let thread = clarificationThreadView else { return true }
        return thread.preparedRowCount == thread.input.entries.count
    }

    private func revealAfterKeyboardDismissalIfReady() {
        guard revealWhenKeyboardCloses, keyboardHeight <= pageBottom, laidOutWidth == scroll.bounds.width,
              clarificationRowsAreMeasured, let reveal else { return }
        let offset = revealOffset(for: reveal, bottomInset: isHireDecision ? 0 : pageBottom)
        self.reveal = nil
        revealWhenKeyboardCloses = false
        // Animate the inset and offset together so UIScrollView does not first
        // clamp the old offset to the shorter keyboard-free scroll range.
        UIView.animate(withDuration: 0.25, delay: 0, options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction]) {
            self.updateScrollInset()
            if let offset { self.scroll.contentOffset.y = offset }
        }
    }

    @objc private func keyboardMoved(_ notification: Notification) {
        guard let screenFrame = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect,
              let window = view.window else { return }
        let frame = window.screen.coordinateSpace.convert(screenFrame, to: view)
        keyboardHeight = frame.maxY >= view.bounds.maxY ? max(0, view.bounds.maxY - frame.minY) : 0
        if revealWhenKeyboardCloses, keyboardHeight <= pageBottom {
            view.setNeedsLayout()
            return
        }
        let duration = notification.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double ?? 0.25
        UIView.animate(withDuration: duration) { self.updateScrollInset() }
        if !revealWhenKeyboardCloses, keyboardHeight > 150 { revealIfReady() }
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        for paragraphs in paragraphViews { paragraphs.updateViewport() }
        evidenceRowsView?.updateViewport()
        if !layingOutRows {
            clarificationThreadView?.updateViewport()
            placeMentionList()
        }
        for strip in photoStrips.values { strip.view.fetchVisiblePhotos() }
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        keepClarificationAnchored = false
        readingPosition = nil
    }

    private func trackParagraphViews() {
        paragraphViews.removeAll(keepingCapacity: true)
        func collect(_ subtree: UIView) {
            if let paragraphs = subtree as? AskPageParagraphsView {
                paragraphViews.append(paragraphs)
                paragraphs.sizeDidChange = { [weak self] view in self?.relayoutContent(from: view) }
            } else { subtree.subviews.forEach(collect) }
        }
        collect(content)
    }

    private final class WeakSource {
        weak var view: UIView?
        init(_ view: UIView) { self.view = view }
    }

    func registerSource(_ source: UIView, for ref: AskAttachmentRef) { attachmentSources[ref] = WeakSource(source) }

    func attachmentComputerName(for requestID: String) -> String? {
        guard computerNames.count > 1 else { return nil }
        return RecordOpenProblem.name(model.linkComputer(for: requestID), in: computerNames)
    }

    func openAttachment(_ item: OpenAskAttachment, source: UIView?) {
        if let source { registerSource(source, for: item.ref) }
        guard reader == nil else { return }
        openedAttachment = item.ref
        let record = current
        let controller = AskAttachmentReaderController(model: model, requestID: record.requestID, item: item,
             reviewTarget: ReviewTarget.asker(of: record, in: .shared), items: AskPhotos.readerFiles(in: record),
             computerName: attachmentComputerName(for: record.requestID),
             goesWithAnswer: !isHireDecision && model.isOpen(record),
            selectionChanged: { [weak self] in self?.openedAttachment = $0 }, close: { [weak self] in self?.closeReader() })
        controller.modalPresentationStyle = .fullScreen
        controller.preferredTransition = .zoom { [weak self] _ in
            guard let self, let ref = openedAttachment, let source = attachmentSources[ref]?.view, source.window != nil else { return nil }
            return source
        }
        reader = controller
        present(controller, animated: true)
    }

    private func closeReader() { reader?.dismiss(animated: true) }
    /// The reversibility at and above which undoing is cheap enough to stay
    /// unmentioned.
    ///
    /// Measured across the 699 asks in the live store that carry the field:
    /// 354 sit at 0.9–1.0 (trivially undoable) and 227 more at 0.7–0.9. A
    /// line on any of those would be noise on 83% of asks, training a reader
    /// to skip the region — including the one ask where it matters. Another
    /// 65 sit at 0.4–0.7: undoable, at a cost. The 45 below 0.4 are genuinely
    /// hard to undo, and they are the only asks the line is drawn for, so it
    /// stays rare enough to be believed when it appears.
    static let hardToUndoCeiling = 0.4

    /// Whether the ask's reversibility is low enough to show. Absent draws
    /// nothing — not a placeholder — because a missing value is a producer
    /// that never measured the stakes.
    static func isHardToUndo(_ ask: AskRequest) -> Bool {
        guard let reversibility = ask.reversibility else { return false }
        return reversibility < hardToUndoCeiling
    }

    /// Whether an agent is stopped waiting for this answer. Only true is
    /// drawable: false is the ordinary case, and saying "not blocking" on
    /// nearly every ask would bury the one that is. An ask that's over keeps
    /// its `blocking`, but the agent has gone on.
    static func isBlocking(_ ask: AskRequest) -> Bool {
        ask.blocking == true && ask.answeredAt == nil && ask.canceledAt == nil && ask.autoProceededAt == nil
    }

    /// The sentence describing what the decision touches, or nil when the
    /// producer sent none. An empty string reads as absent for the same
    /// reason: a label with nothing after it is a rendering bug, not
    /// information.
    static func scopeText(_ ask: AskRequest) -> String? {
        guard let scope = ask.scope, !scope.isEmpty else { return nil }
        return scope
    }

    /// The attachments key is optional on the wire. A missing key means the
    /// producer did not emit evidence, so this must be false rather than drawing
    /// an empty heading where an attachment list would normally be.
    static func hasAttachments(_ ask: AskRequest) -> Bool {
        ask.attachments?.isEmpty == false
    }

    /// Thread presence follows the same absent-versus-empty rule as attachments.
    static func hasClarificationThread(_ ask: AskRequest) -> Bool {
        ask.thread?.isEmpty == false
    }

    static let unopenableLinkText = String(localized: .Asks.attachmentNoAddress)

    /// Where a link attachment points, or nil when the phone won't open it.
    ///
    /// Only http and https addresses with a host are opened. The address comes
    /// from an agent, and handing the system any other scheme on the reader's
    /// tap could launch another app or open a local file.
    static func linkDestination(_ attachment: AskAttachment) -> URL? {
        guard attachment.kind == AskAttachment.linkKind,
              let text = attachment.url?.trimmingCharacters(in: .whitespacesAndNewlines),
              let url = URL(string: text),
              let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = url.host, !host.isEmpty
        else { return nil }
        return url
    }

    /// The line under a link's title: its address without the scheme, so the
    /// reader sees where it goes before tapping.
    static func linkLine(_ url: URL) -> String {
        let text = url.absoluteString
        guard let schemeEnd = text.range(of: "://") else { return text }
        return String(text[schemeEnd.upperBound...])
    }

    static func isRefused(_ state: AskAttachmentFetchState?) -> Bool {
        if case .refused = state { return true }
        return false
    }

    static func attachmentIcon(for mime: String, title: String? = nil) -> String {
        if isImage(mime: mime) { return "photo" }
        if VideoPlayerModel.isVideo(mime: mime, title: title) { return "play.rectangle" }
        if isTextEvidence(mime: mime) { return "doc.text" }
        return "doc"
    }

    static func isTextEvidence(mime: String) -> Bool {
        let normalized = mime.lowercased()
        return normalized.hasPrefix("text/")
            || normalized.contains("json")
            || normalized.contains("patch")
            || normalized.contains("diff")
    }

    /// Markdown by declared type, or by filename when the type is the generic
    /// `text/plain` a producer falls back to for a `.md` file.
    static func isMarkdown(mime: String, title: String) -> Bool {
        let normalized = mime.lowercased()
        if normalized == "text/markdown" || normalized == "text/x-markdown" { return true }
        return normalized.hasPrefix("text/") && title.lowercased().hasSuffix(".md")
    }

    /// Text whose columns carry meaning: diffs, patches, structured data, logs.
    static func isColumnar(mime: String, title: String) -> Bool {
        let normalized = mime.lowercased()
        if normalized.contains("json") || normalized.contains("patch") || normalized.contains("diff") {
            return true
        }
        let name = title.lowercased()
        return [".diff", ".patch", ".json", ".log", ".csv", ".tsv", ".yaml", ".yml", ".toml"]
            .contains { name.hasSuffix($0) }
    }

    static func isImage(mime: String) -> Bool {
        mime.lowercased().hasPrefix("image/")
    }

    static func byteCountText(_ byteCount: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(byteCount), countStyle: .file)
    }

    /// The mime and size line under an attachment's title.
    ///
    /// A size the producer did not state is omitted rather than rendered as
    /// "Zero bytes", which reads as an empty attachment instead of an unstated
    /// one.
    static func digestLine(_ attachment: AskAttachment) -> String {
        guard let byteCount = attachment.byteCount else { return attachment.mime }
        return "\(attachment.mime) • \(byteCountText(byteCount))"
    }

    /// The same line for a fetched payload, whose size is also optional.
    static func digestLine(_ payload: AskAttachmentPayload) -> String {
        guard let byteCount = payload.byteCount else { return payload.mime }
        return "\(payload.mime) • \(byteCountText(byteCount))"
    }

    /// Known speakers are distinct; an unfamiliar wire value remains a visible
    /// third presentation rather than an enum decode failure or a hidden turn.
    static func clarificationSpeaker(for entry: AskThreadEntry) -> String {
        if entry.who == "user" { return String(localized: .Asks.talkYou) }
        if entry.who == "agent" { return "Fonso" }
        return String(localized: .Asks.talkOther)
    }

    /// The notice to render for the ask on screen, or nil when the recorded
    /// notice belongs to a different ask. The answer engine is shared by every
    /// ask detail, so a notice is feedback for exactly one answer; matching it to
    /// the ask being displayed is what keeps ask A's "Answer sent." off an
    /// unanswered ask B. The body renders only what this returns.
    static func noticeText(for requestID: String, notice: ScopedAskNotice?) -> String? {
        guard let notice, notice.requestID == requestID else { return nil }
        return notice.text
    }

    /// How a settled ask reached its end, in the user's terms.
    ///
    /// A closed record fetched by id has terminal timestamps and can have a
    /// resolution, but has no `state`. Use `state` only as a fallback when there
    /// is no terminal timestamp.
    enum TerminalOutcome: Equatable {
        case answered, dismissed, cancelled, proceeded, other
    }

    static func terminalOutcome(_ ask: AskRequest) -> TerminalOutcome {
        if ask.answeredAt != nil { return .answered }
        if let kind = cancellationKind(ask) { return kind == .dismissed ? .dismissed : .cancelled }
        if ask.autoProceededAt != nil { return .proceeded }
        return .other
    }

    static func outcomeState(_ ask: AskRequest) -> String {
        switch terminalOutcome(ask) {
        case .answered: return String(localized: .Asks.askAnswered)
        case .dismissed: return String(localized: .Asks.askDismissed)
        case .cancelled: return String(localized: .Asks.askCancelled)
        case .proceeded: return String(localized: .Asks.askWentAhead)
        case .other:
            // For an outcome this build doesn't model, report the server's own word.
            return ask.state ?? String(localized: .Asks.askResolved)
        }
    }

    private enum CancellationKind {
        case dismissed, taskEnded, unspecified
    }

    private static func cancellationKind(_ ask: AskRequest) -> CancellationKind? {
        guard ask.answeredAt == nil, ask.canceledAt != nil else { return nil }
        switch ask.resolution {
        case "dismissed": return .dismissed
        case "execution_completed": return .taskEnded
        default: return .unspecified
        }
    }

    /// The quiet line under the outcome explains a cancellation or pending delivery.
    /// With no other recipient, the question was the person's to answer.
    static func outcomeExtraLine(_ ask: AskRequest, recipient: AskRecipientFacts? = nil) -> String? {
        switch cancellationKind(ask) {
        case .taskEnded:
            let words: LocalizedStringResource = recipient.map { .Asks.askCancelledWorkEndedRecipient(name: $0.name) } ?? .Asks.askCancelledWorkEnded
            return String(localized: words)
        case .unspecified:
            let words: LocalizedStringResource = recipient.map { .Asks.askCancelledBeforeRecipient(name: $0.name) } ?? .Asks.askCancelledBefore
            return String(localized: words)
        case .dismissed, nil:
            return isAwaitingDelivery(ask) ? String(localized: .Asks.askDelivering) : nil
        }
    }

    /// Whether an answer is recorded but not yet in the agent's hands.
    ///
    /// The resolution is the daemon's statement that delivery LANDED. Its absence
    /// on an answered ask is the only signal that redelivery is still in flight —
    /// there is no failure value to look for, by contract.
    ///
    /// Only an answer can be delivered; a cancellation without a resolution
    /// does not indicate pending delivery.
    static func isAwaitingDelivery(_ ask: AskRequest) -> Bool {
        ask.answeredAt != nil && ask.canceledAt == nil && ask.resolution == nil
    }

    /// Cancelled asks have no answers to list, and a dismissal can have a note
    /// instead. Other settled forms show their recorded answers by question.
    static func outcomeFormRounds(_ ask: AskRequest) -> [AskFormRound] {
        guard cancellationKind(ask) == nil, AskForm.isForm(ask) else { return [] }
        return AskForm.allRounds(of: ask)
    }

    /// Label the text in `answer` only when it is shown. For a dismissal the
    /// producer stores the person's note in that field, not in `resolution`.
    static func outcomeNoteLabel(_ ask: AskRequest) -> String? {
        if let kind = cancellationKind(ask), kind != .dismissed { return nil }
        guard let answer = ask.answer, !answer.isEmpty, outcomeFormRounds(ask).isEmpty else { return nil }
        return ask.answeredAt != nil ? String(localized: .Asks.askAnswer) : String(localized: .Asks.askNote)
    }

    /// The symbol shown beside a settled ask's outcome line. It reads the same
    /// closing fields as `outcomeState`, so the symbol and the words agree.
    static func outcomeSymbol(_ ask: AskRequest) -> String {
        if ask.answeredAt != nil { return "checkmark.circle.fill" }
        if let kind = cancellationKind(ask) { return kind == .dismissed ? "xmark.circle" : "slash.circle" }
        if ask.autoProceededAt != nil { return "arrow.forward.circle" }
        return "circle.dashed"
    }

}

extension AskDetailView {
    /// The editor stays mounted while rows around it are replaced. Keep the names above
    /// the entire column so a new reply can neither cover them nor intercept a tap.
    func registerEditor(_ box: MentionTextBoxView, key: String) {
        mentionEditors[key] = box
        box.onSuggestionsChange = { [weak self] box in
            guard let self else { return }
            if box.suggestions.isHidden {
                box.suggestions.removeFromSuperview()
                if mentioning === box { mentioning = nil }
                return
            }
            if mentioning !== box {
                mentioning?.suggestions.removeFromSuperview()
                mentioning = box
                scroll.addSubview(box.suggestions)
            }
            placeMentionList()
        }
    }

    private func placeMentionList() {
        guard let box = mentioning else { return }
        let list = box.suggestions
        guard box.editor.isFirstResponder, box.isDescendant(of: content) else {
            list.removeFromSuperview()
            mentioning = nil
            return
        }
        let viewport = scroll.bounds.inset(by: scroll.adjustedContentInset)
        let field = box.convert(box.bounds, to: scroll)
        let gap = MentionTextBoxView.listGap
        let card = sequence(first: box as UIView, next: { $0.superview }).first { $0 is AskPageCard } ?? box
        var anchor = card.convert(card.bounds, to: scroll)
        // Ask lists contain names only. Fit whole rows between the field and the
        // header or keyboard; the list has its own scroller for the remaining names.
        let padding = MentionSuggestionListView.verticalPadding * 2
        let row = MentionSuggestionListView.rowHeight
        // A very tall answer card can fill the screen. In that case keep just
        // the text field clear, rather than losing the list behind the keyboard.
        func room(_ rect: CGRect) -> CGFloat { max(rect.minY - viewport.minY, viewport.maxY - rect.maxY) - gap }
        if room(anchor) < row + padding { anchor = field }
        let space = min(MentionSuggestionListView.height(of: list.items), room(anchor))
        let height = floor((space - padding) / row) * row + padding
        list.isHidden = height < row + padding || !viewport.intersects(field)
        guard !list.isHidden else { return }
        let above = anchor.minY - gap - height
        let frame = CGRect(x: anchor.minX, y: above >= viewport.minY ? above : anchor.maxY + gap,
                           width: anchor.width, height: height)
        if list.frame != frame { list.frame = frame }
    }
}
