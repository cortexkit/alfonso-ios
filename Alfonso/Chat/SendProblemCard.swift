import UIKit

/// What the mark beside an unsent message opens: what went wrong, in plain
/// words, and what the reader can do about it. The technical wording sits
/// folded under Details, for someone reporting a problem.
final class SendProblemCard: UIView {
    struct Action: Identifiable {
        let id: String
        let title: String
        enum Role { case destructive }
        let role: Role?
        let isProminent: Bool
        let perform: @MainActor () -> Void
    }

    static let width: CGFloat = 300
    static let popoverTint = UIColor { traits in
        .white.withAlphaComponent(traits.userInterfaceStyle == .dark ? 0.12 : 0.5)
    }

    /// What the card offers for a message, in the order shown.
    enum ActionKind: Equatable {
        case tryNow, edit, sendAgain, delete

        /// A waiting message can be tried now; a refused one edited. A refused
        /// placement can be tried again while the computer still has the file
        /// and checks the folder. A share that may have arrived through the share
        /// sheet's own session can only be edited into a new message. A
        /// message that waits for a time a refusal named can't be tried
        /// sooner (`SendProblem.waitsForNamedTime`).
        static func offered(
            for kind: SendProblem.Kind, sendingAgainAllowed: Bool, canRetryPlacement: Bool = false,
            canTryNow: Bool = true, canEditWaiting: Bool = false
        ) -> [ActionKind] {
            switch kind {
            case .waiting: return (canTryNow ? [.tryNow] : []) + (canEditWaiting ? [.edit] : []) + [.delete]
            case .refused: return sendingAgainAllowed && canRetryPlacement ? [.sendAgain, .edit, .delete] : [.edit, .delete]
            case .notDelivered, .triesEnded: return sendingAgainAllowed ? [.sendAgain, .delete] : [.delete]
            case .agentMoving, .agentMoved: return sendingAgainAllowed ? [.sendAgain, .edit, .delete] : [.edit, .delete]
            case .uncertain: return sendingAgainAllowed ? [.sendAgain, .delete] : [.edit, .delete]
            case .waitingForAgentMove: return [.edit, .delete]
            }
        }
    }

    private(set) var problem: SendProblem
    private(set) var note: String?
    private(set) var actions: [Action]
    private let symbol = UIImageView()
    private let titleLabel = ProblemTitleLabel()
    private let explanation = UILabel()
    private let noteLabel = UILabel()
    private var buttons: [PaperButton] = []
    private let disclosure = ProblemDisclosure()
    private let detail = ProblemDetailText()
    private let scroll = UIScrollView()
    private let content = UIView()
    private(set) var showsDetail = false
    var onHeightChange: (() -> Void)?
    private var heightLimit: CGFloat = .greatestFiniteMagnitude

    init(problem: SendProblem, note: String?, actions: [Action]) {
        self.problem = problem
        self.note = note
        self.actions = actions
        super.init(frame: .zero)
        addSubview(scroll)
        scroll.addSubview(content)
        scroll.contentInsetAdjustmentBehavior = .never
        symbol.contentMode = .center
        titleLabel.icon = symbol
        noteLabel.textColor = .secondaryLabel
        for label in [titleLabel, explanation, noteLabel] {
            label.numberOfLines = 0
            content.addSubview(label)
        }
        content.addSubview(symbol)
        disclosure.addAction(UIAction { [weak self] _ in self?.toggleDetails() }, for: .touchUpInside)
        content.addSubview(disclosure)
        detail.backgroundColor = .clear
        detail.isEditable = false
        detail.isSelectable = true
        detail.isScrollEnabled = false
        detail.textColor = .secondaryLabel
        detail.textContainerInset = .zero
        detail.textContainer.lineFragmentPadding = 0
        content.addSubview(detail)
        fill()
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: Self, _) in
            view.setNeedsLayout()
            view.onHeightChange?()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    private func fill() {
        symbol.tintColor = problem.kind.markTint
        titleLabel.text = problem.title
        explanation.text = problem.explanation
        noteLabel.text = note
        detail.text = problem.detail
        for button in buttons { button.removeFromSuperview() }
        buttons = actions.map { action in
            let kind: PaperButton.Kind = action.role == .destructive ? .danger : (action.isProminent ? .primary : .quiet)
            return PaperButton(action.title, style: .init(kind: kind, compact: true)) { action.perform() }
        }
        for button in buttons { content.insertSubview(button, belowSubview: disclosure) }
    }

