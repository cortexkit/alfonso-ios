import UIKit

/// The cell draws at the frames prepared off the main thread. Text or a wait
/// badge changing does not replace the other views in a visible row.
final class AgentBoardCell: AgentPageCell<AgentBoardRow.Action> {
    func configure(_ row: AgentBoardRow, tint: CreatureTint, scope: ChatLinkScope,
                   face: (String) -> UIImage?, openNote: @escaping (AgentPagePresentation.NeedsYouItem) -> Void,
                   perform: @escaping (AgentBoardRow.Action) -> Void) {
        if let note = row.note {
            showNote(note, before: row.before, width: row.width, height: row.bodyHeight, open: openNote)
            return
        }
        let hint: String? = switch row.action {
        case .lane(_, let opens): opens ? String(localized: .Home.boardLaneOpens) : String(localized: .Home.boardLaneFolds)
        case .item(_, let opens): opens ? String(localized: .Home.boardNoteOpens) : String(localized: .Home.boardNoteFolds)
        default: nil
        }
        draw(width: row.width, height: row.bodyHeight, before: row.before, pieces: row.pieces,
             card: row.card, radius: row.radius, tabs: row.id == .tabs, action: row.action,
             accessibility: row.accessibility, hint: hint, tint: tint, scope: scope, face: face,
             button: { piece, action in
                 switch action {
                 case .ask:
                     if case .shape = piece.content { return (.init(), piece.accessibilityLabel, false) }
                     return (.init(), piece.accessibilityLabel ?? String(localized: .Home.boardOpenAsk), true)
                  case .tab(let tab): return (.init(selected: piece.content == .capsule(.accent)), piece.accessibilityLabel ?? tab.title, false)
                  case .endQuiet: return (.init(), piece.accessibilityLabel, false)
                 default: return (.init(), nil, true)
                 }
             }, perform: perform)
    }
}

/// Draws rows at the prepared geometry, so the collection never asks a
/// visible cell to size itself. Board and details pass their own actions.
class AgentPageCell<Action: Equatable>: UICollectionViewCell {
    typealias Piece = AgentPagePiece<Action>
    typealias Button = (Piece, Action) -> (AgentPageButtonStyle, String?, Bool)
    private let canvas = UIView()
    private var strip: UIScrollView?
    private let back = AgentBoardRowBackground()
    private let rowAction = BoardRowButton()
    private var noteView: NeedsYouNoteView?
    private var parts: [(Piece, UIView)] = []
    private var tint: CreatureTint?
    private var tabWidth: CGFloat?
    private weak var scope: ChatLinkScope?
    var creatureRole = CreatureAnchor.Role.board
    var drawsCardShadow = false

    var creatureAnchor: CreatureAnchor? { parts.lazy.compactMap { $0.1 as? CreatureAnchor }.first }

