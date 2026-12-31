import UIKit

/// This row is kept on a filter update, including while its input is focused.
package final class PaperSearchRow: UIView, UITextFieldDelegate {
    private typealias Palette = AgentPagePalette.UIColors
    private let field: SearchField
    private let icon = UIImageView(image: UIImage(systemName: "magnifyingglass"))
    private let clear = SearchClearButton(type: .custom)
    private let surface: PaperSurface
    private let compactGlyph: Bool
    package var onQuery: ((String) -> Void)?
    package var isEditing: Bool { field.isFirstResponder }
    package func beginEditing() { field.becomeFirstResponder() }

    package init(prompt: String, style: PaperSurface.Style = .warm(radius: 14), compactGlyph: Bool = false) {
        self.compactGlyph = compactGlyph
        field = SearchField(prompt: prompt, placeholderInk: compactGlyph ? PaperPalette.inkSoft : Palette.inkFaint)
        surface = PaperSurface(style: style)
        super.init(frame: .zero)
        addSubview(surface)
        addSubview(icon)
        addSubview(field)
        addSubview(clear)
        surface.isUserInteractionEnabled = false
        icon.tintColor = compactGlyph ? PaperPalette.ink : Palette.inkFaint
        icon.contentMode = .scaleAspectFit
        field.returnKeyType = .search
        field.delegate = self
        clear.setImage(UIImage(systemName: "xmark.circle.fill"), for: .normal)
        clear.tintColor = Palette.inkFaint
        clear.accessibilityLabel = String(localized: .Shared.searchClear)
        field.addAction(UIAction { [weak self] _ in self?.edited() }, for: .editingChanged)
        clear.addAction(UIAction { [weak self] _ in self?.field.text = ""; self?.edited() }, for: .touchUpInside)
        accessibilityElements = [field]
    }

    package required init?(coder: NSCoder) { nil }

    package static func height(_ category: UIContentSizeCategory) -> CGFloat {
        max(48, PaperText.lineHeight(PaperText.font(.subheadline, category: category)))
    }

    package static func emptyResult(_ text: String, width: CGFloat, category: UIContentSizeCategory) -> MenuBox {
        let size = PaperText.font(.caption1, category: category).pointSize
        let font = PaperText.font(size, weight: .medium, design: .rounded, monoDigits: true)
        return MenuBox.text(text, font, Palette.inkFaint, width: width - 4, bodyLeading: true).inset(x: 2, width: width)
    }

    package func configure(query: String, category: UIContentSizeCategory) {
        if field.text != query { field.text = query }
        let font = PaperText.font(.subheadline, category: category)
        if field.font != font { field.font = font }
        let symbol = UIImage.SymbolConfiguration(pointSize: font.pointSize)
        icon.image = UIImage(systemName: "magnifyingglass", withConfiguration: compactGlyph
            ? UIImage.SymbolConfiguration(pointSize: font.pointSize * 0.84) : symbol)
        clear.setPreferredSymbolConfiguration(symbol, forImageIn: .normal)
        clear.glyphSize = font.pointSize > 22 ? font.pointSize + 4 : font.pointSize + 2
        clear.isHidden = query.isEmpty
        // Named one by one, a hidden button would still be read out.
        accessibilityElements = query.isEmpty ? [field] : [field, clear]
        setNeedsLayout()
    }

    package override func layoutSubviews() {
        super.layoutSubviews()
        let font = field.font ?? .systemFont(ofSize: 15)
        let iconWidth = (icon.image?.size.width ?? 20) + (font.pointSize > 22 ? 4.33 : 2.33)
        let textHeight = PaperText.lineHeight(font) + ((field.text ?? "").isEmpty ? (font.pointSize < 22 ? 4 : 0) : 1.67)
        let clearWidth = max(28, clear.glyphSize + (font.pointSize > 22 ? 6.67 : 0))
        surface.frame = bounds
        icon.frame = CGRect(x: 14, y: (bounds.height - iconWidth) / 2, width: iconWidth, height: iconWidth)
        clear.frame = CGRect(x: bounds.width - 14 - clearWidth, y: (bounds.height - clearWidth) / 2,
                             width: clearWidth, height: clearWidth)
        field.frame = CGRect(x: icon.frame.maxX + 8, y: (bounds.height - textHeight) / 2,
                             width: max(1, (clear.isHidden ? bounds.width - 14 : clear.frame.minX - 8) - icon.frame.maxX - 8),
                             height: textHeight)
    }

    private func edited() { onQuery?(field.text ?? "") }
    package func textFieldShouldReturn(_ textField: UITextField) -> Bool { textField.resignFirstResponder(); return true }
}

private final class SearchClearButton: UIButton {
    var glyphSize: CGFloat = 17
    override var accessibilityFrame: CGRect {
        get {
            UIAccessibility.convertToScreenCoordinates(bounds.insetBy(dx: (bounds.width - glyphSize) / 2,
                dy: (bounds.height - glyphSize) / 2), in: self)
        }
        set { }
    }

    override func accessibilityActivate() -> Bool {
        guard isEnabled else { return false }
        sendActions(for: .touchUpInside)
        return true
    }
}

private final class SearchField: UITextField {
    init(prompt: String, placeholderInk: UIColor) {
        super.init(frame: .zero)
        autocapitalizationType = .none
        autocorrectionType = .no
        spellCheckingType = .no
        smartQuotesType = .no
        smartDashesType = .no
        textColor = AgentPagePalette.UIColors.ink
        tintColor = AgentPagePalette.UIColors.ink
        attributedPlaceholder = NSAttributedString(string: prompt,
            attributes: [.foregroundColor: placeholderInk])
        backgroundColor = .clear
        borderStyle = .none
    }

    required init?(coder: NSCoder) { nil }

    override var accessibilityLabel: String? { get { nil } set { } }
    override var accessibilityValue: String? {
        get { text.flatMap { $0.isEmpty ? nil : $0 } ?? placeholder }
        set { }
    }
}
