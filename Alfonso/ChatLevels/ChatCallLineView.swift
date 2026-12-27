import UIKit

/// A work box's ground and edge, as the desktop draws a block's ground
/// (`src/chat/draw.rs`, `ground`): rounded, sunken, with a thin edge. A box
/// the live reply's thinking continues is drawn in two pieces, the stored
/// rows' with no bottom and the live row's with no top, which meet without
/// a seam.
final class WorkBoxShape: UIView {
    var openTop = false { didSet { if openTop != oldValue { setNeedsLayout() } } }
    var openBottom = false { didSet { if openBottom != oldValue { setNeedsLayout() } } }
    private let ground = CAShapeLayer()
    private let edge = CAShapeLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        edge.fillColor = UIColor.clear.cgColor
        layer.addSublayer(ground)
        layer.addSublayer(edge)
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: WorkBoxShape, _: UITraitCollection) in
            view.setNeedsLayout()
        }
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        let line = 1 / max(traitCollection.displayScale, 1)
        // A box not placed yet draws nothing: arcs of a negative radius have
        // no defined points.
        guard bounds.width > 2 * line, bounds.height > 2 * line else {
            ground.path = nil
            edge.path = nil
            return
        }
        let box = bounds.insetBy(dx: line / 2, dy: 0)
        let r = max(0, min(TranscriptWorkBoxView.radius, box.width / 2, box.height / 2))
        let top = openTop ? box.minY : box.minY + line / 2
        let bottom = openBottom ? box.maxY : box.maxY - line / 2
        let outline = UIBezierPath()
        // From the bottom left up, across the top and down the right side;
        // an open end has no edge and square corners.
        outline.move(to: CGPoint(x: box.minX, y: openBottom ? bottom : bottom - r))
        if openTop {
            outline.addLine(to: CGPoint(x: box.minX, y: top))
            outline.move(to: CGPoint(x: box.maxX, y: top))
        } else {
            outline.addLine(to: CGPoint(x: box.minX, y: top + r))
            outline.addArc(withCenter: CGPoint(x: box.minX + r, y: top + r), radius: r,
                           startAngle: .pi, endAngle: 3 * .pi / 2, clockwise: true)
            outline.addLine(to: CGPoint(x: box.maxX - r, y: top))
            outline.addArc(withCenter: CGPoint(x: box.maxX - r, y: top + r), radius: r,
                           startAngle: 3 * .pi / 2, endAngle: 0, clockwise: true)
        }
        outline.addLine(to: CGPoint(x: box.maxX, y: openBottom ? bottom : bottom - r))
        if !openBottom {
            outline.addArc(withCenter: CGPoint(x: box.maxX - r, y: bottom - r), radius: r,
                           startAngle: 0, endAngle: .pi / 2, clockwise: true)
            outline.addLine(to: CGPoint(x: box.minX + r, y: bottom))
            outline.addArc(withCenter: CGPoint(x: box.minX + r, y: bottom - r), radius: r,
                           startAngle: .pi / 2, endAngle: .pi, clockwise: true)
        }
        var corners: UIRectCorner = []
        if !openTop { corners.formUnion([.topLeft, .topRight]) }
        if !openBottom { corners.formUnion([.bottomLeft, .bottomRight]) }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        ground.path = UIBezierPath(roundedRect: bounds, byRoundingCorners: corners,
                                   cornerRadii: CGSize(width: r, height: r)).cgPath
        ground.fillColor = PaperPalette.sunken.resolvedColor(with: traitCollection).cgColor
        edge.path = outline.cgPath
        edge.lineWidth = line
        edge.strokeColor = PaperPalette.hairline.resolvedColor(with: traitCollection).cgColor
        CATransaction.commit()
    }
}

/// The layout's word on a box: whether the live reply's thinking continues
/// it below the stored rows, so it has no bottom.
final class TranscriptWorkBoxAttributes: UICollectionViewLayoutAttributes {
    var openBottom = false

    override func copy(with zone: NSZone? = nil) -> Any {
        let copy = super.copy(with: zone)
        (copy as? TranscriptWorkBoxAttributes)?.openBottom = openBottom
        return copy
    }

    override func isEqual(_ object: Any?) -> Bool {
        guard let other = object as? TranscriptWorkBoxAttributes, other.openBottom == openBottom else { return false }
        return super.isEqual(object)
    }
}

