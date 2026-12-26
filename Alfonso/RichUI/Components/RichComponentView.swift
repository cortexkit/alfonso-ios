import UIKit

/// What a block shows in place of its content when it can't draw it: an
/// optional symbol, a short line in the catalog's wording, and for some
/// errors a quiet second line explaining them. Never a diagnostic code.
struct RichStateFace {
    var symbol: String?
    var title: String
    var tone: UIColor
    var detail: String?
    var detailTone: UIColor

    /// The face for the held, unavailable, error and over states (catalog
    /// `states`); loading and text are drawn by each view itself.
    /// `component` is the catalog name, which an error names in words.
    /// `symbol` is the component's own picture for unavailable, such as a
    /// photo for an Image, so the empty box still says what it was.
    static func face(for state: RichComponentState, component: String, unavailableSymbol: String = "circle.slash") -> RichStateFace? {
        switch state {
        case .ready, .text, .loading:
            return nil
        case .held:
            return RichStateFace(symbol: "hourglass", title: RichStateWording.held, tone: RichPalette.inkSoft, detail: nil, detailTone: RichPalette.inkFaint)
        case .unavailable:
            return RichStateFace(symbol: unavailableSymbol, title: RichStateWording.unavailable, tone: RichPalette.inkFaint, detail: nil, detailTone: RichPalette.inkFaint)
        case .error(let code):
            return RichStateFace(
                symbol: "exclamationmark.circle", title: RichStateWording.couldNotShow(component), tone: RichPalette.inkSoft,
                detail: RichStateWording.explanation(code: code), detailTone: RichPalette.inkFaint
            )
        case .over:
            return RichStateFace(symbol: "minus.circle", title: RichStateWording.over, tone: RichPalette.inkFaint, detail: nil, detailTone: RichPalette.inkFaint)
        }
    }
}

/// The base of every reply component view.
///
/// A component view never sizes itself. Its owner gives it the box the
/// language library measured, `measuredSize`, as its frame, and every state
/// draws inside that box and clips (catalog `states.sameBox`). Changing the
/// state rebuilds the content but never the size, which is what keeps a row
/// from moving when late data arrives.
///
/// Parts are placed with the catalog's constants from the top of the box,
/// and the part whose height the formula leaves open takes whatever is left
/// above the bottom padding, so a part can only ever be cut, never pushed
/// outside.
class RichComponentView: UIView {
    let component: RichComponent
    let measuredSize: CGSize
    let typography: RichTextTypography

    var state: RichComponentState {
        didSet {
            guard state != oldValue else { return }
            needsBuild = true
            setNeedsLayout()
        }
    }

    /// Main-thread text measurements for placing parts (centring a label,
    /// right-aligning a number). The engine's workers each own their own
    /// measurer; this one is only ever used from views.
    static let measurer = RichTextMeasurer()

    private var needsBuild = true
    private var builtSize: CGSize?
    private var parts: [UIView] = []
    /// Borders are `CGColor`s, which hold one value, so each is resolved
    /// against the view's traits on every layout pass.
    private var borders: [(layer: CALayer, color: UIColor)] = []

    init(component: RichComponent, measuredSize: CGSize, state: RichComponentState, typography: RichTextTypography = .reply) {
        self.component = component
        self.measuredSize = measuredSize
        self.state = state
        self.typography = typography
        super.init(frame: CGRect(origin: .zero, size: measuredSize))
        clipsToBounds = true
        isOpaque = false
        backgroundColor = .clear
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: RichComponentView, _) in
            view.setNeedsLayout()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func sizeThatFits(_ size: CGSize) -> CGSize { measuredSize }
    override var intrinsicContentSize: CGSize { measuredSize }

    override func layoutSubviews() {
        super.layoutSubviews()
        if needsBuild || builtSize != bounds.size {
            parts.forEach { $0.removeFromSuperview() }
            parts = []
            borders = []
            build(in: bounds)
            builtSize = bounds.size
            needsBuild = false
        }
        for border in borders {
            border.layer.borderColor = border.color.resolvedColor(with: traitCollection).cgColor
        }
    }

    /// Subclasses add the parts for `state` here, inside `bounds`.
    func build(in bounds: CGRect) {}

    // MARK: Parts

    @discardableResult
    func addPart<V: UIView>(_ part: V) -> V {
        addSubview(part)
        parts.append(part)
        return part
    }

    /// A text part. Its frame is cut to the box, so a text the box can't
    /// hold lays out fewer lines instead of drawing past the edge.
    @discardableResult
    func addText(_ spec: RichTextSpec, frame: CGRect, in container: UIView? = nil) -> RichTextView {
        var spec = spec
        spec.typography = typography
        let view = RichTextView(spec: spec)
        let limit = container?.bounds ?? bounds
        view.frame = frame.intersection(limit).isNull ? CGRect(origin: frame.origin, size: .zero) : frame.intersection(limit)
        if let container { container.addSubview(view) } else { addPart(view) }
        return view
    }