    override init(frame: CGRect) {
        super.init(frame: frame)
        canvas.clipsToBounds = false
        back.isUserInteractionEnabled = false
        canvas.addSubview(back)
        contentView.addSubview(canvas)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func preferredLayoutAttributesFitting(_ layoutAttributes: UICollectionViewLayoutAttributes) -> UICollectionViewLayoutAttributes {
        layoutAttributes
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        tabWidth = nil
    }

    func showNote(_ note: AgentBoardRow.Note, before: CGFloat, width: CGFloat, height: CGFloat,
                  open: @escaping (AgentPagePresentation.NeedsYouItem) -> Void) {
        canvas.isHidden = true
        tabWidth = nil
        strip?.isHidden = true
        let noteView = self.noteView ?? NeedsYouNoteView()
        self.noteView = noteView
        if noteView.superview == nil { contentView.addSubview(noteView) }
        let content = NeedsYouNoteView.Content(item: note.item, question: note.question, age: note.age)
        noteView.frame = CGRect(x: 0, y: before, width: width, height: min(height, NeedsYouNoteView.height(content, width: width)))
        noteView.configure(content, width: width, open: open)
    }

    func updateNoteAge(_ age: String?) { noteView?.updateAge(age) }

    func draw(width: CGFloat, height: CGFloat, before: CGFloat, pieces: [Piece],
              card: AgentBoardRow.Position?, radius: CGFloat, tabs: Bool = false, action: Action?,
              accessibility: String?, hint: String? = nil, tint: CreatureTint, scope: ChatLinkScope, stripWidth: CGFloat? = nil,
              face: (String) -> UIImage? = { _ in nil }, button: Button,
              perform: @escaping (Action) -> Void) {
        noteView?.removeFromSuperview()
        canvas.isHidden = false
        if let stripWidth, stripWidth > width {
            let scroll = strip ?? UIScrollView()
            if strip == nil {
                strip = scroll
                scroll.showsHorizontalScrollIndicator = false
                scroll.contentInsetAdjustmentBehavior = .never
                contentView.addSubview(scroll)
            }
            if canvas.superview !== scroll { scroll.addSubview(canvas) }
            scroll.isHidden = false
            scroll.setFrameKeepingBounce(CGRect(x: 0, y: before, width: width, height: height))
            scroll.contentSize = CGSize(width: stripWidth, height: height)
            canvas.frame = CGRect(origin: .zero, size: scroll.contentSize)
        } else {
            strip?.removeFromSuperview()
            strip = nil
            if canvas.superview !== contentView { contentView.addSubview(canvas) }
            canvas.frame = CGRect(x: 0, y: before, width: width, height: height)
        }
        back.frame = canvas.bounds
        back.style = card.map { .card($0, radius: radius, shadow: drawsCardShadow) }
        if card == .whole, tabs { back.style = .tabs }
        back.isHidden = back.style == nil
        let paletteChanged = self.tint != tint
        let scopeChanged = self.scope !== scope
        let slidesSelection = tabs && tabWidth == width
        tabWidth = tabs ? width : nil
        self.tint = tint
        self.scope = scope

        rowAction.removeFromSuperview()
        while parts.count > pieces.count { parts.removeLast().1.removeFromSuperview() }
        for (index, piece) in pieces.enumerated() {
            if index < parts.count {
                let (previous, element) = parts[index]
                if let pill = element as? AgentPageTabPill, piece.content == .tabSelection {
                    pill.move(to: piece.frame, animated: slidesSelection)
                } else {
                    element.frame = piece.frame
                }
                if previous.content == piece.content, previous.action == piece.action,
                   previous.accessibilityLabel == piece.accessibilityLabel, previous.buttonStyle == piece.buttonStyle, !paletteChanged {
                    if scopeChanged, let linked = element as? SelectableMarkdownTextView { linked.linkScope = scope }
                    continue
                }
                let view = make(piece, reusing: element, tint: tint, scope: scope, face: face, button: button, perform: perform)
                if view !== element {
                    element.removeFromSuperview()
                    canvas.insertSubview(view, at: index + 1)
                }
                parts[index] = (piece, view)
            } else {
                let view = make(piece, reusing: nil, tint: tint, scope: scope, face: face, button: button, perform: perform)
                canvas.addSubview(view)
                parts.append((piece, view))
            }
        }
        if let action {
            rowAction.frame = canvas.bounds
            rowAction.press = { perform(action) }
            rowAction.accessibilityLabel = accessibility ?? pieces.filter { !$0.isDecorative }.compactMap { piece in
                if case let .text(text, _, _, _, _, _) = piece.content { return text }
                if case let .label(text, _, _, _, _, _) = piece.content { return text }
                if case let .prose(prose) = piece.content { return prose.string }
                if case let .limitedProse(prose, _) = piece.content { return prose.string }
                if case let .richLabel(prose, _) = piece.content { return prose.string }
                if case let .shellMark(mark) = piece.content { return mark.text }
                return nil
            }.joined(separator: ", ")
            rowAction.isAccessibilityElement = true
            // Below every part: words and pictures let a tap through to it, and a button in the row keeps its own. The parts stay in
            // the order in which they are drawn, so that a button's background doesn't cover the words that stand on it.
            canvas.insertSubview(rowAction, aboveSubview: back)
        }
        rowAction.accessibilityHint = hint
        for case let (_, text as SelectableMarkdownTextView) in parts {
            let taps = text.gestureRecognizers?.lazy.compactMap { $0 as? TapBesideLinks }.first
            guard let action else { taps.map(text.removeGestureRecognizer); continue }
            let recognizer = taps ?? TapBesideLinks()
            if taps == nil { text.addGestureRecognizer(recognizer) }
            recognizer.press = { perform(action) }
        }
        for (index, piece) in pieces.enumerated() {
            let view = parts[index].1
            if !(view is CreatureAnchor) { view.alpha = 1 }
            if view is UILabel { view.isAccessibilityElement = action == nil && !tabs && !piece.isDecorative }
        }
    }

    func replaceClockText(_ text: String, at index: Int) {
        guard parts.indices.contains(index), let label = parts[index].1 as? UILabel,
              let old = label.attributedText, old.string != text, old.length > 0 else { return }
        label.attributedText = NSAttributedString(string: text, attributes: old.attributes(at: 0, effectiveRange: nil))
        updateRowAccessibility()
    }

    func replaceShellMark(_ mark: ShellsWording.Mark, at index: Int) {
        guard parts.indices.contains(index), let view = parts[index].1 as? AgentPageShellMark, let tint,
              view.update(mark, tint: tint) else { return }
        updateRowAccessibility()
    }

    private func updateRowAccessibility() {
        guard rowAction.superview != nil else { return }
        rowAction.accessibilityLabel = parts.filter { !$0.0.isDecorative }.compactMap { (_, view) in
            if let mark = view as? AgentPageShellMark { return mark.mark?.text }
            return (view as? UILabel)?.text ?? (view as? SelectableMarkdownTextView)?.text
        }.joined(separator: ", ")
    }

    func connectCreatureConcealment() {
        guard let anchor = creatureAnchor else { return }
        anchor.onConcealedChange = { [weak self, weak anchor] hidden in
            let reveal = {
                for (_, view) in self?.parts ?? [] where view !== anchor { view.alpha = hidden ? 0 : 1 }
            }
            if hidden { reveal() } else { UIView.animate(withDuration: 0.3, animations: reveal) }
        }
        for (_, view) in parts where view !== anchor { view.alpha = anchor.isConcealed ? 0 : 1 }
    }

    private func make(_ piece: Piece, reusing old: UIView?, tint: CreatureTint, scope: ChatLinkScope,
                      face: (String) -> UIImage?, button style: Button, perform: @escaping (Action) -> Void) -> UIView {
        typealias Ink = AgentBoardRow.Ink
        let element: UIView
        if let action = piece.action {
            let button = old as? BoardRowButton ?? BoardRowButton()
            button.press = { perform(action) }
            let (description, label, filled) = style(piece, action)
            button.accessibilityLabel = label
            button.accessibilityHint = description.hint
            button.accessibilityTraits = description.selected ? [.button, .selected] : .button
            button.backgroundColor = filled ? Ink.wash.color(tint) : .clear
            if filled {
                button.layer.cornerRadius = piece.frame.height / 2
            }
            element = button
        } else {
            switch piece.content {
            case let .text(text, font, ink, lines, spacing, alignment):
                let label = old as? UILabel ?? UILabel()
                let paragraph = NSMutableParagraphStyle()
                paragraph.lineSpacing = spacing
                paragraph.alignment = alignment
                paragraph.lineBreakMode = lines == 0 ? .byWordWrapping : .byTruncatingTail
                var attributes: [NSAttributedString.Key: Any] = [
                    .font: font.ui, .foregroundColor: ink.color(tint), .paragraphStyle: paragraph,
                ]
                if font == .section { attributes[.kern] = 1.1 }
                label.numberOfLines = lines
                label.attributedText = NSAttributedString(string: text, attributes: attributes)
                element = label
            case let .label(text, font, ink, lines, mode, struck):
                let label = old as? UILabel ?? UILabel()
                var attributes: [NSAttributedString.Key: Any] = [.font: font.ui, .foregroundColor: ink.color(tint)]
                if struck { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
                label.numberOfLines = lines
                label.lineBreakMode = mode
                label.attributedText = NSAttributedString(string: text, attributes: attributes)
                element = label
            case let .prose(text):
                let linked = old as? SelectableMarkdownTextView ?? SelectableMarkdownTextView()
                linked.linkScope = scope
                linked.textContainer.maximumNumberOfLines = 0
                linked.textContainer.lineBreakMode = .byWordWrapping
                linked.setLinkedText(text, retention: .transient)
                element = linked
            case let .limitedProse(text, lines):
                let linked = old as? SelectableMarkdownTextView ?? SelectableMarkdownTextView()
                linked.linkScope = scope
                linked.textContainer.maximumNumberOfLines = lines
                linked.textContainer.lineBreakMode = .byTruncatingTail
                linked.setLinkedText(text, retention: .transient)
                element = linked
            case let .richLabel(text, lines):
                let label = old as? UILabel ?? UILabel()
                label.numberOfLines = lines
                label.lineBreakMode = .byTruncatingTail
                label.attributedText = text
                element = label
            case let .shellMark(mark):
                let label = old as? AgentPageShellMark ?? AgentPageShellMark()
                label.update(mark, tint: tint)
                element = label
            case let .symbol(name, size, ink, bold, weight):
                let image = old as? UIImageView ?? UIImageView()
                image.contentMode = .center
                image.image = UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(
                    pointSize: size, weight: weight ?? (bold ? .bold : .medium)))
                image.tintColor = ink.color(tint)
                element = image
            case let .creature(breathes, quiet):
                let anchor = old as? CreatureAnchor ?? CreatureAnchor(role: creatureRole)
                anchor.update(breathes: breathes)
                anchor.setQuietMark(quiet)
                element = anchor
            case let .quietGlyph(mark):
                let glyph = old as? QuietMarkView ?? QuietMarkView(disc: false)
                glyph.update(mark)
                element = glyph
            case let .face(id):
                let image = old as? UIImageView ?? UIImageView()
                image.contentMode = .scaleAspectFit
                image.tintColor = Ink.soft.color(tint)
                image.image = face(id) ?? UIImage(systemName: "hourglass", withConfiguration: UIImage.SymbolConfiguration(pointSize: 10))
                element = image
            case .spinner:
                let spinner = old as? UIActivityIndicatorView ?? UIActivityIndicatorView(style: .medium)
                spinner.startAnimating()
                element = spinner
            case let .line(ink, alpha):
                let line = BoardRowFill()
                line.backgroundColor = ink.color(tint).withAlphaComponent(alpha)
                element = line
            case let .capsule(ink):
                if ink == .card || ink == .wash {
                    let chip = old as? AgentBoardRowBackground ?? AgentBoardRowBackground()
                    chip.style = ink == .card ? .tabs : .answer
                    element = chip
                } else {
                    let chip = old as? BoardRowFill ?? BoardRowFill()
                    chip.backgroundColor = ink.color(tint).withAlphaComponent(ink == .accent ? 0.14 : 1)
                    chip.layer.cornerRadius = piece.frame.height / 2
                    chip.layer.cornerCurve = .continuous
                    chip.clipsToBounds = true
                    element = chip
                }
            case .tabSelection:
                let pill = old as? AgentPageTabPill ?? AgentPageTabPill()
                pill.backgroundColor = Ink.accent.color(tint).withAlphaComponent(0.14)
                element = pill
            case .iconBack:
                let icon = old as? BoardRowFill ?? BoardRowFill()
                icon.layer.cornerCurve = .continuous
                icon.layer.cornerRadius = 10
                icon.backgroundColor = Ink.paper.color(tint)
                element = icon
            case let .shape(ink, alpha, radius, stroke, strokeAlpha, shadow, strokeWidth):
                let shape = old as? AgentPageShape ?? AgentPageShape()
                shape.fill = ink.color(tint).withAlphaComponent(alpha)
                shape.stroke = stroke.map { $0.color(tint).withAlphaComponent(strokeAlpha) }
                shape.strokeWidth = strokeWidth
                shape.layer.cornerRadius = radius
                shape.hasShadow = shadow
                element = shape
            case .bubble:
                let bubble = old as? AgentBoardRowBackground ?? AgentBoardRowBackground()
                bubble.style = .bubble
                element = bubble
            case let .dot(tone):
                let dot = old as? BoardRowDot ?? BoardRowDot()
                dot.set(bead: tone == .working ? .done : tone == .away ? .pending : .waitingElsewhere, tint: tint, pulses: tone == .working)
                element = dot
            case .liveDot:
                let dot = old as? AgentPageLiveDot ?? AgentPageLiveDot()
                dot.color = Ink.accent.color(tint)
                element = dot
            case let .bead(bead):
                let mark = old as? BoardRowMark ?? BoardRowMark()
                mark.set(bead: bead, tint: tint)
                element = mark
            }
            element.isUserInteractionEnabled = element is SelectableMarkdownTextView
        }
        if piece.action == nil { element.accessibilityLabel = piece.accessibilityLabel }
        element.frame = piece.frame
        return element
    }
}

/// Both tab bars keep one pill at a stable drawing index. The explicit layer
/// animation works even when the collection applies a nonanimated snapshot.
final class AgentPageTabPill: UIView {
    static let animationKey = "tab-selection"

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        NotificationCenter.default.addObserver(self, selector: #selector(reduceMotionChanged),
            name: UIAccessibility.reduceMotionStatusDidChangeNotification, object: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = bounds.height / 2
        layer.cornerCurve = .continuous
    }