/// The box a block of work stands in. The chat's layout places one behind
/// each block, from its `boxTop` row to its `boxEnd` row
/// (`TranscriptExactFlowLayout`), so rows added to a block that is still
/// growing never change the rows above them.
final class TranscriptWorkBoxView: UICollectionReusableView {
    static let kind = "transcript-work-box"
    /// The edge and the room inside it, above the block's first row and
    /// below its last: the `boxTop` and `boxEnd` rows are this tall plus the
    /// chat's room outside the box.
    static let cap: CGFloat = 5
    static let radius: CGFloat = 12
    private let shape = WorkBoxShape()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        shape.frame = bounds
        shape.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(shape)
    }

    required init?(coder: NSCoder) { nil }

    override func apply(_ layoutAttributes: UICollectionViewLayoutAttributes) {
        super.apply(layoutAttributes)
        shape.openBottom = (layoutAttributes as? TranscriptWorkBoxAttributes)?.openBottom == true
    }
}

/// One call in a chat's work, on one line as the desktop draws it
/// (`src/chat/draw.rs`, `call_row`): its symbol, what it did, the folder it
/// did it in, then how it ended. Where the level shows them, how long it took
/// and what its result costs share one small column at the row's end, and a
/// call whose result is to be dropped carries the desktop's seal. Under the
/// line come a room post's words and a command's last lines of output.
///
/// It also draws a `ride`: a notice that came with a call's result and asks
/// nothing, one quiet line under the call; and an arrivals box's `caption`,
/// the line that says how its arrivals came.
///
/// Placed by frame from `plan(for:width:size:)`, which `height(for:width:size:)`
/// also answers from, so the row draws at exactly the height it was given.
@MainActor
final class ChatCallLineView: UIControl, ChatPooledLine {
    /// From the box's edge to the row's symbol: the box's own room and the
    /// row's.
    static let inset: CGFloat = 16
    static let symbolSide: CGFloat = 16
    /// Where the words start, the same for calls and thinking in a box.
    static let wordsX: CGFloat = inset + symbolSide + 10
    private static let gap: CGFloat = 8
    private static let spinnerGap: CGFloat = 6
    private static let minimumLine: CGFloat = 36
    private static let rideLine: CGFloat = 26
    private static let previewHeight: CGFloat = 58
    /// The room a row keeps at its end for the seal, so its columns stay in
    /// line whether or not it is stamped; wider without the facts' column.
    private static func sealRoom(_ row: ChatFoldLine) -> CGFloat {
        guard row.facts?.showsSeal == true else { return 0 }
        return showsFacts(row) ? 12 : 20
    }

    private var row: ChatFoldLine
    private var action: () -> Void
    private let symbol = UIImageView()
    private let title = UILabel()
    private let subtitle = UILabel()
    private let trailing = UILabel()
    private var spinner: WorkingSpinner?
    private let time = UILabel()
    private let tokens = UILabel()
    // Parts most rows don't show are made the first time a row shows them.
    // Every view a line holds costs its share when the line joins the
    // window, and a level change brings a screen of lines in at once.
    private var highlight: UIView?
    private var ridesSign: UIImageView?
    private var body: UILabel?
    private var preview: UIView?
    private var previewLines: [UILabel] = []
    private var rule: UIView?
    private var stripes: UIView?
    private var seal: UIImageView?
    /// The context facts last shown: a stamp, a drop and the cost come from
    /// Magic Context after the row is drawn, and change only its drawing.
    private var details: ToolContextDetails?
    private var factsObservation = 0
    private var placedFor: (size: CGSize, textSize: UIContentSizeCategory)?
    /// Where the plan puts the spinner, and whether that is the time's slot.
    private var spinnerPlace: (frame: CGRect, inTimeSlot: Bool)?
    /// Counts the seconds of a call that runs. Nothing but its number is drawn again.
    private var runningClock: Task<Void, Never>?

    init(_ row: ChatFoldLine, toolDetails: ToolContextDetailsStore?, action: @escaping () -> Void) {
        self.row = row
        self.action = action
        super.init(frame: .zero)
        addAction(UIAction { [weak self] _ in self?.action() }, for: .touchUpInside)
        for view in [symbol, title, subtitle, trailing, time, tokens] as [UIView] {
            view.isUserInteractionEnabled = false
            addSubview(view)
        }
        symbol.contentMode = .scaleAspectFit
        title.textColor = PaperPalette.ink
        subtitle.textColor = PaperPalette.inkSoft
        subtitle.lineBreakMode = .byTruncatingMiddle
        time.textAlignment = .right
        tokens.textAlignment = .right
        for label in [time, tokens] {
            label.textColor = PaperPalette.inkSoft
            label.adjustsFontSizeToFitWidth = true
            label.minimumScaleFactor = 0.5
        }
        time.accessibilityIdentifier = "chat-fold-call-time"
        tokens.accessibilityIdentifier = "chat-fold-call-facts"
        isAccessibilityElement = true
        configure(row, toolDetails: toolDetails, action: action)
    }

    required init?(coder: NSCoder) { nil }

    override var isHighlighted: Bool {
        didSet {
            guard isHighlighted || highlight != nil else { return }
            madeHighlight().alpha = isHighlighted ? 1 : 0
        }
    }

    // MARK: Parts made on first use

