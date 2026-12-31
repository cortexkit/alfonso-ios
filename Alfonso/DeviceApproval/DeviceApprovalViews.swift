import Observation
import UIKit

@MainActor
enum DeviceApprovalDrawing {
    static let body = AskPageProse.body.font
    static let title = PaperText.font(22, weight: .semibold, design: .rounded)
    static let lane = PaperText.font(16, weight: .semibold, design: .rounded)
    static let action = PaperText.font(15, weight: .semibold, design: .rounded)
    static let meta = PaperText.font(12, weight: .medium, design: .rounded, monoDigits: true)
    static let codeFont = UIFont.monospacedSystemFont(ofSize: 24, weight: .semibold)
    static let largeCodeFont = UIFont.monospacedSystemFont(ofSize: 38, weight: .semibold)

    static func text(_ text: String, _ font: UIFont = body, _ color: UIColor = PaperPalette.ink,
                     width: CGFloat, lines: Int = 0, header: Bool = false) -> MenuBox {
        MenuBox.text(text, font, color, width: width, lines: lines, header: header, bodyLeading: font == body)
    }

    /// `sentence` puts the name into its words. When the whole takes more than two lines,
    /// the end of the name is left out, and VoiceOver still reads all of it.
    static func named(_ name: String,
                      in sentence: (String) -> String = { String(localized: .DeviceApproval.callsItself(name: $0)) },
                      font: UIFont = body, width: CGFloat) -> MenuBox {
        let complete = sentence(name)
        var shown = name
        let glyphs = Array(name)
        var display = complete
        let scale = max(1, UITraitCollection.current.displayScale)
        let twoLines = 2 * (font.lineHeight * scale).rounded(.up) / scale
        if PaperText.size(complete, font: font, width: width).height > twoLines {
            var low = 0
            var high = glyphs.count
            while low < high {
                let middle = (low + high + 1) / 2
                let candidate = sentence(String(glyphs.prefix(middle)) + "…")
                if PaperText.size(candidate, font: font, width: width).height <= twoLines { low = middle }
                else { high = middle - 1 }
            }
            shown = String(glyphs.prefix(low)) + "…"
            display = sentence(shown)
        }
        // The name may repeat a word of the sentence, which has the name at its end in English.
        let emphasized = (display as NSString).range(of: shown, options: [.backwards, .literal])
        let original = text(display, font, PaperPalette.inkSoft, width: width, lines: 2)
        return MenuBox(size: original.size) {
            let label = original.make() as! UILabel
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineBreakMode = .byWordWrapping
            let attributed = NSMutableAttributedString(string: display, attributes: [
                .font: font, .foregroundColor: PaperPalette.inkSoft, .paragraphStyle: paragraph,
            ])
            if emphasized.location != NSNotFound {
                attributed.addAttribute(.foregroundColor, value: PaperPalette.ink, range: emphasized)
            }
            label.lineBreakMode = .byWordWrapping
            label.attributedText = attributed
            label.accessibilityLabel = complete
            return label
        }
    }

    static func marked(_ text: String, symbol: String, font: UIFont = body, color: UIColor,
                       width: CGFloat, lines: Int = 0) -> MenuBox {
        let icon = MenuBox.icon(symbol, size: font.pointSize, color: color)
        let gap: CGFloat = 8
        let label = self.text(text, font, color, width: width - icon.size.width - gap, lines: lines)
        let scale = max(1, UITraitCollection.current.displayScale)
        let trailingLeading = scale == 2 ? 0.5 : 0
        let box = MenuBox.positioned([(icon, CGPoint(x: 0, y: max(0, (font.lineHeight - icon.size.height) / 2))),
            (label, CGPoint(x: icon.size.width + gap, y: 0))], width: icon.size.width + gap + label.size.width,
            height: max(icon.size.height, label.size.height) + trailingLeading)
        return MenuBox(size: box.size) {
            let row = DeviceApprovalMarkedLine(leading: symbol == "arrow.triangle.swap" ? 1.67 : 1.33)
            let content = box.make()
            content.frame = CGRect(origin: .zero, size: box.size)
            row.addSubview(content)
            row.isAccessibilityElement = true
            row.accessibilityTraits = .staticText
            row.accessibilityLabel = text
            return row
        }
    }

    static func progress(_ text: String, width: CGFloat, gap: CGFloat = 12, category: UIContentSizeCategory) -> MenuBox {
        let spinner = MenuBox.spinner(PaperPalette.inkSoft, category: category)
        let box = MenuBox.line([spinner, self.text(text, body, PaperPalette.inkSoft, width: width - spinner.size.width - gap)], gap: gap)
            .combined(text, traits: .updatesFrequently)
        return MenuBox(size: box.size) {
            let view = box.make()
            view.accessibilityValue = "1"
            return view
        }
    }

