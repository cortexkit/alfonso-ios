import Observation
import UIKit

/// The summary stays put while the reader pans and zooms the steps below it.
final class WorkGraphViewController: UIViewController {
    private enum Surface: Equatable {
        case missing, loading, notice(symbol: String, text: String), chart
    }

    private static let margin: CGFloat = 20
    private static let meta = PaperText.font(12, weight: .medium, design: .rounded, monoDigits: true)
    private let route: WorkGraphRoute
    private let computerName: String?
    let model: WorkGraphModel?
    private let openStep: (WorkGraphNode) -> (() -> Void)?
    private let creature: (String) -> UIImage?
    private let clock: () -> Date
    private let sleep: (Duration) async throws -> Void
    private let reduceMotion: () -> Bool
    private let focusElement: (Any?) -> Void
    private let canvas = WorkGraphCanvas()
    private lazy var scroll = ChartScrollView(chart: canvas)
    private let summary = UILabel()
    private let truncation = UILabel()
    private let freshness = UILabel()
    private let notice = UILabel()
    private let symbol = UIImageView()
    private let progress = UIActivityIndicatorView(style: .medium)
    private lazy var noticeMark = UIAccessibilityElement(accessibilityContainer: view)
    private(set) lazy var whatsRunningButton = makeWhatsRunningButton()
    private var runningCardFrames: [CGRect] = []
    private var visibleChartRect: CGRect = .zero
    private var didChooseOpeningTarget = false
    private var pendingFocusStepID: String?
    private var surface: Surface?
    private var version: String?
    private var polling: Task<Void, Never>?
    private var ticker: Task<Void, Never>?
    private var interval: Duration?
    private(set) var snapshotsApplied = 0
    private(set) var headersConfigured = 0
    var cardsConfigured: Int { canvas.cardConfigurations }

