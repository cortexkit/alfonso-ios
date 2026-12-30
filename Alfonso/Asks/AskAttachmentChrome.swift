import UIKit

final class AskAttachmentHeader: UIView {
    private let title = AskPageUI.text("", AskPageFonts.option)
    private let digest = AskPageUI.text("", AskPageFonts.meta, AgentPagePalette.UIColors.inkSoft)
    private let position = AskPageUI.text("", AskPageFonts.meta, AgentPagePalette.UIColors.inkSoft)
    private let icon = UIImageView()
    private let close: AskPageButton
    private let backToCall: Bool

    init(backToCall: Bool = false, close: @escaping () -> Void) {
        self.backToCall = backToCall
        let size = CGSize(width: 38, height: 38)
        let mark = AskPageUI.symbol(backToCall ? "chevron.backward" : "xmark",
            font: .systemFont(ofSize: 15, weight: .semibold), color: AgentPagePalette.UIColors.ink)
        let circle = AskPageCard(mark, radius: 19, fill: AgentPagePalette.UIColors.card,
            stroke: AgentPagePalette.UIColors.hairline, inset: 0, castsShadow: false, isCapsule: true)
        let label = backToCall ? PaperPageTopBar.backLabel : String(localized: .Asks.attachmentClose)
        self.close = AskPageButton(label, content: circle, size: size, action: close)
        super.init(frame: .zero)
        icon.tintColor = AgentPagePalette.UIColors.inkSoft
        icon.contentMode = .center
        icon.isHidden = backToCall
        for label in [title, digest, position] {
            label.numberOfLines = 1
            label.lineBreakMode = .byTruncatingMiddle
        }
        title.accessibilityTraits = [.header, .staticText]
        for piece in [icon, title, digest, position, self.close] { addSubview(piece) }
    }

    required init?(coder: NSCoder) { nil }

    func show(_ item: OpenAskAttachment, position current: AttachmentPagePosition?, move: @escaping (Int) -> Bool) {
        show(title: item.title, mime: item.mime, digest: item.digest, position: current, move: move)
    }

    func show(title: String, mime: String, digest: String,
              position current: AttachmentPagePosition? = nil, move: @escaping (Int) -> Bool = { _ in false }) {
        self.title.text = title
        self.digest.text = digest
        icon.image = UIImage(systemName: AskDetailView.attachmentIcon(for: mime),
                             withConfiguration: UIImage.SymbolConfiguration(pointSize: 17))
        position.text = current?.text
        position.accessibilityLabel = current?.accessibilityLabel
        position.isHidden = current == nil
        var actions: [UIAccessibilityCustomAction] = []
        if let current {
            if current.index > 0 { actions.append(UIAccessibilityCustomAction(name: String(localized: .Asks.attachmentPrevious)) { _ in move(-1) }) }
            if current.index + 1 < current.count { actions.append(UIAccessibilityCustomAction(name: String(localized: .Asks.attachmentNext)) { _ in move(1) }) }
        }
        let leaves: [UIView] = backToCall ? [close, self.title, self.digest]
            : current == nil ? [self.title, self.digest, close] : [self.title, position, self.digest, close]
        for leaf in leaves { leaf.accessibilityCustomActions = actions }
        accessibilityElements = leaves
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        close.frame = CGRect(x: backToCall ? 16 : bounds.width - 56, y: 10, width: 38, height: 38)
        let iconWidth = icon.image?.size.width ?? 0
        icon.frame = CGRect(x: 18, y: 0, width: iconWidth, height: bounds.height)
        let x = (backToCall ? close.frame.maxX : icon.frame.maxX) + 10
        let positionSize = position.isHidden ? CGSize.zero : position.intrinsicContentSize
        position.frame = CGRect(x: close.frame.minX - 10 - positionSize.width,
                                y: (bounds.height - positionSize.height) / 2,
                                width: positionSize.width, height: positionSize.height)
        let end = backToCall ? bounds.width : position.isHidden ? close.frame.minX : position.frame.minX
        let maxWidth = max(0, end - 18 - x)
        let titleSize = title.intrinsicContentSize
        let digestSize = digest.intrinsicContentSize
        let top = (bounds.height - titleSize.height - digestSize.height - 1) / 2
        title.frame = CGRect(x: x, y: top, width: min(maxWidth, titleSize.width), height: titleSize.height)
        digest.frame = CGRect(x: x, y: title.frame.maxY + 1, width: min(maxWidth, digestSize.width), height: digestSize.height)
    }