    static func code(_ code: String, font: UIFont, width: CGFloat) -> MenuBox {
        let natural = PaperText.size(code, font: font, width: .greatestFiniteMagnitude, wraps: false)
        let scale = max(1, UITraitCollection.current.displayScale)
        let fitted = font.withSize(font.pointSize * max(0.6, min(1, (width - 1.5) / max(1, natural.width))))
        let base = MenuBox.text(code, fitted, PaperPalette.ink, width: width, lines: 1, selectable: true)
        let leading: CGFloat = font == codeFont ? 0.15 : 0
        let size = CGSize(width: base.size.width, height: ((fitted.lineHeight + leading) * scale).rounded() / scale)
        return MenuBox(size: size) {
            let view = base.make()
            view.accessibilityLabel = code.map { $0 == "-" ? "," : String($0) }.joined(separator: " ")
            return view
        }
    }

    static func highlightedCode(_ code: String, width: CGFloat, inset: CGFloat, vertical: CGFloat, radius: CGFloat) -> MenuBox {
        self.code(code, font: largeCodeFont, width: width - inset * 2)
            .inset(top: vertical, bottom: vertical, width: width, centered: true)
            .card(.warm(radius: radius, fill: PaperPalette.amberWash, border: .init(width: 0.75, color: PaperPalette.amberLine)))
    }

    static func button(_ title: String, width: CGFloat, destructive: Bool = false, fullWidth: Bool = false,
                       enabled: Bool = true, action: @escaping () -> Void = {}) -> MenuBox {
        let font = self.action
        let natural = PaperText.size(title, font: font, width: .greatestFiniteMagnitude, wraps: false)
        let size = CGSize(width: fullWidth ? width : min(width, PaperText.drawingWidth(natural.width) + 32), height: 38)
        return MenuBox(size: size) {
            let button = DeviceApprovalCapsule(title, destructive: destructive, action: action)
            button.setAvailable(enabled)
            return button
        }
    }

    static func working(_ controls: MenuBox, _ working: Bool) -> MenuBox {
        guard working else { return controls }
        let spinner = MenuBox.spinner(PaperPalette.ink)
        return MenuBox(size: controls.size) {
            let container = controls.make()
            let indicator = spinner.make()
            indicator.isUserInteractionEnabled = false
            indicator.accessibilityElementsHidden = true
            indicator.frame = CGRect(origin: CGPoint(x: (controls.size.width - spinner.size.width) / 2,
                                                       y: (controls.size.height - spinner.size.height) / 2), size: spinner.size)
            container.addSubview(indicator)
            return container
        }
    }

    static func frame(_ rows: [MenuBox], waiting: Bool, symbol: String, width: CGFloat) -> MenuBox {
        let content = MenuBox.column(rows, gap: 12, width: width - 36).inset(x: 18, top: 18, bottom: 18, width: width)
        return MenuBox(size: content.size) {
            let glyph = UIImageView(image: UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 150)))
            glyph.tintColor = PaperPalette.amber.withAlphaComponent(waiting ? 0.10 : 0.04)
            glyph.accessibilityElementsHidden = true
            let canvas = UIView()
            canvas.clipsToBounds = true
            let size = glyph.image?.size ?? .zero
            glyph.frame = CGRect(x: content.size.width - size.width + 26, y: content.size.height - size.height + 30,
                                 width: size.width, height: size.height)
            canvas.addSubview(glyph)
            let foreground = content.make()
            foreground.frame = CGRect(origin: .zero, size: content.size)
            canvas.addSubview(foreground)
            canvas.accessibilityElements = [foreground]
            return PaperSurface(style: .warm(radius: 18,
                border: .init(width: 0.75, color: waiting ? PaperPalette.amberLine : PaperPalette.hairline)), content: canvas)
        }
    }
}

private final class DeviceApprovalMarkedLine: UIView {
    private let leading: CGFloat

    init(leading: CGFloat) {
        self.leading = leading
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { nil }

    override var accessibilityFrame: CGRect {
        get {
            UIAccessibility.convertToScreenCoordinates(
                CGRect(x: leading, y: 0, width: max(0, bounds.width - leading), height: bounds.height), in: self)
        }
        set {}
    }
}

@MainActor
final class DeviceApprovalCapsule: UIButton {
    private let stroke: UIColor

    init(_ title: String, destructive: Bool, symbol: String? = nil, action: @escaping () -> Void) {
        stroke = destructive ? PaperPalette.brick.withAlphaComponent(0.45) : PaperPalette.inkFaint.withAlphaComponent(0.6)
        super.init(frame: .zero)
        setTitle(title, for: .normal)
        accessibilityLabel = VerificationWords.accessibilityLabel(for: title, symbol: symbol)
        setTitleColor(destructive ? PaperPalette.brick : PaperPalette.ink, for: .normal)
        titleLabel?.font = DeviceApprovalDrawing.action
        titleLabel?.adjustsFontSizeToFitWidth = true
        titleLabel?.minimumScaleFactor = 0.8
        contentEdgeInsets = .init(top: 0, left: 16, bottom: 0, right: 16)
        if let symbol {
            setImage(UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(font: DeviceApprovalDrawing.action)), for: .normal)
            tintColor = destructive ? PaperPalette.brick : PaperPalette.ink
            imageEdgeInsets = .init(top: 0, left: -6, bottom: 0, right: 0)
        }
        backgroundColor = PaperPalette.card
        layer.borderWidth = 1
        layer.cornerCurve = .continuous
        addAction(UIAction { _ in action() }, for: .touchUpInside)
    }

    required init?(coder: NSCoder) { nil }

