import Observation
import UIKit

final class PeerThreadPage: ChatSidePage {
    private let model: PeerThreadModel
    let ownName: String
    let otherName: String
    private let knownOtherName: String?
    let focus: String
    let ownCreature: UIImage?
    let otherCreature: UIImage?
    let openAgent: () -> Void
    private let navigator: ScreenNavigator?

    private struct Content: Equatable {
        let messages: [PeerThreadMessage]
        let loading: Bool
        let hasRead: Bool
        let problem: PeerThreadModel.Problem?
        let hasEarlier: Bool
        let ownTint: CreatureTint?
        let otherTint: CreatureTint?
        let mentions: MentionDisplaySnapshot
    }

    private var content: Content?
    private var read, readNewer: Task<Void, Never>?
    private var fade: Task<Void, Never>?
    private(set) var didPlaceInitial = false
    private(set) var highlightingFocus = false
    private var initialPositionPending = false
    private var nearTop = false
    private var layingOut = false
    private var firstID: String?
    private var messageLayout: [String: BubbleLayout] = [:]
    private var laidOutMentions: MentionDisplaySnapshot?

    init(route: PeerThreadRoute, client: (any ManagementClient)?, navigator: ScreenNavigator? = nil,
         openAgent: @escaping () -> Void) {
        let own = AgentCreatureDirectory.shared.entry(agentID: route.agentID)
        let other = AgentCreatureDirectory.shared.entry(agentID: route.otherAgentID)
        model = PeerThreadModel(client: client, agent: route.agentID, other: route.otherAgentID)
        ownName = own?.name ?? route.agentName
        knownOtherName = other?.name ?? route.otherName
        otherName = knownOtherName ?? String(localized: .Chat.anotherFonsoFirst)
        focus = route.messageID
        ownCreature = own?.creature
        otherCreature = other?.creature
        self.navigator = navigator
        self.openAgent = openAgent
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    override func viewDidLoad() {
        super.viewDidLoad()
        bar = PaperPageTopBar(title: "\(ownName) ⇄ \(otherName)",
            titleAccessibilityLabel: String(localized: .Chat.threadTwo(name: ownName, other: knownOtherName)), trailing: .init(
            title: otherCreature == nil ? otherName : String(localized: .Chat.threadOpen(name: otherName)), image: otherCreature, perform: openAgent)) { [weak self] in
                guard let self else { return }
                if let navigator { navigator.close() }
                else if let navigationController, navigationController.viewControllers.count > 1 { navigationController.popViewController(animated: true) }
                else { dismiss(animated: true) }
            }
        if let bar {
            let subtitle = PaperText.label(String(localized: .Chat.threadSecond), color: PaperPalette.inkSoft)
            subtitle.font = .systemFont(ofSize: 13)
            subtitle.translatesAutoresizingMaskIntoConstraints = false
            bar.addSubview(subtitle)
            NSLayoutConstraint.activate([
                subtitle.centerXAnchor.constraint(equalTo: bar.centerXAnchor),
                subtitle.bottomAnchor.constraint(equalTo: bar.bottomAnchor, constant: -4),
            ])
            // Read the subtitle after the participant title, before the trailing action.
            bar.accessibilityElements?.insert(subtitle, at: 2)
        }
        if let topBar = bar as? PaperPageTopBar, otherCreature != nil {
            AgentCreatureImages.follow(topBar, agentID: model.other) { $0.replaceTrailingImage($1) }
        }
        topPadding = 12
        bottomPadding = 20
        list.gap = 12
        list.onScroll = { [weak self] in self?.didScroll() }
        refresh()
    }

    override func viewDidLayoutSubviews() {
        (bar as? PaperPageTopBar)?.paperExtensionAbove = view.safeAreaInsets.top
        super.viewDidLayoutSubviews()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        load()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        read?.cancel()
        readNewer?.cancel()
        (read, readNewer) = (nil, nil)
    }

    private func load() {
        guard read == nil else { return }
        read = Task { [weak self, model] in
            guard let self else { return }
            await model.load(at: didPlaceInitial || focus.isEmpty ? nil : focus)
            guard !Task.isCancelled else { return }
            read = nil
            refresh()
            guard !didPlaceInitial, model.problem == nil else { return }
            didPlaceInitial = true
            initialPositionPending = true
            if model.messages.contains(where: { $0.id == focus }) {
                highlightingFocus = true
                fade = Task { [weak self] in
                    do { try await Task.sleep(for: .milliseconds(600)) } catch { return }
                    guard let self else { return }
                    highlightingFocus = false
                    UIView.animate(withDuration: 1.2, delay: 0, options: .curveEaseOut) {
                        for cell in self.list.visibleCells { Self.finishHighlight(in: cell) }
                    }
                }
            }
            invalidateRows()
        }
    }

    private static func finishHighlight(in view: UIView) {
        if let bubble = view as? PeerBubble { bubble.finishHighlight() }
        else { for child in view.subviews { finishHighlight(in: child) } }
    }

    func refresh() {
        let next = withObservationTracking {
            Content(messages: model.messages, loading: model.loading, hasRead: model.hasRead, problem: model.problem,
                    hasEarlier: model.next != nil, ownTint: AgentCreatureDirectory.shared.entry(agentID: model.agent)?.tint,
                    otherTint: AgentCreatureDirectory.shared.entry(agentID: model.other)?.tint, mentions: MentionDisplay.current)
        } onChange: { [weak self] in Task { @MainActor in self?.refresh() } }
        guard next != content else { return }
        content = next
        invalidateRows()
    }

    private func didScroll() {
        guard !layingOut else { return }
        let nowNearTop = list.contentOffset.y + list.contentInset.top - topPadding < 36
        defer { nearTop = nowNearTop }
        if nowNearTop, !nearTop, didPlaceInitial, model.next != nil, !model.loading, model.problem == nil { load() }
        // A screen ahead, so the reader never waits for them. There's no word about it below the messages.
        let isNearEnd = list.contentOffset.y + 2 * list.bounds.height > list.contentSize.height
        if isNearEnd, didPlaceInitial, model.newer != nil, readNewer == nil {
            readNewer = Task { [weak self, model] in
                await model.loadNewer()
                if !Task.isCancelled { self?.readNewer = nil }
            }
        }
    }

    override func placeRows(width: CGFloat, category: UIContentSizeCategory, geometryChanged: Bool) {
        guard let content else { return }
        layingOut = true
        defer { layingOut = false }
        if geometryChanged || content.mentions != laidOutMentions {
            messageLayout.removeAll(keepingCapacity: true)
            laidOutMentions = content.mentions
        }
        let available = max(1, width - 36)
        var rows: [ChatSideRow] = []
        if content.messages.isEmpty {
            let height = max(1, list.bounds.height - list.contentInset.top - list.contentInset.bottom + 32)
            rows.append(.init(id: "empty", height: height) { [weak self] in
                guard let self else { return UIView() }
                let view = UIView()
                // The empty branch has no transcript padding.
                let center = (height - 24) / 2
                if let problem = content.problem { self.drawRetry(problem, in: view, width: width, center: center) }
                else if content.hasRead, !content.loading {
                    let text = ChatSideText(text: String(localized: .Chat.threadEmpty), font: PaperText.font(.body, category: category), color: AgentPagePalette.UIColors.inkSoft)
                    text.add(to: view, x: 0, y: center - text.size(width).height / 2, width: width, alignment: .center)
                } else {
                    let spinner = DiagnosticsRowStyle.spinner(side: DiagnosticsRowStyle.spinnerSide(category))
                    spinner.center = CGPoint(x: width / 2, y: center)
                    view.addSubview(spinner)
                }
                return view
            })
        } else if let problem = content.problem {
            let height = retryHeight(problem, width: available) + 32
            rows.append(.init(id: "retry", height: height) { [weak self] in
                let view = UIView()
                self?.drawRetry(problem, in: view, width: width, center: height / 2)
                return view
            })
        } else if content.loading {
            let side = DiagnosticsRowStyle.spinnerSide(category)
            let height = max(28, side)
            rows.append(.init(id: "loading", height: height) {
                let view = UIView()
                let spinner = DiagnosticsRowStyle.spinner(side: side)
                spinner.center = CGPoint(x: width / 2, y: height / 2)
                view.addSubview(spinner)
                return view
            })
        } else if content.hasEarlier {
            let font = PaperText.font(.footnote, category: category)
            let size = PaperText.size(String(localized: .Chat.threadEarlier), font: font, width: available)
            rows.append(.init(id: "earlier", height: size.height) { [weak self] in
                let view = UIView()
                let button = Self.plainButton(String(localized: .Chat.threadEarlier), font: font) { self?.load() }
                button.frame = CGRect(x: (width - size.width) / 2, y: 0, width: size.width, height: size.height)
                view.addSubview(button)
                return view
            })
        }
        let viewportCenter: CGFloat = {
            // The thread's original scroll space begins below the page bar.
            // The collection itself extends beneath it for the fade.
            let tallTablet = view.traitCollection.userInterfaceIdiom == .pad && view.bounds.height > view.bounds.width
            return view.bounds.midY + (bar?.frame.maxY ?? 0) - (tallTablet ? 2 : 0)
        }()
        let start: RowStart? = if initialPositionPending, content.messages.contains(where: { $0.id == focus }) {
            .row(focus, at: viewportCenter)
        } else if initialPositionPending || !didPlaceInitial {
            .bottom
        } else {
            nil
        }
        let anchor = didPlaceInitial && !initialPositionPending ? list.firstViewportRow?.id ?? firstID : nil
        let mentions = content.mentions
        let scale = ChatSideText.displayScale
        let cached = messageLayout
        placeMeasuredRows(before: rows, inputs: content.messages, id: \.id, estimate: 90, startingAt: start, keeping: anchor,
                          measurement: .detached { message in
            if let layout = cached[message.id], layout.message == message { return layout }
            return BubbleLayout(message: message, width: available, category: category, mentions: mentions, scale: scale)
        }, draw: { [weak self] message, layout in
            guard let self else { return ChatSideRow(id: message.id, height: layout.height, makeView: nil) }
            let own = message.fromAgentId == model.agent
            messageLayout[message.id] = layout
            let selected = message.id == focus
            let tint = own ? content.ownTint : content.otherTint
            let creature = own ? ownCreature : otherCreature
            let name = own ? ownName : otherName
            return ChatSideRow(id: message.id, height: layout.height) { [weak self] in
                let view = UIView()
                let bubble = PeerBubble(layout: layout, own: own, name: name, creature: creature, tint: tint,
                                        selected: selected, highlighted: selected && self?.highlightingFocus == true)
                bubble.followCreature(agentID: message.fromAgentId)
                bubble.frame = CGRect(x: 18, y: 0, width: available, height: layout.height)
                view.addSubview(bubble)
                return view
            }
        })
        firstID = content.messages.first?.id
        if initialPositionPending {
            initialPositionPending = false
            if !content.messages.isEmpty {
                if !list.center(focus, at: viewportCenter) { list.scrollToEnd() }
            }
        } else if !didPlaceInitial, !content.messages.isEmpty {
            list.scrollToEnd()
        }
        nearTop = list.contentOffset.y + list.contentInset.top - topPadding < 36
    }

    private func retryHeight(_ problem: PeerThreadModel.Problem, width: CGFloat) -> CGFloat {
        let font = UIFont.systemFont(ofSize: 15)
        return PaperText.size(problem.explanation, font: font, width: width - 32).height + 8 + PaperText.lineHeight(font)
    }

    private func drawRetry(_ problem: PeerThreadModel.Problem, in view: UIView, width: CGFloat, center: CGFloat) {
        let font = UIFont.systemFont(ofSize: 15)
        let text = ChatSideText(text: problem.explanation, font: font, color: AgentPagePalette.UIColors.inkSoft)
        let y = center - retryHeight(problem, width: width) / 2
        let labelFrame = text.add(to: view, x: 16, y: y, width: width - 32, alignment: .center)
        let button = Self.plainButton(String(localized: .Chat.threadTryAgain), font: font) { [weak self] in self?.load() }
        let size = PaperText.size(String(localized: .Chat.threadTryAgain), font: font, width: width - 32)
        button.frame = CGRect(x: (width - size.width) / 2, y: labelFrame.maxY + 8, width: size.width, height: size.height)
        view.addSubview(button)
    }

    private static func plainButton(_ title: String, font: UIFont, action: @escaping () -> Void) -> UIButton {
        let button = UIButton(type: .system)
        button.titleLabel?.font = font
        button.setTitle(title, for: .normal)
        button.setTitleColor(AgentPagePalette.UIColors.info, for: .normal)
        button.addAction(UIAction { _ in action() }, for: .touchUpInside)
        return button
    }

    static func bubbleFill(tint: CreatureTint?) -> UIColor {
        guard let tint, tint.hue != nil else { return AgentPagePalette.UIColors.bubble }
        return tint.washColor
    }
}

struct BubbleLayout: Sendable {
    let message: PeerThreadMessage
    let time: ChatSideText
    let urgency: ChatSideText?
    let proseHeight: CGFloat
    let width: CGFloat
    let category: UIContentSizeCategory
    let mentions: MentionDisplaySnapshot
    let metaHeight: CGFloat

