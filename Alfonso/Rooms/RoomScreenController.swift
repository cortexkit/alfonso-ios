import UIKit

/// How far a room's transcript keeps clear of the bottom of the screen: up to
/// the top of the message bar's capsule while the bar is offered, or room for
/// the line saying why the room can't be written to. The screen that owns the
/// bar sets it; the transcript, which runs under the bar's glass, reads it.
@MainActor
@Observable
final class RoomComposerClearance {
    var bottom: CGFloat = 0 { didSet { if oldValue != bottom { applyBottom?() } } }
    /// The clearance with the keyboard down: `bottom` never falls below it,
    /// and it doesn't change while the keyboard moves.
    var resting: CGFloat = 0 { didSet { if oldValue != resting { applyBottom?() } } }
    /// The scroll view that displays this room, once it has been installed.
    @ObservationIgnored var applyBottom: (() -> Void)?
}

/// What a room's screen and its transcript tell each other about where the
/// transcript is scrolled: the transcript reports whether its newest post is
/// out of view, so the screen shows its jump button, and the screen asks for
/// the newest post when that button is tapped or the reader sends a post.
@MainActor
@Observable
final class RoomTranscriptControl {
    /// Whether the newest post is out of view.
    var awayFromNewest = false
    #if DEBUG
    @ObservationIgnored var postCardDidBuildForTesting: (() -> Void)?
    #endif
    /// Counts requests to go to the newest post. The transcript goes there
    /// each time it changes, and follows new posts from then on.
    private(set) var newestRequests = 0

    func requestNewest() { newestRequests &+= 1 }
}

/// A room's screen: its transcript, with the chat's own
/// message bar (`ScreenComposerContainer`) standing in the page on the
/// keyboard (`ComposerPagePlacement`), so writing in a room looks and moves
/// as writing to an agent does. Dragging the transcript down takes the
/// keyboard and the bar away together. While the room is active or convened,
/// the bar's leading slot holds Agree, which tells the room in one tap that
/// the reader agrees.
///
/// The bar shows only once the room's read says the reader may post there
/// (`canPost`). Otherwise the screen says why it can't be written to.
///
/// Above the bar stand the chat's jump-to-newest button, shown while the
/// newest post is out of view, and, while the reader types a mention, the
/// names to pick from (`MentionSuggestionListView`, shared with the chat).
@MainActor
final class RoomScreenController: UIViewController, UITextViewDelegate {
    private let model: RoomsViewModel
    private let roomId: String
    /// Which post a notification opened to, by sequence. The transcript
    /// scrolls to it once it is loaded; older pages are read until it is
    /// found or the start is reached.
    private let targetPostSeq: UInt64?
    private let openAsk: OpenAskAction
    private let clearance = RoomComposerClearance()
    private let transcriptControl = RoomTranscriptControl()
    private lazy var transcript = RoomTranscriptController(model: model, roomId: roomId, targetPostSeq: targetPostSeq,
        clearance: clearance, control: transcriptControl, openAsk: openAsk)
    private lazy var banner = RoomScreenNotice(symbol: "wifi.exclamationmark", filled: true)
    private lazy var faultBanner = RoomScreenNotice(symbol: "arrow.trianglehead.clockwise", filled: true,
        action: (String(localized: .Rooms.memberRepair), { [weak self] in self?.confirmRepair() }))
    private lazy var hubBanner = RoomScreenNotice(symbol: "wifi.exclamationmark", filled: true, scalesText: true)
    private lazy var hubBand = UIStackView(arrangedSubviews: [hubBanner])
    private var hubAboveBar: NSLayoutConstraint?
    private var hubAboveSafeArea: NSLayoutConstraint?
    private var refusalAboveSafeArea: NSLayoutConstraint?
    private var refusalAboveHub: NSLayoutConstraint?
    private var hubNoticeHeight: CGFloat = 0
    private lazy var repairResult = RoomScreenNotice(symbol: "info.circle", filled: true)
    private lazy var actionRefusal = RoomScreenNotice(symbol: "exclamationmark.circle", filled: true,
        action: (String(localized: .Rooms.roomRefusalDismiss), { [weak self] in self?.dismissActionRefusal() }))
    private lazy var refusal = RoomScreenNotice(symbol: "lock", filled: false)
    private let field = ComposerTextField()
    private lazy var container = ScreenComposerContainer(field: field)
    private lazy var voiceInput = VoiceInputButton(field: field, transport: model.voiceTransport(forRoom: roomId))
    private let jumpBand = ControlOnlyHitTestView()
    private let jumpButton = ComposerControlStyle.jumpToNewestButton(
        accessibilityLabel: String(localized: .Rooms.roomToNewest))
    private var showsJumpButton = false
    private let mentionList = MentionSuggestionListView(sideMargin: RoomScreenController.urgencySideMargin)
    private var mentionHeight: NSLayoutConstraint?
    /// The mention being typed, while the list of names to pick from shows.
    private var mentionQuery: MentionQuery?
    private var mentionItems: [MentionSuggestionItem] = []
    /// The Urgent switch for a draft that addresses someone; it stands where
    /// the names to mention do, and gives way to them while they show.
    private lazy var urgencyCard = RoomUrgencyCard(urgent: false, addressing: .nobody) { [weak self] urgent in
        guard let self, model.activeRoomId == roomId else { return }
        model.composerUrgent = urgent
    }
    private var showsUrgency = false
    /// What the switch's card last drew: whether it was on, and whom the
    /// draft addressed.
    private var urgencyCardDrawn: (urgent: Bool, addressing: RoomAddressing)?
    /// The card's height, set from its content by `fitUrgencyCard()`.
    private lazy var urgencyHeight = urgencyCard.heightAnchor.constraint(equalToConstant: 0)
    /// Between the card and the page's sides.
    private static let urgencySideMargin: CGFloat = 12
    /// The card for a post the share sheet may already have made in this
    /// room (`RoomShareCard`); it stands where the Urgent switch does and
    /// gives way to it and to the names to mention.
    private lazy var shareCard = RoomShareCard(text: "", more: 0, onEdit: { [weak self] in
        guard let self, let id = shareCardDrawn?.id else { return }
        editShare(id)
    }, onDelete: { [weak self] in
        guard let self, let id = shareCardDrawn?.id else { return }
        deleteShare(id)
    })
    private lazy var shareHeight = shareCard.heightAnchor.constraint(equalToConstant: 0)
    private var showsShareCard = false
    /// The share the card last drew, and how many waited behind it.
    private var shareCardDrawn: (id: String, more: Int)?
    /// Where the share sheet's unconfirmed room posts are kept.
    private let unknownShares: UnknownRoomShares
    /// Holds the bar's height in the page.
    private var barHeightConstraint: NSLayoutConstraint?
    private var observation: Task<Void, Never>?
    private var transcriptObservation: Task<Void, Never>?
    /// Runs `mirrorDrawnBar()` once per display frame while the keyboard's
    /// own animation moves the bar; see `followDrawnBar()`.
    private var drawnBarLink: CADisplayLink?