    func setAvailable(_ enabled: Bool) {
        isEnabled = enabled
        alpha = enabled ? 1 : 0.35
    }

    override var isHighlighted: Bool {
        didSet { if isEnabled { alpha = isHighlighted ? 0.6 : 1 } }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = bounds.height / 2
        layer.borderColor = stroke.resolvedColor(with: traitCollection).cgColor
    }
}

@MainActor
struct DeviceApprovalCardContent {
    let presentation: DeviceApprovalCardPresentation
    var isWorking = false
    var pendingSymbol: String? = nil
    var tap: (DeviceApprovalCardPresentation.Button) -> Void = { _ in }

    func box(width: CGFloat) -> MenuBox {
        typealias Draw = DeviceApprovalDrawing
        let w = max(1, width - 36)
        var rows = [Draw.text(presentation.title, Draw.lane, width: w, header: true)]
        if let name = presentation.deviceName { rows.append(Draw.named(name, width: w)) }
        if let summary = presentation.summary { rows.append(Draw.text(summary, width: w)) }
        if let code = presentation.code {
            rows.append(.column([.section(String(localized: .DeviceApproval.codeHeading), width: w), Draw.code(code, font: Draw.codeFont, width: w)], gap: 2))
        }
        if !presentation.rows.isEmpty {
            let labelWidth = presentation.rows.map { Draw.text($0.label, Draw.meta, width: w).size.width }.max() ?? 0
            let firstWidth = min(labelWidth, w * 0.42)
            let parts = presentation.rows.map { row -> MenuBox in
                let label = Draw.text(row.label, Draw.meta, PaperPalette.inkSoft, width: firstWidth)
                let value = Draw.text(row.value, width: w - firstWidth - 14)
                let offset = max(0, Draw.body.ascender - Draw.meta.ascender)
                return .positioned([(label, CGPoint(x: 0, y: offset)), (value, CGPoint(x: firstWidth + 14, y: 0))],
                                   width: w, height: max(label.size.height + offset, value.size.height))
            }
            rows.append(.column(parts, gap: 4, width: w))
        }
        if let deadline = presentation.deadline {
            var parts = [Draw.marked(deadline, symbol: "clock", font: Draw.action, color: PaperPalette.amber, width: w)]
            if let hold = presentation.holdNote {
                parts.append(Draw.text(hold, Draw.meta, PaperPalette.inkSoft, width: w - 26).inset(x: 26, width: w))
            }
            rows.append(.column(parts, gap: 3, width: w))
        }
        if let predecessor = presentation.predecessor {
            rows.append(Draw.marked(predecessor, symbol: "arrow.triangle.swap", color: PaperPalette.brick, width: w, lines: 2))
        }
        let note = presentation.note.map { Draw.marked($0, symbol: "info.circle", color: PaperPalette.inkSoft, width: w) }
        if let note, !presentation.isNoteBelowActions { rows.append(note) }
        if let notice = presentation.notice {
            rows.append(Draw.marked(notice, symbol: "exclamationmark.triangle", color: PaperPalette.brick, width: w))
        }
        if let resolved = presentation.resolved { rows.append(Draw.text(resolved, width: w)) }
        if !presentation.actions.isEmpty {
            let actions = presentation.actions.map { item in
                Draw.button(item.title, width: w, destructive: item.isDestructive, enabled: !isWorking) { tap(item.button) }
            }
            let gaps = 10 * CGFloat(actions.count - 1)
            let contentWidth = actions.reduce(0) { $0 + $1.size.width }
            let fraction = min(1, max(1, w - gaps) / max(1, contentWidth))
            let fitted = actions.map { action in MenuBox(size: .init(width: action.size.width * fraction, height: 38), make: action.make) }
            rows.append(Draw.working(.line(fitted, gap: 10), isWorking).inset(top: 2))
        }
        if let cancelNote = presentation.cancelNote { rows.append(Draw.text(cancelNote, Draw.meta, PaperPalette.inkSoft, width: w)) }
        if let note, presentation.isNoteBelowActions { rows.append(note) }
        let symbol = presentation.isResolved ? "checkmark.circle" : pendingSymbol
            ?? (presentation.linksAccounts ? "person.2" : "checkmark.shield")
        return Draw.frame(rows, waiting: !presentation.isResolved, symbol: symbol, width: width)
    }
}

@MainActor
struct DeviceApprovalKeyCard {
    let presentation: DeviceApprovalKeyPresentation

    func box(width: CGFloat) -> MenuBox {
        typealias Draw = DeviceApprovalDrawing
        let w = max(1, width - 36)
        let rows = [Draw.text(presentation.title, Draw.lane, width: w, header: true), Draw.text(presentation.body, width: w)]
        return Draw.frame(rows, waiting: false, symbol: "lock.slash", width: width)
    }
}

@MainActor
struct DeviceApprovalCardView {
    let subject: DeviceApprovalSubject
    let screen: DeviceApprovalScreenModel
    let now: Date
    var opening: DeviceApprovalPushOpening? = nil

    func box(width: CGFloat, presenter: UIViewController) -> MenuBox {
        content(presenter: presenter).box(width: width)
    }

