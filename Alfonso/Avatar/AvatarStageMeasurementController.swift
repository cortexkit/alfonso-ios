import AvatarStage
import UIKit

final class AvatarStageMeasurementController: UIViewController {
    private let heldAgentIDs: @MainActor () -> [String]
    private let close: @MainActor () -> Void
    private let statsSession: AvatarStageStatsSession
    private let presentStatsShare: (@MainActor (String) -> Void)?
    private let stage: AvatarStageView
    private let modeControl = UISegmentedControl(items: AvatarStageCast.Choice.allCases.map(\.title))
    private let footnote = PaperText.label(String(localized: .Avatar.stageNote),
                                           color: PaperPalette.inkSoft)
    private let stats = PaperText.label("", color: PaperPalette.inkSoft)
    private lazy var shareStatsButton = PaperButton(String(localized: .Avatar.stageShare), style: .init(compact: true)) { [weak self] in
        self?.shareStats()
    }
    private lazy var reactions = AvatarReactionFlow(Reaction.allCases.map { reaction in
        PaperButton(reaction.title, style: .init(compact: true)) { [weak stage] in
            stage?.play(reaction)
        }
    })
    private var maxStageWidth: NSLayoutConstraint?
    private var choice: AvatarStageCast.Choice = .stage
    private var cast: AvatarStageCast?

    init(heldAgentIDs: @escaping @MainActor () -> [String], close: @escaping @MainActor () -> Void,
         statsSession: AvatarStageStatsSession = .init(), presentStatsShare: (@MainActor (String) -> Void)? = nil) {
        self.heldAgentIDs = heldAgentIDs
        self.close = close
        self.statsSession = statsSession
        self.presentStatsShare = presentStatsShare
        stage = AvatarStageView(statsSession: statsSession)
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = PaperPalette.paper
        let topBar = PaperPageTopBar(title: String(localized: .Avatar.stageTitle)) { [weak self] in self?.close() }
        let scroll = UIScrollView()
        let stageBox = UIView()
        let column = UIStackView(arrangedSubviews: [modeControl, footnote, stageBox, stats, shareStatsButton, reactions])
        column.axis = .vertical
        column.spacing = UIStackView.spacingUseSystem
        for (child, parent) in [(topBar as UIView, view!), (scroll, view!), (column, scroll), (stage, stageBox)] {
            child.translatesAutoresizingMaskIntoConstraints = false
            parent.addSubview(child)
        }

        let margins = view.layoutMarginsGuide
        let safe = view.safeAreaLayoutGuide
        let preferredWidth = stage.widthAnchor.constraint(equalTo: stageBox.widthAnchor)
        preferredWidth.priority = .defaultHigh
        let maxWidth = stage.widthAnchor.constraint(lessThanOrEqualToConstant: stageWidthLimit)
        maxStageWidth = maxWidth
        NSLayoutConstraint.activate([
            topBar.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
            topBar.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
            topBar.topAnchor.constraint(equalTo: safe.topAnchor),
            scroll.topAnchor.constraint(equalTo: topBar.bottomAnchor),
            scroll.bottomAnchor.constraint(equalTo: safe.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: margins.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: margins.trailingAnchor),
            column.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            column.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            column.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            column.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            column.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor),
            stage.centerXAnchor.constraint(equalTo: stageBox.centerXAnchor),
            stage.topAnchor.constraint(equalTo: stageBox.topAnchor),
            stage.bottomAnchor.constraint(equalTo: stageBox.bottomAnchor),
            stage.widthAnchor.constraint(lessThanOrEqualTo: stageBox.widthAnchor),
            stage.heightAnchor.constraint(equalTo: stage.widthAnchor),
            preferredWidth, maxWidth,
        ])

