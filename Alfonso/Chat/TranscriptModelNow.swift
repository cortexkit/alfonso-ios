import Observation
import UIKit

/// The quiet line in a chat from which on the Fonso works with another model. It's no message, and no part of the work around it.
final class TranscriptModelNowView: UIView {
    private static let font = UIFont.systemFont(ofSize: 12, weight: .medium)
    private static let lineHeight = ceil(font.lineHeight)
    /// The least of a rule beside the words, with the gap to them.
    private static let rule: CGFloat = 20
    private let model: String
    private let names: ModelNamesStore?
    private let words = UILabel()
    private let rules = [UIView(), UIView()]

    /// By the model's id, so that the catalog's name can take its place without moving the row.
    static func height(for model: String, width: CGFloat) -> CGFloat {
        let bounds = (String(localized: .Chat.modelNow(model: model)) as NSString).boundingRect(
            with: CGSize(width: width - 2 * rule, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: font], context: nil)
        return bounds.height > lineHeight ? 2 * lineHeight : lineHeight
    }

    /// The catalog's name, and until it's there this phone's own words for the id.
    private static func sentence(_ model: String, names: ModelNamesStore?) -> String {
        let parts = model.split(separator: "/", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return String(localized: .Chat.modelNow(model: model)) }
        return String(localized: .Chat.modelNow(model: HeadModelPresentation.modelName(
            provider: parts[0], model: parts[1], answer: names?.answer(for: model))))
    }

    init(model: String, names: ModelNamesStore?) {
        self.model = model
        self.names = names
        super.init(frame: .zero)
        words.font = Self.font
        words.textColor = AgentPagePalette.UIColors.inkSoft
        words.textAlignment = .center
        words.numberOfLines = 2
        words.lineBreakMode = .byTruncatingTail
        words.accessibilityIdentifier = "transcript-model-now"
        addSubview(words)
        for rule in rules {
            rule.backgroundColor = AgentPagePalette.UIColors.ink.withAlphaComponent(0.12)
            addSubview(rule)
        }
        followNames()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        let fits = words.sizeThatFits(CGSize(width: bounds.width - 2 * Self.rule, height: bounds.height))
        let width = min(ceil(fits.width), bounds.width - 2 * Self.rule), hairline = 1 / max(1, traitCollection.displayScale)
        words.frame = CGRect(x: (bounds.width - width) / 2, y: 0, width: width, height: bounds.height)
        let length = max(0, words.frame.minX - 10)
        rules[0].frame = CGRect(x: 0, y: bounds.midY, width: length, height: hairline)
        rules[1].frame = CGRect(x: bounds.width - length, y: bounds.midY, width: length, height: hairline)
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil else { return }
        followNames()
        names?.noteAppeared(model)
    }

    private func followNames() {
        withObservationTracking {
            words.text = Self.sentence(model, names: names)
        } onChange: { [weak self] in
            Task { @MainActor in self?.followNames() }
        }
        setNeedsLayout()
    }
}