    func content(presenter: UIViewController) -> DeviceApprovalCardContent {
        DeviceApprovalCardContent(presentation: screen.presentation(for: subject, now: now), isWorking: screen.isWorking(subject),
                                  tap: { [weak presenter] in tap($0, presenter: presenter) })
    }

    private func tap(_ button: DeviceApprovalCardPresentation.Button, presenter: UIViewController?) {
        switch button {
        case .approve: confirm(.approve, from: presenter)
        case .authorizeRemoval: confirm(.authorizeRemoval, from: presenter)
        case .cancel: Task { await screen.perform(.cancel, on: subject) }
        case .cancelRemoval: Task { await screen.perform(.cancelRemoval, on: subject) }
        case .vetoMerge: Task { await screen.perform(.vetoMerge, on: subject) }
        case .checkAgain: Task { await screen.checkAgain(subject) }
        }
    }

    private func confirm(_ action: DeviceApprovalAction, from presenter: UIViewController?) {
        guard let presenter, let confirmation = DeviceApprovalConfirmation.make(subject, action: action) else { return }
        let isCurrent: @MainActor () -> Bool = { [weak presenter] in
            guard screen.outcomes[subject.id] != .outcomeUnknown,
                  action != .authorizeRemoval || !screen.isAlsoJoining(subject) else { return false }
            if let opening, screen.model.pushOpening != opening { return false }
            if let list = presenter as? AttentionListController, !list.showsApprovalAccount(screen) { return false }
            return screen.pendingSubjects.contains { $0.id == subject.id && $0.displayedVersion == subject.displayedVersion }
        }
        guard isCurrent() else { return }
        let page = DeviceApprovalCodeCheckSheet(confirmation: confirmation,
             confirm: { entry in Task {
                 guard isCurrent() else { return }
                 await screen.perform(action, on: subject, codeEntry: entry)
             } },
             other: {
                 if confirmation.otherCancelsRequest { Task {
                     guard isCurrent() else { return }
                     await screen.perform(.cancel, on: subject)
                 } }
             }, isCurrent: isCurrent)
        Self.present(page, above: presenter, isCurrent: isCurrent)
    }

    private static func present(_ page: UIViewController, above owner: UIViewController, isCurrent: @escaping () -> Bool) {
        guard isCurrent(), owner.viewIfLoaded?.window != nil else { return }
        var top = owner
        while let parent = top.parent { top = parent }
        while let presented = top.presentedViewController { top = presented }
        if (top.isBeingDismissed || top.isBeingPresented), let coordinator = top.transitionCoordinator,
           coordinator.animate(alongsideTransition: nil, completion: { [weak owner] _ in
               if let owner { present(page, above: owner, isCurrent: isCurrent) }
           }) { return }
        top.present(page, animated: true)
    }
}

/// The account section is measured before it is mounted. Its cards are rebuilt only
/// when a drawn value changes, not merely when the account is read again.
final class DeviceApprovalAccountCards: UIView {
    private struct Card: Equatable {
        let id: String
        let version: String
        let content: DeviceApprovalCardPresentation
        let working: Bool
    }

    struct State {
        let now: Date
        let subjects: [DeviceApprovalSubject]
        let key: DeviceApprovalKeyPresentation?
        fileprivate let presentations: [DeviceApprovalCardPresentation]
        fileprivate let working: [Bool]

        @MainActor init(screen: DeviceApprovalScreenModel, now: Date) {
            self.now = now
            subjects = screen.pendingSubjects + screen.finished.map(\.subject)
            key = screen.keyPresentation
            presentations = subjects.map { screen.presentation(for: $0, now: now) }
            working = subjects.map { screen.isWorking($0) }
        }
    }

    private struct Layout: Equatable {
        let width: CGFloat
        let key: DeviceApprovalKeyPresentation?
        let cards: [Card]
    }
    let screen: DeviceApprovalScreenModel
    private var rendered: Layout?
    private(set) var viewsReconfigured = 0
    private(set) var contentHeight: CGFloat = 0