    private var isEditingText = false
    private var state = ComposerState()
    private var textHeight = ComposerMetrics.lineHeight
    /// The bar's own height, which grows with the draft.
    private var barContentHeight = ComposerMetrics.capsuleBandHeight(
        textHeight: ComposerMetrics.lineHeight, editing: false, stacked: false)
    /// How far above the page's bottom edge the bar stands, as the page's
    /// keyboard layout guide places it (`ComposerPagePlacement.bottomInset`).
    private var keyboardBottomInset: CGFloat = 0

    /// What the bar shows, read from the rooms model.
    struct ComposerState: Equatable, Sendable {
        var text = ""
        var title: String?
        var isSending = false
        var mayPost = false
        /// Whether the next post goes out urgent.
        var urgent = false
        var statusMessage: String?
        var postRefusal: String?
        var hubLine: String?
        var hasHubFault = false
        var mayRepair = false
        var repairNotice: String?
        var creationStatus: String?
        var actionRefusal: RoomPendingRefusal?
    }

    /// The height of the line that says why a room can't be written to,
    /// kept clear at the bottom of the transcript while it shows.
    private static let refusalLineHeight: CGFloat = 44

    init(model: RoomsViewModel, roomId: String, targetPostSeq: UInt64? = nil, unknownShares: UnknownRoomShares = .shared,
         openAsk: OpenAskAction = OpenAskAction(perform: nil)) {
        self.model = model
        self.roomId = roomId
        self.targetPostSeq = targetPostSeq
        self.unknownShares = unknownShares
        self.openAsk = openAsk
        super.init(nibName: nil, bundle: nil)
        navigationItem.title = String(localized: .Rooms.roomNameUnknown)
        navigationItem.largeTitleDisplayMode = .never
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    deinit {
        observation?.cancel()
        transcriptObservation?.cancel()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = AgentPagePalette.UIColors.paper
        let members = UIBarButtonItem(image: UIImage(systemName: "person.2"), style: .plain,
                                      target: self, action: #selector(showMembers))
        members.accessibilityLabel = String(localized: .Rooms.roomMembers)
        members.accessibilityIdentifier = "room-members"
        navigationItem.rightBarButtonItem = members
        // The room's stored posts are put in place before the transcript is
        // built, so its first frame shows them rather than an empty room.
        model.prepareRoom(roomId)

        installTranscript()

        field.delegate = self
        field.font = .systemFont(ofSize: ComposerMetrics.pointSize)
        // The email layout puts @ beside the space bar and keeps the return
        // key, so naming a member doesn't need the number keys and a post can
        // still start a new line. The social layout (.twitter) has @ too but
        // drops return. Typing @ opens the names to mention either way.
        field.keyboardType = .emailAddress
        barHeightConstraint = ComposerPagePlacement.install(container, in: view, height: barContentHeight)
        // Hidden until the room's read says the reader may post here.
        container.isHidden = true
        container.onSend = { [weak self] in self?.send() }
        voiceInput.onVisibilityChange = { [weak self] in self?.applyVoiceAccessory() }
        // Applied in the same turn as the text change that caused it, as the
        // chat does: a height applied a turn later draws one frame with the
        // new lines inside the old capsule.
        container.onHeightChange = { [weak self] height in self?.barHeightChanged(height) }
        installHubBand()
        installJumpBand()
        installMentionList()
        observeModel()
        observeTranscript()
    }

    @objc private func showMembers() {
        guard presentedViewController == nil else { return }
        present(RoomMembersSheet(model: model), animated: true)
    }

    private func installTranscript() {
        addChild(transcript)
        let surface = UIStackView(arrangedSubviews: [faultBanner, repairResult, banner, actionRefusal, transcript.view])
        surface.axis = .vertical
        surface.translatesAutoresizingMaskIntoConstraints = false
        refusal.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(surface)
        view.addSubview(refusal)
        let refusalBottom = refusal.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -14)
        refusalAboveSafeArea = refusalBottom
        NSLayoutConstraint.activate([
            surface.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            // The transcript keeps its full height while the keyboard moves;
            // only the composer moves with the keyboard layout guide.
            surface.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            surface.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            surface.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            refusalBottom,
            refusal.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            refusal.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 14),
            refusal.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -14),
        ])
        transcript.didMove(toParent: self)
    }

    private func installHubBand() {
        hubBand.axis = .vertical
        hubBand.translatesAutoresizingMaskIntoConstraints = false
        hubBand.isUserInteractionEnabled = false
        view.addSubview(hubBand)
        let aboveBar = hubBand.bottomAnchor.constraint(equalTo: container.topAnchor)
        hubAboveBar = aboveBar
        hubAboveSafeArea = hubBand.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor)
        refusalAboveHub = refusal.bottomAnchor.constraint(equalTo: hubBand.topAnchor, constant: -14)
        NSLayoutConstraint.activate([
            hubBand.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            hubBand.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            aboveBar,
        ])
    }

    /// The jump button stands centred in its own band just above the bar, as
    /// in a chat, so showing it never moves the bar.
    private func installJumpBand() {
        jumpBand.translatesAutoresizingMaskIntoConstraints = false
        jumpButton.translatesAutoresizingMaskIntoConstraints = false
        jumpButton.addTarget(self, action: #selector(jumpTapped), for: .touchUpInside)
        jumpBand.control = jumpButton
        jumpBand.addSubview(jumpButton)
        view.addSubview(jumpBand)
        NSLayoutConstraint.activate([
            jumpBand.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            jumpBand.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            jumpBand.bottomAnchor.constraint(
                 equalTo: hubBand.topAnchor, constant: -ComposerMetrics.jumpControlSpacing),
            jumpBand.heightAnchor.constraint(equalToConstant: ComposerMetrics.jumpControlBandHeight),
            jumpButton.centerXAnchor.constraint(equalTo: jumpBand.centerXAnchor),
            jumpButton.centerYAnchor.constraint(equalTo: jumpBand.centerYAnchor),
            jumpButton.widthAnchor.constraint(equalToConstant: ComposerControlStyle.jumpButtonDiameter),
            jumpButton.heightAnchor.constraint(equalToConstant: ComposerControlStyle.jumpButtonDiameter),
        ])
    }

    /// The names to mention float just above the bar's capsule, over the
    /// newest posts, while the reader picks one.
    private func installMentionList() {
        mentionList.onPick = { [weak self] target in self?.pickMention(target) }
        mentionList.isHidden = true
        mentionList.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(mentionList)
        let height = mentionList.heightAnchor.constraint(equalToConstant: 0)
        mentionHeight = height
        NSLayoutConstraint.activate([
            mentionList.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            mentionList.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            mentionList.bottomAnchor.constraint(
                equalTo: hubBand.topAnchor, constant: ComposerMetrics.topGap - 6),
            height,
        ])
    }

    /// The Urgent switch floats in the same place as the names to mention.
    private func installFloatingCard(_ card: UIView, height: NSLayoutConstraint) {
        card.isHidden = true
        card.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(card)
        NSLayoutConstraint.activate([
            card.leadingAnchor.constraint(
                equalTo: view.leadingAnchor, constant: Self.urgencySideMargin),
            card.trailingAnchor.constraint(
                equalTo: view.trailingAnchor, constant: -Self.urgencySideMargin),
            card.bottomAnchor.constraint(
                equalTo: hubBand.topAnchor, constant: ComposerMetrics.topGap - 6),
            height,
        ])
    }

    /// Whether the share card shows: while the room keeps a share that may
    /// already be posted and the room can be posted to, unless the names to
    /// mention or the Urgent switch are showing in its place.
    static func showsShareCard(waiting: Int, mayPost: Bool, mentionsShowing: Bool, urgencyShowing: Bool) -> Bool {
        waiting > 0 && mayPost && !mentionsShowing && !urgencyShowing
    }

    /// The room's shares that may already be posted, oldest first.
    private var waitingShares: [UnknownRoomShares.Share] {
        guard let computer = model.computerID(ofRoom: roomId) else { return [] }
        return unknownShares.shares(inRoom: roomId, computer: computer)
    }

    private func updateShareCard() {
        let waiting = waitingShares
        let shown = Self.showsShareCard(
            waiting: waiting.count, mayPost: state.mayPost,
            mentionsShowing: !mentionItems.isEmpty, urgencyShowing: showsUrgency)
        if shown, shareCard.superview == nil { installFloatingCard(shareCard, height: shareHeight) }
        if shown, let first = waiting.first,
           shareCardDrawn?.id != first.id || shareCardDrawn?.more != waiting.count - 1 {
            shareCardDrawn = (first.id, waiting.count - 1)
            shareCard.configure(text: first.text, more: waiting.count - 1)
            fitShareCard()
        }
        if shown != showsShareCard {
            showsShareCard = shown
            shareCard.isHidden = !shown
        }
    }

    private func fitShareCard() {
        let width = view.bounds.width - Self.urgencySideMargin * 2
        guard width > 0 else { return }
        let height = shareCard.height(width: width, category: traitCollection.preferredContentSizeCategory)
        if shareHeight.constant != height { shareHeight.constant = height }
    }

    /// Puts a share's words in the message bar as a new draft, to post as a
    /// new message with its own send id. The share leaves the list: it is
    /// never posted under its old id.
    private func editShare(_ id: String) {
        guard let text = unknownShares.takeForEditing(shareId: id) else { return }
        field.text = text
        field.selectedRange = NSRange(location: (text as NSString).length, length: 0)
        textViewDidChange(field)
        field.becomeFirstResponder()
        updateShareCard()
    }

    private func deleteShare(_ id: String) {
        unknownShares.delete(shareId: id)
        updateShareCard()
    }

    /// Whether the share card shows, for tests.
    var shareCardShownForTesting: Bool { showsShareCard }

    /// Taps Edit on the share card, for tests.
    func editShareForTesting() { shareCardDrawn.map { editShare($0.id) } }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if showsUrgency { fitUrgencyCard() }
        if showsShareCard { fitShareCard() }
        // The bar stands on the keyboard layout guide, and this pass has just
        // placed it; the transcript's clearance is taken from the same guide.
        let inset = ComposerPagePlacement.bottomInset(of: view)
        let noticeHeight = hubBand.bounds.height
        guard inset != keyboardBottomInset || noticeHeight != hubNoticeHeight else { return }
        keyboardBottomInset = inset
        hubNoticeHeight = noticeHeight
        if UIView.inheritedAnimationDuration > 0 {
            followDrawnBar()
        } else {
            updateClearance()
        }
    }

    /// Follows the bar's drawn place into the transcript's clearance, one
    /// display frame at a time, while the keyboard's own animation moves the
    /// bar.
    ///
    /// The inset follows the drawn bar, not the destination of its animation.
    /// A drag needs none of this: the keyboard
    /// layout guide moves the bar with the finger in a layout pass every
    /// frame, and each pass sets the clearance itself.
    private func followDrawnBar() {
        mirrorDrawnBar()
        guard drawnBarLink == nil else { return }
        let link = CADisplayLink(target: DrawnBarTarget(self), selector: #selector(DrawnBarTarget.tick))
        link.preferredFrameRateRange = AppFrameRate.standard
        link.add(to: .main, forMode: .common)
        drawnBarLink = link
    }

    /// One frame of `followDrawnBar()`: the clearance from where the bar is
    /// drawn now. Once the bar is drawn where it was placed, following ends
    /// on the placed clearance.
    fileprivate func mirrorDrawnBar() {
        let drawn = container.layer.presentation()?.frame ?? container.frame
        setClearance(barBottom: max(0, view.bounds.maxY - drawn.maxY))
        let animating = container.layer.animationKeys()?.isEmpty == false
        guard !animating, abs(drawn.maxY - container.frame.maxY) < 0.5 else { return }
        drawnBarLink?.invalidate()
        drawnBarLink = nil
        updateClearance()
    }

    /// Holds the screen weakly: a display link retains its target, and the
    /// screen must be free to go while one runs.
    private final class DrawnBarTarget: NSObject {
        weak var screen: RoomScreenController?
        init(_ screen: RoomScreenController) { self.screen = screen }
        @MainActor @objc func tick(_ link: CADisplayLink) {
            guard let screen else {
                link.invalidate()
                return
            }
            screen.mirrorDrawnBar()
        }
    }

    // MARK: The bar in the page

    private func barHeightChanged(_ height: CGFloat) {
        guard barContentHeight != height else { return }
        barContentHeight = height
        if let barHeightConstraint {
            ComposerPagePlacement.setHeight(height, of: barHeightConstraint, in: view)
        }
        updateClearance()
    }

    /// Wherever the reader may post, the transcript keeps clear up to the top
    /// of the capsule, the rounded field the reader types in, not to the top
    /// of the bar: the bar keeps a gap above the capsule for its glass, and
    /// counting it would stop the last post short of the capsule, above a
    /// band of empty paper.
    private func updateClearance() {
        setClearance(barBottom: keyboardBottomInset)
    }

    /// The clearance for a bar whose bottom stands `barBottom` above the
    /// page's bottom edge.
    private func setClearance(barBottom: CGFloat) {
        // With the keyboard down, the keyboard layout guide's top is the
        // page's bottom safe area.
        let resting = clearanceHeight(barBottom: view.safeAreaInsets.bottom)
        if clearance.resting != resting { clearance.resting = resting }
        let bottom = clearanceHeight(barBottom: barBottom)
        if clearance.bottom != bottom { clearance.bottom = bottom }
    }

    private func clearanceHeight(barBottom: CGFloat) -> CGFloat {
        if state.hubLine != nil {
            if state.mayPost { return barBottom + barContentHeight + hubNoticeHeight }
            return view.safeAreaInsets.bottom + hubNoticeHeight + (refusal.isHidden ? 0 : Self.refusalLineHeight)
        }
        return state.mayPost
            ? barContentHeight - ComposerMetrics.topGap + barBottom
            : barBottom + Self.refusalLineHeight
    }

    /// How far the transcript keeps clear of the bottom of the screen, for
    /// tests.
    var transcriptClearance: CGFloat { clearance.bottom }

    // MARK: The room's state

    /// Follows whether the transcript's newest post is out of view, to show
    /// or hide the jump button.
    private func observeTranscript() {
        let control = transcriptControl
        transcriptObservation = Task { [weak self] in
            for await away in Observations({ @MainActor in control.awayFromNewest }) {
                guard let self else { return }
                self.updateJumpButton(away: away)
            }
        }
    }

    /// The jump button shows while the newest post is out of view, except
    /// while the names to mention or the Urgent switch cover its place.
    private func updateJumpButton(away: Bool) {
        let shown = away && mentionItems.isEmpty && !showsUrgency && !showsShareCard
        guard shown != showsJumpButton else { return }
        showsJumpButton = shown
        ComposerControlStyle.setJumpButton(jumpButton, shown: shown)
    }

    @objc private func jumpTapped() {
        transcriptControl.requestNewest()
    }

    private func observeModel() {
        let model = model
        // Applied now as well as by the observation, whose first value comes
        // only after the screen has loaded: a room whose posting answer is
        // known shows its bar from the first frame and slides in with it.
        apply(Self.composerState(of: model))
        observation = Task { [weak self] in
            for await next in Observations({ @MainActor in
                RoomScreenController.composerState(of: model)
            }) {
                guard let self else { return }
                self.apply(next)
            }
        }
    }

    /// What the bar shows for the room as the model holds it now.
    ///
    /// The bar is offered only once the model knows whether the reader may
    /// post in this room (`postingAnswerKnown`): from a read since the room
    /// opened, or from the answer stored with its posts. Until then it
    /// reports posting as allowed, its default, so a bar offered on that
    /// would show in a room that takes no posts and then be taken away.
    static func composerState(of model: RoomsViewModel) -> ComposerState {
        ComposerState(
            text: model.composerText,
            title: model.snapshot?.room.title,
            isSending: model.isSending,
            mayPost: model.postingAnswerKnown && model.postAvailability.isPermitted,
            urgent: model.composerUrgent,
            statusMessage: model.status.message,
            postRefusal: model.postAvailability.postRefusal,
            hubLine: model.roomHubLine,
            hasHubFault: model.hubFault != nil,
            mayRepair: model.offersRepair,
            repairNotice: model.repairNotice,
            creationStatus: model.roomCreationStatus,
            actionRefusal: model.pendingLifecycleRefusals.first)
    }

    private func apply(_ next: ComposerState) {
        let previous = state
        state = next
        if next.title != previous.title { navigationItem.title = next.title ?? String(localized: .Rooms.roomNameUnknown) }
        banner.show(next.creationStatus ?? next.statusMessage)
        hubBanner.show(next.hubLine)
        let hubTakesBarPlace = next.hubLine != nil && !next.mayPost
        if hubTakesBarPlace {
            hubAboveBar?.isActive = false
            refusalAboveSafeArea?.isActive = false
            hubAboveSafeArea?.isActive = true
            refusalAboveHub?.isActive = true
        } else {
            hubAboveSafeArea?.isActive = false
            refusalAboveHub?.isActive = false
            hubAboveBar?.isActive = true
            refusalAboveSafeArea?.isActive = true
        }
        faultBanner.show(next.hasHubFault ? SharedRoomWording.stoppedSyncing : nil)
        faultBanner.showAction(next.mayRepair)
        repairResult.show(next.repairNotice)
        if let row = next.actionRefusal {
            actionRefusal.show([row.status, row.reasonLine, row.removalFailure].compactMap { $0 }.joined(separator: "\n"))
            actionRefusal.showAction(row.write.sendId != nil)
        } else {
            actionRefusal.show(nil)
        }
        if next.hasHubFault { refusal.show(nil) }
        else { refusal.show(next.postRefusal) }
        // Compared as plain text, since chips are kept in the room's draft
        // as "@name": a field whose chips spell the draft is left as drawn.
        if MentionDraft.plainText(of: field) != next.text {
            field.text = next.text
            voiceInput.fieldDidChange()
            field.refreshPlaceholder()
        }
        field.placeholder = Self.placeholder(forRoomTitled: next.title)
        field.isEditable = next.mayPost
        updateBar()
        if next.mayPost != previous.mayPost {
            container.isHidden = !next.mayPost
            if !next.mayPost, field.isFirstResponder { field.resignFirstResponder() }
        }
        updateUrgency()
        updateClearance()
    }

    private func confirmRepair() {
        guard model.activeRoomId == roomId, model.offersRepair, presentedViewController == nil else { return }
        let sheet = PaperConfirmationController(.init(title: String(localized: .Rooms.memberRepairTitle), message: model.repairConfirmation,
            confirmTitle: String(localized: .Rooms.memberRepair), multilineTextSpacing: 2.2), regularForm: RoomLifecycleControls.confirmationForm) { [weak self] in
                guard let self, model.activeRoomId == roomId else { return }
                Task { await model.repairRoom() }
            }
        sheet.present(from: self)
    }

    private func dismissActionRefusal() {
        guard model.activeRoomId == roomId, let row = state.actionRefusal else { return }
        Task { await model.dismissLifecycleRefusal(row) }
    }

    /// Offers the Urgent switch in a channel while the draft addresses
    /// someone, the only posts urgency changes, unless the names to mention
    /// are showing in its place.
    private func updateUrgency() {
        let addressing = model.addressing(of: state.text)
        let shown = state.mayPost && model.offersUrgency && mentionItems.isEmpty
            && addressing != .nobody
        // The card is often absent for an entire visit. Do not build and
        // measure it in the room's first layout when it is hidden.
        if shown, urgencyCard.superview == nil { installFloatingCard(urgencyCard, height: urgencyHeight) }
        if shown, urgencyCardDrawn?.urgent != state.urgent || urgencyCardDrawn?.addressing != addressing {
            urgencyCardDrawn = (state.urgent, addressing)
            urgencyCard.configure(urgent: state.urgent, addressing: addressing)
            fitUrgencyCard()
        }
        if shown != showsUrgency {
            showsUrgency = shown
            urgencyCard.isHidden = !shown
        }
        updateShareCard()
        updateJumpButton(away: transcriptControl.awayFromNewest)
    }

    /// Sizes the Urgent switch's card to its content at the page's width. Its
    /// text wraps at large text sizes and on narrow screens, and a fixed
    /// height would cut it off.
    private func fitUrgencyCard() {
        let width = view.bounds.width - Self.urgencySideMargin * 2
        guard width > 0 else { return }
        let height = urgencyCard.height(width: width, category: traitCollection.preferredContentSizeCategory)
        if urgencyHeight.constant != height { urgencyHeight.constant = height }
    }

    /// What the empty field says: the room's name when it is short enough to
    /// read in the field, as the chat names its agent.
    static func placeholder(forRoomTitled title: String?) -> String {
        let trimmed = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !trimmed.isEmpty, trimmed.count <= 24 else { return String(localized: .Rooms.writingMessageRoom) }
        return String(localized: .Rooms.writingMessage(name: trimmed))
    }

    private var hasText: Bool {
        !state.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func updateBar() {
        let showsSend = hasText && state.mayPost
        voiceInput.setCanSend(state.mayPost, busy: state.isSending)
        container.setChrome(
            attachOffered: false, attachEnabled: false, attachmentSources: .none,
            hasSendControl: showsSend, isSending: state.isSending, attachments: [])
        container.setLayout(
            editing: isEditingText, stacked: false, hasSendControl: showsSend, attachmentRow: .none)
        resizeField()
    }

    private func applyVoiceAccessory() {
        container.setTrailingAccessory(voiceInput.isHidden ? nil : voiceInput, width: VoiceInputButton.size)
        resizeField()
    }

    private func resizeField() {
        let leading = ComposerMetrics.textLeading(
            editing: isEditingText, stacked: false, attachOffered: container.showsLeadingControl)
        let trailing = ComposerMetrics.textTrailing(
            editing: isEditingText, stacked: false, hasSendControl: hasText && state.mayPost)
        // The bar spans this page, so the page's width is the bar's.
        let width = view.bounds.width - leading - trailing - container.trailingAccessoryWidth
        guard width > 0 else { return }
        let needed = field.heightThatFits(width: width)
        guard needed != textHeight else { return }
        textHeight = needed
        container.setTextHeight(needed)
    }

    // MARK: Writing

    /// Sends the draft, and takes the transcript to its newest post so the
    /// reader sees their post arrive, wherever they had scrolled.
    private func send() {
        guard hasText, state.mayPost, !state.isSending else { return }
        Haptics.play(.light)
        transcriptControl.requestNewest()
        Task { await model.post { [weak self] in self?.voiceInput.textSent() } }
    }

    func textViewDidChange(_ textView: UITextView) {
        guard model.activeRoomId == roomId else { return }
        // Chips are posted and kept as the "@name" text they stand for.
        let text = MentionDraft.plainText(of: textView)
        model.composerText = text
        state.text = text
        voiceInput.fieldDidChange()
        field.refreshPlaceholder()
        updateBar()
        updateMentions()
        updateUrgency()
    }

    func textViewDidChangeSelection(_ textView: UITextView) {
        updateMentions()
    }

    func textViewDidBeginEditing(_ textView: UITextView) {
        isEditingText = true
        updateBar()
    }

    func textViewDidEndEditing(_ textView: UITextView) {
        isEditingText = false
        updateBar()
        showMentions([], for: nil)
    }

    // MARK: Mentions

    /// Offers names while the caret follows an "@" and the start of a name
    /// (`MentionDraft.query`).
    private func updateMentions() {
        guard state.mayPost, isEditingText, let query = MentionDraft.query(in: field)
        else { return showMentions([], for: nil) }
        showMentions(model.mentionSuggestions(prefix: query.prefix), for: query)
    }

    private func showMentions(_ items: [MentionSuggestionItem], for query: MentionQuery?) {
        guard items != mentionItems || query != mentionQuery else { return }
        mentionQuery = items.isEmpty ? nil : query
        mentionItems = items
        mentionList.show(items, typed: query?.prefix ?? "")
        mentionHeight?.constant = MentionSuggestionListView.height(of: items)
        mentionList.isHidden = items.isEmpty
        updateUrgency()
    }

    /// Puts a chip for the picked name over the mention being typed, then
    /// carries on as any other edit of the draft does.
    private func pickMention(_ target: MentionTarget) {
        guard let query = mentionQuery else { return }
        MentionDraft.insert(target, replacing: query, in: field)
    }

    /// The names offered to mention, in order, for tests.
    var mentionHandlesForTesting: [String] { mentionItems.compactMap(\.target?.name) }

    /// Picks a name offered to mention, as a tap on its row does, for tests.
    func pickMentionForTesting(_ handle: String) { mentionList.pickForTesting(handle) }

    /// Whether the Urgent switch is shown, for tests.
    var showsUrgencyForTesting: Bool { showsUrgency }
    /// The Urgent switch card's height on screen, and the height its content
    /// needs at its width.
    var urgencyCardHeightsForTesting: (shown: CGFloat, needed: CGFloat) {
        let needed = urgencyCard.height(width: urgencyCard.bounds.width, category: urgencyCard.traitCollection.preferredContentSizeCategory)
        return (urgencyCard.bounds.height, needed)
    }

    /// Whether the jump button is shown, for tests.
    var showsJumpButtonForTesting: Bool { showsJumpButton }

    /// How many times the screen asked its transcript for the newest post,
    /// for tests.
    var newestRequestsForTesting: Int { transcriptControl.newestRequests }
}

@MainActor
private final class RoomScreenNotice: UIView {
    private let symbol: String
    private let filled: Bool
    private let scalesText: Bool
    private let action: (String, () -> Void)?
    private var label: UILabel?
    private var actionButton: UIButton?

    init(symbol: String, filled: Bool, scalesText: Bool = false, action: (String, () -> Void)? = nil) {
        self.symbol = symbol
        self.filled = filled
        self.scalesText = scalesText
        self.action = action
        super.init(frame: .zero)
        isHidden = true
    }

    // The slot keeps its place in the page layout without building a label,
    // symbol or button for a notice that may never have a message.
    private func installContent() -> UILabel {
        let label = UILabel()
        let base = UIFont.systemFont(ofSize: 12.5, weight: .medium)
        let font = base.fontDescriptor.withDesign(.rounded).map { UIFont(descriptor: $0, size: base.pointSize) } ?? base
        label.font = font
        if scalesText {
            label.font = UIFontMetrics(forTextStyle: .footnote).scaledFont(for: font)
            label.adjustsFontForContentSizeCategory = true
        }
        label.numberOfLines = 0
        label.textColor = AgentPagePalette.UIColors.inkSoft
        label.setContentCompressionResistancePriority(.required, for: .vertical)
        let icon = UIImageView(image: UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(font: font)))
        icon.tintColor = label.textColor
        icon.contentMode = .scaleAspectFit
        icon.setContentHuggingPriority(.required, for: .horizontal)
        icon.setContentCompressionResistancePriority(.required, for: .horizontal)
        let row = UIStackView(arrangedSubviews: [icon, label])
        row.spacing = 6
        row.alignment = .center
        if let (title, handler) = action {
            var configuration = UIButton.Configuration.filled()
            configuration.title = title
            configuration.baseForegroundColor = AgentPagePalette.UIColors.ink
            configuration.baseBackgroundColor = AgentPagePalette.UIColors.card
            configuration.cornerStyle = .capsule
            let button = UIButton(configuration: configuration, primaryAction: UIAction { _ in handler() })
            button.setContentCompressionResistancePriority(.required, for: .horizontal)
            button.setContentHuggingPriority(.required, for: .horizontal)
            button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
            row.addArrangedSubview(button)
            actionButton = button
        }
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        let horizontal: CGFloat = filled ? 14 : 0
        let vertical: CGFloat = filled ? 7 : 0
        let top = row.topAnchor.constraint(equalTo: topAnchor, constant: vertical)
        top.priority = .defaultHigh
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: horizontal),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -horizontal),
            top, row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -vertical),
        ])
        if filled { backgroundColor = AgentPagePalette.UIColors.amberWash }
        self.label = label
        return label
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    func show(_ message: String?) {
        guard message != label?.text else { return }
        let label = self.label ?? installContent()
        label.text = message
        isHidden = message == nil
    }

    func showAction(_ visible: Bool) { actionButton?.isHidden = !visible }
}