    /// Changes an open card in place, when what it's about has changed.
    func show(problem: SendProblem, note: String?, actions: [Action]) {
        let isOther = problem.title != self.problem.title
        (self.problem, self.note, self.actions) = (problem, note, actions)
        fill()
        setNeedsLayout()
        onHeightChange?()
        if isOther { UIAccessibility.post(notification: .layoutChanged, argument: titleLabel) }
    }

    private func toggleDetails() {
        showsDetail.toggle()
        setNeedsLayout()
        onHeightChange?()
    }

    static func height(problem: SendProblem, note: String?, actions: [Action], expanded: Bool, category: UIContentSizeCategory) -> CGFloat {
        Layout(problem: problem, note: note, actions: actions, expanded: expanded, category: category).height
    }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        measuredSize(category: traitCollection.preferredContentSizeCategory)
    }

    func measuredSize(category: UIContentSizeCategory) -> CGSize {
        let desired = Self.height(problem: problem, note: note, actions: actions, expanded: showsDetail, category: category)
        return CGSize(width: Self.width, height: min(desired, heightLimit))
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let category = traitCollection.preferredContentSizeCategory
        let layout = Layout(problem: problem, note: note, actions: actions, expanded: showsDetail, category: category)
        scroll.setFrameKeepingBounce(bounds)
        scroll.contentSize = CGSize(width: Self.width, height: max(bounds.height, layout.height))
        content.frame = CGRect(x: 0, y: 0, width: Self.width, height: layout.height)
        symbol.image = UIImage(systemName: "exclamationmark.circle.fill", withConfiguration: UIImage.SymbolConfiguration(font: layout.titleFont))
        symbol.frame = layout.icon
        titleLabel.font = layout.titleFont
        titleLabel.frame = layout.title
        explanation.font = layout.bodyFont
        explanation.frame = layout.explanation
        explanation.isHidden = layout.explanation.isEmpty
        noteLabel.font = layout.noteFont
        noteLabel.frame = layout.note
        noteLabel.isHidden = layout.note.isEmpty
        for (index, button) in buttons.enumerated() {
            button.frame = layout.actions[index]
        }
        disclosure.frame = layout.disclosure
        disclosure.isHidden = layout.disclosure.isEmpty
        disclosure.configure(font: layout.noteFont, expanded: showsDetail)
        detail.font = layout.detailFont
        detail.frame = layout.detail
        detail.isHidden = layout.detail.isEmpty
    }

    /// The popover is measured before presentation and keeps its lower edge
    /// next to the mark when the disclosure or text size changes.
    func present(from presenter: UIViewController, at mark: UIView, delegate: SendProblemPopoverDelegate) {
        // Match the lighter popover surface without replacing the system's
        // blur, rounded edge or shadow.
        backgroundColor = Self.popoverTint
        if let window = mark.window {
            let safe = window.safeAreaInsets
            // Keep tall cards inside the popover's safe-area margins.
            let wideTablet = window.traitCollection.userInterfaceIdiom == .pad && window.bounds.width > window.bounds.height
            heightLimit = max(1, window.bounds.height - safe.top - safe.bottom - (wideTablet ? 40 : 20))
        }
        let host = SendProblemCardHost(card: self)
        host.mark = mark
        host.modalPresentationStyle = .popover
        if let popover = host.popoverPresentationController {
            popover.sourceView = mark
            popover.permittedArrowDirections = []
            popover.delegate = delegate
        }
        host.measure(category: mark.traitCollection.preferredContentSizeCategory)
        presenter.present(host, animated: true)
    }
}

/// Hosts the send-problem card in its popover and keeps the card's bottom
/// edge just above the mark as the card's height changes, such as when
/// Details opens. A popover with no arrow is centred on its source
/// rectangle, so that rectangle moves with the card's height.
final class SendProblemCardHost: UIViewController {
    let card: SendProblemCard