    init(screen: DeviceApprovalScreenModel) {
        self.screen = screen
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { nil }

    func prepare(width: CGFloat, state: State, presenter: UIViewController) {
        let subjects = state.subjects
        let key = state.key
        let layout = Layout(width: width, key: key,
            cards: subjects.indices.map { index in
                let subject = subjects[index]
                return Card(id: subject.id, version: subject.displayedVersion,
                            content: state.presentations[index], working: state.working[index])
            })
        guard layout != rendered else { return }
        rendered = layout
        viewsReconfigured += 1
        var boxes: [MenuBox] = []
        if let key {
            boxes.append(DeviceApprovalKeyCard(presentation: key).box(width: width))
        }
        boxes += subjects.map { DeviceApprovalCardView(subject: $0, screen: screen, now: state.now).box(width: width, presenter: presenter) }
        let column = MenuBox.column(boxes, gap: 10, width: width)
        let content = column.make()
        subviews.forEach { $0.removeFromSuperview() }
        addSubview(content)
        content.frame = CGRect(origin: .zero, size: column.size)
        accessibilityElements = [content]
        contentHeight = column.size.height
    }
}

@MainActor
extension DeviceApprovalDrawing {
    static func header(_ title: String, font: UIFont, width: CGFloat, close: @escaping () -> Void) -> MenuBox {
        let heading = text(title, font, width: width - 46, header: true)
        let button = MenuBox(size: CGSize(width: 38, height: 38)) {
            let icon = MenuBox.icon("xmark", size: 15, weight: .semibold, color: PaperPalette.ink)
            return icon.inset(top: (38 - icon.size.height) / 2, bottom: (38 - icon.size.height) / 2,
                              width: 38, centered: true)
                .card(.init(radius: 19, fill: PaperPalette.card, border: .init(width: 0.75, color: PaperPalette.hairline), shadow: nil))
                .action(String(localized: .DeviceApproval.verifyClose), perform: close).make()
        }
        let height = max(38, heading.size.height)
        return .positioned([(heading, CGPoint(x: 0, y: (height - heading.size.height) / 2)),
                            (button, CGPoint(x: width - 38, y: (height - 38) / 2))], width: width, height: height)
    }
}

/// Keep the code field mounted as the entry is regrouped and the warning changes.
final class DeviceApprovalCodeCheckSheet: UIViewController {
    let confirmation: DeviceApprovalConfirmation
    private let confirm: (String) -> Void
    private let other: () -> Void
    private let close: (() -> Void)?
    private let isCurrent: () -> Bool
    private let scroll = UIScrollView()
    private let keyboardEdge = UIView()
    private let fieldCard = PaperSurface(style: .init(radius: 18, fill: PaperPalette.card,
        border: .init(width: 0.75, color: PaperPalette.amberLine), shadow: .warm))
    let codeField = UITextField()
    private let heading = UIView()
    private let body = UIView()
    private let mismatch = UILabel()
    private let tail = UIView()
    private lazy var confirmButton = DeviceApprovalCapsule(confirmation.confirmTitle, destructive: confirmation.isDestructive,
                                                           symbol: DeviceOwnerCheck.current().symbol) { [weak self] in
        self?.confirmIfMatched()
    }
    private lazy var otherButton = DeviceApprovalCapsule(confirmation.otherTitle, destructive: false) { [weak self] in
        self?.finish(self?.other)
    }
    private var finishing = false
    private var isMismatch = false
    private var layoutWidth: CGFloat = 0
    private var headingHeight: CGFloat = 0
    private var bodyHeight: CGFloat = 0
    private var tailHeight: CGFloat = 0
    private(set) var codeEntry: String
    var canConfirm: Bool { confirmation.matches(codeEntry) }

