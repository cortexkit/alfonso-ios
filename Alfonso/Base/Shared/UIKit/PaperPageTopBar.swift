import UIKit

/// A page-owned bar that travels with the page during a back swipe. The
/// navigation controller, not the bar, owns the pop gesture's delegate.
package final class PaperPageTopBar: UIView {
    package struct Action {
        package let title: String
        package var image: UIImage? = nil
        /// An SF Symbol, drawn like the back chevron. An `image` keeps its own colors.
        package var symbol: String? = nil
        package var showsText: Bool { image == nil && symbol == nil }
        package let perform: () -> Void

        package init(title: String, image: UIImage? = nil, symbol: String? = nil, perform: @escaping () -> Void) {
            self.title = title
            self.image = image
            self.symbol = symbol
            self.perform = perform
        }
    }

    package static let buttonSide: CGFloat = 44
    /// What VoiceOver calls the button that leads back.
    package static let backLabel = String(localized: .Shared.hireBack)
    private static let side: CGFloat = 16
    private static let top: CGFloat = 4
    private static let bottom: CGFloat = 10
    private let fade = CAGradientLayer()
    private let title: UILabel
    private let titleImage: UIImageView?
    private let backButton: BarButton
    private let trailingButton: BarButton?
    private let trailingAction: Action?
    private weak var trailingSourceImage: UIImage?
    package var paperExtensionAbove: CGFloat = 0 { didSet { setNeedsLayout() } }

    package init(title: String, titleAccessibilityLabel: String? = nil, titleImage: UIImage? = nil,
         trailing: Action? = nil, onBack: @escaping () -> Void) {
        self.title = PaperText.label(title)
        self.titleImage = titleImage.map { UIImageView(image: $0) }
        var back = UIButton.Configuration.glass()
        back.cornerStyle = .capsule
        back.baseForegroundColor = PaperPalette.ink
        let symbolStyle = UIImage.SymbolConfiguration(pointSize: 17, weight: .semibold, scale: .small)
        back.image = UIImage(systemName: "chevron.backward", withConfiguration: symbolStyle)
        backButton = BarButton(configuration: back)
        backButton.isBackChevron = true
        trailingAction = trailing
        trailingSourceImage = trailing?.image
        if let trailing {
            var config: UIButton.Configuration = trailing.showsText ? .plain() : .glass()
            config.contentInsets = .zero
            config.cornerStyle = .capsule
            config.image = trailing.image.map(Self.actionImage)
            config.baseForegroundColor = trailing.symbol == nil ? PaperPalette.info : PaperPalette.ink
            if let symbol = trailing.symbol { config.image = UIImage(systemName: symbol, withConfiguration: symbolStyle) }
            if trailing.showsText {
                var label = AttributedString(trailing.title)
                label.font = Self.actionFont
                config.attributedTitle = label
            }
            trailingButton = BarButton(configuration: config)
        } else {
            trailingButton = nil
        }
        super.init(frame: .zero)
        layer.insertSublayer(fade, at: 0)
        if let titleAccessibilityLabel { self.title.accessibilityLabel = titleAccessibilityLabel }
        self.title.font = Self.titleFont
        self.title.numberOfLines = 1
        self.title.lineBreakMode = .byTruncatingTail
        // Most languages need more room than English. A title gets a little smaller before it loses its end.
        self.title.adjustsFontSizeToFitWidth = true
        self.title.minimumScaleFactor = 0.8
        self.title.baselineAdjustment = .alignCenters
        self.title.textAlignment = .center
        addSubview(self.title)
        if let titleImage = self.titleImage {
            titleImage.contentMode = .scaleAspectFit
            titleImage.accessibilityElementsHidden = true
            addSubview(titleImage)
        }
        backButton.accessibilityLabel = Self.backLabel
        backButton.addAction(UIAction { _ in onBack() }, for: .touchUpInside)
        addSubview(backButton)
        if let trailing, let trailingButton {
            trailingButton.accessibilityLabel = trailing.title
            trailingButton.addAction(UIAction { _ in trailing.perform() }, for: .touchUpInside)
            addSubview(trailingButton)
        }
        updateAccessibilityElements()
        registerForTraitChanges(UITraitCollection.systemTraitsAffectingColorAppearance) { (view: Self, _) in view.refreshFade() }
        refreshFade()
    }

    @available(*, unavailable)
    package required init?(coder: NSCoder) { fatalError("not from a nib") }

    /// The title keeps the action's room, so it doesn't move when the action comes or goes.
    package var trailingIsHidden: Bool {
        get { trailingButton?.isHidden ?? true }
        set {
            guard let trailingButton, trailingButton.isHidden != newValue else { return }
            trailingButton.isHidden = newValue
            updateAccessibilityElements()
        }
    }

    /// For a page that nothing leads back from.
    package var backIsHidden: Bool {
        get { backButton.isHidden }
        set {
            backButton.isHidden = newValue
            updateAccessibilityElements()
        }
    }

    private func updateAccessibilityElements() {
        // VoiceOver goes to every view in this list, also to a hidden one.
        accessibilityElements = [backButton, title, trailingButton].compactMap(\.self).filter { !$0.isHidden }
    }

    private static var titleFont: UIFont { .systemFont(ofSize: 17, weight: .semibold) }
    private static var actionFont: UIFont { .systemFont(ofSize: 14, weight: .semibold) }

    private static func actionImage(_ image: UIImage) -> UIImage {
        let longest = max(image.size.width, image.size.height)
        guard longest > 0 else { return image }
        let size = CGSize(width: image.size.width * 32 / longest, height: image.size.height * 32 / longest)
        return UIGraphicsImageRenderer(size: size).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }.withRenderingMode(.alwaysOriginal)
    }

    /// Only the pixels change; an image action keeps its existing footprint.
    package func replaceTrailingImage(_ image: UIImage) {
        guard trailingAction?.image != nil, trailingSourceImage !== image,
              let trailingButton, var config = trailingButton.configuration,
              let pixels = image.cgImage else { return }
        trailingSourceImage = image
        let scale = CGFloat(max(pixels.width, pixels.height)) / 32
        config.image = UIImage(cgImage: pixels, scale: scale, orientation: image.imageOrientation).withRenderingMode(.alwaysOriginal)
        trailingButton.configuration = config
    }

    package static func height(category _: UIContentSizeCategory) -> CGFloat { top + buttonSide + bottom }

    /// Where a bar at the top of this area has its action. No title gets there, whether the bar has an action or not.
    package static func actionFrame(in area: CGRect, rightToLeft: Bool) -> CGRect {
        CGRect(x: rightToLeft ? area.minX + side : area.maxX - side - buttonSide, y: area.minY + top, width: buttonSide, height: buttonSide)
    }

    package override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: Self.height(category: traitCollection.preferredContentSizeCategory))
    }

    package override func layoutSubviews() {
        super.layoutSubviews()
        let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
        func frame(_ x: CGFloat, _ y: CGFloat, _ size: CGSize) -> CGRect {
            CGRect(x: rtl ? bounds.width - x - size.width : x, y: y, width: size.width, height: size.height)
        }
        let side = Self.buttonSide
        let midY = Self.top + side / 2
        backButton.frame = frame(Self.side, Self.top, CGSize(width: side, height: side))
        let textTrailing = trailingAction?.showsText == true
        let titleClearance = Self.side * 2 + (textTrailing ? 88 : side)
        let imageSide: CGFloat = 32
        let imageSpace = titleImage == nil ? 0 : imageSide + 8
        let titleSize = PaperText.size(title.text ?? "", font: title.font,
                                       width: max(1, bounds.width - 2 * titleClearance - imageSpace), wraps: false)
        let titleGroupX = bounds.midX - (titleSize.width + imageSpace) / 2
        title.frame = frame(titleGroupX + imageSpace, midY - titleSize.height / 2, titleSize)
        titleImage?.frame = frame(titleGroupX, midY - imageSide / 2, CGSize(width: imageSide, height: imageSide))
        if let trailingButton, let trailingAction {
            let width = textTrailing ? max(side, PaperText.size(trailingAction.title, font: Self.actionFont, width: 88, wraps: false).width) : side
            trailingButton.frame = frame(bounds.width - Self.side - width, Self.top, CGSize(width: width, height: side))
        }
        fade.frame = bounds.inset(by: UIEdgeInsets(top: -paperExtensionAbove, left: 0, bottom: 0, right: 0))
        let fraction = fade.bounds.height > 0 ? (paperExtensionAbove + bounds.height * 0.75) / fade.bounds.height : 0.75
        fade.locations = [0, NSNumber(value: Double(fraction)), 1]
    }

    private func refreshFade() {
        let paper = PaperPalette.paper.resolvedColor(with: traitCollection)
        fade.colors = [paper.cgColor, paper.cgColor, paper.withAlphaComponent(0).cgColor]
    }
}

/// The hosted bar exposes the drawn glyph or words to accessibility while
/// the surrounding glass or clear button continues to take the whole tap.
private final class BarButton: UIButton {
    var isBackChevron = false

    override var accessibilityFrame: CGRect {
        get {
            if isBackChevron {
                // The symbol's optical centre is inset one point toward the
                // leading edge; its image contains transparent padding.
                let offset: CGFloat = effectiveUserInterfaceLayoutDirection == .rightToLeft ? 1 : -1
                let glyph = CGRect(x: bounds.midX - 4.5 + offset, y: bounds.midY - 7.5, width: 9, height: 15)
                return UIAccessibility.convertToScreenCoordinates(glyph, in: self)
            }
            if let imageView, imageView.image != nil {
                return UIAccessibility.convertToScreenCoordinates(imageView.bounds, in: imageView)
            }
            if let titleLabel, titleLabel.text != nil {
                return UIAccessibility.convertToScreenCoordinates(titleLabel.bounds, in: titleLabel)
            }
            return super.accessibilityFrame
        }
        set { super.accessibilityFrame = newValue }
    }
}