/// The floating cards use the same radius as the mention list. Text is measured
/// from the content and the requested category before either card is displayed.
@MainActor
enum RoomFloatingCard {
    nonisolated static let inset: CGFloat = 12
    static let cornerRadius = ComposerMetrics.floatingCardCornerRadius
    static func surface() -> PaperSurface {
        PaperSurface(style: .init(radius: cornerRadius, fill: RoomsUI.Ink.card, border: .hairline,
            shadow: PaperShadow(color: .black, opacity: 0.08, radius: 12, offset: CGSize(width: 0, height: 4))))
    }
}

final class RoomUrgencyCard: UIView {
    private static let titleText = String(localized: .Rooms.roomUrgent)
    private static let switchSize = CGSize(width: 61, height: 28)
    private let surface = RoomFloatingCard.surface()
    private let bell = UIImageView()
    private lazy var bellAccessibility = UIAccessibilityElement(accessibilityContainer: bell)
    private let title = UILabel()
    private let subtitle = UILabel()
    private let toggle = UISwitch()
    private var urgent = false
    private var addressing = RoomAddressing.nobody

    init(urgent: Bool, addressing: RoomAddressing, onChange: @escaping (Bool) -> Void) {
        super.init(frame: .zero)
        addSubview(surface)
        title.text = Self.titleText
        title.textColor = RoomsUI.Ink.ink
        title.numberOfLines = 0
        subtitle.textColor = RoomsUI.Ink.inkSoft
        subtitle.numberOfLines = 0
        bell.contentMode = .center
        bell.isAccessibilityElement = false
        bellAccessibility.accessibilityTraits = .image
        bell.accessibilityElements = [bellAccessibility]
        toggle.onTintColor = RoomsUI.Ink.amber
        toggle.accessibilityLabel = Self.titleText
        toggle.accessibilityIdentifier = "room-urgent-toggle"
        toggle.addAction(UIAction { [weak toggle] _ in if let toggle { onChange(toggle.isOn) } }, for: .valueChanged)
        [bell, title, subtitle, toggle].forEach(surface.content.addSubview)
        configure(urgent: urgent, addressing: addressing)
    }