    func setDigest(_ text: String) {
        digest.text = text
        setNeedsLayout()
    }
}

/// A centered loading indicator or a notice with optional disclosure and retry.
final class AskAttachmentMessage: UIView {
    private struct Piece {
        let view: UIView
        let gap: CGFloat
    }
    private var pieces: [Piece] = []
    private let scalesSpinner: Bool

    init(loading: String = String(localized: .Asks.attachmentFetching), scalesSpinner: Bool = false) {
        self.scalesSpinner = scalesSpinner
        super.init(frame: .zero)
        let spinner = AskAttachmentSpinner(style: .medium)
        spinner.startAnimating()
        spinner.isAccessibilityElement = true
        spinner.accessibilityTraits = .updatesFrequently
        install(spinner, gap: 0)
        install(AskPageUI.text(loading, AskPageFonts.meta, AgentPagePalette.UIColors.inkSoft), gap: 10)
        if scalesSpinner {
            registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: Self, _) in view.setNeedsLayout() }
        }
    }

    init(symbol: String, symbolLabel: String, title: String, detail: String? = nil, retry: (() -> Void)? = nil) {
        scalesSpinner = false
        super.init(frame: .zero)
        let mark = AttachmentNoticeSymbol(symbol: symbol)
        mark.tintColor = AgentPagePalette.UIColors.inkFaint
        mark.contentMode = .center
        mark.isAccessibilityElement = true
        mark.accessibilityTraits = .image
        mark.accessibilityLabel = symbolLabel
        install(mark, gap: 0)
        let title = AskPageUI.text(title, AskPageFonts.option)
        title.textAlignment = .center
        title.lineBreakStrategy = .pushOut
        install(title, gap: 8)
        if let detail {
            let copy = AskAttachmentTextView(text: detail, font: AskPageFonts.body, color: AgentPagePalette.UIColors.inkSoft)
            copy.textAlignment = .center
            install(copy, gap: 8)
        }
        if let retry { install(AskPageUI.capsule(String(localized: .Asks.attachmentRetry), enabled: true, action: retry), gap: 14) }
    }

    init(failed item: OpenAskAttachment, failure: AskAttachmentFailure, computerName: String?, retry: @escaping () -> Void) {
        scalesSpinner = false
        super.init(frame: .zero)
        let isPicture = AskDetailView.isImage(mime: item.mime)
        let isPage = PageViewModel.isHTML(mime: item.mime, title: item.title)
        let kind: LocalizedStringResource = isPicture ? .Asks.attachmentPicture : isPage ? .Asks.attachmentPage : .Asks.attachmentFile
        let symbol = isPage ? "doc.richtext" : AskDetailView.attachmentIcon(for: item.mime, title: item.title)
        let palette = AgentPagePalette.UIColors.self
        let mark = UIImageView(image: UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 26)))
        mark.tintColor = palette.inkSoft
        mark.backgroundColor = palette.hover
        mark.contentMode = .center
        mark.layer.cornerRadius = 27
        mark.isAccessibilityElement = true
        mark.accessibilityTraits = .image
        mark.accessibilityLabel = String(localized: kind)
        install(AskPageFixedView(mark, width: 54, height: 54), gap: 0)
        let heading: LocalizedStringResource = isPicture ? .Asks.attachmentPictureFailed : isPage ? .Asks.attachmentPageFailed : .Asks.attachmentFileFailed
        let title = AskPageUI.text(String(localized: heading), AskPageFonts.question)
        title.textAlignment = .center
        title.accessibilityTraits.insert(.header)
        install(title, gap: 14)
        let sentence = AskPageUI.text(failure.sentence(computerName: computerName), AskPageFonts.body, palette.inkSoft)
        sentence.textAlignment = .center
        install(sentence, gap: 7)
        if failure.canRetry { install(AskPageUI.capsule(String(localized: .Asks.attachmentRetry), enabled: true, action: retry), gap: 18) }
    }

    required init?(coder: NSCoder) { nil }

    private func install(_ view: UIView, gap: CGFloat) {
        pieces.append(.init(view: view, gap: gap))
        addSubview(view)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let maximum = CGSize(width: max(1, bounds.width - 64), height: .greatestFiniteMagnitude)
        let visible = pieces.filter { !$0.view.isHidden }
        let sizes = visible.map { piece -> CGSize in
            switch piece.view {
            case is UIActivityIndicatorView:
                // The progress indicator grows with body text, but the fixed caption underneath does not.
                let side = scalesSpinner ? 20 + PaperText.font(.body, category: traitCollection.preferredContentSizeCategory).pointSize
                    - PaperText.font(.body, category: .large).pointSize : 20
                return CGSize(width: side, height: side)
            case let mark as UIImageView: return mark.image?.size ?? .zero
            default: return piece.view.sizeThatFits(maximum)
            }
        }
        let total = zip(visible, sizes).reduce(CGFloat.zero) { $0 + $1.0.gap + $1.1.height }
        var y = (bounds.height - total) / 2
        for (piece, size) in zip(visible, sizes) {
            y += piece.gap
            let x = (bounds.width - size.width) / 2
            let frame = CGRect(x: x, y: y, width: size.width, height: size.height)
            if scalesSpinner, piece.view is UIActivityIndicatorView {
                piece.view.bounds = CGRect(x: 0, y: 0, width: 20, height: 20)
                piece.view.center = CGPoint(x: frame.midX, y: frame.midY)
                piece.view.transform = CGAffineTransform(scaleX: size.width / 20, y: size.height / 20)
            } else {
                piece.view.frame = frame
            }
            y += size.height
        }
    }
}

