import UIKit

/// The history's two filters, each a menu. The view stays while rows arrive
/// below it, so a menu that is open isn't taken away.
@MainActor
final class AnswerHistoryFilters: UIView {
    struct Choice: Equatable {
        var answerer = AnswerHistoryModel.Answerer.person
        var fonsoID: String?
        var fonsos: [AnswerHistoryModel.Fonso] = []

        static let allFonsos = String(localized: .Permissions.answersAllFonsos)
        /// What the page starts with, which asks for the person's own answers.
        var isStart: Bool { answerer == .person && fonsoID == nil }
        var fonsoTitle: String { fonsoID.map { id in fonsos.first { $0.id == id }?.name ?? String(localized: .Permissions.permUnknownFonso) } ?? Self.allFonsos }
    }

    /// The space above and below a menu that still takes its tap.
    private static let touch: CGFloat = 4
    private let answeredBy = Pill()
    private let fonso = Pill()
    private let onAnswerer: (AnswerHistoryModel.Answerer) -> Void
    private let onFonso: (String?) -> Void
    private var choice: Choice?
    private var frames: [CGRect] = [.zero, .zero]

    init(onAnswerer: @escaping (AnswerHistoryModel.Answerer) -> Void, onFonso: @escaping (String?) -> Void) {
        self.onAnswerer = onAnswerer
        self.onFonso = onFonso
        super.init(frame: .zero)
        addSubview(answeredBy)
        addSubview(fonso)
        answeredBy.accessibilityLabel = String(localized: .Permissions.answersAnsweredBy)
        fonso.accessibilityLabel = "Fonso"
        accessibilityElements = [answeredBy, fonso]
    }

    required init?(coder: NSCoder) { nil }

    /// Returns the height the filters need at this width.
    func configure(_ choice: Choice, width: CGFloat, category: UIContentSizeCategory) -> CGFloat {
        if choice != self.choice {
            self.choice = choice
            answeredBy.menu = UIMenu(options: .singleSelection, children: AnswerHistoryModel.Answerer.allCases.map { answerer in
                UIAction(title: answerer.title, state: choice.answerer == answerer ? .on : .off) { [onAnswerer] _ in onAnswerer(answerer) }
            })
            let all = UIAction(title: Choice.allFonsos, state: choice.fonsoID == nil ? .on : .off) { [onFonso] _ in onFonso(nil) }
            fonso.menu = UIMenu(options: .singleSelection, children: [all] + choice.fonsos.map { option in
                UIAction(title: option.name, state: choice.fonsoID == option.id ? .on : .off) { [onFonso] _ in onFonso(option.id) }
            })
            answeredBy.accessibilityValue = choice.answerer.title
            fonso.accessibilityValue = choice.fonsoTitle
        }
        let first = answeredBy.configure(caption: String(localized: .Permissions.answersAnsweredBy), value: choice.answerer.title, width: width, category: category)
        let second = fonso.configure(caption: nil, value: choice.fonsoTitle, width: width, category: category)
        let stacked = first.width + 8 + second.width > width
        frames = [CGRect(origin: CGPoint(x: 0, y: Self.touch), size: first),
                  CGRect(origin: stacked ? CGPoint(x: 0, y: Self.touch + first.height + 8) : CGPoint(x: first.width + 8, y: Self.touch),
                         size: second)]
        setNeedsLayout()
        return max(frames[0].maxY, frames[1].maxY) + Self.touch
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        answeredBy.frame = frames[0]
        fonso.frame = frames[1]
    }

    private final class Pill: UIButton {
        private let words = UILabel()
        private let arrow = UIImageView(image: UIImage(systemName: "chevron.down",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold)))
        private static let side: CGFloat = 13

        init() {
            super.init(frame: .zero)
            showsMenuAsPrimaryAction = true
            backgroundColor = PaperPalette.card
            words.numberOfLines = 0
            words.isAccessibilityElement = false
            arrow.tintColor = PaperPalette.inkFaint
            arrow.contentMode = .center
            addSubview(words)
            addSubview(arrow)
            registerForTraitChanges(UITraitCollection.systemTraitsAffectingColorAppearance) { (view: Self, _) in view.refreshEdge() }
            refreshEdge()
        }

        required init?(coder: NSCoder) { nil }

        private var arrowSize: CGSize { arrow.image?.size ?? .zero }

        func configure(caption: String?, value: String, width: CGFloat, category: UIContentSizeCategory) -> CGSize {
            let text = NSMutableAttributedString()
            if let caption {
                text.append(NSAttributedString(string: caption + "  ", attributes: [
                    .font: PaperText.font(.footnote, category: category), .foregroundColor: PaperPalette.inkSoft]))
            }
            text.append(NSAttributedString(string: value, attributes: [
                .font: PaperText.font(.footnote, category: category, weight: .semibold), .foregroundColor: PaperPalette.ink]))
            words.attributedText = text
            let around = 2 * Self.side + 7 + arrowSize.width
            let size = words.sizeThatFits(CGSize(width: max(1, width - around), height: .greatestFiniteMagnitude))
            setNeedsLayout()
            return CGSize(width: min(width, ceil(size.width) + around), height: max(36, ceil(size.height) + 14))
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            layer.cornerRadius = min(18, bounds.height / 2)
            let arrowX = bounds.width - Self.side - arrowSize.width
            arrow.frame = CGRect(x: arrowX, y: 0, width: arrowSize.width, height: bounds.height)
            words.frame = CGRect(x: Self.side, y: 0, width: max(1, arrowX - 7 - Self.side), height: bounds.height)
        }

        private func refreshEdge() { PaperBorder.hairline.apply(to: layer, traits: traitCollection) }
    }
}