    required init?(coder: NSCoder) { nil }

    func configure(urgent: Bool, addressing: RoomAddressing) {
        self.urgent = urgent
        self.addressing = addressing
        toggle.setOn(urgent, animated: false)
        bell.image = UIImage(systemName: urgent ? "bell.badge.fill" : "bell",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold))
        bellAccessibility.accessibilityLabel = urgent ? "bell.badge.fill" : String(localized: .Rooms.urgentBell)
        bell.tintColor = urgent ? RoomsUI.Ink.amber : RoomsUI.Ink.inkSoft
        subtitle.text = Self.detail(urgent: urgent, addressing: addressing)
        surface.backgroundColor = urgent ? RoomsUI.Ink.amberWash : RoomsUI.Ink.card
        setNeedsLayout()
    }

    static func detail(urgent: Bool, addressing: RoomAddressing) -> String {
        if urgent { return String(localized: .Rooms.writingUrgentNow) }
        return addressing == .everyone ? String(localized: .Rooms.writingUrgentEverybody) : String(localized: .Rooms.writingUrgentMembers)
    }

    private static func sizes(urgent: Bool, addressing: RoomAddressing, width: CGFloat, category: UIContentSizeCategory) -> (CGSize, CGSize) {
        let textWidth = width - 2 * RoomFloatingCard.inset - 20 - 3 * 12 - switchSize.width
        let font = RoomFormFont.footnote(category)
        var description = RoomsUI.textSize(detail(urgent: urgent, addressing: addressing), font: font, width: textWidth)
        if category.isAccessibilityCategory {
            let lines = (description.height / PaperText.lineHeight(font)).rounded()
            description.height += max(0, lines - 1) * 0.83
        }
        return (RoomsUI.textSize(titleText, font: PaperText.font(.subheadline, category: category, weight: .semibold), width: textWidth), description)
    }

    static func height(urgent: Bool, addressing: RoomAddressing, width: CGFloat, category: UIContentSizeCategory) -> CGFloat {
        let (a, b) = sizes(urgent: urgent, addressing: addressing, width: width, category: category)
        return max(switchSize.height, a.height + 1 + b.height) + 2 * RoomFloatingCard.inset
    }

    func height(width: CGFloat, category: UIContentSizeCategory) -> CGFloat {
        Self.height(urgent: urgent, addressing: addressing, width: width, category: category)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        surface.frame = bounds
        if urgent {
            PaperBorder(width: 0.75, color: RoomsUI.Ink.amberLine).apply(to: surface.layer, traits: traitCollection)
        } else { PaperBorder.hairline.apply(to: surface.layer, traits: traitCollection) }
        let category = traitCollection.preferredContentSizeCategory
        let (a, b) = Self.sizes(urgent: urgent, addressing: addressing, width: bounds.width, category: category)
        let inset = RoomFloatingCard.inset
        let x = inset + 20 + 12
        let y = RoomsUI.unit(bounds.midY - (a.height + 1 + b.height) / 2)
        title.font = PaperText.font(.subheadline, category: category, weight: .semibold)
        subtitle.font = RoomFormFont.footnote(category)
        title.frame = RoomsUI.place(a, x: x, y: y)
        subtitle.frame = RoomsUI.place(b, x: x, y: y + a.height + 1)
        let bellSize = bell.image?.size ?? CGSize(width: 16, height: 16)
        bell.frame = RoomsUI.place(bellSize, x: inset, y: RoomsUI.unit(bounds.midY - bellSize.height / 2))
        bellAccessibility.accessibilityFrameInContainerSpace = bell.bounds.insetBy(dx: 1.4, dy: 1.33)
        let natural = toggle.sizeThatFits(CGSize(width: 100, height: 60))
        if natural.width > 0, natural.height > 0 {
            toggle.bounds.size = natural
            toggle.transform = CGAffineTransform(scaleX: Self.switchSize.width / natural.width, y: Self.switchSize.height / natural.height)
        }
        toggle.center = CGPoint(x: bounds.width - inset - Self.switchSize.width / 2, y: bounds.midY)
        if category.isAccessibilityCategory {
            surface.content.accessibilityElements = b.height > PaperText.lineHeight(subtitle.font) + 1
                ? [title, bell, subtitle, toggle] : [bell, title, toggle, subtitle]
        } else { surface.content.accessibilityElements = [bell, title, subtitle, toggle] }
    }
}

