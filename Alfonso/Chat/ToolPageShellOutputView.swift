import UIKit

@MainActor
final class ToolPageShellOutputView: UIStackView {
    private let heading = ToolPageShellOutputView.label()
    private let caption = ToolPageShellOutputView.label()
    private let facts = ToolPageShellOutputView.label()
    private let captionRow = UIStackView()
    private let waiting = ToolPageShellOutputView.label()
    private let log = UIStackView()
    private var lineLabels: [Int: UILabel] = [:]
    private var orderedIDs: [Int] = []
    private lazy var waitingCard = Card(content: waiting, dashed: true)
    private lazy var logCard = Card(content: log, dashed: false)
    private var fonts: Fonts?

    override init(frame: CGRect) {
        super.init(frame: frame)
        axis = .vertical
        spacing = 8
        heading.textColor = PaperPalette.inkSoft
        caption.textColor = PaperPalette.inkSoft
        caption.accessibilityTraits.insert(.header)
        caption.setContentHuggingPriority(.required, for: .horizontal)
        facts.textAlignment = .right
        captionRow.spacing = 4
        captionRow.addArrangedSubview(caption)
        captionRow.addArrangedSubview(facts)
        waiting.textColor = PaperPalette.inkSoft
        log.axis = .vertical
        log.spacing = 1
        for view in [heading, captionRow, waitingCard, logCard] as [UIView] { addArrangedSubview(view) }
        setCustomSpacing(14, after: heading)
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("not from a nib") }

    static func height(for output: ToolPageShellOutput, width: CGFloat, category: UIContentSizeCategory) -> CGFloat {
        let block = ToolPageShellOutputView(frame: .zero)
        block.apply(output, width: width, category: category)
        let size = block.systemLayoutSizeFitting(CGSize(width: width, height: 0),
                                                withHorizontalFittingPriority: .required,
                                                verticalFittingPriority: .fittingSizeLevel)
        return size.height
    }

    func apply(_ output: ToolPageShellOutput, width: CGFloat, category: UIContentSizeCategory) {
        if fonts?.category != category { fonts = Fonts(category) }
        guard let fonts else { return }
        heading.font = fonts.body
        heading.text = output.heading
        heading.isHidden = output.heading == nil
        caption.attributedText = NSAttributedString(string: output.caption, attributes: [
            .font: fonts.section, .kern: 1.1,
        ])
        let factText = NSMutableAttributedString(string: "")
        let meta: [NSAttributedString.Key: Any] = [.font: fonts.meta, .foregroundColor: PaperPalette.inkSoft]
        if let count = output.count { factText.append(NSAttributedString(string: count, attributes: meta)) }
        if let status = output.status {
            if factText.length > 0 { factText.append(NSAttributedString(string: " · ", attributes: meta)) }
            factText.append(NSAttributedString(string: status, attributes: [
                .font: fonts.meta, .foregroundColor: output.statusWarns ? PaperPalette.warning : PaperPalette.inkSoft,
            ]))
        }
        facts.attributedText = factText
        facts.isHidden = factText.length == 0
        let wraps = !facts.isHidden && caption.intrinsicContentSize.width + facts.intrinsicContentSize.width + 12 > width
        captionRow.axis = wraps ? .vertical : .horizontal
        captionRow.alignment = wraps ? .fill : .firstBaseline
        waiting.font = fonts.body
        waiting.text = output.emptyText
        waitingCard.isHidden = waiting.text == nil
        logCard.isHidden = output.lines.isEmpty
        applyLines(output.lines, font: fonts.mono)
    }

    private func applyLines(_ lines: [ShellOutputLine], font: UIFont) {
        orderedIDs = lines.map(\.id)
        let ids = Set(orderedIDs)
        for id in lineLabels.keys.filter({ !ids.contains($0) }) {
            lineLabels.removeValue(forKey: id)?.removeFromSuperview()
        }
        for line in lines {
            let label: UILabel
            if let existing = lineLabels[line.id] {
                label = existing
            } else {
                label = Self.label()
                label.lineBreakMode = .byWordWrapping
                lineLabels[line.id] = label
                log.addArrangedSubview(label)
            }
            let text = line.withheld ? String(localized: .Chat.textWithheld) : line.text
            let display = text.isEmpty ? " " : text
            if label.text != display { label.text = display }
            if label.font != font { label.font = font }
            label.textColor = line.withheld ? PaperPalette.inkSoft : PaperPalette.ink
            label.isAccessibilityElement = !text.isEmpty
        }
    }

    func visibleLine(in scroll: UIScrollView) -> (id: Int, y: CGFloat)? {
        for id in orderedIDs {
            guard let label = lineLabels[id] else { continue }
            let frame = label.convert(label.bounds, to: scroll)
            if frame.intersects(scroll.bounds) { return (id, frame.minY - scroll.bounds.minY) }
        }
        return nil
    }

    func lineY(_ id: Int, in scroll: UIScrollView) -> CGFloat? {
        lineLabels[id].map { $0.convert(.zero, to: scroll).y }
    }

    private static func label() -> UILabel {
        let label = UILabel()
        label.numberOfLines = 0
        return label
    }

    private struct Fonts {
        let category: UIContentSizeCategory
        let body: UIFont
        let meta: UIFont
        let section: UIFont
        let mono: UIFont

        init(_ category: UIContentSizeCategory) {
            self.category = category
            let traits = UITraitCollection(preferredContentSizeCategory: category)
            body = UIFontMetrics(forTextStyle: .subheadline).scaledFont(for: .systemFont(ofSize: 15), compatibleWith: traits)
            let caption = UIFontMetrics(forTextStyle: .caption1)
            meta = caption.scaledFont(for: PaperText.font(12, weight: .medium, design: .rounded, monoDigits: true), compatibleWith: traits)
            section = caption.scaledFont(for: PaperText.font(12, weight: .bold, design: .rounded), compatibleWith: traits)
            mono = caption.scaledFont(for: PaperText.font(12.5, design: .monospaced), compatibleWith: traits)
        }
    }

    private final class Card: UIView {
        private let outline = CAShapeLayer()

        init(content: UIView, dashed: Bool) {
            super.init(frame: .zero)
            layer.cornerRadius = 22
            layer.cornerCurve = .continuous
            clipsToBounds = true
            backgroundColor = dashed ? .clear : PaperPalette.card
            if dashed {
                updateStroke()
                outline.fillColor = UIColor.clear.cgColor
                outline.lineDashPattern = [4, 4]
                layer.addSublayer(outline)
                registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitAccessibilityContrast.self]) { (card: Card, _) in
                    card.updateStroke()
                }
            }
            addSubview(content)
            content.translatesAutoresizingMaskIntoConstraints = false
            let inset = ShellOutputLayout.inset
            let bottom = content.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -inset)
            // A hidden arranged subview has a required zero height.
            bottom.priority = .defaultHigh
            NSLayoutConstraint.activate([
                content.topAnchor.constraint(equalTo: topAnchor, constant: inset),
                content.leadingAnchor.constraint(equalTo: leadingAnchor, constant: inset),
                content.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -inset),
                bottom,
            ])
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if outline.superlayer != nil { updateStroke() }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            guard outline.superlayer != nil, bounds.height > 2 else { return }
            outline.frame = bounds
            outline.path = UIBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), cornerRadius: 21).cgPath
        }

        private func updateStroke() {
            outline.strokeColor = PaperPalette.inkFaint.resolvedColor(with: traitCollection).cgColor
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("not from a nib") }
    }
}