        modeControl.selectedSegmentIndex = 0
        modeControl.selectedSegmentTintColor = PaperPalette.card
        modeControl.backgroundColor = PaperPalette.bubble
        modeControl.addAction(UIAction { [weak self] _ in self?.changeMode() }, for: .valueChanged)
        stats.accessibilityIdentifier = "avatar-stage-stats"
        shareStatsButton.accessibilityIdentifier = "avatar-stage-share-stats"
        stage.onUpdate = { [weak self] in self?.refresh() }
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self, UITraitDisplayScale.self]) { (owner: Self, _) in
            owner.updateStyles()
        }
        updateStyles()
        refresh()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        refresh()
        stage.setPageVisible(true)
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        stage.setPageVisible(false)
    }

    private var stageWidthLimit: CGFloat { 1000 / max(1, traitCollection.displayScale) }

    private func updateStyles() {
        let category = traitCollection.preferredContentSizeCategory
        let font = PaperText.font(.footnote, category: category)
        footnote.font = font
        stats.font = PaperText.font(.footnote, category: category, design: .monospaced)
        modeControl.setTitleTextAttributes([.font: font, .foregroundColor: PaperPalette.inkSoft], for: .normal)
        modeControl.setTitleTextAttributes([.font: font, .foregroundColor: PaperPalette.ink], for: .selected)
        maxStageWidth?.constant = stageWidthLimit
    }

    private func changeMode() {
        guard let choice = AvatarStageCast.Choice(rawValue: modeControl.selectedSegmentIndex) else { return }
        self.choice = choice
        refresh()
    }

    private func refresh() {
        let cast = choice.cast(held: heldAgentIDs)
        self.cast = cast
        stage.show(cast)
        let onlyRobots = choice == .stage || choice == .plaza
        footnote.isHidden = !onlyRobots
        reactions.isHidden = cast.mode != .stage
        let reading = stage.reading
        for button in reactions.buttons {
            if case .running = stage.policy {
                button.isEnabled = !cast.seeds.isEmpty && reading?.available == true
            } else {
                button.isEnabled = false
            }
        }
        if reading?.available == false {
            stats.text = String(localized: .Avatar.stageFailed)
            return
        }
        let cap: String
        switch stage.policy {
        case .paused(let heat): cap = heat ? String(localized: .Avatar.stagePausedHeat) : String(localized: .Avatar.stagePaused)
        case .running(let rate, let limits):
            let fps = Int(rate)
            let reasons = limits.map {
                $0 == .lowPower ? String(localized: .Avatar.stageLimitLowPower) : String(localized: .Avatar.stageLimitHeat)
            }.joined(separator: ", ")
            cap = reasons.isEmpty
                ? String(localized: .Avatar.stageFps(count: fps)) : String(localized: .Avatar.stageFpsBecause(count: fps, reasons: reasons))
        }

        let skipped = reading?.skipped ?? 0
        let count = max(0, cast.seeds.count - skipped)
        let shown = cast.mode == .stage ? min(1, count) : count
        let creatures = onlyRobots
            ? String(localized: .Avatar.stageRobots(count: shown)) : String(localized: .Avatar.stageCreatures(count: shown))
        let castSummary = cast.seeds.isEmpty
            ? String(localized: .Avatar.stageNoFonsos) : String(localized: .Avatar.stageSkipped(creatures: creatures, count: skipped))
        let frame = reading?.stats
        let cpu = milliseconds(frame?.cpu)
        let gpu = milliseconds(frame?.gpu)
        let dropped = frame.map { String($0.framesDropped) } ?? "—"
        let memory = frame.map { String(format: "%.2f MB", Double($0.gpuMemoryBytes) / 1_000_000) } ?? "—"
        let text = String(localized: .Avatar.stageNumbers(
            cpu: cpu, gpu: gpu, dropped: dropped, memory: memory, limit: cap, creatures: castSummary))
        if stats.text != text { stats.text = text }
    }

    private func shareStats() {
        let bundle = Bundle.main
        let text = statsSession.shareText(
            deviceModel: Self.deviceModelIdentifier(), iOSVersion: UIDevice.current.systemVersion,
            appVersion: bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown",
            appBuild: bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown",
            cast: cast, runID: stage.runID)
        if let presentStatsShare {
            presentStatsShare(text)
            return
        }
        let sheet = UIActivityViewController(activityItems: [text], applicationActivities: nil)
        sheet.popoverPresentationController?.sourceView = shareStatsButton
        sheet.popoverPresentationController?.sourceRect = shareStatsButton.bounds
        present(sheet, animated: true)
    }

    private static func deviceModelIdentifier() -> String {
        #if targetEnvironment(simulator)
        if let model = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] { return model }
        #endif
        var info = utsname()
        guard uname(&info) == 0 else { return "unknown" }
        return withUnsafeBytes(of: &info.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }

    private func milliseconds(_ timing: StageTiming?) -> String {
        guard let timing, timing.count > 0 else { return "—" }
        return String(format: "%.2f ms", Double(timing.p50Us) / 1000)
    }
}

private extension Reaction {
    var title: String {
        switch self {
        case .hello: String(localized: .Avatar.stageReactHello)
        case .ask: String(localized: .Avatar.stageReactAsk)
        case .done: String(localized: .Avatar.stageReactDone)
        case .blocked: String(localized: .Avatar.stageReactBlocked)
        case .poke: String(localized: .Avatar.stageReactPoke)
        }
    }
}

private final class AvatarReactionFlow: UIView {
    let buttons: [PaperButton]
    private let spacing: CGFloat = 8
    private var lastWidth: CGFloat?

    init(_ buttons: [PaperButton]) {
        self.buttons = buttons
        super.init(frame: .zero)
        buttons.forEach(addSubview)
        accessibilityElements = buttons
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (owner: Self, _) in
            owner.invalidateIntrinsicContentSize()
            owner.setNeedsLayout()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    override var intrinsicContentSize: CGSize {
        let rows = rows(for: buttonSizes)
        let height = rows.reduce(0) { $0 + $1.height } + CGFloat(max(0, rows.count - 1)) * spacing
        return CGSize(width: UIView.noIntrinsicMetric, height: height)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if lastWidth != bounds.width {
            lastWidth = bounds.width
            invalidateIntrinsicContentSize()
        }
        let sizes = buttonSizes
        let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
        var y: CGFloat = 0
        for row in rows(for: sizes) {
            var x: CGFloat = 0
            for index in row.indices {
                let size = sizes[index]
                let leading = rtl ? bounds.width - x - size.width : x
                buttons[index].frame = CGRect(origin: CGPoint(x: leading, y: y), size: size)
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private var buttonSizes: [CGSize] {
        buttons.map { button in
            let size = button.intrinsicContentSize
            return CGSize(width: ceil(size.width), height: max(PaperPageTopBar.buttonSide, ceil(size.height)))
        }
    }

    private func rows(for sizes: [CGSize]) -> [FlowLayout.Row] {
        FlowLayout.rows(sizes: sizes, availableWidth: bounds.width > 0 ? bounds.width : .greatestFiniteMagnitude,
                        spacing: spacing)
    }
}