    static var proseStyle: MarkdownProseStyle { .page(ProseStyle(color: AgentPagePalette.UIColors.ink)) }
    static let fixedWidth: CGFloat = 46 + 28 + 8 + 22

    @MainActor init(message: PeerThreadMessage, width: CGFloat, category: UIContentSizeCategory, mentions: MentionDisplaySnapshot = .init()) {
        self.init(message: message, width: width, category: category, mentions: mentions, scale: ChatSideText.displayScale)
    }

    init(message: PeerThreadMessage, width: CGFloat, category: UIContentSizeCategory, mentions: MentionDisplaySnapshot, scale: CGFloat) {
        self.message = message
        self.width = width
        self.category = category
        self.mentions = mentions
        time = ChatSideText(text: PeerMessageTime.label(message.sentAt), font: .monospacedDigitSystemFont(ofSize: 12, weight: .regular),
                            color: AgentPagePalette.UIColors.inkSoft)
        urgency = message.urgencyLabel.map { ChatSideText(text: $0, font: .systemFont(ofSize: 12, weight: .semibold), color: AgentPagePalette.UIColors.amber) }
        let offered = max(1, width - Self.fixedWidth)
        proseHeight = MarkdownProseView.height(markdown: message.body, width: offered, category: category,
                                                mentions: mentions, style: Self.proseStyle)
        metaHeight = max(time.size(offered, scale: scale).height, urgency.map { $0.size(offered, scale: scale).height + 4 } ?? 0)
    }

