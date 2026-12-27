import Observation
import UIKit

@MainActor
final class RoomsListController: UIViewController {
    private typealias Ink = AgentPagePalette.UIColors

    private enum Row: Equatable {
        case section(String, toggle: String? = nil, isOpen: Bool = false)
        case room(RoomCardView.Content)
        case creation(RoomPendingCreation)
        case status(String, symbol: String?)
        case unreachable(RoomsViewModel.UnreachableNote)
        case hub(String, UIContentSizeCategory)

        @MainActor func height(width: CGFloat, category: UIContentSizeCategory) -> CGFloat {
            switch self {
            case let .section(title, toggle, _):
                return (toggle == nil ? 8 : 14) + PaperSectionHeader.height(for: title, width: width, category: category)
            case let .room(content): return RoomCardView.height(content, width: width)
            case let .creation(row): return RoomCreationCard.height(row, width: width, category: category)
            case let .status(text, symbol):
                return RoomsUI.textSize(text, font: RoomStyle.line, width: width - (symbol == nil ? 0 : 22)).height + (symbol == nil ? 12 : 8)
            case let .hub(text, category):
                return RoomsUI.textSize(text, font: RoomListMessage.noticeFont(category), width: width - 22).height + 8
            case let .unreachable(note):
                return max(42, RoomsUI.textSize(note.title, font: RoomStyle.author, width: width - 82).height + 3
                    + RoomsUI.textSize(note.detail, font: RoomStyle.meta, width: width - 82).height) + 24
            }
        }
    }

    private let model: RoomsViewModel
    private let now: () -> Date
    private let onAddActionChanged: (((() -> Void)?) -> Void)?
    private let creationCandidates: ((Int) -> [RoomsViewModel.InviteCandidate])?
    private let openRoom: (RoomRoute) -> Void
    private let pollActivation = PollActivation()
    private var pollTask: Task<Void, Never>?
    private var releaseInitialListRead: (@MainActor @Sendable () -> Void)?
    private var delay: Task<Void, Never>?
    private var appeared = false
    private var startedWhileVisible = false
    private var sceneActive: Bool
    private var tabVisible: Bool
    private var showsEnded: Bool
    private lazy var rows = RoomsCollection<Row> { [weak self] row in self?.makeView(row) ?? UIView() }
    private let refresh = UIRefreshControl()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let loadingIndicator = UIView(frame: CGRect(x: 0, y: 0, width: 20, height: 20))
    private var empty: RoomsEmptyContent?
    private var emptyMessage: String?

    var snapshotsApplied: Int { rows.snapshotsApplied }
    var viewsConfigured: Int { rows.viewsConfigured }
    #if DEBUG
    var ownsPollForTesting: Bool { pollTask != nil }
    var beforePollForTesting: (@MainActor () async -> Void)?
    #endif