    /// Adds a part made on first use where the line's views stack: under the
    /// words for the band, the rule and the stripes, over them otherwise and
    /// under the seal. Its frame comes from the next layout pass.
    private func place(_ part: UIView, underWords: Bool) {
        part.isUserInteractionEnabled = false
        if underWords {
            insertSubview(part, belowSubview: symbol)
        } else if let seal {
            insertSubview(part, belowSubview: seal)
        } else {
            addSubview(part)
        }
        placedFor = nil
        setNeedsLayout()
    }

    private func madeHighlight() -> UIView {
        if let highlight { return highlight }
        let view = UIView()
        view.backgroundColor = PaperPalette.hover
        view.layer.cornerRadius = 8
        view.layer.cornerCurve = .continuous
        view.alpha = 0
        place(view, underWords: true)
        // The hover band is the line's bottom view, under the stripes too.
        sendSubviewToBack(view)
        highlight = view
        return view
    }

    private func madeStripes() -> UIView {
        if let stripes { return stripes }
        let view = UIView()
        view.backgroundColor = ChatWorkMarks.stripes
        view.layer.cornerRadius = 6
        view.clipsToBounds = true
        place(view, underWords: true)
        stripes = view
        return view
    }

    private func madeRule() -> UIView {
        if let rule { return rule }
        let view = UIView()
        view.backgroundColor = PaperPalette.hairline
        place(view, underWords: true)
        rule = view
        return view
    }

    private func madeRidesSign() -> UIImageView {
        if let ridesSign { return ridesSign }
        let view = UIImageView(image: ChatLineSymbols.image("info.circle", pointSize: 11))
        view.contentMode = .scaleAspectFit
        view.tintColor = PaperPalette.inkFaint
        place(view, underWords: false)
        ridesSign = view
        return view
    }

    private func madeBody() -> UILabel {
        if let body { return body }
        let label = UILabel()
        label.textColor = PaperPalette.inkSoft
        label.numberOfLines = 3
        label.lineBreakMode = .byTruncatingTail
        place(label, underWords: false)
        body = label
        return label
    }

    private func madePreview() -> UIView {
        if let preview { return preview }
        let view = UIView()
        view.backgroundColor = PaperPalette.card
        view.layer.cornerRadius = 6
        view.layer.borderColor = PaperPalette.hairline.resolvedColor(with: traitCollection).cgColor
        view.layer.borderWidth = 1
        view.clipsToBounds = true
        place(view, underWords: false)
        preview = view
        return view
    }

    private func madeSeal() -> UIImageView {
        if let seal { return seal }
        let view = UIImageView(image: ChatWorkMarks.seal)
        view.transform = CGAffineTransform(rotationAngle: -12 * .pi / 180)
        view.alpha = 0.5
        place(view, underWords: false)
        seal = view
        return view
    }

    /// Whether a row of this style is drawn by this view.
    static func draws(_ row: ChatFoldLine) -> Bool { [.call, .ride, .caption].contains(row.style) }

    func park() {
        factsObservation &+= 1
        runningClock?.cancel()
        isHighlighted = false
    }