    func move(to destination: CGRect, animated: Bool, reduceMotion: Bool = UIAccessibility.isReduceMotionEnabled) {
        if reduceMotion { layer.removeAnimation(forKey: Self.animationKey) }
        guard frame != destination else { return }
        let current = layer.presentation() ?? layer
        let position = current.position
        let bounds = current.bounds
        layer.removeAnimation(forKey: Self.animationKey)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        frame = destination
        CATransaction.commit()
        guard animated, !reduceMotion, window != nil else { return }
        func spring(_ key: String, from: Any, to: Any) -> CASpringAnimation {
            let animation = CASpringAnimation(keyPath: key)
            animation.preferredFrameRateRange = AppFrameRate.standard
            animation.stiffness = 600
            animation.damping = 37
            animation.fromValue = from
            animation.toValue = to
            animation.duration = animation.settlingDuration
            return animation
        }
        let positionSpring = spring("position", from: position, to: layer.position)
        let boundsSpring = spring("bounds", from: bounds, to: layer.bounds)
        let movement = CAAnimationGroup()
        movement.preferredFrameRateRange = AppFrameRate.standard
        movement.animations = [positionSpring, boundsSpring]
        movement.duration = positionSpring.settlingDuration
        movement.speed = Float(movement.duration / 0.28)
        layer.add(movement, forKey: Self.animationKey)
    }