    init(model: RoomsViewModel, isTabVisible: Bool = true, sceneState: UIScene.ActivationState = .foregroundActive,
         showsEnded: Bool = false, now: @escaping () -> Date = Date.init,
         onAddActionChanged: (((() -> Void)?) -> Void)? = nil,
         creationCandidates: ((Int) -> [RoomsViewModel.InviteCandidate])? = nil,
         openRoom: @escaping (RoomRoute) -> Void = { _ in }) {
        self.model = model
        self.now = now
        self.onAddActionChanged = onAddActionChanged
        self.creationCandidates = creationCandidates
        self.openRoom = openRoom
        sceneActive = sceneState == .foregroundActive
        tabVisible = isTabVisible
        self.showsEnded = showsEnded
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    deinit { pollTask?.cancel(); delay?.cancel() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Ink.paper
        view.addSubview(rows.view)
        rows.view.refreshControl = refresh
        refresh.addTarget(self, action: #selector(refreshRooms), for: .valueChanged)
        loadingIndicator.addSubview(spinner)
        spinner.frame = loadingIndicator.bounds
        loadingIndicator.isAccessibilityElement = true
        loadingIndicator.accessibilityValue = "1"
        loadingIndicator.accessibilityTraits = .updatesFrequently
        loadingIndicator.isHidden = true
        view.addSubview(loadingIndicator)
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (controller: Self, _) in controller.render() }
        observe()
        NotificationCenter.default.addObserver(self, selector: #selector(activationChanged(_:)), name: UIScene.didActivateNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(activationChanged(_:)), name: UIScene.willDeactivateNotification, object: nil)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        appeared = true
        offerCreation()
        updatePoll()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        appeared = false
        startedWhileVisible = false
        onAddActionChanged?(nil)
        updatePoll()
    }

    func setTabVisible(_ visible: Bool) {
        tabVisible = visible
        if !visible { startedWhileVisible = false }
        updatePoll()
    }

    @objc private func activationChanged(_ notification: Notification) {
        guard let scene = viewIfLoaded?.window?.windowScene, notification.object as? UIScene === scene else { return }
        sceneActive = notification.name == UIScene.didActivateNotification
        updatePoll()
    }

    private func updatePoll() {
        guard appeared, tabVisible, sceneActive else {
            pollTask?.cancel()
            pollTask = nil
            releaseInitialListRead?()
            releaseInitialListRead = nil
            pollActivation.reset()
            return
        }
        guard pollTask == nil else { return }
        let id = pollActivation.initialReadID(model: ObjectIdentifier(model))
        let release = model.reserveInitialListRead(id)
        releaseInitialListRead = release
        let poll = model.makePollingLoop(initialReadID: id)
        let resuming = startedWhileVisible
        #if DEBUG
        let beforePoll = beforePollForTesting
        #endif
        pollTask = Task { [weak self, model] in
            await withTaskCancellationHandler {
                defer { release?() }
                #if DEBUG
                await beforePoll?()
                #endif
                guard !Task.isCancelled else { return }
                self?.startedWhileVisible = true
                async let watches: Void = model.runWatches()
                await ManagementReadPriority.withBackground(if: resuming) { await poll() }
                await watches
            } onCancel: {
                Task { @MainActor in release?() }
            }
        }
    }

    @objc private func refreshRooms() {
        Task { [weak self, model] in
            await model.refreshRooms()
            self?.refresh.endRefreshing()
        }
    }

    /// The add button stands at once, as nearly every computer lets a phone make
    /// a room, and goes when none of them does.
    private func offerCreation() {
        guard let onAddActionChanged else { return }
        onAddActionChanged { [weak self] in self?.showCreation() }
        Task { [weak self, model] in
            guard await !model.offersRoomCreation(), let self, appeared else { return }
            onAddActionChanged(nil)
        }
    }

    private func showCreation() {
        guard presentedViewController == nil else { return }
        present(NewRoomSheet(model: model, candidates: creationCandidates, openRoom: openRoom), animated: true)
    }

    private func observe() {
        withObservationTracking {
            render()
        } onChange: { [weak self] in
            Task { @MainActor in self?.observe() }
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        rows.view.frame = view.safeAreaLayoutGuide.layoutFrame
        loadingIndicator.center = CGPoint(x: rows.view.frame.midX, y: rows.view.frame.midY)
        render()
    }

    func render() {
        let width = max(0, rows.view.bounds.width - 32)
        let creations = model.pendingCreations
        let hubLines = model.listHubLines
        if !model.rooms.isEmpty || !creations.isEmpty || !hubLines.isEmpty {
            setEmpty(false)
            stopSpinner()
            let instant = now()
            let ended = model.rooms.filter { Self.isEnded($0.room.state) }
            let live = model.rooms.filter { !Self.isEnded($0.room.state) }
            let channels = live.filter { $0.room.mode != "meeting" }
            let meetings = live.filter { $0.room.mode == "meeting" }
            var items: [RoomsCollection<Row>.Item] = []
            func add(_ id: String, _ row: Row) { items.append(.init(id: id, row: row)) }
            if let message = model.status.message { add("status", .status(message, symbol: model.unconfirmedList?.symbol ?? "wifi.exclamationmark")) }
            if let note = model.unreachableNote { add("unreachable", .unreachable(note)) }
            for (index, note) in model.unconfirmedNotes.enumerated() { add("unconfirmed-\(index)", .unreachable(note)) }
            for line in hubLines {
                add("hub-\(line.computer)", .hub(line.text, traitCollection.preferredContentSizeCategory))
            }
            for row in creations { add("create-\(row.id)", .creation(row)) }
            if live.isEmpty && creations.isEmpty { add("no-live", .status(String(localized: .Rooms.roomsNoneLive), symbol: nil)) }
            for (id, title, group) in [("channels", String(localized: .Rooms.roomsCaptionChannels), channels),
                                       ("meetings", String(localized: .Rooms.roomsCaptionMeetings), meetings)] where !group.isEmpty {
                add(id, .section("\(title) · \(group.count)"))
                for row in group { add("room-\(row.room.roomId)", .room(.init(row, now: instant))) }
            }
            if !ended.isEmpty {
                let toggle = String(localized: showsEnded ? .Rooms.roomHideEnded : .Rooms.roomShowEnded(count: ended.count))
                add("ended", .section(String(localized: .Rooms.roomsCaptionEnded) + " · \(ended.count)", toggle: toggle, isOpen: showsEnded))
                if showsEnded {
                    for row in ended { add("room-\(row.room.roomId)", .room(.init(row, isEnded: true, now: instant))) }
                }
            }
            guard width > 0 else { return }
            var y: CGFloat = 12
            let frames = items.map { item in
                let height = item.row.height(width: width, category: traitCollection.preferredContentSizeCategory)
                defer { y += height + 10 }
                return CGRect(x: 16, y: y, width: width, height: height)
            }
            rows.render(items, frames: frames, size: CGSize(width: width + 32, height: y + 2))
        } else if model.listRead || model.status.message != nil {
            stopSpinner()
            setEmpty(true)
            rows.render([], frames: [], size: .zero)
        } else {
            setEmpty(false)
            rows.render([], frames: [], size: .zero)
            if delay == nil {
                delay = Task { [weak self] in
                    do { try await Task.sleep(for: .milliseconds(600)) } catch { return }
                    self?.loadingIndicator.isHidden = false
                    self?.spinner.startAnimating()
                }
            }
        }
    }

    private static func isEnded(_ state: String) -> Bool {
        ["adjourned", "cancelled", "canceled"].contains(state.lowercased())
    }

    private func stopSpinner() {
        delay?.cancel()
        delay = nil
        spinner.stopAnimating()
        loadingIndicator.isHidden = true
    }

    private func setEmpty(_ shown: Bool) {
        guard shown else { empty?.removeFromSuperview(); empty = nil; return }
        let unconfirmed = model.status.message == nil ? nil : model.unconfirmedList
        let shownMessage = unconfirmed?.title ?? model.status.message
        if empty == nil || emptyMessage != shownMessage {
            empty?.removeFromSuperview()
            if let unconfirmed {
                empty = RoomsEmptyContent(title: unconfirmed.title, symbol: unconfirmed.symbol, detail: unconfirmed.detail)
            } else if let message = model.status.message {
                empty = RoomsEmptyContent(title: String(localized: .Rooms.roomsFailed), symbol: "wifi.exclamationmark",
                    detail: String(localized: .Rooms.roomsFailedExplained), message: message)
            } else {
                empty = RoomsEmptyContent(title: String(localized: .Rooms.roomNone), symbol: "bubble.left.and.bubble.right",
                    detail: String(localized: .Rooms.roomNoneText))
            }
            emptyMessage = shownMessage
            if let empty { rows.view.addSubview(empty) }
        }
        empty?.frame = CGRect(origin: .zero, size: rows.view.bounds.size)
    }

    private func makeView(_ row: Row) -> UIView {
        switch row {
        case let .section(title, toggle, isOpen):
            let label = PaperSectionHeader(title)
            let content = RoomListSection(label: label, action: toggle.map { _ in { [weak self] in
                guard let self else { return }
                showsEnded.toggle()
                render()
            } })
            content.accessibilityLabel = toggle ?? title
            if toggle != nil { content.indicator = isOpen ? "chevron.up" : "chevron.down" }
            return content
        case let .room(card):
            return RoomCardView(content: card) { [weak self] in self?.openRoom(RoomRoute(roomID: card.roomID)) }
        case let .creation(row):
            return RoomCreationCard(row: row, showCreating: { [weak self] in
                guard let self, presentedViewController == nil else { return }
                let title = SharedRoomWording.pendingLine(waiting: row.create.waiting, otherwise: SharedRoomWording.creatingRoom)
                let alert = UIAlertController(title: title, message: nil, preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: String(localized: .Rooms.roomCreatingOk), style: .default))
                present(alert, animated: true)
            }, dismiss: { [weak self] in
                guard let self else { return }
                Task { await model.dismissCreation(row) }
            })
        case let .status(text, symbol):
            return RoomListMessage(text: text, symbol: symbol)
        case let .hub(text, category):
            return RoomListMessage(text: text, symbol: "wifi.exclamationmark", font: RoomListMessage.noticeFont(category))
        case let .unreachable(note):
            return RoomUnreachableCard(note: note)
        }
    }
}

private final class RoomsEmptyContent: UIView {
    private let icon = UIImageView()
    private let title: UILabel
    private let detail: UILabel
    private let message: UITextView?
    private let symbol: String
    private lazy var heading = UIAccessibilityElement(accessibilityContainer: self)

    init(title: String, symbol: String, detail: String, message: String? = nil) {
        self.symbol = symbol
        self.title = RoomsUI.label(title, font: .systemFont(ofSize: 22, weight: .bold), color: .label)
        self.detail = RoomsUI.label(detail, font: .systemFont(ofSize: 16), color: .secondaryLabel)
        self.message = message.map { text in
            let label = RoomsDiagnosticText()
            label.text = text
            label.accessibilityLabel = text
            label.accessibilityTraits = .staticText
            label.isEditable = false
            label.isScrollEnabled = false
            label.backgroundColor = .clear
            label.textColor = .secondaryLabel
            label.textAlignment = .center
            label.textContainerInset = .zero
            label.textContainer.lineFragmentPadding = 0
            return label
        }
        super.init(frame: .zero)
        heading.accessibilityLabel = title
        heading.accessibilityTraits = .staticText
        icon.contentMode = .scaleAspectFit
        icon.tintColor = .secondaryLabel
        self.title.textAlignment = .center
        self.detail.textAlignment = .center
        [icon, self.title, self.detail].forEach(addSubview)
        if let message = self.message { addSubview(message) }
        accessibilityElements = [heading, self.detail] + (self.message.map { [$0] } ?? [])
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: Self, _) in view.setNeedsLayout() }
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        let category = traitCollection.preferredContentSizeCategory
        let width = max(1, bounds.width - 32)
        let regular = traitCollection.horizontalSizeClass == .regular
        let detailWidth = category.isAccessibilityCategory ? max(1, width - (regular ? 8 : 0)) : max(1, bounds.width - 68)
        title.font = PaperText.font(.title2, category: category, weight: .bold)
        detail.font = PaperText.font(.subheadline, category: category)
        let titleSize = RoomsUI.textSize(title.text ?? "", font: title.font, width: width)
        let detailText = detail.text ?? ""
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakStrategy = .standard
        paragraph.lineSpacing = category.isAccessibilityCategory ? 0 : 2.2
        let text = NSAttributedString(string: detailText, attributes: [.font: detail.font as UIFont, .paragraphStyle: paragraph])
        detail.attributedText = text
        var detailSize = RoomRowTextMeter().size(text, width: detailWidth, rounds: false)
        if detailSize.height > PaperText.lineHeight(detail.font),
           category.isAccessibilityCategory || detailSize.width > detailWidth - 3 { detailSize.width = detailWidth }
        let iconSlot = UIFontMetrics(forTextStyle: .title1).scaledValue(for: 61, compatibleWith: traitCollection)
        let space = iconSlot * (message == nil ? 1.18 : 1.10)
        let messageSize = message.map { label -> CGSize in
            let size = UIFont.preferredFont(forTextStyle: .caption1, compatibleWith: traitCollection).pointSize
            label.font = .monospacedSystemFont(ofSize: size, weight: .regular)
            return RoomsUI.textSize(label.text ?? "", font: label.font ?? .monospacedSystemFont(ofSize: size, weight: .regular), width: width)
        } ?? .zero
        let h = space + titleSize.height + 3 + detailSize.height + (message == nil ? 0 : 20 + messageSize.height)
        let top = RoomsUI.unit(bounds.midY - h / 2 - 8 + (regular && category.isAccessibilityCategory ? 1.25 : 0))
        // ContentUnavailableView fits the two symbols differently at the
        // same text size: the bubble's larger accessibility artwork nearly
        // fills its slot, while the error symbol keeps more breathing room.
        let drawingRatio: CGFloat = category.isAccessibilityCategory ? (message == nil ? 1.085 : 1) : (message == nil ? 0.985 : 0.91)
        let pointSize = iconSlot * drawingRatio
        icon.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: pointSize, weight: .regular))
        icon.frame = CGRect(x: bounds.midX - pointSize, y: top + (iconSlot - pointSize) / 2,
                            width: 2 * pointSize, height: pointSize)
        title.frame = RoomsUI.place(titleSize, x: (bounds.width - titleSize.width) / 2, y: top + space)
        detail.frame = RoomsUI.place(detailSize, x: (bounds.width - detailSize.width) / 2, y: title.frame.maxY + 3)
        message?.frame = RoomsUI.place(messageSize, x: (bounds.width - messageSize.width) / 2, y: detail.frame.maxY + 20)
        heading.accessibilityFrameInContainerSpace = CGRect(x: title.frame.minX, y: top, width: title.frame.width, height: title.frame.maxY - top)
    }
}

