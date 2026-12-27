import UIKit

@MainActor
enum ShareLayout {
    static func textSize(_ label: UILabel, width: CGFloat) -> CGSize {
        let size = label.sizeThatFits(CGSize(width: max(1, width), height: .greatestFiniteMagnitude))
        // Round outward to a physical pixel so UILabel does not clip the last glyph.
        let scale = max(1, label.traitCollection.displayScale)
        return CGSize(width: min(width, ceil(size.width * scale) / scale), height: ceil(size.height * scale) / scale)
    }

    static func icon(_ name: String, size: CGFloat, weight: UIImage.SymbolWeight, color: UIColor) -> UIImageView {
        let view = UIImageView()
        view.contentMode = .center
        view.tintColor = color
        setIcon(view, name, size: size, weight: weight)
        return view
    }

    static func setIcon(_ view: UIImageView, _ name: String, size: CGFloat, weight: UIImage.SymbolWeight) {
        view.image = UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: size, weight: weight))
    }

    static func wholeLineHeight(_ fitted: CGFloat, font: UIFont) -> CGFloat {
        let lines = (fitted / font.lineHeight).rounded()
        // The small form styles have leading between lines; at accessibility
        // sizes the scaled font's own line height already leaves that space.
        let leading = font.pointSize < 20 ? max(0, lines - 1) * 2 : 0
        return lines * ceil(font.lineHeight) + leading
    }
}

final class ShareFace: UIView {
    private let title: UILabel?
    private let symbol: UIImageView?