    @objc private func reduceMotionChanged() {
        if UIAccessibility.isReduceMotionEnabled { layer.removeAnimation(forKey: Self.animationKey) }
    }
}

/// Uses the same growing halo as the work sheet's SwiftUI live mark. The
/// dot stays solid and the compositor runs the halo without another layout.
final class AgentPageLiveDot: UIView {
    let halo = PulseHaloView()
    var color: UIColor = .clear { didSet { updateMotion() } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        addSubview(halo)
        NotificationCenter.default.addObserver(self, selector: #selector(updateMotion),
            name: UIAccessibility.reduceMotionStatusDidChangeNotification, object: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = bounds.height / 2
        halo.frame = bounds
    }

    func configureHalo(reduceMotion: Bool) {
        backgroundColor = color
        halo.configure(color: color, alpha: 0.3, scale: 2, animates: !reduceMotion)
    }

    @objc private func updateMotion() { configureHalo(reduceMotion: UIAccessibility.isReduceMotionEnabled) }
}

private final class AgentPageShellMark: UILabel {
    private(set) var mark: ShellsWording.Mark?
    private var tint: CreatureTint?

    @discardableResult func update(_ mark: ShellsWording.Mark, tint: CreatureTint) -> Bool {
        guard self.mark != mark || self.tint != tint else { return false }
        self.mark = mark
        self.tint = tint
        let tone: AgentBoardRow.Ink = switch mark.tone {
        case .running: .accent
        case .quiet: .faint
        case .succeeded: .moss
        case .failed: .brick
        case .neutral: .hairline
        }
        let ink: AgentBoardRow.Ink = mark.tone == .running ? .normal : .soft
        let font = AgentBoardRow.Font.meta.ui
        // A mark and its clock share a right-aligned line, so longer elapsed
        // times move the dot without measuring or resizing the row.
        let markText = NSMutableAttributedString(string: "●", attributes: [
            .font: UIFont.systemFont(ofSize: 10), .foregroundColor: tone.color(tint), .baselineOffset: 0.5,
        ])
        if !mark.text.isEmpty {
            markText.append(NSAttributedString(string: "  " + mark.text, attributes: [.font: font, .foregroundColor: ink.color(tint)]))
        }
        textAlignment = .right
        lineBreakMode = .byTruncatingTail
        attributedText = markText
        return true
    }
}

private final class AgentPageShape: UIView {
    var fill: UIColor = .clear { didSet { updateColors() } }
    var stroke: UIColor? { didSet { updateColors() } }
    var strokeWidth: CGFloat = 0.75 { didSet { updateColors() } }
    var hasShadow = false { didSet { if hasShadow != oldValue { setNeedsLayout() } } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        layer.cornerCurve = .continuous
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: AgentPageShape, _) in self.updateColors() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.shadowOpacity = hasShadow ? 0.045 : 0
        layer.shadowRadius = 10
        layer.shadowOffset = CGSize(width: 0, height: 3)
        layer.shadowPath = hasShadow ? UIBezierPath(roundedRect: bounds, cornerRadius: layer.cornerRadius).cgPath : nil
    }