    init(confirmation: DeviceApprovalConfirmation, confirm: @escaping (String) -> Void, other: @escaping () -> Void,
         close: (() -> Void)? = nil, codeEntry: String = "", isCurrent: @escaping () -> Bool = { true }) {
        self.confirmation = confirmation
        self.confirm = confirm
        self.other = other
        self.close = close
        self.isCurrent = isCurrent
        self.codeEntry = codeEntry
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .pageSheet
        sheetPresentationController?.detents = [.large()]
        sheetPresentationController?.prefersGrabberVisible = true
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = PaperPalette.paper
        scroll.contentInsetAdjustmentBehavior = .never
        view.addSubview(heading)
        view.addSubview(scroll)
        view.addSubview(confirmButton)
        view.addSubview(otherButton)
        scroll.addSubview(body)
        scroll.addSubview(fieldCard)
        scroll.addSubview(mismatch)
        scroll.addSubview(tail)
        scroll.accessibilityElements = [body, tail, codeField, mismatch]
        view.accessibilityElements = [heading, scroll, confirmButton, otherButton]
        fieldCard.addSubview(codeField)
        fieldCard.accessibilityElements = [codeField]
        codeField.font = DeviceApprovalDrawing.codeFont
        codeField.textColor = PaperPalette.ink
        codeField.placeholder = String(localized: .DeviceApproval.codePlaceholder)
        codeField.keyboardType = .numberPad
        codeField.textContentType = nil
        codeField.autocorrectionType = .no
        codeField.accessibilityLabel = confirmation.lead
        codeField.text = codeEntry
        codeField.addTarget(self, action: #selector(entryChanged), for: .editingChanged)
        mismatch.font = DeviceApprovalDrawing.body
        mismatch.textColor = PaperPalette.brick
        mismatch.numberOfLines = 0
        keyboardEdge.isUserInteractionEnabled = false
        keyboardEdge.accessibilityElementsHidden = true
        keyboardEdge.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(keyboardEdge)
        NSLayoutConstraint.activate([
            keyboardEdge.topAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
            keyboardEdge.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            keyboardEdge.widthAnchor.constraint(equalToConstant: 0), keyboardEdge.heightAnchor.constraint(equalToConstant: 0),
        ])
        updateEntry()
        observeRequest()
    }

    private func observeRequest() {
        let current = withObservationTracking { isCurrent() } onChange: { [weak self] in
            Task { @MainActor in self?.observeRequest() }
        }
        if !current { finish(nil) }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isBeingDismissed || presentingViewController == nil { clearEntry() }
    }

    @objc private func entryChanged() {
        let input = codeField.text ?? ""
        let end = codeField.selectedTextRange?.start ?? codeField.endOfDocument
        let offset = codeField.offset(from: codeField.beginningOfDocument, to: end)
        let digitOffset = input.utf16.prefix(max(0, offset)).filter { $0 != 45 }.count
        codeEntry = DeviceApprovalConfirmation.groupedEntry(input)
        if codeEntry != input {
            codeField.text = codeEntry
            var count = 0
            let index = codeEntry.utf16.prefix { unit in
                guard count < digitOffset else { return false }
                if unit != 45 { count += 1 }
                return true
            }.count
            if let caret = codeField.position(from: codeField.beginningOfDocument, offset: index) {
                codeField.selectedTextRange = codeField.textRange(from: caret, to: caret)
            }
        }
        updateEntry()
    }

    private func updateEntry() {
        let warning = confirmation.mismatchMessage(for: codeEntry)
        if warning != nil && !isMismatch { Haptics.play(.error) }
        isMismatch = warning != nil
        mismatch.text = warning
        mismatch.isHidden = warning == nil
        confirmButton.setAvailable(canConfirm && !finishing)
        view.setNeedsLayout()
    }

    func confirmIfMatched() {
        guard canConfirm, isCurrent() else { return }
        let entry = codeEntry
        finish { [confirm] in confirm(entry) }
    }

    private func finish(_ action: (() -> Void)?) {
        guard !finishing else { return }
        finishing = true
        clearEntry()
        // Dismiss the sheet before the phone can display its unlock prompt.
        if presentingViewController != nil {
            dismiss(animated: true, completion: action)
        } else {
            action?()
        }
    }

    private func clearEntry() {
        codeEntry = ""
        if isViewLoaded {
            codeField.text = nil
            updateEntry()
        }
    }

    override func accessibilityPerformEscape() -> Bool { finish(close); return true }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        typealias Draw = DeviceApprovalDrawing
        let safe = view.safeAreaLayoutGuide.layoutFrame
        let w = max(1, safe.width - 40)
        let x = safe.minX + 20
        if layoutWidth != w {
            layoutWidth = w
            headingHeight = mount(Draw.header(confirmation.title, font: Draw.title, width: w) { [weak self] in self?.finish(self?.close) }, in: heading)
            var boxes = [Draw.text(confirmation.lead, width: w)]
            if let code = confirmation.code {
                boxes.append(Draw.highlightedCode(code, width: w, inset: 18, vertical: 18, radius: 18))
            }
            bodyHeight = mount(.column(boxes, gap: 18, width: w), in: body)
            tailHeight = mount(.column((confirmation.deviceName.map { [Draw.named($0, width: w)] } ?? []) + [
                Draw.marked(confirmation.warning, symbol: "exclamationmark.triangle", color: PaperPalette.brick, width: w)],
                gap: 18, width: w), in: tail)
        }
        heading.frame = CGRect(x: x, y: safe.minY + 24, width: w, height: headingHeight)
        let bottom = min(safe.maxY, view.keyboardLayoutGuide.layoutFrame.minY) - 16
        otherButton.frame = CGRect(x: x, y: bottom - 38, width: w, height: 38)
        confirmButton.frame = otherButton.frame.offsetBy(dx: 0, dy: -48)
        let top = heading.frame.maxY + 18
        scroll.setFrameKeepingBounce(CGRect(x: x, y: top, width: w, height: max(0, confirmButton.frame.minY - 18 - top)))
        body.frame = CGRect(x: 0, y: 0, width: w, height: bodyHeight)
        let scale = max(1, traitCollection.displayScale)
        let fieldLineHeight: CGFloat = codeEntry.isEmpty ? 29 : (30.4 * scale).rounded() / scale
        let fieldHeight = 32 + fieldLineHeight
        fieldCard.frame = CGRect(x: 0, y: body.frame.maxY + 18, width: w, height: fieldHeight)
        codeField.frame = fieldCard.bounds.insetBy(dx: 16, dy: 16)
        var y = fieldCard.frame.maxY + 18
        if let warning = mismatch.text {
            let size = Draw.text(warning, Draw.body, PaperPalette.brick, width: w).size
            mismatch.frame = CGRect(origin: CGPoint(x: 0, y: y), size: size)
            y += size.height + 18
        }
        tail.frame = CGRect(x: 0, y: y, width: w, height: tailHeight)
        scroll.contentSize = CGSize(width: w, height: tail.frame.maxY)
    }

    private func mount(_ box: MenuBox, in container: UIView) -> CGFloat {
        container.subviews.forEach { $0.removeFromSuperview() }
        let content = box.make()
        container.addSubview(content)
        content.frame = CGRect(origin: .zero, size: box.size)
        container.accessibilityElements = [content]
        return box.size.height
    }
}

private extension DeviceApprovalSubject {
    var displayedVersion: String {
        switch self {
        case let .enrollment(card): card.stateVersion
        case let .removal(card): card.stateVersion
        case let .merge(card): card.stateVersion
        }
    }
}

/// A push is only a pointer. Only the verified opening in the model may
/// supply a card, and even then only the subject at its verified operation id.
final class DeviceApprovalOpeningSheet: UIViewController {
    private enum Content: Equatable {
        case checking
        case message(symbol: String, text: String)
        case card(id: String, version: String, presentation: DeviceApprovalCardPresentation, working: Bool)
    }