    var proseWidth: CGFloat { max(1, width - Self.fixedWidth) }
    var height: CGFloat { 22 + ceil(proseHeight) + 6 + metaHeight }
}

final class PeerBubble: UIView {
    private let layout: BubbleLayout
    private let own: Bool
    private let body: MarkdownProseView
    private let tile: CreatureImageView
    private let surface = UIView()
    private let restingColor: UIColor
    private var drawn = false

    init(layout: BubbleLayout, own: Bool, name: String, creature: UIImage?, tint: CreatureTint?, selected: Bool, highlighted: Bool) {
        self.layout = layout
        self.own = own
        restingColor = PeerThreadPage.bubbleFill(tint: tint)
        body = MarkdownProseView(markdown: layout.message.body, mentions: layout.mentions, style: BubbleLayout.proseStyle)
        tile = CreatureImageView(side: 28, shape: .transcript)
        super.init(frame: .zero)
        surface.layer.cornerRadius = 12
        surface.layer.cornerCurve = .continuous
        surface.backgroundColor = highlighted ? AgentPagePalette.UIColors.amberWash : restingColor
        tile.tintColor = AgentPagePalette.UIColors.inkSoft
        tile.image = creature ?? UIImage(systemName: "person.crop.circle.fill")
        tile.accessibilityElementsHidden = true
        addSubview(surface)
        addSubview(tile)
        surface.addSubview(body)
        accessibilityContainerType = .semanticGroup
        accessibilityLabel = name
        if selected { accessibilityTraits.insert(.selected) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    func finishHighlight() { surface.backgroundColor = restingColor }

    func followCreature(agentID: String) {
        AgentCreatureImages.follow(tile, agentID: agentID) { view, image in
            if view.image !== image { view.image = image }
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard !drawn, bounds.width > 0 else { return }
        drawn = true
        let width = layout.proseWidth
        let fullWidth = width + 22
        surface.frame = CGRect(x: own ? 46 : 36, y: 0, width: fullWidth, height: bounds.height)
        tile.frame = CGRect(x: own ? bounds.width - 28 : 0, y: 0, width: 28, height: 28)
        body.frame = CGRect(x: 11, y: 11, width: width, height: layout.proseHeight)
        let time = layout.time.size(width)
        let urgency = layout.urgency?.size(max(1, width - time.width - 20))
        let natural = time.width + (urgency.map { $0.width + 20 } ?? 0)
        let x = own ? 11 + max(0, width - natural) : 11
        let y = body.frame.minY + ceil(layout.proseHeight) + 6
        layout.time.add(to: surface, x: x, y: y + (layout.metaHeight - time.height) / 2, width: time.width + 1)
        if let text = layout.urgency, let urgency {
            let pillWidth = urgency.width + 14
            let pill = UIView(frame: CGRect(x: x + time.width + 6, y: y + (layout.metaHeight - urgency.height - 4) / 2,
                                           width: pillWidth, height: urgency.height + 4))
            pill.backgroundColor = AgentPagePalette.UIColors.amberWash
            pill.layer.cornerRadius = pill.bounds.height / 2
            text.add(to: pill, x: 7, y: 2, width: urgency.width + 1)
            surface.addSubview(pill)
        }
    }
}