    init(card: SendProblemCard) {
        self.card = card
        super.init(nibName: nil, bundle: nil)
        card.onHeightChange = { [weak self] in
            guard let self else { return }
            measure(category: self.card.traitCollection.preferredContentSizeCategory)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    override func loadView() { view = card }

    func measure(category: UIContentSizeCategory) {
        let size = card.measuredSize(category: category)
        guard size != preferredContentSize else { return }
        // Changing the anchor and the size separately can leave UIKit's old
        // transition view in front of the resized card.
        UIView.performWithoutAnimation {
            place(cardHeight: size.height)
            preferredContentSize = size
            presentationController?.containerView?.layoutIfNeeded()
        }
    }
    /// The space between the card's bottom edge and the mark.
    static let gap: CGFloat = 8

    weak var mark: UIView?

    func place(cardHeight: CGFloat) {
        guard let mark, cardHeight > 0 else { return }
        popoverPresentationController?.sourceRect = Self.sourceRect(above: mark.bounds, cardHeight: cardHeight)
    }

    /// The point, in the mark's coordinates, a card of `cardHeight` is
    /// centred on so that its bottom edge sits `gap` above the mark.
    static func sourceRect(above mark: CGRect, cardHeight: CGFloat) -> CGRect {
        CGRect(x: mark.midX, y: mark.minY - gap - cardHeight / 2, width: 0, height: 0)
    }
}

/// Keeps the send-problem card a popover on iPhone, where a popover would
/// otherwise become a full sheet, and reports when the reader closes it by
/// tapping outside.
@MainActor
final class SendProblemPopoverDelegate: NSObject, UIPopoverPresentationControllerDelegate {
    var onDismiss: (() -> Void)?

    func adaptivePresentationStyle(
        for controller: UIPresentationController, traitCollection: UITraitCollection
    ) -> UIModalPresentationStyle {
        .none
    }

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        onDismiss?()
    }
}

/// The mark beside a message that hasn't got through. Tapping it opens the
/// card that says why.
@MainActor
final class SendProblemMarkButton: UIButton {
    nonisolated static let side: CGFloat = 28
    static let accessibilityID = "sent-message-problem"

    init(problem: SendProblem) {
        super.init(frame: CGRect(x: 0, y: 0, width: Self.side, height: Self.side))
        var configuration = UIButton.Configuration.plain()
        configuration.image = UIImage(
            systemName: "exclamationmark.circle.fill",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 20, weight: .semibold))
        configuration.contentInsets = .zero
        self.configuration = configuration
        tintColor = problem.kind.markTint
        accessibilityLabel = problem.kind == .waitingForAgentMove ? problem.explanation : problem.title
        accessibilityHint = String(localized: .Chat.problemHint)
        accessibilityIdentifier = Self.accessibilityID
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }
}

private extension SendProblem.Kind {
    var markTint: UIColor { self == .refused ? PaperPalette.brick : PaperPalette.amber }
}

private extension SendProblemCard {
    @MainActor
    struct Layout {
        let titleFont: UIFont
        let bodyFont: UIFont
        let noteFont: UIFont
        let detailFont: UIFont
        let actionFont: UIFont
        let title: CGRect
        let icon: CGRect
        let explanation: CGRect
        let note: CGRect
        let actions: [CGRect]
        let disclosure: CGRect
        let detail: CGRect
        let height: CGFloat