    private let screen: DeviceApprovalScreenModel
    private let close: () -> Void
    private let clock: AttentionClock
    private let heading = UIView()
    private let scroll = UIScrollView()
    private var now: Date
    private var ticker: Task<Void, Never>?
    private var previous: Content?
    private var layoutWidth: CGFloat = 0
    private var category: UIContentSizeCategory?
    private var headingHeight: CGFloat = 0
    private(set) var viewsReconfigured = 0
    #if DEBUG
    let clientIdentityAtConstruction: ObjectIdentifier?
    #endif

    init(screen: DeviceApprovalScreenModel, clock: AttentionClock = .live, client: AnyObject? = nil, close: @escaping () -> Void) {
        self.screen = screen
        self.clock = clock
        now = clock.now()
        self.close = close
        #if DEBUG
        clientIdentityAtConstruction = client.map(ObjectIdentifier.init)
        #endif
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .pageSheet
        sheetPresentationController?.prefersGrabberVisible = true
    }

    required init?(coder: NSCoder) { nil }
    deinit { ticker?.cancel() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = PaperPalette.paper
        scroll.showsVerticalScrollIndicator = false
        scroll.contentInsetAdjustmentBehavior = .never
        view.addSubview(heading)
        view.addSubview(scroll)
        view.accessibilityViewIsModal = true
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (controller: Self, _) in
            controller.view.setNeedsLayout()
        }
        observe()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard ticker == nil else { return }
        let sleep = clock.sleep
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                do { try await sleep(.seconds(60)) } catch { return }
                guard let self, !Task.isCancelled else { return }
                updateClock()
            }
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let safe = view.safeAreaLayoutGuide.layoutFrame
        let w = max(1, safe.width - 32)
        let sizeCategory = traitCollection.preferredContentSizeCategory
        if layoutWidth != w || category != sizeCategory {
            layoutWidth = w
            category = sizeCategory
            let box = DeviceApprovalDrawing.header(String(localized: .DeviceApproval.securityRequest), font: PaperText.font(.headline, category: sizeCategory, weight: .semibold),
                                                  width: w, close: close)
            heading.subviews.forEach { $0.removeFromSuperview() }
            let content = box.make()
            heading.addSubview(content)
            content.frame = CGRect(origin: .zero, size: box.size)
            heading.accessibilityElements = [content]
            headingHeight = box.size.height
            previous = nil
            refresh()
        }
        heading.frame = CGRect(x: safe.minX + 16, y: safe.minY + 24, width: w, height: headingHeight)
        let top = heading.frame.maxY + 18
        scroll.setFrameKeepingBounce(CGRect(x: heading.frame.minX, y: top, width: w, height: max(0, view.bounds.maxY - top)))
        scroll.contentInset.bottom = view.safeAreaInsets.bottom
    }

    func updateClock() {
        now = clock.now()
        refresh()
    }

    private func observe() {
        withObservationTracking { refresh() } onChange: { [weak self] in
            Task { @MainActor in self?.observe() }
        }
    }

    func refresh() {
        let opening = screen.model.pushOpening
        var subject: DeviceApprovalSubject?
        let next: Content
        switch opening?.phase {
        case .verifying?, nil:
            next = .checking
        case .verified(let cardID)?:
            if let cardID, let verified = screen.pendingSubject(cardID: cardID) ?? screen.finishedCard(cardID: cardID)?.subject {
                subject = verified
                next = .card(id: verified.id, version: verified.displayedVersion, presentation: screen.presentation(for: verified, now: now),
                             working: screen.isWorking(verified))
            } else {
                let ending = opening.flatMap { screen.model.noticeEndings[$0.noticeID] }
                if cardID != nil || ending != nil {
                    next = .message(symbol: "checkmark.circle", text: DeviceApprovalOpeningPresentation.settledLine(ending))
                } else {
                    next = .message(symbol: "wifi.exclamationmark", text: DeviceApprovalOpeningPresentation.unavailable)
                }
            }
        case .unavailable?:
            next = .message(symbol: "wifi.exclamationmark", text: DeviceApprovalOpeningPresentation.unavailable)
        }
        guard layoutWidth > 0, previous != next else { return }
        previous = next
        viewsReconfigured += 1
        let box: MenuBox
        switch next {
        case .checking:
            box = DeviceApprovalDrawing.progress(DeviceApprovalOpeningPresentation.checking,
                width: layoutWidth - 32, category: traitCollection.preferredContentSizeCategory)
                .inset(x: 16, top: 16, bottom: 16, width: layoutWidth)
        case let .message(symbol, text):
            box = DeviceApprovalDrawing.frame([DeviceApprovalDrawing.text(text, width: layoutWidth - 36)],
                                               waiting: false, symbol: symbol, width: layoutWidth)
        case .card:
            guard let subject else { return }
            box = DeviceApprovalCardView(subject: subject, screen: screen, now: now, opening: opening)
                .box(width: layoutWidth, presenter: self)
        }
        scroll.subviews.forEach { $0.removeFromSuperview() }
        let content = box.make()
        scroll.addSubview(content)
        content.frame = CGRect(origin: .zero, size: box.size)
        scroll.contentSize = box.size
        scroll.accessibilityElements = [content]
    }
}