/// A share with no conclusive reply is never sent again automatically.
/// Edit and Delete act on the oldest waiting share.
final class RoomShareCard: UIView {
    private static let heading = String(localized: .Rooms.shareUnknown)
    private static let warning = String(localized: .Rooms.shareUnknownExplained)
    private let surface = RoomFloatingCard.surface()
    private let question = RoomsUI.symbol("questionmark.circle.fill", size: 15, color: RoomsUI.Ink.amber)
    private lazy var questionAccessibility = UIAccessibilityElement(accessibilityContainer: question)
    private let title = UILabel()
    private let tail = UILabel()
    private let words = UILabel()
    private let hint = UILabel()
    private let edit: UIButton
    private let delete: UIButton
    private var shareText: String
    private var more: Int

    init(text: String, more: Int, onEdit: @escaping () -> Void, onDelete: @escaping () -> Void) {
        shareText = text
        self.more = more
        edit = UIButton(type: .system, primaryAction: UIAction { _ in onEdit() })
        delete = UIButton(type: .system, primaryAction: UIAction { _ in onDelete() })
        super.init(frame: .zero)
        title.text = Self.heading
        title.textColor = RoomsUI.Ink.ink
        title.numberOfLines = 0
        tail.textColor = RoomsUI.Ink.inkFaint
        words.textColor = RoomsUI.Ink.ink
        words.numberOfLines = 2
        hint.text = Self.warning
        hint.textColor = RoomsUI.Ink.inkSoft
        hint.numberOfLines = 0
        question.isAccessibilityElement = false
        questionAccessibility.accessibilityLabel = "questionmark.circle.fill"
        questionAccessibility.accessibilityTraits = .image
        question.accessibilityElements = [questionAccessibility]
        edit.tintColor = RoomsUI.Ink.ink
        delete.tintColor = RoomsUI.Ink.brick
        edit.accessibilityIdentifier = "room-share-edit"
        delete.accessibilityIdentifier = "room-share-delete"
        addSubview(surface)
        [question, title, tail, words, hint, edit, delete].forEach(surface.content.addSubview)
        configure(text: text, more: more)
    }