private final class RoomsDiagnosticText: UITextView {
    override var accessibilityValue: String? {
        get { nil }
        set { super.accessibilityValue = newValue }
    }
}

private final class RoomListSection: UIControl {
    let label: UILabel
    private let icon = UIImageView()
    var indicator: String? {
        didSet { icon.image = indicator.flatMap { UIImage(systemName: $0, withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold)) } }
    }

    init(label: UILabel, action: (() -> Void)?) {
        self.label = label
        super.init(frame: .zero)
        isAccessibilityElement = true
        accessibilityTraits = action == nil ? .staticText : .button
        label.isAccessibilityElement = false
        icon.tintColor = RoomsUI.Ink.inkSoft
        icon.contentMode = .center
        addSubview(label)
        addSubview(icon)
        if let action { addAction(UIAction { _ in action() }, for: .touchUpInside) }
    }

    required init?(coder: NSCoder) { nil }

    override var accessibilityFrame: CGRect {
        get { accessibilityTraits.contains(.button) ? UIAccessibility.convertToScreenCoordinates(CGRect(x: 0, y: 14, width: bounds.width, height: bounds.height - 14), in: self)
                                                    : UIAccessibility.convertToScreenCoordinates(label.frame, in: self) }
        set { super.accessibilityFrame = newValue }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let top: CGFloat = indicator == nil ? 8 : 14
        let size = label.sizeThatFits(CGSize(width: bounds.width, height: .greatestFiniteMagnitude))
        label.frame = CGRect(x: 0, y: top, width: min(bounds.width, size.width), height: bounds.height - top)
        icon.frame = CGRect(x: bounds.width - 18, y: top, width: 18, height: bounds.height - top)
    }

    override func accessibilityActivate() -> Bool {
        guard accessibilityTraits.contains(.button) else { return false }
        sendActions(for: .touchUpInside)
        return true
    }
}

private final class RoomListMessage: UIView {
    private let label: UILabel
    private let icon: UIImageView?

    static func noticeFont(_ category: UIContentSizeCategory) -> UIFont {
        UIFontMetrics(forTextStyle: .footnote).scaledFont(for: RoomStyle.line,
            compatibleWith: UITraitCollection(preferredContentSizeCategory: category))
    }

    init(text: String, symbol: String?, font: UIFont = RoomStyle.line) {
        label = RoomsUI.label(text, font: font, color: RoomsUI.Ink.inkSoft)
        icon = symbol.map { RoomsUI.symbol($0, size: 12.5, color: RoomsUI.Ink.inkSoft) }
        super.init(frame: .zero)
        if let icon { addSubview(icon) }
        addSubview(label)
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        let top: CGFloat = icon == nil ? 6 : 4
        let x: CGFloat = icon == nil ? 0 : 22
        let size = RoomsUI.textSize(label.text ?? "", font: label.font, width: bounds.width - x)
        label.frame = RoomsUI.place(size, x: x, y: top)
        icon?.frame = CGRect(x: 0, y: top, width: 18, height: min(18, size.height))
    }
}