        init(problem: SendProblem, note: String?, actions: [Action], expanded: Bool, category: UIContentSizeCategory) {
            titleFont = PaperText.font(.headline, category: category, weight: .semibold)
            bodyFont = PaperText.font(.subheadline, category: category)
            noteFont = PaperText.font(.footnote, category: category)
            detailFont = PaperText.font(.caption1, category: category, design: .monospaced)
            actionFont = PaperText.font(.body, category: category)
            let width = SendProblemCard.width - 32
            let iconWidth = titleFont.pointSize * 1.18
            let scale = ChatSideText.displayScale
            icon = CGRect(x: 16, y: 16, width: iconWidth, height: iconWidth)
            var y: CGFloat
            if category.isAccessibilityCategory {
                let titleSize = PaperText.size(problem.title, font: titleFont, width: width)
                title = CGRect(x: 16, y: icon.maxY + 8, width: width, height: titleSize.height)
                y = title.maxY
            } else {
                let titleSize = PaperText.size(problem.title, font: titleFont, width: width - iconWidth - 8)
                let titleLines = max(1, (titleSize.height / titleFont.lineHeight).rounded())
                let titleHeight = max(titleLines * ChatSideText.lineHeight(titleFont), iconWidth)
                title = CGRect(x: 24 + iconWidth, y: 16,
                               width: PaperText.drawingWidth(titleSize.width), height: titleSize.height)
                y = 16 + titleHeight
            }
            func textFrame(_ text: String?, font: UIFont, footnote: Bool = false) -> CGRect {
                guard let text, !text.isEmpty else { return .zero }
                y += 12
                let size = PaperText.size(text, font: font, width: width)
                let count = max(1, (size.height / font.lineHeight).rounded())
                let lineSpacing: CGFloat = category.isAccessibilityCategory ? 0 : 2
                let height = footnote && category.isAccessibilityCategory
                    ? count * ChatSideText.lineHeight(font) + (count - 1) / 2
                    : ceil((size.height + (count - 1) * lineSpacing) * scale - 0.00001) / scale
                let bounds = CGRect(x: 16, y: y, width: PaperText.drawingWidth(size.width), height: height)
                y += height
                return bounds
            }
            explanation = textFrame(problem.explanation, font: bodyFont)
            self.note = textFrame(note, font: noteFont, footnote: true)
            let buttonFont = actionFont
            let padding: CGFloat = category.isAccessibilityCategory ? 18 : 12
            func buttonHeight(for measured: CGSize) -> CGFloat {
                let lines = max(1, (measured.height / buttonFont.lineHeight).rounded())
                return lines * ChatSideText.lineHeight(buttonFont) + 14
            }
            if !actions.isEmpty { y += 12 }
            if category.isAccessibilityCategory {
                self.actions = actions.enumerated().map { index, action in
                    if index > 0 { y += 8 }
                    let measured = PaperText.size(action.title, font: buttonFont, width: width - 2 * padding)
                    let height = buttonHeight(for: measured)
                    defer { y += height }
                    return CGRect(x: 16, y: y, width: width, height: height)
                }
            } else {
                let natural = actions.map { PaperText.size($0.title, font: buttonFont, width: width).width }
                var available = width - CGFloat(max(0, actions.count - 1)) * 8
                var widths = Array(repeating: CGFloat.zero, count: actions.count)
                var heights = widths
                // Less flexible titles take their fitting width before the remaining
                // space is offered to actions with longer, more wrappable titles.
                for (placed, index) in actions.indices.sorted(by: { natural[$0] < natural[$1] }).enumerated() {
                    let offered = ceil(available / CGFloat(actions.count - placed) * scale) / scale
                    let measured = PaperText.size(actions[index].title, font: buttonFont, width: max(1, offered - 2 * padding))
                    widths[index] = min(offered, PaperText.drawingWidth(measured.width, scale: scale) + 2 * padding)
                    heights[index] = buttonHeight(for: measured)
                    available -= widths[index]
                }
                let actionHeight = heights.max() ?? 0
                let actionY = y
                var x: CGFloat = 16
                self.actions = zip(widths, heights).map { width, height in
                    defer { x += width + 8 }
                    return CGRect(x: x, y: actionY + (actionHeight - height) / 2, width: width, height: height)
                }
                y += actionHeight
            }
            if let raw = problem.detail, !raw.isEmpty {
                y += 12
                let line = ChatSideText.lineHeight(noteFont) + 8
                disclosure = CGRect(x: 16, y: y, width: width, height: line)
                y += line
                if expanded {
                    let size = PaperText.size(raw, font: detailFont, width: width)
                    let lines = max(1, (size.height / detailFont.lineHeight).rounded())
                    let extraLeading: CGFloat = category.isAccessibilityCategory ? 0.5 : 5 / 3
                    let detailHeight = lines * ChatSideText.lineHeight(detailFont) + (lines - 1) * extraLeading
                    detail = CGRect(x: 16, y: y, width: PaperText.drawingWidth(size.width, scale: scale), height: detailHeight)
                    y += detailHeight
                } else { detail = .zero }
            } else {
                disclosure = .zero
                detail = .zero
            }
            height = y + 16
        }
    }
}

private final class ProblemDetailText: UITextView {
    override var accessibilityLabel: String? {
        get { text }
        set { super.accessibilityLabel = newValue }
    }

    override var accessibilityValue: String? {
        get { nil }
        set { super.accessibilityValue = newValue }
    }
}

private final class ProblemTitleLabel: UILabel {
    weak var icon: UIView?

    override var accessibilityFrame: CGRect {
        get {
            guard let icon else { return super.accessibilityFrame }
            let inset = font.pointSize / 12
            return super.accessibilityFrame.union(icon.accessibilityFrame.insetBy(dx: inset, dy: inset))
        }
        set { super.accessibilityFrame = newValue }
    }
}

private final class ProblemDisclosure: UIControl {
    private let label = PaperText.label(String(localized: .Chat.problemDetails), color: .secondaryLabel)
    private let icon = UIImageView()

    init() {
        super.init(frame: .zero)
        addSubview(label)
        addSubview(icon)
        icon.contentMode = .center
        icon.tintColor = .label
        isAccessibilityElement = true
        accessibilityLabel = String(localized: .Chat.problemDetails)
        accessibilityTraits = .button
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    func configure(font: UIFont, expanded: Bool) {
        label.font = font
        icon.image = UIImage(systemName: expanded ? "chevron.down" : "chevron.right",
                             withConfiguration: UIImage.SymbolConfiguration(pointSize: font.pointSize, weight: .semibold))
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let side = bounds.height
        label.frame = CGRect(x: 0, y: 0, width: max(0, bounds.width - side), height: bounds.height)
        icon.frame = CGRect(x: bounds.width - side, y: 0, width: side, height: side)
    }

    override func accessibilityActivate() -> Bool { sendActions(for: .touchUpInside); return true }
}