    required init?(coder: NSCoder) { nil }

    func configure(text: String, more: Int) {
        shareText = text
        self.more = more
        words.text = text
        tail.text = String(localized: .Rooms.sharesMore(count: more))
        tail.isHidden = more == 0
        setNeedsLayout()
    }

    private struct Frames {
        let question: CGRect, title: CGRect, tail: CGRect, words: CGRect, hint: CGRect, edit: CGRect, delete: CGRect
        var height: CGFloat { max(edit.maxY, delete.maxY) + RoomFloatingCard.inset }
    }

    private static func frames(text: String, more: Int, width: CGFloat, category: UIContentSizeCategory) -> Frames {
        let inset = RoomFloatingCard.inset
        let available = width - 2 * inset
        let actionFont = PaperText.font(.subheadline, category: category, weight: .semibold)
        let bodyFont = RoomFormFont.footnote(category)
        let tail = more > 0 ? RoomsUI.textSize(String(localized: .Rooms.sharesMore(count: more)), font: RoomStyle.meta, width: available, lines: 1) : .zero
        let titleWidth = available - 34 - (more > 0 ? tail.width + 8 : 0)
        var title = RoomsUI.textSize(heading, font: actionFont, width: titleWidth)
        if title.height > PaperText.lineHeight(actionFont) {
            let drawn = RoomRowTextMeter().size(NSAttributedString(string: heading, attributes: [.font: actionFont]), width: titleWidth, rounds: false)
            title.width = min(titleWidth, max(1, drawn.width))
            // As in `multilineSize`: a label draws its lines farther apart than they measure, and without the room it cuts the last one.
            if !category.isAccessibilityCategory {
                title.height += ((title.height / PaperText.lineHeight(actionFont)).rounded() - 1) * 2.67
            }
        }
        let headingY = inset
        let wordsY = headingY + max(18, title.height) + 8
        var quote = Self.multilineSize(text, font: bodyFont, width: available, lines: 2, category: category)
        if category.isAccessibilityCategory, RoomsUI.textSize(text, font: bodyFont, width: available).height > quote.height {
            quote.width = max(1, available - 3)
        }
        let hint = Self.multilineSize(warning, font: bodyFont, width: available, category: category)
        let hintY = wordsY + quote.height + 8
        let actionY = hintY + hint.height + 10
        let edit = RoomsUI.textSize(String(localized: .Rooms.shareEdit), font: actionFont, width: available)
        let delete = RoomsUI.textSize(String(localized: .Rooms.shareDelete), font: actionFont, width: available)
        let questionY = headingY + 1.33 + max(0, actionFont.pointSize - 15) * 0.95
        return Frames(question: CGRect(x: inset, y: questionY, width: 18, height: 15.33),
            title: RoomsUI.place(title, x: inset + 26, y: headingY - 0.5),
            tail: RoomsUI.place(tail, x: width - inset - tail.width, y: headingY + 2.5),
            words: RoomsUI.place(quote, x: inset, y: wordsY), hint: RoomsUI.place(hint, x: inset, y: hintY),
            edit: RoomsUI.place(edit, x: inset, y: actionY), delete: RoomsUI.place(delete, x: inset + edit.width + 18, y: actionY))
    }

