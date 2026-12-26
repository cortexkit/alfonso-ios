import UIKit

@MainActor
final class ToolElapsedView: ToolMeasuredView {
    let label = UILabel()
    private let start: Double?
    private let end: Double?
    private let nowMs: () -> Double
    private var ticker: Task<Void, Never>?

    init(box: CGSize, start: Double?, end: Double?, nowMs: @escaping () -> Double) {
        self.start = start
        self.end = end
        self.nowMs = nowMs
        super.init(box: box)
        label.font = .monospacedDigitSystemFont(ofSize: RichTextTypography.tool.bodyPointSize, weight: .regular)
        label.textColor = RichPalette.inkSoft
        label.lineBreakMode = .byTruncatingTail
        addSubview(label)
        tick()
    }

    deinit { ticker?.cancel() }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        ticker?.cancel()
        ticker = nil
        tick()
        guard window != nil, start != nil, end == nil else { return }
        ticker = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                self?.tick()
            }
        }
    }

    private func tick() { label.text = Self.text(start: start, end: end, nowMs: nowMs()) }

    static func text(start: Double?, end: Double?, nowMs: Double) -> String {
        guard let start, start.isFinite, (end ?? nowMs).isFinite else { return "—" }
        let seconds = max(((end ?? nowMs) - start) / 1_000, 0).rounded(.down)
        guard seconds < Double(Int.max) else { return "—" }
        let total = Int(seconds)
        if total >= 3_600 {
            return "\(total / 3_600):" + String(format: "%02d:%02d", (total / 60) % 60, total % 60)
        }
        return "\(total / 60):" + String(format: "%02d", total % 60)
    }

    override func layoutSubviews() { super.layoutSubviews(); label.frame = bounds }
}

@MainActor
final class ToolIdentityView: ToolMeasuredView {
    let label = UILabel()
    let creature = UIImageView()
    private var modelID: String?
    private var modelNames: ModelNamesStore?

    /// `name` is for a Fonso that this phone doesn't know.
    init(box: CGSize, agentID: String, name: String? = nil, directory: AgentCreatureDirectory) {
        super.init(box: box)
        let entry = directory.entry(agentID: agentID)
        configure(text: entry?.name ?? name ?? agentID)
        creature.image = entry?.creature
        AgentCreatureImages.follow(creature, agentID: agentID, in: directory) { view, image in
            if view.image !== image { view.image = image }
        }
        creature.contentMode = .scaleAspectFit
        addSubview(creature)
    }

    /// A model's name. The row was measured before this view was built and its
    /// height is never asked for again, so the label keeps the measured box and
    /// truncates: a longer catalog name must not change the row's height.
    init(box: CGSize, modelID: String, names: ModelNamesStore?) {
        self.modelID = modelID
        self.modelNames = names
        super.init(box: box)
        configure(text: ModelNamesStore.label(for: modelID, store: names))
        followAnswer()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil, let modelID else { return }
        followAnswer()
        modelNames?.noteAppeared(modelID)
    }

    /// Draws the catalog's name once it arrives, in the box already measured.
    private func followAnswer() {
        guard let names = modelNames, let modelID else { return }
        withObservationTracking {
            _ = names.answer(for: modelID)
            showModelName()
        } onChange: { [weak self] in
            Task { @MainActor in self?.followAnswer() }
        }
    }

    private func showModelName() {
        guard let modelID, let modelNames else { return }
        let text = ModelNamesStore.label(for: modelID, store: modelNames)
        guard text != label.text else { return }
        label.text = text
        accessibilityLabel = text
    }

    private func configure(text: String) {
        label.text = text
        label.font = RichTextStyleTable.font(for: .body, typography: .tool)
        label.textColor = RichPalette.inkSoft
        label.lineBreakMode = .byTruncatingTail
        addSubview(label)
        isAccessibilityElement = true
        accessibilityLabel = text
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let side = creature.image == nil ? 0 : min(bounds.height, bounds.width)
        creature.frame = CGRect(x: 0, y: 0, width: side, height: side)
        let textX = side == 0 ? 0 : side + RichLayout.gapS
        label.frame = CGRect(x: textX, y: 0, width: max(bounds.width - textX, 0), height: bounds.height)
    }
}

@MainActor
final class ToolOpenItemView: ToolMeasuredView {
    let label = UILabel()
    private let id: String
    private var context: ToolComponentContext
    private(set) var button: UIButton?
    var shellTaskID: String? { ToolComponentContext.shellTaskID(id) }

    init(box: CGSize, id: String, label text: String, context: ToolComponentContext) {
        self.id = id
        self.context = context
        super.init(box: box)
        label.text = text
        label.numberOfLines = 0
        label.font = RichTextStyleTable.font(for: .body, typography: .tool)
        label.textColor = RichPalette.inkSoft
        label.lineBreakMode = .byTruncatingTail
        addSubview(label)
        refreshAction()
    }

    /// Recheck before drawing; a target that cannot open has no fallback label.
    func refreshAction() {
        button?.removeFromSuperview()
        button = nil
        guard context.itemAction(id: id, source: self) != nil else {
            label.isHidden = true
            return
        }
        label.isHidden = false
        let spec = RichTextSpec(text: label.text ?? "", style: .body, tone: RichTone.info.ink, typography: .tool)
        label.attributedText = NSAttributedString(string: spec.text, attributes: RichTextStyleTable.attributes(for: spec))
        label.isAccessibilityElement = false
        let control = UIButton(type: .system)
        control.accessibilityLabel = label.text
        control.contentHorizontalAlignment = .leading
        control.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.context.itemAction(id: self.id, source: self)?()
        }, for: .touchUpInside)
        addSubview(control)
        button = control
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        label.frame = bounds
        button?.frame = bounds
    }
}
