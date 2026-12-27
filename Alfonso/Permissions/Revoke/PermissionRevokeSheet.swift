import UIKit

/// Asks on which computers a permission is taken away when it counts on several. The person isn't asked to verify who
/// they are, because taking access away never needs that.
final class PermissionRevokeSheet: MenuScrollPage {
    private let question: PermissionRevokeQuestion
    private let revoke: (PermissionRevokeQuestion.Choice) -> Void
    private var chosen = 0
    private var measuredHeight: CGFloat = 400
    private var isOver = false

    init(_ question: PermissionRevokeQuestion, revoke: @escaping (PermissionRevokeQuestion.Choice) -> Void) {
        self.question = question
        self.revoke = revoke
        super.init()
    }

    required init?(coder: NSCoder) { nil }
    override var sides: CGFloat { 22 }
    override var topPadding: CGFloat { 28 }
    override var bottomPadding: CGFloat { 16 }
    override var scrollsUnderBottomSafeArea: Bool { false }

    func present(from presenter: UIViewController, animated: Bool = true) {
        PaperSheetStyle.apply(to: self, detents: [PaperSheetStyle.fittedDetent { [weak self] in self?.measuredHeight ?? 400 }])
        // On an iPad it's a form in the middle of the window, which takes its height from here and not from the detent.
        modalPresentationStyle = .formSheet
        preferredContentSize = CGSize(width: Self.confirmationForm.width, height: measuredHeight)
        presenter.present(self, animated: animated)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        scroll.alwaysBounceVertical = false
    }

    override func refresh() {
        super.refresh()
        let height = scroll.contentSize.height
        guard height > 0, abs(height - measuredHeight) > 0.5 else { return }
        measuredHeight = height
        preferredContentSize.height = height
        sheetPresentationController?.invalidateDetents()
    }

    override func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        let body = PaperText.font(.subheadline, category: category)
        let choice = question.choices[chosen]
        var boxes = [
            MenuBox.text(PermissionRevokeWords.title, PaperSheetStyle.titleFont(category), PaperPalette.ink, width: width, header: true),
            MenuBox.text(question.sentence, body, PaperPalette.inkSoft, width: width).inset(top: 10),
        ]
        boxes += question.details.map { MenuBox.text($0, body, PaperPalette.inkSoft, width: width).inset(top: 2) }
        let rows = question.choices.indices.map { row($0, width: width, category: category) }
        boxes.append(MenuBox.column(rows, gap: 0, width: width).card(.paper).inset(top: 16))
        if choice.isEverywhere {
            boxes.append(MenuBox.text(PermissionRevokeWords.offline, PaperText.font(.footnote, category: category), PaperPalette.amber, width: width)
                .inset(top: 12))
        }
        boxes.append(button(choice, width: width, category: category).inset(top: 20))
        boxes.append(MenuBox.capsule(String(localized: .Permissions.cancel), font: PaperText.font(.body, category: category, weight: .semibold), width: width, fullWidth: true) {
            [weak self] in self?.dismiss(animated: true)
        }.inset(top: 10))
        return boxes
    }

    private func row(_ index: Int, width: CGFloat, category: UIContentSizeCategory) -> MenuBox {
        let choice = question.choices[index], isChosen = index == chosen
        let mark = MenuBox.icon(isChosen ? "largecircle.fill.circle" : "circle", size: PaperText.font(.title3, category: category).pointSize,
                                color: isChosen ? PaperPalette.ink : PaperPalette.inkFaint)
        // At the largest sizes the circle stands above the words, which then have room for "computers" in one piece.
        let isStacked = category.isAccessibilityCategory
        let inside = max(1, width - 32), textWidth = isStacked ? inside : max(1, inside - mark.size.width - 12)
        let words = MenuBox.column([
            .text(choice.title, PaperText.font(.body, category: category, weight: .semibold), PaperPalette.ink, width: textWidth),
            .text(choice.detail, PaperText.font(.footnote, category: category), PaperPalette.inkSoft, width: textWidth),
        ], gap: 2)
        let content = (isStacked ? MenuBox.column([mark, words], gap: 6) : MenuBox.line([mark, words], gap: 12, centered: false))
            .inset(x: 16, top: 12, bottom: 12, width: width)
        let button = content.action(choice.title, value: choice.detail) { [weak self] in self?.choose(index) }
        return MenuBox(size: button.size) {
            let view = button.make()
            if isChosen { view.accessibilityTraits.insert(.selected) }
            guard index > 0 else { return view }
            let line = UIView(frame: CGRect(x: 16, y: 0, width: inside, height: 1 / max(1, UITraitCollection.current.displayScale)))
            line.backgroundColor = PaperPalette.hairline.withAlphaComponent(0.55)
            line.isUserInteractionEnabled = false
            view.addSubview(line)
            return view
        }
    }

    private func button(_ choice: PermissionRevokeQuestion.Choice, width: CGFloat, category: UIContentSizeCategory) -> MenuBox {
        // White on the light theme's red, and the reverse on the dark theme's paler one.
        let words = MenuBox.text(choice.button, PaperText.font(.body, category: category, weight: .semibold), PaperPalette.onAmber,
                                 width: width - 36, alignment: .center)
        let content = words.inset(top: 14, bottom: 14, width: width, centered: true)
        return content.card(.init(radius: content.size.height / 2, fill: PaperPalette.brick, border: .init(width: 0, color: .clear), shadow: nil))
            .action(choice.button) { [weak self] in
                guard let self, !isOver else { return }
                isOver = true
                revoke(choice)
                dismiss(animated: true)
            }
    }

    private func choose(_ index: Int) {
        guard index != chosen else { return }
        chosen = index
        refresh()
    }
}