    /// Shows another row in this view: a level change keeps the view of a row
    /// that stays a call.
    func configure(_ row: ChatFoldLine, toolDetails: ToolContextDetailsStore?, action: @escaping () -> Void) {
        self.row = row
        self.action = action
        let ride = row.style == .ride || row.style == .caption
        accessibilityIdentifier = row.style == .call ? "chat-fold-call" : "chat-fold-\(row.style.rawValue)"
        accessibilityTraits = row.style == .caption ? .staticText : .button
        isUserInteractionEnabled = row.style != .caption
        let fonts = Self.fonts(at: traitCollection.preferredContentSizeCategory, row: row)
        title.font = fonts.title
        title.text = row.title
        title.textColor = ride ? PaperPalette.inkSoft : PaperPalette.ink
        title.lineBreakMode = row.cutsMiddle ? .byTruncatingMiddle : .byTruncatingTail
        subtitle.font = fonts.small
        subtitle.text = ride ? row.details.first : row.subtitle
        subtitle.lineBreakMode = ride ? .byTruncatingTail : .byTruncatingMiddle
        symbol.image = row.symbol.flatMap { ChatLineSymbols.image($0, pointSize: ride ? 11 : 14) }
        symbol.tintColor = row.failed ? PaperPalette.brick : ride ? PaperPalette.inkFaint : PaperPalette.inkSoft
        if row.rides.isEmpty { ridesSign?.isHidden = true } else { madeRidesSign().isHidden = false }
        switch row.trailing {
        case .note(let words, let failed):
            trailing.text = words
            trailing.textColor = failed ? PaperPalette.brick : PaperPalette.inkSoft
            trailing.font = fonts.small
        case .running, nil:
            trailing.text = nil
        }
        if row.trailing == .running {
            if spinner == nil {
                let view = WorkingSpinner()
                addSubview(view)
                spinner = view
            }
        } else {
            spinner?.removeFromSuperview()
            spinner = nil
        }
        time.font = fonts.figures
        tokens.font = fonts.figures
        time.text = Self.showsFacts(row) ? row.facts?.duration : nil
        followRunningTime()
        if let words = row.body {
            let body = madeBody()
            body.font = fonts.body
            body.text = words
            body.isHidden = false
        } else {
            body?.text = nil
            body?.isHidden = true
        }
        previewLines.forEach { $0.removeFromSuperview() }
        previewLines = []
        if let lines = row.preview {
            let preview = madePreview()
            previewLines = lines.map { line in
                let label = UILabel()
                label.text = line
                label.font = fonts.code
                label.textColor = PaperPalette.inkSoft
                label.lineBreakMode = .byTruncatingTail
                preview.addSubview(label)
                return label
            }
            preview.isHidden = false
        } else {
            preview?.isHidden = true
        }
        if row.separator { madeRule().isHidden = false } else { rule?.isHidden = true }
        details = nil
        placedFor = nil
        setNeedsLayout()

        factsObservation &+= 1
        if let toolDetails, contextMessageID != nil {
            observeFacts(toolDetails, token: factsObservation)
        } else {
            present(nil)
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        followRunningTime()
    }

    private func followRunningTime() {
        runningClock?.cancel()
        runningClock = nil
        guard row.trailing == .running, let began = row.facts?.began else { return accessibilityValue = nil }
        showRunningTime(ChatRunningTime.soFar(began: began, now: ChatRunningTime.now))
        guard window != nil else { return }
        runningClock = ChatRunningTime.follow(began: began) { [weak self] words in
            self?.showRunningTime(words)
            return self != nil
        }
    }

    private func showRunningTime(_ words: String?) {
        if accessibilityValue != words { accessibilityValue = words }
        guard time.text != words else { return }
        time.text = words
        placeSpinner()
    }

    /// The message whose context facts this row shows, where the level shows
    /// what a result costs or the seal.
    var contextMessageID: String? {
        guard row.call?.partKey != nil, row.facts?.showsTokens == true || row.facts?.showsSeal == true else { return nil }
        return row.facts?.messageID
    }

    private func observeFacts(_ store: ToolContextDetailsStore, token: Int) {
        guard let call = row.call, let messageID = contextMessageID else { return }
        let details = withObservationTracking {
            store.details(for: call, messageID: messageID)
        } onChange: { [weak self, weak store] in
            guard let self, let store else { return }
            Task { @MainActor in
                // A view given another row since then follows that row's facts.
                guard self.factsObservation == token else { return }
                self.observeFacts(store, token: token)
            }
        }
        present(details)
    }

    /// Shows the context facts: the cost, \"dropped\" or \"not sent\" in its
    /// place, the seal on a result to be dropped, and stripes across a
    /// dropped one. A dropped call says so at every level; the seal only
    /// where the level shows it.
    private func present(_ details: ToolContextDetails?) {
        self.details = details
        let dropped = details?.isDropped == true
        tokens.text = row.facts?.showsTokens == true ? details.flatMap(Self.tokenWords) : nil
        if row.facts?.showsSeal == true && details?.isStamped == true && !dropped {
            madeSeal().isHidden = false
        } else {
            seal?.isHidden = true
        }
        if dropped { madeStripes().isHidden = false } else { stripes?.isHidden = true }
        for view in [symbol, title, subtitle, ridesSign, trailing, time, tokens] as [UIView?] {
            view?.alpha = dropped ? 0.5 : 1
        }
        spinner?.alpha = dropped ? 0.5 : 1
        var words = [row.title]
        if row.style == .ride { words += row.details } else { words.append(row.subtitle) }
        if case .note(let note, _) = row.trailing { words.append(note) }
        // A running call's time is the row's value, which changes every second.
        words += [row.facts?.duration == nil ? "" : time.text ?? "", details?.notSent == true ? ToolContextDetails.notSentWords : tokens.text ?? ""]
        if seal?.isHidden == false { words.append(String(localized: .ChatLevels.callStamped)) }
        if !row.rides.isEmpty { words.append(String(localized: .ChatLevels.callCameWith(notices: row.rides.joined(separator: "; ")))) }
        words += [row.body ?? ""] + (row.preview ?? [])
        let label = words.filter { !$0.isEmpty }.joined(separator: ", ")
        if accessibilityLabel != label { accessibilityLabel = label }
        placedFor = nil
        setNeedsLayout()
    }

    static func tokenWords(_ details: ToolContextDetails) -> String? {
        if details.isDropped { return String(localized: .ChatLevels.callDropped) }
        if details.notSent { return String(localized: .ChatLevels.callNotSent) }
        guard let tokens = details.tokens, tokens >= 0 else { return nil }
        return writtenTokens((details.isEstimated ? "~" : "") + ChatFold.thousands(UInt64(tokens)))
    }

    private static func writtenTokens(_ count: String) -> String {
        String(localized: .ChatLevels.callTokens(count: count))
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let size = traitCollection.preferredContentSizeCategory
        guard bounds.width > 0, placedFor?.size != bounds.size || placedFor?.textSize != size else { return }
        placedFor = (bounds.size, size)
        let plan = Self.plan(for: row, width: bounds.width, size: size)
        let fonts = Self.fonts(at: size, row: row)
        for (label, font) in [(title, fonts.title), (subtitle, fonts.small), (trailing, fonts.small),
                              (time, fonts.figures), (tokens, fonts.figures)] where label.font != font {
            label.font = font
        }
        if let body, body.font != fonts.body { body.font = fonts.body }
        highlight?.frame = plan.band.insetBy(dx: 4, dy: 0)
        stripes?.frame = CGRect(x: 4, y: plan.band.minY + 1, width: bounds.width - 8, height: plan.height - plan.band.minY - 2)
        rule?.frame = plan.rule ?? .zero
        symbol.frame = plan.symbol
        title.frame = plan.title
        subtitle.frame = plan.subtitle ?? .zero
        subtitle.isHidden = plan.subtitle == nil
        ridesSign?.frame = plan.ridesSign ?? .zero
        trailing.frame = plan.trailing ?? .zero
        // A label with nothing to say here takes no room and is not drawn.
        trailing.isHidden = plan.trailing == nil || row.trailing == .running
        time.isHidden = plan.time == nil
        tokens.isHidden = plan.tokens == nil
        // The time stands level with the title until a cost comes under it.
        let alone = tokens.text?.isEmpty != false
        time.frame = plan.time.map { alone && plan.tokens != nil ? $0.offsetBy(dx: 0, dy: $0.height / 2) : $0 } ?? .zero
        spinnerPlace = plan.trailing.map { ($0, plan.time.map { $0.maxX } == $0.maxX) }
        placeSpinner()
        tokens.frame = plan.tokens ?? .zero
        body?.frame = plan.body ?? .zero
        preview?.frame = plan.preview ?? .zero
        let lineHeight = ceil(fonts.code.lineHeight)
        for (index, label) in previewLines.enumerated() {
            label.frame = CGRect(x: 10, y: 5 + CGFloat(index) * lineHeight,
                                 width: max(0, (preview?.bounds.width ?? 0) - 20), height: lineHeight)
        }
        if let seal {
            let side: CGFloat = 22
            seal.bounds = CGRect(x: 0, y: 0, width: side, height: side)
            // Where the desktop pins it: 5 pt from the call row's right, which
            // sits 4 pt inside the box, and 9 pt from the row's bottom.
            seal.center = CGPoint(x: bounds.width - 4 - 5 - side / 2, y: plan.band.maxY - 9 - side / 2)
        }
    }

    /// The spinner stands before the number that counts, and in the number's
    /// place as long as there is none.
    private func placeSpinner() {
        guard let spinner, let (frame, inTimeSlot) = spinnerPlace else { return }
        var right = frame.maxX
        if inTimeSlot, let words = time.text, !words.isEmpty { right -= min(Self.width(words, time.font), time.frame.width) + Self.spinnerGap }
        // In the time's slot it moves with the time.
        let midY = inTimeSlot ? time.frame.midY : frame.midY
        spinner.frame = CGRect(x: right - WorkingSpinner.side, y: midY - WorkingSpinner.side / 2,
                               width: WorkingSpinner.side, height: WorkingSpinner.side)
    }

    override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        preview?.layer.borderColor = PaperPalette.hairline.resolvedColor(with: traitCollection).cgColor
        if previous?.preferredContentSizeCategory != traitCollection.preferredContentSizeCategory {
            placedFor = nil
            setNeedsLayout()
        }
    }