    /// A filled, optionally bordered, rounded rectangle.
    @discardableResult
    func addBox(_ frame: CGRect, fill: UIColor?, border: UIColor? = nil, radius: CGFloat = 0, in container: UIView? = nil) -> UIView {
        let box = UIView(frame: frame)
        box.backgroundColor = fill
        box.layer.cornerRadius = radius
        box.layer.cornerCurve = .continuous
        box.clipsToBounds = true
        box.isUserInteractionEnabled = false
        if let border {
            box.layer.borderWidth = RichComponentView.hairlineWidth
            borders.append((box.layer, border))
        }
        if let container { container.addSubview(box) } else { addPart(box) }
        return box
    }

    /// The lifted-container look: a card with a hairline border.
    @discardableResult
    func addCard(_ frame: CGRect, radius: CGFloat = 10) -> UIView {
        addBox(frame, fill: RichPalette.card, border: RichPalette.hairline, radius: radius)
    }

    @discardableResult
    func addSymbol(_ name: String, tone: UIColor, pointSize: CGFloat, frame: CGRect, in container: UIView? = nil) -> UIImageView {
        let configuration = UIImage.SymbolConfiguration(pointSize: pointSize, weight: .medium)
        let view = UIImageView(image: UIImage(systemName: name, withConfiguration: configuration))
        view.tintColor = tone
        view.contentMode = .center
        view.frame = frame
        if let container { container.addSubview(view) } else { addPart(view) }
        return view
    }

    static let hairlineWidth: CGFloat = 0.75

    /// The single-line width of `text` in `style`, rounded up.
    static func width(_ text: String, _ style: OccipitalTextStyle) -> CGFloat {
        ceil(measurer.tw(text, style: style))
    }

    // MARK: States

    /// This component's face for `state`.
    func face(for state: RichComponentState, unavailableSymbol: String = "circle.slash") -> RichStateFace? {
        RichStateFace.face(for: state, component: component.name, unavailableSymbol: unavailableSymbol)
    }

    /// A state face centred in `rect`: the symbol and title on one line, and
    /// the explanation on a second line when there is room for it, else
    /// after the title on the same line.
    func addFace(_ face: RichStateFace, in rect: CGRect, container: UIView? = nil) {
        let titleL = RichLayout.lineHeight(.footnote)
        let detailL = RichLayout.lineHeight(.caption1)
        let twoLines = face.detail != nil && rect.height >= titleL + detailL
        var title = face.title
        if let detail = face.detail, !twoLines { title += " · " + detail }
        let symbolSide: CGFloat = face.symbol == nil ? 0 : titleL
        let gap: CGFloat = face.symbol == nil ? 0 : 6
        let titleWidth = min(Self.width(title, .footnote), max(rect.width - symbolSide - gap, 0))
        let lineWidth = symbolSide + gap + titleWidth
        let blockHeight = twoLines ? titleL + detailL : titleL
        let x = rect.minX + max((rect.width - lineWidth) / 2, 0)
        let y = rect.minY + max((rect.height - blockHeight) / 2, 0)
        let lineHeight = min(titleL, rect.height)
        if let symbol = face.symbol {
            addSymbol(symbol, tone: face.tone, pointSize: 12, frame: CGRect(x: x, y: y, width: symbolSide, height: lineHeight), in: container)
        }
        addText(RichTextSpec(text: title, style: .footnote, maxLines: 1, tone: face.tone),
                frame: CGRect(x: x + symbolSide + gap, y: y, width: titleWidth, height: lineHeight), in: container)
        if twoLines, let detail = face.detail {
            let width = min(Self.width(detail, .caption1), rect.width)
            addText(RichTextSpec(text: detail, style: .caption1, maxLines: 1, tone: face.detailTone),
                    frame: CGRect(x: rect.minX + (rect.width - width) / 2, y: y + titleL, width: width, height: detailL), in: container)
        }
    }

    /// Loading placeholders: plain rounded bars at one text line's pitch,
    /// the last one shorter, as many as fit. No shimmer: nothing moves.
    func addPlaceholderBars(in rect: CGRect, pitch: CGFloat, container: UIView? = nil) {
        guard rect.height > 0, rect.width > 0 else { return }
        let barHeight = min(10, max(pitch - 8, 4))
        let count = max(Int(rect.height / pitch), 1)
        for index in 0..<count {
            let last = index == count - 1 && count > 1
            let y = rect.minY + CGFloat(index) * pitch + (pitch - barHeight) / 2
            let frame = CGRect(x: rect.minX, y: y, width: rect.width * (last ? 0.6 : 1), height: barHeight)
            addBox(frame.intersection(rect), fill: RichPalette.hairline, radius: barHeight / 2, in: container)
        }
    }

    /// The plain-text form, as a paragraph clipped to the box with no
    /// chrome: what the component is when the renderer can't draw it.
    func addTextForm(in rect: CGRect, body: String? = nil) {
        addText(RichTextSpec(text: component.textForm(body: body), style: .body, tone: RichPalette.inkSoft), frame: rect)
    }
}