private final class AskAttachmentSpinner: UIActivityIndicatorView {
    override var accessibilityLabel: String? {
        get { nil }
        set { }
    }
}

private final class AttachmentNoticeSymbol: UIImageView {
    private static var glyphFrames: [String: CGRect] = [:]
    private let glyphFrame: CGRect?

    init(symbol: String) {
        let image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 26))
        let glyph = Self.glyphFrames[symbol] ?? image.flatMap(Self.paintedBounds)
        Self.glyphFrames[symbol] = glyph
        glyphFrame = glyph
        super.init(image: image)
    }

    required init?(coder: NSCoder) { nil }

    override var accessibilityFrame: CGRect {
        get { UIAccessibility.convertToScreenCoordinates(glyphFrame ?? bounds, in: self) }
        set { }
    }

    override var accessibilityIdentifier: String? {
        get { nil }
        set { }
    }

    /// SF Symbols include transparent bearings for inline placement. VoiceOver
    /// highlights the mark itself, not the padding around the mark.
    private static func paintedBounds(_ image: UIImage) -> CGRect? {
        guard image.size.width > 0, image.size.height > 0 else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        let raster = UIGraphicsImageRenderer(size: image.size, format: format).image { _ in
            image.withTintColor(.black, renderingMode: .alwaysOriginal).draw(in: CGRect(origin: .zero, size: image.size))
        }
        guard let pixels = raster.cgImage else { return nil }
        let width = pixels.width, height = pixels.height, stride = width * 4
        var rgba = [UInt8](repeating: 0, count: stride * height)
        return rgba.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                    bytesPerRow: stride, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { return nil }
            context.draw(pixels, in: CGRect(x: 0, y: 0, width: width, height: height))
            var minX = width, maxX = -1, minY = height, maxY = -1
            for y in 0..<height {
                for x in 0..<width where buffer[y * stride + x * 4 + 3] >= 128 {
                    minX = min(minX, x); maxX = max(maxX, x)
                    minY = min(minY, y); maxY = max(maxY, y)
                }
            }
            guard minX <= maxX, minY <= maxY else { return nil }
            return CGRect(x: CGFloat(minX) / raster.scale, y: CGFloat(minY) / raster.scale,
                width: CGFloat(maxX + 1 - minX) / raster.scale, height: CGFloat(maxY + 1 - minY) / raster.scale)
        }
    }
}