    // MARK: Measuring

    struct Fonts {
        let title: UIFont
        let small: UIFont
        let figures: UIFont
        let body: UIFont
        let code: UIFont
    }

    private struct FontKey: Hashable {
        let size: UIContentSizeCategory
        let monospaced: Bool
        let style: ChatFoldLine.Style
    }

    private static var fontCache: [FontKey: Fonts] = [:]

    /// The row's fonts at a text size, kept because every row of a chat asks
    /// for the same few.
    static func fonts(at size: UIContentSizeCategory, row: ChatFoldLine) -> Fonts {
        let key = FontKey(size: size, monospaced: row.monospaced, style: row.style)
        if let fonts = fontCache[key] { return fonts }
        let traits = UITraitCollection(preferredContentSizeCategory: size)
        func scaled(_ font: UIFont) -> UIFont {
            UIFontMetrics(forTextStyle: .caption1).scaledFont(for: font, compatibleWith: traits)
        }
        let title: UIFont = switch key.style {
        case .ride: .systemFont(ofSize: 12, weight: .medium)
        case .caption: .systemFont(ofSize: 11)
        default: key.monospaced ? .monospacedSystemFont(ofSize: 13, weight: .regular) : .systemFont(ofSize: 14, weight: .medium)
        }
        let fonts = Fonts(title: scaled(title), small: scaled(.systemFont(ofSize: 12)),
                          figures: scaled(.monospacedDigitSystemFont(ofSize: 11, weight: .regular)),
                          body: scaled(.systemFont(ofSize: 13)),
                          code: scaled(.monospacedSystemFont(ofSize: 11, weight: .regular)))
        fontCache[key] = fonts
        return fonts
    }