    init(route: WorkGraphRoute, client: (any ManagementClient)?, computerName: String?,
         sceneState: UIScene.ActivationState, clock: @escaping () -> Date = { Date() },
         sleep: @escaping (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
         creature: @escaping (String) -> UIImage? = { AgentCreatureDirectory.creature(of: $0) },
         reduceMotion: @escaping () -> Bool = { UIAccessibility.isReduceMotionEnabled },
         focusElement: @escaping (Any?) -> Void = { UIAccessibility.post(notification: .layoutChanged, argument: $0) },
         openStep: @escaping (WorkGraphNode) -> (() -> Void)?) {
        self.route = route
        self.computerName = computerName
        self.openStep = openStep
        self.creature = creature
        self.clock = clock
        self.sleep = sleep
        self.reduceMotion = reduceMotion
        self.focusElement = focusElement
        model = client.map { WorkGraphModel(workID: route.workID, client: $0) }
        super.init(nibName: nil, bundle: nil)
        setSceneState(sceneState)
        navigationItem.largeTitleDisplayMode = .never
        if client != nil { navigationItem.title = route.title }
    }

    required init?(coder: NSCoder) { nil }

    deinit {
        polling?.cancel()
        ticker?.cancel()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = model == nil ? .systemBackground : AgentPagePalette.UIColors.paper
        summary.font = PaperText.font(15, weight: .semibold, design: .rounded)
        for label in [summary, truncation, freshness, notice] {
            label.numberOfLines = 0
            label.isAccessibilityElement = true
            label.accessibilityTraits = .staticText
        }
        for label in [truncation, freshness] {
            label.font = Self.meta
            label.textColor = AgentPagePalette.UIColors.inkSoft
        }
        notice.textAlignment = .center
        symbol.tintColor = AgentPagePalette.UIColors.inkFaint
        symbol.isAccessibilityElement = false
        progress.isAccessibilityElement = false
        noticeMark.isAccessibilityElement = true
        canvas.creature = creature
        scroll.viewportDidChange = { [weak self, weak canvas] viewport in
            canvas?.updateViewport(viewport)
            self?.visibleChartRect = viewport
            self?.updateWhatsRunningButton()
        }
        scroll.willBeginDragging = { [weak self] in self?.pendingFocusStepID = nil }
        scroll.didEndScrollingAnimation = { [weak self] in self?.completePendingFocus() }
        for part in [summary, truncation, freshness, scroll, progress, symbol, notice] { view.addSubview(part) }
        view.addSubview(whatsRunningButton)
        applyWhatsRunningStyle(to: whatsRunningButton, category: traitCollection.preferredContentSizeCategory)
        observeModel()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        guard isViewLoaded,
              traitCollection.preferredContentSizeCategory != previousTraitCollection?.preferredContentSizeCategory
        else { return }
        applyWhatsRunningStyle(to: whatsRunningButton, category: traitCollection.preferredContentSizeCategory)
        view.setNeedsLayout()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        model?.setVisible(true)
        reconcileTasks()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        model?.setVisible(false)
        reconcileTasks()
    }

    func setSceneState(_ state: UIScene.ActivationState) {
        model?.setAppActive(state == .foregroundActive)
        reconcileTasks()
    }

    private func observeModel() {
        withObservationTracking {
            refresh()
            reconcileTasks()
        } onChange: { [weak self] in
            Task { @MainActor in self?.observeModel() }
        }
    }

    private func reconcileTasks() {
        if let model, model.shouldPoll {
            if polling == nil { polling = Task { await model.makePollingLoop()() } }
        } else {
            polling?.cancel()
            polling = nil
        }

        let cadence: Duration? = if let model, model.isVisible, model.isAppActive, let graph = model.graph {
            graph.state.isLive ? .seconds(1) : .seconds(3_600)
        } else { nil }
        guard interval != cadence else { return }
        interval = cadence
        ticker?.cancel()
        ticker = cadence.map { cadence in
            Task { [weak self, sleep] in
                while !Task.isCancelled {
                    do { try await sleep(cadence) } catch { return }
                    guard !Task.isCancelled else { return }
                    self?.refresh()
                }
            }
        }
    }

    func refresh() {
        guard isViewLoaded else { return }
        let next: Surface
        if let model {
            if let graph = model.graph, let drawing = model.drawing {
                let now = clock()
                let (ownerName, ownerID) = (route.ownerName, route.ownerID)
                let receivedAt = model.receivedAt
                func step(_ id: String) -> WorkGraphPresentation.Step? {
                    drawing.stepByID[id].map {
                        WorkGraphPresentation.step($0, now: now, ownerName: ownerName, ownerID: ownerID,
                                                   receivedAt: receivedAt[id])
                    }
                }
                if version != graph.version {
                    version = graph.version
                    snapshotsApplied += 1
                    let margin = Self.margin
                    let openStep = self.openStep
                    canvas.install(drawing, margin: margin, tint: route.tint, step: step,
                                   open: { id in drawing.stepByID[id].flatMap(openStep) })
                    scroll.openCentredOn = margin + WorkGraphCanvas.topCentre(of: drawing.layout)
                    let size = CGSize(width: drawing.size.width + margin * 2, height: drawing.size.height + margin * 2)
                    if scroll.chartSize != size { scroll.chartSize = size }
                    if !didChooseOpeningTarget {
                        didChooseOpeningTarget = true
                        scroll.openingTargetFrame = WorkGraphOpening.topmostRunningStep(in: drawing.layout, nodes: graph.nodes)
                            .flatMap { WorkGraphOpening.cardFrame(id: $0, in: drawing, margin: margin) }
                    }
                    runningCardFrames = WorkGraphOpening.runningCardFrames(in: drawing, margin: margin)
                    updateWhatsRunningButton()
                    scroll.setNeedsLayout()
                } else {
                    canvas.updateSteps(step)
                }
                let summary = WorkGraphPresentation.summary(graph, now: now)
                let truncation = WorkGraphPresentation.truncationNotice(graph)
                let freshness = WorkGraphPresentation.readNotice(hasGraph: true, lastPollFailed: model.lastPollFailed,
                    refusal: model.refusal, computerName: computerName)
                if self.summary.text != summary || self.truncation.text != truncation || self.freshness.text != freshness {
                    headersConfigured += 1
                    self.summary.text = summary
                    self.summary.textColor = graph.state.isLive ? route.tint.accentColor : AgentPagePalette.UIColors.ink
                    self.truncation.text = truncation
                    self.freshness.text = freshness
                    self.truncation.isHidden = truncation == nil
                    self.freshness.isHidden = freshness == nil
                    view.setNeedsLayout()
                }
                next = .chart
            } else if model.phase == .unavailable {
                next = .notice(symbol: "point.3.connected.trianglepath.dotted",
                    text: String(localized: .WorkGraph.runNotOffered(computer: computerName)))
            } else if let text = WorkGraphPresentation.readNotice(hasGraph: false, lastPollFailed: model.lastPollFailed,
                    refusal: model.refusal, computerName: computerName) {
                next = .notice(symbol: "exclamationmark.triangle", text: text)
            } else {
                next = .loading
            }
        } else {
            next = .missing
        }
        guard surface != next else { return }
        surface = next
        headersConfigured += 1
        scroll.isHidden = next != .chart
        summary.isHidden = next != .chart
        if next != .chart { truncation.isHidden = true; freshness.isHidden = true }
        symbol.isHidden = true
        notice.isHidden = next == .chart
        if next == .loading { progress.startAnimating() } else { progress.stopAnimating() }
        notice.font = Self.meta
        notice.textColor = AgentPagePalette.UIColors.inkSoft
        switch next {
        case .chart:
            view.accessibilityElements = [summary, truncation, freshness, scroll]
        case .missing:
            view.accessibilityElements = [notice]
            notice.text = String(localized: .WorkGraph.runNotHere)
        case .loading:
            view.accessibilityElements = [noticeMark, notice]
            noticeMark.accessibilityLabel = nil
            noticeMark.accessibilityTraits = .updatesFrequently
            notice.text = String(localized: .WorkGraph.runReading)
        case let .notice(name, text):
            symbol.isHidden = false
            symbol.image = UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: 26))
            view.accessibilityElements = [noticeMark, notice]
            noticeMark.accessibilityLabel = name == "exclamationmark.triangle" ? String(localized: .WorkGraph.contextWarning) : name
            noticeMark.accessibilityTraits = .image
            notice.font = PaperText.font(16, weight: .semibold, design: .rounded)
            notice.textColor = AgentPagePalette.UIColors.ink
            notice.text = text
        }
        updateWhatsRunningButton()
        view.setNeedsLayout()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let safe = view.safeAreaLayoutGuide.layoutFrame
        if surface == .chart {
            var y = safe.minY + 12
            let width = min(340, safe.width - Self.margin * 2)
            for label in [summary, truncation, freshness] where !label.isHidden {
                label.frame = labelFrame(label, x: safe.minX + Self.margin, y: y, width: width)
                y = label.frame.maxY + 6
            }
            y += 6
            scroll.setFrameKeepingBounce(CGRect(x: safe.minX, y: y, width: safe.width, height: max(0, safe.maxY - y)))
            // Above the home bar, at the trailing edge, away from the summary.
            let maxButtonWidth = max(0, safe.width - Self.margin * 2)
            let fitting = whatsRunningButton.sizeThatFits(CGSize(width: maxButtonWidth, height: .greatestFiniteMagnitude))
            let buttonWidth = min(maxButtonWidth, fitting.width.rounded(.up))
            let buttonHeight = whatsRunningButton.sizeThatFits(
                CGSize(width: buttonWidth, height: .greatestFiniteMagnitude)).height.rounded(.up)
            whatsRunningButton.frame = CGRect(x: safe.maxX - Self.margin - buttonWidth,
                                              y: safe.maxY - 16 - buttonHeight,
                                              width: buttonWidth, height: buttonHeight)
        } else {
            let inset: CGFloat = symbol.isHidden ? 24 : 32
            let frame = labelFrame(notice, x: 0, y: 0, width: safe.width - inset * 2)
            let accessory = progress.isAnimating ? CGSize(width: 20, height: 20) : symbol.isHidden ? .zero : (symbol.image?.size ?? .zero)
            let gap: CGFloat = progress.isAnimating ? 10 : symbol.isHidden ? 0 : 8
            let top = safe.midY - (frame.height + accessory.height + gap) / 2
            let iconFrame = CGRect(x: safe.midX - accessory.width / 2, y: top, width: accessory.width, height: accessory.height)
            if progress.isAnimating {
                progress.frame = iconFrame
                noticeMark.accessibilityFrameInContainerSpace = iconFrame
                noticeMark.accessibilityValue = progress.accessibilityValue
            } else {
                symbol.frame = iconFrame
                noticeMark.accessibilityValue = nil
                // The drawing rectangle includes transparent padding around
                // the 26-point symbol; focus the visible mark rather than that padding.
                let inkHeight: CGFloat = noticeMark.accessibilityLabel == String(localized: .WorkGraph.contextWarning) ? 24 : 22
                noticeMark.accessibilityFrameInContainerSpace = CGRect(x: iconFrame.midX - 13.5,
                    y: iconFrame.midY - inkHeight / 2 - 0.5, width: 27, height: inkHeight)
            }
            notice.frame = CGRect(x: safe.midX - frame.width / 2, y: top + accessory.height + gap,
                                  width: frame.width, height: frame.height)
        }
    }

    private func labelFrame(_ label: UILabel, x: CGFloat, y: CGFloat, width: CGFloat) -> CGRect {
        let size = PaperText.size(label.text ?? "", font: label.font, width: width)
        return CGRect(x: x, y: y, width: PaperText.drawingWidth(size.width, scale: traitCollection.displayScale), height: size.height)
    }

    /// A Liquid Glass capsule like the floating controls on transcripts and
    /// shells, sized to its words at every text size.
    private func makeWhatsRunningButton() -> UIButton {
        var configuration = UIButton.Configuration.glass()
        configuration.cornerStyle = .capsule
        configuration.title = String(localized: .WorkGraph.runFindRunning)
        configuration.titleAlignment = .center
        configuration.titleLineBreakMode = .byWordWrapping
        configuration.imagePadding = 6
        configuration.contentInsets = .init(top: 10, leading: 16, bottom: 10, trailing: 16)
        configuration.baseForegroundColor = AgentPagePalette.UIColors.ink
        let button = UIButton(configuration: configuration)
        button.accessibilityLabel = String(localized: .WorkGraph.runFindRunning)
        button.accessibilityIdentifier = "work-graph-whats-running"
        button.titleLabel?.numberOfLines = 0
        button.titleLabel?.lineBreakMode = .byWordWrapping
        button.isHidden = true
        button.isUserInteractionEnabled = false
        button.addAction(UIAction { [weak self] _ in self?.whatsRunningTapped() }, for: .touchUpInside)
        return button
    }

    private func applyWhatsRunningStyle(to button: UIButton, category: UIContentSizeCategory) {
        let font = PaperText.font(.subheadline, category: category, weight: .semibold, design: .rounded)
        var configuration = button.configuration ?? .glass()
        configuration.title = String(localized: .WorkGraph.runFindRunning)
        configuration.titleAlignment = .center
        configuration.titleLineBreakMode = .byWordWrapping
        configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var attributes = attributes
            attributes.font = font
            return attributes
        }
        configuration.image = UIImage(systemName: "arrow.down", withConfiguration: UIImage.SymbolConfiguration(font: font))
        button.configuration = configuration
        button.titleLabel?.numberOfLines = 0
        button.titleLabel?.lineBreakMode = .byWordWrapping
        button.accessibilityLabel = String(localized: .WorkGraph.runFindRunning)
    }

    private func updateWhatsRunningButton() {
        guard isViewLoaded else { return }
        let shows = surface == .chart && !scroll.isHidden
            && scroll.bounds.width > 0 && scroll.bounds.height > 0
            && WorkGraphOpening.showsWhatsRunning(runningFrames: runningCardFrames, visibleRect: visibleChartRect)
        if whatsRunningButton.isHidden == shows {
            whatsRunningButton.isHidden = !shows
            whatsRunningButton.isUserInteractionEnabled = shows
            if shows { view.bringSubviewToFront(whatsRunningButton) }
            view.setNeedsLayout()
        }
        if surface == .chart {
            view.accessibilityElements = shows
                ? [summary, truncation, freshness, whatsRunningButton, scroll]
                : [summary, truncation, freshness, scroll]
        }
    }

    private func whatsRunningTapped() {
        guard surface == .chart, let model, let graph = model.graph, let drawing = model.drawing else { return }
        view.layoutIfNeeded()
        scroll.layoutIfNeeded()
        guard let id = WorkGraphOpening.topmostRunningStep(in: drawing.layout, nodes: graph.nodes),
              let target = WorkGraphOpening.cardFrame(id: id, in: drawing, margin: Self.margin) else { return }
        let offset = WorkGraphOpening.contentOffset(
            for: target, viewportSize: scroll.bounds.size, zoom: scroll.zoomScale,
            contentSize: scroll.contentSize, insets: scroll.contentInset, baseOffset: scroll.contentOffset)
        let animated = !reduceMotion() && offset != scroll.contentOffset
        pendingFocusStepID = id
        scroll.setContentOffset(offset, animated: animated)
        if !animated { completePendingFocus() }
    }

    private func completePendingFocus() {
        guard let id = pendingFocusStepID else { return }
        pendingFocusStepID = nil
        scroll.layoutIfNeeded()
        let viewport = canvas.convert(scroll.bounds, from: scroll)
        canvas.updateViewport(viewport)
        visibleChartRect = viewport
        updateWhatsRunningButton()
        focusElement(canvas.cardView(for: id) ?? scroll)
    }
}