    init(title: String, image: UIImage?, room: Bool, side: CGFloat, fill: UIColor = PaperPalette.hairline) {
        self.title = image == nil && !room ? PaperText.label(String(title.prefix(1)).uppercased()) : nil
        symbol = room ? ShareLayout.icon("number", size: 16, weight: .semibold, color: PaperPalette.ink) : nil
        super.init(frame: CGRect(x: 0, y: 0, width: side, height: side))
        backgroundColor = fill
        clipsToBounds = true
        layer.cornerRadius = side / 2
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true
        if let image {
            let creature = CreatureImageView(side: side, shape: .circle, image: image)
            creature.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            addSubview(creature)
        }
        if let label = self.title {
            label.textAlignment = .center
            label.textColor = side == 48 ? PaperPalette.ink : PaperPalette.inkSoft
            addSubview(label)
        }
        if let symbol {
            symbol.tintColor = side == 48 ? PaperPalette.ink : PaperPalette.inkSoft
            addSubview(symbol)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    override func layoutSubviews() {
        super.layoutSubviews()
        let category = traitCollection.preferredContentSizeCategory
        let isConfirmation = bounds.width == 48
        title?.font = isConfirmation ? PaperText.font(.title3, category: category, weight: .semibold)
            : PaperText.font(16, weight: .semibold)
        title?.frame = bounds
        if let symbol {
            let size = isConfirmation ? PaperText.font(.title3, category: category).pointSize : 16
            ShareLayout.setIcon(symbol, "number", size: size, weight: .semibold)
            symbol.frame = bounds
        }
    }
}

final class SharePreview: UIView {
    private let icon: UIImageView
    private let title: UILabel
    private let detail: UILabel?
    private let isFile: Bool

    init(symbol: String, title: String, detail: String? = nil, isFile: Bool = false) {
        self.isFile = isFile
        icon = ShareLayout.icon(symbol, size: 17, weight: .semibold, color: PaperPalette.inkSoft)
        self.title = PaperText.label(title)
        self.detail = detail.map { PaperText.label($0, color: PaperPalette.inkSoft) }
        super.init(frame: .zero)
        icon.backgroundColor = PaperPalette.hairline
        icon.layer.cornerRadius = 20
        addSubview(icon)
        self.title.numberOfLines = isFile ? 0 : 2
        self.title.lineBreakMode = isFile ? .byWordWrapping : .byTruncatingTail
        addSubview(self.title)
        if let label = self.detail {
            label.numberOfLines = 1
            label.lineBreakMode = .byTruncatingTail
            addSubview(label)
        }
        // A share with nothing the extension can read draws only the icon, so
        // VoiceOver skips it rather than reading the symbol's name.
        isAccessibilityElement = !title.isEmpty
        accessibilityTraits = .staticText
        accessibilityLabel = [title, detail].compactMap { $0 }.joined(separator: ", ")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    func height(width: CGFloat, category: UIContentSizeCategory) -> CGFloat {
        let sizes = textSizes(width: width, category: category)
        return max(40, sizes.title.height + (detail == nil ? 0 : 2 + sizes.detail.height)) + 24
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let sizes = textSizes(width: bounds.width, category: traitCollection.preferredContentSizeCategory)
        let textHeight = sizes.title.height + (detail == nil ? 0 : 2 + sizes.detail.height)
        icon.frame = CGRect(x: 12, y: bounds.midY - 20, width: 40, height: 40)
        title.frame = CGRect(x: 64, y: bounds.midY - textHeight / 2, width: sizes.title.width, height: sizes.title.height)
        detail?.frame = CGRect(x: 64, y: title.frame.maxY + 2, width: sizes.detail.width, height: sizes.detail.height)
    }

    private func textSizes(width: CGFloat, category: UIContentSizeCategory) -> (title: CGSize, detail: CGSize) {
        title.font = isFile ? PaperText.font(.subheadline, category: category, weight: .semibold, design: .rounded)
            : PaperText.font(15, weight: .semibold, design: .rounded)
        detail?.font = PaperText.font(.footnote, category: category)
        let available = max(1, width - 76)
        return (ShareLayout.textSize(title, width: available), detail.map { ShareLayout.textSize($0, width: available) } ?? .zero)
    }
}

/// A row remains full colour after sending. Interactivity and accessibility
/// traits change independently from the row's label and picture.
final class ShareTargetRow: UIControl {
    struct State: Equatable {
        let id: String
        let title: String
        let detail: String?
        let result: ShareSendResult?
        let picked: Bool
        let canPick: Bool
        let dimmed: Bool
    }

    private let face: ShareFace
    private let title = PaperText.label("")
    private let detail = PaperText.label("")
    private let resultSymbol = ShareLayout.icon("checkmark", size: 13, weight: .regular, color: PaperPalette.ink)
    private let tick = ShareLayout.icon("circle", size: 22, weight: .regular, color: PaperPalette.inkFaint)
    private var rowState: State?
    var targetID: String? { rowState?.id }

    init(title: String, image: UIImage?, room: Bool) {
        face = ShareFace(title: title, image: image, room: room, side: 40)
        super.init(frame: .zero)
        for view in [face, self.title, detail, resultSymbol, tick] {
            view.isUserInteractionEnabled = false
            addSubview(view)
        }
        self.title.font = PaperText.font(16, weight: .semibold, design: .rounded)
        self.title.numberOfLines = 1
        isAccessibilityElement = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    func apply(_ value: State) {
        guard value != rowState else { return }
        rowState = value
        title.text = value.title
        detail.text = value.detail
        detail.isHidden = value.detail == nil
        detail.textColor = value.result == nil ? PaperPalette.inkSoft : PaperPalette.ink
        isUserInteractionEnabled = value.canPick
        alpha = value.dimmed ? 0.4 : 1
        ShareLayout.setIcon(tick, value.picked ? "checkmark.circle.fill" : "circle", size: 22, weight: .regular)
        tick.tintColor = value.picked ? PaperPalette.ink : PaperPalette.inkFaint
        accessibilityLabel = value.title
        accessibilityValue = value.result == nil ? (value.picked ? String(localized: .AlfonsoShare.shareSelected) : "") : value.detail
        accessibilityTraits = value.canPick ? .button : []
        if value.picked { accessibilityTraits.insert(.selected) }
        resultSymbol.isHidden = value.result == nil
        setNeedsLayout()
    }

    func height(width: CGFloat, category: UIContentSizeCategory) -> CGFloat {
        guard let state = rowState, let detail = state.detail else { return 60 }
        let detailFont = PaperText.font(.footnote, category: category)
        let iconWidth = state.result == nil ? 0 : detailFont.pointSize + 4
        let lines = PaperText.size(detail, font: detailFont, width: width - 114 - iconWidth)
        return max(60, PaperText.lineHeight(title.font) + 1 + ShareLayout.wholeLineHeight(lines.height, font: detailFont))
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let category = traitCollection.preferredContentSizeCategory
        let sizes = textSizes(width: bounds.width, category: category)
        face.frame = CGRect(x: 14, y: bounds.midY - 20, width: 40, height: 40)
        tick.frame = CGRect(x: bounds.width - 38, y: bounds.midY - 11, width: 22, height: 22)
        let height = sizes.title.height + (detail.isHidden ? 0 : 1 + sizes.detail.height)
        title.frame = CGRect(x: 66, y: bounds.midY - height / 2, width: sizes.title.width, height: sizes.title.height)
        detail.frame = CGRect(x: 66 + sizes.iconWidth, y: title.frame.maxY + 1, width: sizes.detail.width, height: sizes.detail.height)
        if let result = rowState?.result {
            ShareLayout.setIcon(resultSymbol, result == .sent ? "checkmark" : (result == .willSend ? "tray.and.arrow.down" : "exclamationmark.circle"),
                                size: detail.font.pointSize, weight: .regular)
            resultSymbol.tintColor = result == .mayHaveArrived ? PaperPalette.amber : PaperPalette.ink
            resultSymbol.frame = CGRect(x: 66, y: detail.frame.minY, width: sizes.iconWidth - 4, height: min(detail.frame.height, detail.font.lineHeight))
        }
    }

    private func textSizes(width: CGFloat, category: UIContentSizeCategory) -> (title: CGSize, detail: CGSize, iconWidth: CGFloat) {
        let available = max(1, width - 114)
        detail.font = PaperText.font(.footnote, category: category)
        let iconWidth = resultSymbol.isHidden ? 0 : detail.font.pointSize + 4
        return (ShareLayout.textSize(title, width: available), ShareLayout.textSize(detail, width: available - iconWidth), iconWidth)
    }
}