    private static func showsFacts(_ row: ChatFoldLine) -> Bool {
        row.style == .call && (row.facts?.showsTime == true || row.facts?.showsTokens == true)
    }

    /// Where everything in a row goes, at a width and a text size.
    struct Plan {
        var height: CGFloat
        /// The line, from the rule under the row above to the line's bottom.
        var band: CGRect
        var rule: CGRect?
        var symbol: CGRect
        var title: CGRect
        var subtitle: CGRect?
        var ridesSign: CGRect?
        var trailing: CGRect?
        var time: CGRect?
        var tokens: CGRect?
        var body: CGRect?
        var preview: CGRect?
    }

    private struct WidthKey: Hashable {
        let text: String
        let font: UIFont
    }

    private static var widths: [WidthKey: CGFloat] = [:]

    private static func width(_ text: String, _ font: UIFont) -> CGFloat {
        let key = WidthKey(text: text, font: font)
        if let width = widths[key] { return width }
        let width = ceil((text as NSString).size(withAttributes: [.font: font]).width)
        if widths.count > 4_000 { widths.removeAll(keepingCapacity: true) }
        widths[key] = width
        return width
    }

    /// The widest facts the column holds; longer ones shrink to fit it.
    private static let widestFacts = [
        String(localized: .ChatLevels.runningMinutes(minutes: "59", seconds: "59")), writtenTokens("~999,999"),
        String(localized: .ChatLevels.callNotSent),
    ]