/// A lost reply offers only a status read, never a second signature.
final class RemoveThisPhoneRow: UIViewController {
    enum Style { case capsule, settingsCard }

    private struct Layout: Equatable {
        let width: CGFloat
        let category: UIContentSizeCategory
        let outcome: DeviceApprovalActionOutcome?
        let working: Bool
        let isGrouped: Bool
    }

    private let screen: DeviceApprovalScreenModel
    private let style: Style
    private var current: Layout?
    private var width: CGFloat = 0
    private var sizeCategory = UIContentSizeCategory.large
    private var isGrouped = false
    private(set) var viewsReconfigured = 0

    init(screen: DeviceApprovalScreenModel, style: Style = .capsule) {
        self.screen = screen
        self.style = style
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        view.autoresizingMask = []
        observe()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if parent == nil {
            _ = measure(width: view.bounds.width, category: traitCollection.preferredContentSizeCategory)
        }
    }

    func measure(width: CGFloat, category: UIContentSizeCategory, inGroup: Bool = false) -> CGFloat {
        loadViewIfNeeded()
        self.width = width
        sizeCategory = category
        isGrouped = inGroup
        refresh()
        return preferredContentSize.height
    }

    private func observe() {
        withObservationTracking { refresh() } onChange: { [weak self] in
            Task { @MainActor in self?.observe() }
        }
    }

    private func refresh() {
        let layout = Layout(width: width, category: sizeCategory, outcome: screen.removePhoneOutcome,
                            working: screen.isRemovingPhone, isGrouped: isGrouped)
        guard width > 0, layout != current else { return }
        current = layout
        viewsReconfigured += 1
        let title = layout.outcome == .outcomeUnknown ? String(localized: .DeviceApproval.deviceCheckAgain) : DeviceApprovalRemovePhonePresentation.rowTitle
        let button: MenuBox = switch style {
        case .capsule: capsule(title, working: layout.working)
        case .settingsCard: settingsCard(title, working: layout.working)
        }
        var boxes = [button.action(title, enabled: !layout.working) { [weak self] in self?.tap() }]
        if let line = layout.outcome.flatMap(DeviceApprovalRemovePhonePresentation.outcomeLine) {
            let note = MenuBox.text(line, PaperText.font(.footnote, category: sizeCategory), .secondaryLabel,
                                    width: width, bodyLeading: true)
            boxes.append(note.inset(width: width, centered: true))
        }
        let box = MenuBox.column(boxes, gap: sizeCategory.isAccessibilityCategory ? 12 : 5, width: width)
        let content = box.make()
        view.subviews.forEach { $0.removeFromSuperview() }
        view.addSubview(content)
        content.frame = CGRect(origin: .zero, size: box.size)
        view.accessibilityElements = [content]
        if preferredContentSize != box.size { preferredContentSize = box.size }
    }

    private func capsule(_ title: String, working: Bool) -> MenuBox {
        let style = PaperButton.Style(kind: .danger)
        let font = PaperButton.font(sizeCategory, style: style)
        let available = width - 2 * style.horizontal - (working ? 32 : 0)
        let titleBox = MenuBox.text(title, font, style.ink, width: available, alignment: .center)
        let height = titleBox.size.height + 2 * style.vertical
        var contents: [(MenuBox, CGPoint)] = [(titleBox, CGPoint(x: style.horizontal, y: (height - titleBox.size.height) / 2))]
        if working {
            let spinner = MenuBox.spinner()
            contents.append((spinner, CGPoint(x: width - style.horizontal - spinner.size.width, y: (height - spinner.size.height) / 2)))
        }
        return MenuBox.positioned(contents, width: width, height: height)
            .card(.init(radius: height / 2, fill: PaperPalette.card, border: .init(width: 1, color: PaperPalette.brick.withAlphaComponent(0.45)), shadow: nil))
    }

    private func settingsCard(_ title: String, working: Bool) -> MenuBox {
        let spinner = working ? MenuBox.spinner(category: sizeCategory) : nil
        let row = SettingsRows.menuRow(title, icon: "iphone.slash", chevron: false, color: PaperPalette.brick,
            width: width - (spinner.map { $0.size.width + 12 } ?? 0), category: sizeCategory)
        var pieces = [(row, CGPoint.zero)]
        if let spinner {
            pieces.append((spinner, CGPoint(x: width - SettingsRows.inset - spinner.size.width,
                                            y: (row.size.height - spinner.size.height) / 2)))
        }
        let content = MenuBox.positioned(pieces, width: width, height: row.size.height)
        return isGrouped ? content : content.card(SettingsRows.cardStyle)
    }

    private func tap() {
        if screen.removePhoneOutcome == .outcomeUnknown {
            Task { await screen.checkPhoneRemoval() }
        } else if presentedViewController == nil {
            // The list has to be complete before the person is asked.
            Task {
                let losses = await screen.losses()
                guard presentedViewController == nil, view.window != nil else { return }
                present(RemoveThisPhoneSheet(losses: losses, isLastApprover: { [screen] in await screen.isLastApprover() },
                                             confirm: { [screen] in Task { await screen.removeThisPhone() } }), animated: true)
            }
        }
    }
}