    private static func multilineSize(_ text: String, font: UIFont, width: CGFloat, lines: Int = 0, category: UIContentSizeCategory) -> CGSize {
        var size = RoomsUI.textSize(text, font: font, width: width, lines: lines)
        let lineHeight = PaperText.lineHeight(font)
        let extraLines = max(0, (size.height / lineHeight).rounded() - 1)
        size.height += extraLines * (category.isAccessibilityCategory ? 0.67 : 2.67)
        return size
    }

    static func height(text: String, more: Int, width: CGFloat, category: UIContentSizeCategory) -> CGFloat {
        frames(text: text, more: more, width: width, category: category).height
    }

    func height(width: CGFloat, category: UIContentSizeCategory) -> CGFloat {
        Self.height(text: shareText, more: more, width: width, category: category)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        surface.frame = bounds
        let category = traitCollection.preferredContentSizeCategory
        let frames = Self.frames(text: shareText, more: more, width: bounds.width, category: category)
        let actionFont = PaperText.font(.subheadline, category: category, weight: .semibold)
        question.frame = frames.question
        questionAccessibility.accessibilityFrameInContainerSpace = question.bounds.insetBy(dx: 1.33, dy: 0)
        title.font = actionFont
        tail.font = RoomStyle.meta
        words.font = RoomFormFont.footnote(category)
        hint.font = words.font
        title.frame = frames.title
        tail.frame = frames.tail
        words.frame = frames.words
        hint.frame = frames.hint
        for (button, text, frame) in [(edit, String(localized: .Rooms.shareEdit), frames.edit), (delete, String(localized: .Rooms.shareDelete), frames.delete)] {
            button.setAttributedTitle(NSAttributedString(string: text, attributes: [.font: actionFont, .foregroundColor: button.tintColor ?? RoomsUI.Ink.ink]), for: .normal)
            button.frame = frame
        }
    }
}
