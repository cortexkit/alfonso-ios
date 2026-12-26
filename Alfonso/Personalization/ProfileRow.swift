import UIKit

@MainActor
final class ProfileRow: UIControl {
    private let title: String
    private let detail: String?
    private let value: String?
    private let titleInCode: Bool
    private let saving: Bool
    private let action: (() -> Void)?
    private let titleLabel = ProfileStyle.label()
    private let detailLabel = ProfileStyle.label(color: PaperPalette.inkSoft)
    private let valueLabel = ProfileStyle.label(color: PaperPalette.inkSoft)
    private let savingLabel = ProfileStyle.label(color: PaperPalette.inkSoft)
    private let disclosure = UIImageView(image: UIImage(systemName: "chevron.forward", withConfiguration:
        UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold)))

    init(title: String, detail: String?, value: String?, saving: Bool = false, titleInCode: Bool = false,
         action: (() -> Void)?) {
        self.title = title
        self.detail = detail
        self.value = value
        self.saving = saving
        self.titleInCode = titleInCode
        self.action = action
        super.init(frame: .zero)
        for item in [titleLabel, detailLabel, valueLabel, savingLabel, disclosure] {
            addSubview(item)
            item.isAccessibilityElement = false
            item.isUserInteractionEnabled = false
        }
        disclosure.contentMode = .center
        disclosure.tintColor = PaperPalette.inkFaint
        disclosure.isHidden = action == nil
        isUserInteractionEnabled = action != nil
        isAccessibilityElement = true
        accessibilityLabel = title
        accessibilityValue = [value, detail, saving ? ProfileCopy.saving : nil].compactMap { $0 }.joined(separator: ", ")
        accessibilityTraits = action == nil ? .staticText : .button
        addAction(UIAction { _ in action?() }, for: .touchUpInside)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    override func accessibilityActivate() -> Bool {
        guard let action else { return false }
        action()
        return true
    }

    func arrange(width: CGFloat, category: UIContentSizeCategory) -> CGFloat {
        let large = category.isAccessibilityCategory
        let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
        let side: CGFloat = 16
        let gutter: CGFloat = action == nil || large ? 0 : 20
        let offered = max(1, width - 2 * side - gutter)
        let titleFont = PaperText.font(.subheadline, category: category, weight: .semibold,
                                       design: titleInCode ? .monospaced : .default)
        let valueFont = PaperText.font(.subheadline, category: category)
        let detailFont = PaperText.font(.footnote, category: category)
        var y: CGFloat = 12
        func x(_ offset: CGFloat, _ measure: CGFloat) -> CGFloat { rtl ? width - offset - measure : offset }
        if action != nil && large {
            disclosure.frame = CGRect(x: x(side, 12), y: y, width: 12, height: 14)
            y += 22
        }
        let desiredValue = value.map { ($0 as NSString).size(withAttributes: [.font: valueFont]).width } ?? 0
        let desiredTitle = (title as NSString).size(withAttributes: [.font: titleFont]).width
        let columns = !large && value != nil && ceil(desiredValue) + ceil(desiredTitle) + 10 <= offered
        let valueWidth = columns ? ceil(desiredValue) + 1 : offered
        let titleWidth = columns ? offered - valueWidth - 8 : offered
        let titleHeight = ProfileStyle.place(titleLabel, text: title, font: titleFont,
                                             x: x(side, titleWidth), y: y, width: titleWidth)
        if let value {
            valueLabel.textAlignment = columns ? (rtl ? .left : .right) : .natural
            let valueHeight = ProfileStyle.place(valueLabel, text: value, font: valueFont,
                                                 x: x(columns ? side + offered - valueWidth : side, valueWidth),
                                                 y: columns ? y : y + titleHeight + 3, width: valueWidth)
            y += columns ? max(titleHeight, valueHeight) : titleHeight + 3 + valueHeight
        } else {
            y += titleHeight
        }
        if let detail {
            y += 3
            let detailWidth = value == nil || large ? offered : max(1, offered - 20)
            y += ProfileStyle.place(detailLabel, text: detail, font: detailFont,
                                    x: x(side, detailWidth), y: y, width: detailWidth)
        }
        if saving {
            y += 3
            y += ProfileStyle.place(savingLabel, text: ProfileCopy.saving, font: detailFont,
                                    x: x(side, offered), y: y, width: offered)
        }
        let height = max(44, y + 13)
        if action != nil && !large {
            disclosure.frame = CGRect(x: x(width - side - 8, 8), y: (height - 14) / 2, width: 8, height: 14)
        }
        return height
    }
}
