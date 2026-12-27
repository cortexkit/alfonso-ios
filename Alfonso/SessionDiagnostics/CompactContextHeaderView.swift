import UIKit

/// The context card's head in a compact form, for the creature panel: the
/// total against the usable window with its percentage, the line of notes,
/// and the coloured bar, with no legend.
///
/// Plain UIKit, because the panel lives in the message bar, whose height is
/// set in UIKit and which hosts no SwiftUI. Everything it says and every
/// segment it draws comes from `ContextHeaderSummary`, which the Details
/// card (`SessionContextCard`) draws too; this view only lays them out.
final class CompactContextHeaderView: UIView {
    let totalLabel = UILabel()
    let trailingLabel = UILabel()
    let percentLabel = UILabel()
    let notesLabel = UILabel()
    let bar = ContextBarView()
    private let stack = UIStackView()

    /// The summary drawn now, or nil while a quiet line stands in for it.
    private(set) var summary: ContextHeaderSummary?

    /// What a tap on the section does; nil leaves it a plain picture. While
    /// set, VoiceOver reads the section as one button.
    var onTap: (() -> Void)? {
        didSet {
            tap.isEnabled = onTap != nil
            isAccessibilityElement = onTap != nil
            accessibilityTraits = onTap == nil ? [] : .button
            accessibilityHint = onTap == nil ? nil : String(localized: .SessionDiagnostics.contextOpensDetails)
        }
    }
    private lazy var tap = UITapGestureRecognizer(target: self, action: #selector(tapped))

    override init(frame: CGRect) {
        super.init(frame: frame)
        accessibilityIdentifier = "creature-panel-context"
        totalLabel.font = UIFont.rounded(size: 20, weight: .semibold)
        totalLabel.textColor = AgentPagePalette.UIColors.ink
        trailingLabel.font = UIFont.rounded(size: 13, weight: .medium)
        trailingLabel.textColor = AgentPagePalette.UIColors.inkSoft
        trailingLabel.lineBreakMode = .byTruncatingTail
        trailingLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        percentLabel.font = .systemFont(ofSize: 12, weight: .medium)
        percentLabel.textColor = AgentPagePalette.UIColors.inkSoft
        percentLabel.setContentHuggingPriority(.required, for: .horizontal)
        percentLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        notesLabel.font = .systemFont(ofSize: 11)
        notesLabel.textColor = AgentPagePalette.UIColors.inkFaint
        notesLabel.numberOfLines = 2

        let spacer = UIView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let totalRow = UIStackView(arrangedSubviews: [totalLabel, trailingLabel, spacer, percentLabel])
        totalRow.axis = .horizontal
        totalRow.alignment = .firstBaseline
        totalRow.spacing = 5

        stack.axis = .vertical
        stack.alignment = .fill
        stack.spacing = 6
        stack.addArrangedSubview(totalRow)
        stack.addArrangedSubview(notesLabel)
        stack.addArrangedSubview(bar)
        stack.setCustomSpacing(8, after: notesLabel)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            bar.heightAnchor.constraint(equalToConstant: 8),
        ])
        tap.isEnabled = false
        addGestureRecognizer(tap)
    }

    @objc private func tapped() { onTap?() }

    override func accessibilityActivate() -> Bool {
        guard let onTap else { return false }
        onTap()
        return true
    }

    /// The section's words as one line, read when it is a button: the total
    /// and what it is out of as one phrase, then the share and the notes.
    override var accessibilityLabel: String? {
        get {
            func shown(_ labels: [UILabel], _ separator: String) -> String {
                labels.filter { !$0.isHidden }.compactMap(\.text).filter { !$0.isEmpty }.joined(separator: separator)
            }
            let total = shown([totalLabel, trailingLabel], " ")
            return [total, shown([percentLabel, notesLabel], ", ")].filter { !$0.isEmpty }.joined(separator: ", ")
        }
        set {}
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    /// Draws `breakdown`: its summary when Magic Context measured it, and
    /// otherwise the card's own quiet line in place of the numbers.
    func configure(_ breakdown: SessionContextReads.Breakdown) {
        if case let .managed(row) = breakdown {
            let summary = ContextHeaderSummary(row)
            self.summary = summary
            totalLabel.text = summary.total
            trailingLabel.text = summary.trailing
            percentLabel.text = summary.percent
            percentLabel.isHidden = summary.percent == nil
            notesLabel.text = summary.notes
            notesLabel.isHidden = summary.notes.isEmpty
            bar.segments = summary.segments
            bar.isHidden = false
            totalLabel.isHidden = false
            trailingLabel.isHidden = false
        } else {
            summary = nil
            totalLabel.isHidden = true
            trailingLabel.isHidden = true
            percentLabel.isHidden = true
            notesLabel.text = ContextHeaderSummary.quietLine(breakdown)
            notesLabel.isHidden = false
            bar.isHidden = true
        }
    }
}

/// The context's coloured bar: one stretch per segment from the leading
/// edge, each its share of the width, on a faint track.
final class ContextBarView: UIView {
    /// The gap between neighbouring stretches, the same as the Details
    /// card's.
    static let gap: CGFloat = 1.5

    var segments: [ContextHeaderSummary.Segment] = [] {
        didSet { rebuild() }
    }

    private var stretches: [UIView] = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = true
        backgroundColor = ContextTone.track.uiColor
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    private func rebuild() {
        stretches.forEach { $0.removeFromSuperview() }
        stretches = segments.map { segment in
            let view = UIView()
            view.backgroundColor = segment.tone.uiColor
            addSubview(view)
            return view
        }
        setNeedsLayout()
    }

    /// Each stretch's frame, laid out the way the Details card's bar
    /// lays its rectangles: its share of the width less the gap, then the gap.
    static func frames(for segments: [ContextHeaderSummary.Segment], in bounds: CGRect) -> [CGRect] {
        var x = bounds.minX
        return segments.map { segment in
            let width = max(0, CGFloat(segment.fraction) * bounds.width - gap)
            defer { x += width + gap }
            return CGRect(x: x, y: bounds.minY, width: width, height: bounds.height)
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = bounds.height / 2
        for (view, frame) in zip(stretches, Self.frames(for: segments, in: bounds)) {
            view.frame = frame
        }
    }
}

extension UIFont {
    /// The system font in its rounded design, as SwiftUI's
    /// `.system(size:weight:design: .rounded)` draws it.
    static func rounded(size: CGFloat, weight: UIFont.Weight) -> UIFont {
        let base = UIFont.systemFont(ofSize: size, weight: weight)
        guard let descriptor = base.fontDescriptor.withDesign(.rounded) else { return base }
        return UIFont(descriptor: descriptor, size: size)
    }
}
