import SignedKit
import UIKit

/// The history's two filters, each a menu. The view stays while rows arrive
/// below it, so a menu that is open isn't taken away.
@MainActor
final class HistoryFilterBar: UIView {
    private struct Choice: Equatable {
        let by: HistoryRules.Whose
        let byLabel: PermissionText
        let byChoices: [HistoryRules.ByChoice]
        let selectedFonso: String?
        let fonsoLabel: PermissionText
        let allFonsos: PermissionText
        let fonsos: [HistoryRules.Named]
        let isAboutOne: Bool
    }

    /// The space above and below a menu that still takes its tap.
    private static let touch: CGFloat = 4
    private let answeredBy = Pill()
    private let fonso = Pill()
    private let onAnswerer: (HistoryRules.Whose) -> Void
    private let onFonso: (String?) -> Void
    private var choice: Choice?
    private var frames: [CGRect] = [.zero, .zero]

    init(onAnswerer: @escaping (HistoryRules.Whose) -> Void, onFonso: @escaping (String?) -> Void) {
        self.onAnswerer = onAnswerer
        self.onFonso = onFonso
        super.init(frame: .zero)
        addSubview(answeredBy)
        addSubview(fonso)
        fonso.accessibilityLabel = "Fonso"
        accessibilityElements = [answeredBy, fonso]
    }

    required init?(coder: NSCoder) { nil }

    /// Returns the height the filters need at this width.
    func configure(_ page: HistoryRules.Page, says: PermissionSays, width: CGFloat, category: UIContentSizeCategory) -> CGFloat {
        let choice = Choice(by: page.by, byLabel: says(page.answeredBy), byChoices: page.byChoices, selectedFonso: page.selectedFonso,
                            fonsoLabel: says(page.fonso), allFonsos: says(page.allFonsos), fonsos: page.fonsos, isAboutOne: page.isAboutOne)
        let selected = page.byChoices.first { $0.by == page.by }.map { says($0.label) } ?? PermissionText("")
        if choice != self.choice {
            self.choice = choice
            answeredBy.menu = UIMenu(options: .singleSelection, children: choice.byChoices.map { option in
                UIAction(title: says(option.label).text, state: choice.by == option.by ? .on : .off) { [onAnswerer] _ in onAnswerer(option.by) }
            })
            let all = UIAction(title: choice.allFonsos.text, state: choice.selectedFonso == nil ? .on : .off) { [onFonso] _ in onFonso(nil) }
            var actions: [UIMenuElement] = [all]
            for option in choice.fonsos {
                let title = option.name ?? String(localized: .Permissions.permUnknownFonso)
                let state: UIMenuElement.State = choice.selectedFonso == option.id ? .on : .off
                actions.append(UIAction(title: title, state: state) { [onFonso] _ in onFonso(option.id) })
            }
            fonso.menu = UIMenu(options: .singleSelection, children: actions)
            answeredBy.accessibilityAttributedLabel = PermissionText.spoken([choice.byLabel])
            answeredBy.accessibilityAttributedValue = PermissionText.spoken([selected])
            fonso.accessibilityAttributedValue = PermissionText.spoken([choice.fonsoLabel])
            fonso.isHidden = choice.isAboutOne
        }
        let first = answeredBy.configure(caption: choice.byLabel.text, value: selected.text, width: width, category: category)
        if choice.isAboutOne {
            frames = [CGRect(origin: CGPoint(x: 0, y: Self.touch), size: first), .zero]
            setNeedsLayout()
            return first.height + 2 * Self.touch
        }
        let second = fonso.configure(caption: nil, value: choice.fonsoLabel.text, width: width, category: category)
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
