import SignedKit
import UIKit

/// Says what another model costs in the middle of a turn, and asks from when it counts. The shared rules make its words and buttons
/// (`ModelChoosing`). It stands over the creature panel, whose picker keeps the old model marked until something has been sent.
final class ModelChangeSheet: UIViewController, UIAdaptivePresentationControllerDelegate {
    private(set) var content: ModelChoosing.Sheet
    private let onPress: (ModelChoosing.Button.ID) -> Void
    private let scroll = UIScrollView()
    private let heading = PaperText.label("", header: true)
    private var rows: [Row] = []
    private var buttons: [PaperButton] = []
    private var measuredHeight: CGFloat = 320

    /// A swipe down, a tap beside the sheet and the escape key press the button that changes nothing. Whoever presents the sheet also
    /// takes it away.
    init(_ content: ModelChoosing.Sheet, onPress: @escaping (ModelChoosing.Button.ID) -> Void) {
        self.content = content
        self.onPress = onPress
        super.init(nibName: nil, bundle: nil)
        PaperSheetStyle.apply(to: self, detents: [PaperSheetStyle.fittedDetent { [weak self] in self?.measuredHeight ?? 320 }])
        presentationController?.delegate = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func show(_ content: ModelChoosing.Sheet) {
        guard content != self.content else { return }
        let said = self.content.lines
        self.content = content
        guard isViewLoaded else { return }
        rebuild()
        // The costs come after the sheet, so VoiceOver has read a sheet without them.
        if content.lines != said, !content.lines.isEmpty {
            UIAccessibility.post(notification: .announcement, argument: content.lines.map { CauseText().string($0.says) }.joined(separator: " "))
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = PaperPalette.paper
        view.accessibilityIdentifier = "model-change-sheet"
        scroll.alwaysBounceVertical = false
        scroll.contentInsetAdjustmentBehavior = .never
        view.addSubview(scroll)
        scroll.addSubview(heading)
        rebuild()
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (sheet: Self, _) in sheet.view.setNeedsLayout() }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        becomeFirstResponder()
        UIAccessibility.post(notification: .screenChanged, argument: heading)
    }

    private func rebuild() {
        heading.attributedText = CauseText().attributed(content.title)
        rows.forEach { $0.removeFromSuperview() }
        rows = content.lines.map(Row.init)
        rows.forEach(scroll.addSubview)
        // A button stays the same view while only its words change, so a press that has begun still counts.
        let old = zip(buttons, shownPresses).map { ($0, $1) }
        buttons = content.buttons.map { button in
            let title = CauseText().string(button.title)
            let view = old.first { $0.1.id == button.id && $0.1.filled == button.filled }?.0
                ?? PaperButton(title, style: .init(kind: button.filled ? .primary : .quiet)) { [weak self] in self?.onPress(button.id) }
            view.title = title
            view.note = button.below.isEmpty ? nil : button.below.map { CauseText().string($0) }.joined(separator: "\n")
            return view
        }
        for (view, _) in old where !buttons.contains(where: { $0 === view }) { view.removeFromSuperview() }
        for view in buttons where view.superview == nil { scroll.addSubview(view) }
        shownPresses = content.buttons
        view.setNeedsLayout()
    }

    private var shownPresses: [ModelChoosing.Button] = []

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        scroll.setFrameKeepingBounce(view.safeAreaLayoutGuide.layoutFrame)
        guard scroll.bounds.width > 0 else { return }
        let height = lay(width: scroll.bounds.width)
        scroll.contentSize = CGSize(width: scroll.bounds.width, height: height)
        if abs(measuredHeight - height) > 0.5 {
            measuredHeight = height
            sheetPresentationController?.animateChanges { [sheetPresentationController] in sheetPresentationController?.invalidateDetents() }
        }
    }

    /// Puts everything below one another and gives back how tall it is.
    private func lay(width: CGFloat) -> CGFloat {
        let category = traitCollection.preferredContentSizeCategory
        let side: CGFloat = 20, inside = max(1, width - 2 * side)
        var y: CGFloat = 28
        heading.font = PaperSheetStyle.titleFont(category)
        let title = ceil(heading.sizeThatFits(CGSize(width: inside, height: .greatestFiniteMagnitude)).height)
        heading.frame = CGRect(x: side, y: y, width: inside, height: title)
        y += title + 16
        for row in rows {
            let height = row.lay(width: inside, category: category)
            row.frame = CGRect(x: side, y: y, width: inside, height: height)
            y += height + 10
        }
        y += rows.isEmpty ? 6 : 12
        for (index, button) in buttons.enumerated() {
            let height = button.measuredSize(width: inside, category: category).height
            button.frame = CGRect(x: side, y: y, width: inside, height: height)
            y += height + (index == buttons.count - 1 ? 16 : 10)
        }
        return y
    }

    /// One line behind a dot, or behind a spinner while the costs are on their way.
    private final class Row: UIView {
        private let says: SharedSentence
        private let words = PaperText.label("")
        private let dot = UIView()
        private let spinner: UIActivityIndicatorView?

        init(_ line: ModelChoosing.Line) {
            says = line.says
            spinner = line.kind == .reading ? UIActivityIndicatorView(style: .medium) : nil
            super.init(frame: .zero)
            dot.backgroundColor = line.kind == .cost ? PaperPalette.inkFaint : PaperPalette.amber
            dot.layer.cornerRadius = 3
            dot.isHidden = spinner != nil
            addSubview(dot)
            addSubview(words)
            if let spinner {
                spinner.color = PaperPalette.inkSoft
                spinner.isAccessibilityElement = false
                spinner.startAnimating()
                addSubview(spinner)
            }
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { nil }

        func lay(width: CGFloat, category: UIContentSizeCategory) -> CGFloat {
            let font = PaperText.font(.subheadline, category: category)
            words.attributedText = CauseText().attributed(says, [.font: font, .foregroundColor: PaperPalette.ink])
            let indent: CGFloat = spinner == nil ? 18 : 28, first = PaperText.lineHeight(font)
            let height = ceil(words.sizeThatFits(CGSize(width: width - indent, height: .greatestFiniteMagnitude)).height)
            words.frame = CGRect(x: indent, y: 0, width: width - indent, height: height)
            dot.frame = CGRect(x: 2, y: first / 2 - 3, width: 6, height: 6)
            spinner?.center = CGPoint(x: 10, y: first / 2)
            return height
        }
    }

    // MARK: Closing

    override var canBecomeFirstResponder: Bool { true }

    override var keyCommands: [UIKeyCommand]? {
        [UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(close))]
    }

    @objc private func close() {
        if let way = content.wayOut { onPress(way) }
    }

    override func accessibilityPerformEscape() -> Bool {
        close()
        return true
    }

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) { close() }
}
