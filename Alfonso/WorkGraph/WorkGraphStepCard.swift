import UIKit

/// A card is a control only when its run step can open a transcript.
final class WorkGraphStepCard: UIControl {
    private let title = UILabel()
    private let subtitle = UILabel()
    private let footer = UILabel()
    private let mark = WorkGraphStateMark()
    private let transcript = UIImageView(image: UIImage(systemName: "text.bubble",
        withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold)))
    private let tint: CreatureTint
    private var step: WorkGraphPresentation.Step?
    private(set) var open: (() -> Void)?
    /// The creature of the Fonso the state names. This card's text keeps its size at every text size, so it does too.
    private var creature: UIImage?

    init(step: WorkGraphPresentation.Step, tint: CreatureTint, open: (() -> Void)?, creature: UIImage? = nil) {
        self.tint = tint
        super.init(frame: CGRect(x: 0, y: 0, width: WorkGraphCanvas.cardWidth, height: WorkGraphCanvas.cardHeight))
        backgroundColor = AgentPagePalette.UIColors.card
        layer.cornerRadius = 12
        layer.cornerCurve = .continuous
        title.font = PaperText.font(13, weight: .semibold, design: .rounded)
        title.numberOfLines = 2
        title.textColor = AgentPagePalette.UIColors.ink
        subtitle.font = PaperText.font(11, weight: .medium)
        subtitle.textColor = AgentPagePalette.UIColors.inkSoft
        footer.font = PaperText.font(11, weight: .medium, monoDigits: true)
        transcript.tintColor = tint.accentColor
        transcript.contentMode = .center
        for part in [title, subtitle, footer, mark, transcript] {
            part.isAccessibilityElement = false
            part.isUserInteractionEnabled = false
            addSubview(part)
        }
        addTarget(self, action: #selector(openTranscript), for: .touchUpInside)
        registerForTraitChanges(UITraitCollection.systemTraitsAffectingColorAppearance) { (view: Self, _) in view.setNeedsLayout() }
        configure(step, open: open, creature: creature)
    }

    required init?(coder: NSCoder) { nil }

    @discardableResult
    func configure(_ step: WorkGraphPresentation.Step, open: (() -> Void)?, creature: UIImage? = nil) -> Bool {
        let canOpen = open != nil
        let changed = step != self.step || canOpen != (self.open != nil) || creature !== self.creature
        self.open = open
        guard changed else { return false }
        self.step = step
        self.creature = creature
        title.text = step.title
        subtitle.text = step.subtitle
        subtitle.isHidden = step.subtitle == nil
        footer.textColor = switch step.state {
        case .running: tint.accentColor
        case .waitingForAnswer: AgentPagePalette.UIColors.amber
        case .failed: AgentPagePalette.UIColors.brick
        default: AgentPagePalette.UIColors.inkSoft
        }
        // The text goes in after its color: setting a label's color repaints the text it already has.
        InlineCreature.show(step.namedStatusLine, in: footer, side: InlineCreature.side) { _ in creature }
        mark.configure(step.state, accent: tint.accentColor)
        transcript.isHidden = !canOpen
        alpha = step.state == .stopped ? 0.6 : 1
        isUserInteractionEnabled = canOpen
        isAccessibilityElement = true
        accessibilityTraits = canOpen ? .button : .staticText
        accessibilityLabel = step.accessibilityLabel
        accessibilityValue = step.pausedReason ?? ""
        accessibilityHint = canOpen ? String(localized: .WorkGraph.runStepHint) : nil
        setNeedsLayout()
        return true
    }

    override func accessibilityActivate() -> Bool {
        guard let open else { return false }
        open()
        return true
    }

    @objc private func openTranscript() { open?() }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let step else { return }
        let border: UIColor = switch step.state {
        case .running: tint.accentColor.withAlphaComponent(0.7)
        case .failed: AgentPagePalette.UIColors.brick.withAlphaComponent(0.6)
        default: AgentPagePalette.UIColors.hairline
        }
        layer.borderColor = border.resolvedColor(with: traitCollection).cgColor
        layer.borderWidth = step.state == .running ? 1.5 : 1
        let markSize = mark.diameter
        let x = 10 + markSize + 6
        let width = bounds.width - x - 10 - (open == nil ? 0 : 19)
        let titleHeight = min(32, title.sizeThatFits(CGSize(width: width, height: 32)).height)
        title.frame = CGRect(x: x, y: 10, width: width, height: titleHeight)
        mark.frame = CGRect(x: 10, y: 21.5 - markSize, width: markSize, height: markSize)
        transcript.frame = CGRect(x: bounds.width - 23, y: 10, width: 13, height: 15)
        subtitle.frame = CGRect(x: 10, y: 14 + titleHeight, width: bounds.width - 20, height: 13.5)
        footer.frame = CGRect(x: 10, y: bounds.height - 23.5, width: bounds.width - 20, height: 13.5)
        if creature != nil, !step.stateNames.isEmpty, let font = footer.font {
            // The creature is taller than the line. The frame grows around it and the words stay where they were.
            let overflow = InlineCreature.overflow(font: font, side: InlineCreature.side)
            footer.frame.origin.y += (13.5 - font.lineHeight) / 2 - overflow.above
            footer.frame.size.height = font.lineHeight + overflow.above + overflow.below
        }
    }
}