    static func plan(for row: ChatFoldLine, width: CGFloat, size: UIContentSizeCategory) -> Plan {
        let fonts = fonts(at: size, row: row)
        let ride = row.style == .ride || row.style == .caption
        // An arrivals box's caption sits a little lower in its band, kept
        // short or not, as the desktop's does.
        let lift: CGFloat = row.style == .caption ? (row.short ? 4 : 2) : 0
        let top: CGFloat = (row.separator ? 1 : 0) + lift
        let lineHeight = switch row.style {
        case .ride: max(rideLine, ceil(fonts.title.lineHeight) + 10)
        case .caption: max((row.short ? 24 : 28) - lift, ceil(fonts.title.lineHeight) + 8)
        default: max(minimumLine, ceil(fonts.title.lineHeight) + 18, ceil(fonts.figures.lineHeight) * 2 + 8)
        }
        let band = CGRect(x: 0, y: top, width: width, height: lineHeight)
        let midY = band.midY
        let symbolSide = ride ? 12 : Self.symbolSide
        let symbol = CGRect(x: inset + (Self.symbolSide - symbolSide) / 2, y: midY - symbolSide / 2,
                            width: symbolSide, height: symbolSide)
        var right = width - inset - sealRoom(row)
        var plan = Plan(height: 0, band: band, rule: row.separator ? CGRect(x: wordsX, y: 0, width: width - wordsX, height: 1) : nil,
                        symbol: symbol, title: .zero)
        func line(_ font: UIFont) -> CGFloat { ceil(font.lineHeight) }
        // The right edge of the facts' column, when the row keeps one.
        var factsEnd: CGFloat?
        if showsFacts(row) {
            factsEnd = right
            let column = widestFacts.map { Self.width($0, fonts.figures) }.max() ?? 0
            let figure = line(fonts.figures)
            let x = right - column
            if row.facts?.showsTime == true, row.facts?.showsTokens == true {
                plan.time = CGRect(x: x, y: midY - figure, width: column, height: figure)
                plan.tokens = CGRect(x: x, y: midY, width: column, height: figure)
            } else if row.facts?.showsTime == true {
                plan.time = CGRect(x: x, y: midY - figure / 2, width: column, height: figure)
            } else {
                plan.tokens = CGRect(x: x, y: midY - figure / 2, width: column, height: figure)
            }
            right = x - gap
        }
        switch row.trailing {
        case .running:
            // Where the call's time shows once it ends: in the time's own slot
            // while that is empty, so it never lands on the cost under it.
            // A column that shows no time has no free slot, so the spinner
            // then stands left of it like any other trailing sign.
            if let end = factsEnd, let time = plan.time, row.facts?.duration == nil {
                plan.trailing = CGRect(x: end - WorkingSpinner.side, y: time.midY - WorkingSpinner.side / 2,
                                       width: WorkingSpinner.side, height: WorkingSpinner.side)
                // Room for it before the longest number that can come.
                if row.facts?.began != nil { right -= WorkingSpinner.side + spinnerGap }
            } else {
                plan.trailing = CGRect(x: right - WorkingSpinner.side, y: midY - WorkingSpinner.side / 2,
                                       width: WorkingSpinner.side, height: WorkingSpinner.side)
                right -= WorkingSpinner.side + gap
            }
        case .note(let words, _):
            let wide = min(Self.width(words, fonts.small), max(0, (right - wordsX) / 2))
            plan.trailing = CGRect(x: right - wide, y: midY - line(fonts.small) / 2, width: wide, height: line(fonts.small))
            right -= wide + gap
        case nil:
            break
        }
        // The title keeps its whole width, up to all the room there is; the
        // folder takes what is left and gives way first.
        var room = max(0, right - wordsX)
        let signRoom: CGFloat = row.rides.isEmpty ? 0 : 12 + 6
        let titleWidth = min(Self.width(row.title, fonts.title), max(0, room - signRoom))
        plan.title = CGRect(x: wordsX, y: midY - line(fonts.title) / 2, width: titleWidth, height: line(fonts.title))
        room -= titleWidth
        var x = wordsX + titleWidth
        if !row.rides.isEmpty {
            plan.ridesSign = CGRect(x: x + 6, y: midY - 6, width: 12, height: 12)
            x += signRoom
            room -= signRoom
        }
        let folder = ride ? (row.details.first ?? "") : row.subtitle
        if !folder.isEmpty, room - 8 >= 24 {
            let small = line(fonts.small)
            plan.subtitle = CGRect(x: x + 8, y: midY - small / 2, width: room - 8, height: small)
        }
        var height = band.maxY
        if let words = row.body {
            let bodyWidth = max(1, width - inset - wordsX)
            let full = ceil((words as NSString).boundingRect(
                with: CGSize(width: bodyWidth, height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: fonts.body], context: nil).height)
            let shown = min(full, ceil(fonts.body.lineHeight * 3))
            plan.body = CGRect(x: wordsX, y: height, width: bodyWidth, height: max(shown, line(fonts.body)))
            height += max(shown, line(fonts.body)) + 8
        }
        if row.preview != nil {
            let box = max(previewHeight, ceil(fonts.code.lineHeight) * 3 + 10)
            plan.preview = CGRect(x: wordsX, y: height, width: max(1, width - inset + 8 - wordsX), height: box)
            height += box + 8
        }
        plan.height = height
        return plan
    }

    static func height(for row: ChatFoldLine, width: CGFloat, size: UIContentSizeCategory) -> CGFloat {
        plan(for: row, width: width, size: size).height
    }
}

extension ToolContextDetails {
    /// What VoiceOver says for a call the model was never sent, as the
    /// desktop says it.
    static let notSentWords = String(localized: .ChatLevels.callNotSentSaid)
}

/// The desktop's marks for what Magic Context drops, drawn once.
@MainActor
enum ChatWorkMarks {
    /// Grey stripes that lean to the right, 4.4 points wide every 10 points,
    /// across a dropped row: the desktop's `repeating-linear-gradient(-68deg)`
    /// drawn as a tile that meets itself on every side.
    static let stripes: UIColor = {
        func tile(_ style: UIUserInterfaceStyle) -> UIColor {
            let side: CGFloat = 120, every: CGFloat = 10, wide: CGFloat = 4.4, lean: CGFloat = 50
            let ink = PaperPalette.ink.resolvedColor(with: UITraitCollection(userInterfaceStyle: style))
            let image = UIGraphicsImageRenderer(size: CGSize(width: side, height: side)).image { _ in
                let path = UIBezierPath()
                var from: CGFloat = 0
                // Far enough past the right edge that the bands leaning in
                // from there fill the bottom right corner.
                while from < side + lean {
                    path.move(to: CGPoint(x: from, y: 0))
                    path.addLine(to: CGPoint(x: from + wide, y: 0))
                    path.addLine(to: CGPoint(x: from + wide - lean, y: side))
                    path.addLine(to: CGPoint(x: from - lean, y: side))
                    path.close()
                    from += every
                }
                ink.withAlphaComponent(0.045).setFill()
                path.fill()
            }
            return UIColor(patternImage: image)
        }
        let light = tile(.light), dark = tile(.dark)
        return UIColor { $0.userInterfaceStyle == .dark ? dark : light }
    }()