    private func updateColors() {
        backgroundColor = fill
        layer.borderWidth = stroke == nil ? 0 : strokeWidth
        layer.borderColor = stroke?.resolvedColor(with: traitCollection).cgColor
    }
}

private final class BoardRowButton: UIButton {
    var press: (() -> Void)?

    init() {
        super.init(frame: .zero)
        addTarget(self, action: #selector(tapped), for: .touchUpInside)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    @objc private func tapped() { press?() }
}

/// A text with links lies above its row's button, so that a link can be tapped. This gives the row every tap that isn't on a link.
private final class TapBesideLinks: UITapGestureRecognizer, UIGestureRecognizerDelegate {
    var press: (() -> Void)?

    init() {
        super.init(target: nil, action: nil)
        addTarget(self, action: #selector(tapped))
        delegate = self
    }

    @objc private func tapped() { press?() }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard let text = view as? SelectableMarkdownTextView else { return false }
        return !text.hasLink(at: touch.location(in: text))
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
}

private final class BoardRowFill: UIView {}

/// The dot before a Fonso's state. Only the mark inside it pulses: an animation of this view's own opacity would keep it in sight
/// while its row is hidden, such as beside the creature that travels between two pages.
private final class BoardRowDot: UIView {
    private let mark = BoardRowMark()

    override init(frame: CGRect) {
        super.init(frame: frame)
        addSubview(mark)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        mark.frame = bounds
    }

    func set(bead: AgentPagePresentation.Bead, tint: CreatureTint, pulses: Bool) {
        mark.set(bead: bead, tint: tint)
        mark.layer.removeAnimation(forKey: "pulse")
        guard pulses, !UIAccessibility.isReduceMotionEnabled else { return }
        let animation = CABasicAnimation(keyPath: "opacity")
        animation.preferredFrameRateRange = AppFrameRate.standard
        animation.fromValue = 1
        animation.toValue = 0.55
        animation.duration = 0.9
        animation.autoreverses = true
        animation.repeatCount = .infinity
        mark.layer.add(animation, forKey: "pulse")
    }
}

private final class BoardRowMark: UIView {
    private var tint: CreatureTint = .neutral
    private var bead: AgentPagePresentation.Bead = .pending

    func set(bead: AgentPagePresentation.Bead, tint: CreatureTint) {
        self.bead = bead
        self.tint = tint
        setNeedsDisplay()
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: BoardRowMark, _) in self.setNeedsDisplay() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func draw(_ rect: CGRect) {
        typealias Ink = AgentBoardRow.Ink
        func fill(_ ink: Ink, inset: CGFloat = 0, alpha: CGFloat = 1) {
            ink.color(tint).withAlphaComponent(alpha).setFill()
            UIBezierPath(ovalIn: bounds.insetBy(dx: inset, dy: inset)).fill()
        }
        func ring(_ ink: Ink, ratio: CGFloat, dash: Bool = false) {
            let line = bounds.width * ratio
            let path = UIBezierPath(ovalIn: bounds.insetBy(dx: line / 2, dy: line / 2))
            path.lineWidth = line
            if dash { path.setLineDash([2, 2], count: 2, phase: 0) }
            ink.color(tint).setStroke()
            path.stroke()
        }
        switch bead {
        case .done: fill(.accent)
        case .active: ring(.accent, ratio: 0.16); fill(.accent, inset: bounds.width * 0.3)
        case .waitingOnYou: fill(.amber)
        case .waitingElsewhere: fill(.faint, alpha: 0.55)
        case .pending: ring(.faint, ratio: 0.14)
        case .overdue: fill(.brick, alpha: 0.12); ring(.brick, ratio: 0.16)
        case .unknown: ring(.faint, ratio: 1 / bounds.width, dash: true)
        }
    }
}

private final class AgentBoardRowBackground: UIView {
    enum Style {
        case card(AgentBoardRow.Position, radius: CGFloat, shadow: Bool), bubble, tabs, answer
    }
    var style: Style? { didSet { setNeedsDisplay(); setNeedsLayout() } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        contentMode = .redraw
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: AgentBoardRowBackground, _) in
            self.setNeedsDisplay()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        let path: UIBezierPath
        switch style {
        case .bubble:
            path = speechPath()
            layer.shadowOpacity = 0.05
            layer.shadowRadius = 12
            layer.shadowOffset = CGSize(width: 0, height: 4)
        case .tabs:
            path = UIBezierPath(roundedRect: bounds, cornerRadius: bounds.height / 2)
            layer.shadowOpacity = 0.06
            layer.shadowRadius = 10
            layer.shadowOffset = CGSize(width: 0, height: 3)
        case let .card(.whole, radius, true):
            path = UIBezierPath(roundedRect: bounds, cornerRadius: radius)
            layer.shadowOpacity = 0.045
            layer.shadowRadius = 10
            layer.shadowOffset = CGSize(width: 0, height: 3)
        default:
            layer.shadowOpacity = 0
            layer.shadowPath = nil
            return
        }
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowPath = path.cgPath
    }

    private func speechPath() -> UIBezierPath {
        // Leave room inside the drawing surface for the tail on the left.
        let body = CGRect(x: 10.375, y: 0.375, width: max(0, bounds.width - 10.75), height: max(0, bounds.height - 0.75))
        return UIBezierPath(cgPath: SpeechBubbleShape().outline(in: body))
    }

    override func draw(_ rect: CGRect) {
        guard let style else { return }
        let path: UIBezierPath
        let fill: UIColor
        let stroke: UIColor
        typealias Palette = AgentPagePalette.UIColors
        switch style {
        case let .card(position, radius, _):
            var area = bounds.insetBy(dx: 0.375, dy: 0.375)
            var corners: UIRectCorner = []
            if position == .whole || position == .first { corners.formUnion([.topLeft, .topRight]) }
            else { area.origin.y -= 1; area.size.height += 1 }
            if position == .whole || position == .last { corners.formUnion([.bottomLeft, .bottomRight]) }
            else { area.size.height += 1 }
            path = UIBezierPath(roundedRect: area, byRoundingCorners: corners, cornerRadii: CGSize(width: radius, height: radius))
            fill = Palette.card
            stroke = Palette.hairline
        case .bubble:
            path = speechPath()
            fill = Palette.card
            stroke = Palette.hairline
        case .tabs:
            path = UIBezierPath(roundedRect: bounds.insetBy(dx: 0.375, dy: 0.375), cornerRadius: bounds.height / 2)
            fill = Palette.card
            stroke = Palette.hairline
        case .answer:
            path = UIBezierPath(roundedRect: bounds.insetBy(dx: 0.375, dy: 0.375), cornerRadius: bounds.height / 2)
            fill = Palette.amberWash
            stroke = Palette.amberLine
        }
        fill.setFill()
        stroke.setStroke()
        path.lineWidth = 0.75
        path.fill()
        path.stroke()
    }
}