private final class WorkGraphStateMark: UIView {
    private var state: WorkGraphPresentation.StepState = .pending
    private var accent = UIColor.clear
    var diameter: CGFloat { state == .waiting || state == .waitingForAnswer ? 7 : 9 }

    init() {
        super.init(frame: .zero)
        isOpaque = false
        registerForTraitChanges(UITraitCollection.systemTraitsAffectingColorAppearance) { (view: Self, _) in view.setNeedsDisplay() }
    }

    required init?(coder: NSCoder) { nil }

    func configure(_ state: WorkGraphPresentation.StepState, accent: UIColor) {
        self.state = state
        self.accent = accent
        setNeedsDisplay()
    }

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        typealias Ink = AgentPagePalette.UIColors
        func fill(_ color: UIColor, inset: CGFloat = 0) {
            context.setFillColor(color.resolvedColor(with: traitCollection).cgColor)
            context.fillEllipse(in: bounds.insetBy(dx: inset, dy: inset))
        }
        func ring(_ color: UIColor, _ width: CGFloat, dash: [CGFloat] = []) {
            context.setStrokeColor(color.resolvedColor(with: traitCollection).cgColor)
            context.setLineWidth(width)
            context.setLineDash(phase: 0, lengths: dash)
            context.strokeEllipse(in: bounds.insetBy(dx: width / 2, dy: width / 2))
        }
        func symbol(_ name: String, size: CGFloat, color: UIColor) {
            guard let image = UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: size, weight: .bold))?
                .withTintColor(color.resolvedColor(with: traitCollection), renderingMode: .alwaysOriginal) else { return }
            image.draw(at: CGPoint(x: (bounds.width - image.size.width) / 2, y: (bounds.height - image.size.height) / 2))
        }
        switch state {
        case .done: fill(accent)
        case .running: ring(accent, diameter * 0.16); fill(accent, inset: diameter * 0.3)
        case .waiting: fill(Ink.inkSoft)
        case .waitingForAnswer: fill(Ink.amber)
        case .paused: symbol("pause.fill", size: 9, color: Ink.inkSoft)
        case .delivered: fill(Ink.inkFaint.withAlphaComponent(0.55))
        case .pending: ring(Ink.inkFaint, diameter * 0.14)
        case .unknown: ring(Ink.inkFaint, 1, dash: [2, 2])
        case .failed: symbol("xmark.circle.fill", size: 10, color: Ink.brick)
        case .stopped: symbol("minus.circle", size: 10, color: Ink.inkFaint)
        }
    }
}