    /// The seal on a call whose result is to be dropped, like the round seal
    /// pressed on an official paper: a ring, TO BE DROPPED in very small
    /// letters round inside it, a thin inner ring and a dot in the middle.
    /// The desktop's drawing (`src/chat/draw.rs`, `SEAL`) in its own red,
    /// which no palette role shares.
    static let seal: UIImage = {
        let red = UIColor(red: 0xE2 / 255, green: 0x54 / 255, blue: 0x26 / 255, alpha: 1)
        let side: CGFloat = 22
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side)).image { output in
            let context = output.cgContext
            context.scaleBy(x: side / 100, y: side / 100)
            context.setStrokeColor(red.cgColor)
            context.setFillColor(red.cgColor)
            context.setLineJoin(.round)
            context.setLineWidth(6.5)
            context.strokeEllipse(in: CGRect(x: 50 - 44.5, y: 50 - 44.5, width: 89, height: 89))
            context.setLineWidth(2.6)
            context.strokeEllipse(in: CGRect(x: 25, y: 25, width: 50, height: 50))
            context.fillEllipse(in: CGRect(x: 42, y: 42, width: 16, height: 16))
            let words = Array("TO BE DROPPED")
            let (radius, scale, from, sweep, stroke): (CGFloat, CGFloat, CGFloat, CGFloat, CGFloat) = (38.5, 0.38, -150, 300, 3.6)
            for (at, name) in words.enumerated() where name != " " {
                let turn = (from + sweep * CGFloat(at) / CGFloat(words.count - 1)) * .pi / 180
                context.saveGState()
                context.translateBy(x: 50, y: 50)
                context.rotate(by: turn)
                context.translateBy(x: 0, y: -radius)
                context.scaleBy(x: scale, y: scale)
                context.translateBy(x: -10, y: 0)
                context.setLineWidth(stroke / scale)
                context.addPath(letter(name))
                context.strokePath()
                context.restoreGState()
            }
        }
    }()

    /// One letter of the seal in a box 20 wide and 24 tall from its top left,
    /// the desktop's strokes.
    private static func letter(_ name: Character) -> CGPath {
        let path = CGMutablePath()
        /// Half an ellipse from the top of its right side to the bottom,
        /// bulging right, around `center`.
        func bulge(_ center: CGPoint, rx: CGFloat, ry: CGFloat) {
            let turn = CGAffineTransform(translationX: center.x, y: center.y).scaledBy(x: rx / ry, y: 1)
            path.addArc(center: .zero, radius: ry, startAngle: -.pi / 2, endAngle: .pi / 2, clockwise: false,
                        transform: turn)
        }
        switch name {
        case "D":
            path.move(to: CGPoint(x: 0, y: 0)); path.addLine(to: CGPoint(x: 9, y: 0))
            bulge(CGPoint(x: 9, y: 12), rx: 11, ry: 12)
            path.addLine(to: CGPoint(x: 0, y: 24)); path.closeSubpath()
        case "R", "P":
            path.move(to: CGPoint(x: 0, y: 24)); path.addLine(to: CGPoint(x: 0, y: 0)); path.addLine(to: CGPoint(x: 12, y: 0))
            bulge(CGPoint(x: 12, y: 7), rx: 7, ry: 7)
            path.addLine(to: CGPoint(x: 0, y: 14))
            if name == "R" { path.move(to: CGPoint(x: 10, y: 14)); path.addLine(to: CGPoint(x: 20, y: 24)) }
        case "O":
            path.addEllipse(in: CGRect(x: 0, y: 0, width: 20, height: 24))
        case "T":
            path.move(to: CGPoint(x: 0, y: 0)); path.addLine(to: CGPoint(x: 20, y: 0))
            path.move(to: CGPoint(x: 10, y: 0)); path.addLine(to: CGPoint(x: 10, y: 24))
        case "B":
            path.move(to: CGPoint(x: 0, y: 0)); path.addLine(to: CGPoint(x: 11, y: 0))
            bulge(CGPoint(x: 11, y: 6), rx: 6, ry: 6)
            path.addLine(to: CGPoint(x: 0, y: 12))
            path.move(to: CGPoint(x: 11, y: 12)); path.addLine(to: CGPoint(x: 12, y: 12))
            bulge(CGPoint(x: 12, y: 18), rx: 6, ry: 6)
            path.addLine(to: CGPoint(x: 0, y: 24)); path.closeSubpath()
        case "E":
            path.move(to: CGPoint(x: 16, y: 0)); path.addLine(to: CGPoint(x: 0, y: 0))
            path.addLine(to: CGPoint(x: 0, y: 24)); path.addLine(to: CGPoint(x: 16, y: 24))
            path.move(to: CGPoint(x: 0, y: 12)); path.addLine(to: CGPoint(x: 12, y: 12))
        default:
            break
        }
        return path
    }
}
