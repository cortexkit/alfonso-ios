import UIKit

/// Asks before this phone removes itself from its account, and lists what
/// exists nowhere else and would be lost with it.
final class RemoveThisPhoneSheet: UIViewController, UIScrollViewDelegate {
    private struct Layout: Equatable {
        let width: CGFloat
        let category: UIContentSizeCategory
        let isLastApprover: Bool
    }

    private let losses: AccountLosses
    private let confirm: () -> Void
    private let keep: () -> Void
    private let heading = UIView()
    private let scroll = UIScrollView()
    private let topFade = PaperScrollFade(edge: .top, color: PaperPalette.paper)
    private let bottomFade = PaperScrollFade(edge: .bottom, color: PaperPalette.paper)
    /// Asks the account. Until it has answered, or for five seconds at most, the button that removes waits.
    private let askLastApprover: (() async -> Bool)?
    private let spinner = UIActivityIndicatorView(style: .medium)
    private(set) var isAsking: Bool
    private var isLastApprover = false
    private var finishing = false
    private var current: Layout?
    private var headingSize = CGSize.zero
    private var listSize = CGSize.zero
    private var buttonHeight: CGFloat = 38
    /// How tall the sheet has to be to show everything.
    private(set) var neededHeight: CGFloat = 300
    private lazy var confirmButton = DeviceApprovalCapsule(DeviceApprovalRemovePhonePresentation.confirmTitle, destructive: true) { [weak self] in
        self?.finish(self?.confirm)
    }
    private lazy var keepButton = DeviceApprovalCapsule(DeviceApprovalRemovePhonePresentation.keepTitle, destructive: false) { [weak self] in
        self?.finish(self?.keep)
    }

    init(losses: AccountLosses = AccountLosses(), isLastApprover: (() async -> Bool)? = nil, confirm: @escaping () -> Void, keep: @escaping () -> Void = {}) {
        self.losses = losses
        askLastApprover = isLastApprover
        isAsking = isLastApprover != nil
        self.confirm = confirm
        self.keep = keep
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .pageSheet
        sheetPresentationController?.detents = [.custom { [weak self] in
            min(self?.neededHeight ?? 300, $0.maximumDetentValue)
        }]
        sheetPresentationController?.prefersGrabberVisible = true
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = PaperPalette.paper
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.delegate = self
        view.addSubview(heading)
        view.addSubview(scroll)
        view.addSubview(topFade)
        view.addSubview(bottomFade)
        view.addSubview(confirmButton)
        view.addSubview(keepButton)
        confirmButton.addSubview(spinner)
        spinner.isUserInteractionEnabled = false
        spinner.isAccessibilityElement = false
        spinner.color = PaperPalette.brick
        confirmButton.setTitleColor(.clear, for: .disabled)
        ask()
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (sheet: Self, _) in sheet.view.setNeedsLayout() }
    }

    private func ask() {
        confirmButton.isEnabled = !isAsking
        guard let askLastApprover else { return }
        spinner.startAnimating()
        let answer = Task { await askLastApprover() }
        Task { [weak self] in
            let last = await answer.value
            guard let self else { return }
            isLastApprover = last
            stopAsking()
        }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            self?.stopAsking()
        }
    }

    private func stopAsking() {
        isAsking = false
        confirmButton.isEnabled = true
        spinner.stopAnimating()
        view.setNeedsLayout()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let safe = view.safeAreaLayoutGuide.layoutFrame
        let w = max(1, safe.width - 40)
        let x = safe.minX + 20
        let top = safe.minY + 28
        let layout = Layout(width: w, category: traitCollection.preferredContentSizeCategory, isLastApprover: isLastApprover)
        if layout != current {
            current = layout
            draw(layout)
        }
        keepButton.frame = CGRect(x: x, y: safe.maxY - 16 - buttonHeight, width: w, height: buttonHeight)
        confirmButton.frame = keepButton.frame.offsetBy(dx: 0, dy: -buttonHeight - 10)
        spinner.center = CGPoint(x: confirmButton.bounds.midX, y: confirmButton.bounds.midY)
        heading.frame = CGRect(origin: CGPoint(x: x, y: top), size: headingSize)
        let listTop = headingSize.height > 0 ? heading.frame.maxY + 16 : top
        scroll.setFrameKeepingBounce(CGRect(x: x, y: listTop, width: w, height: max(0, confirmButton.frame.minY - 16 - listTop)))
        scroll.isHidden = listSize.height == 0
        let fade = CGSize(width: w, height: PaperScrollFade.height)
        topFade.frame = CGRect(origin: scroll.frame.origin, size: fade)
        bottomFade.frame = CGRect(origin: CGPoint(x: x, y: scroll.frame.maxY - fade.height), size: fade)
        updateFades()
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) { updateFades() }

    private func updateFades() {
        topFade.show(hidden: scroll.contentOffset.y)
        bottomFade.show(hidden: scroll.contentSize.height - scroll.bounds.maxY)
    }

    private func draw(_ layout: Layout) {
        let w = layout.width
        func font(_ font: UIFont, _ style: UIFont.TextStyle) -> UIFont {
            UIFontMetrics(forTextStyle: style).scaledFont(
                for: font, compatibleWith: UITraitCollection(preferredContentSizeCategory: layout.category))
        }
        let action = font(DeviceApprovalDrawing.action, .subheadline)
        confirmButton.titleLabel?.font = action
        keepButton.titleLabel?.font = action
        buttonHeight = max(38, ceil(action.lineHeight) + 18)

        let title = MenuBox.column([
            DeviceApprovalDrawing.text(DeviceApprovalRemovePhonePresentation.sheetTitle,
                                       font(DeviceApprovalDrawing.title, .title2), width: w, header: true),
            MenuBox.text(DeviceApprovalRemovePhonePresentation.sheetBody, font(DeviceApprovalDrawing.body, .body),
                         PaperPalette.ink, width: w, bodyLeading: true),
        ], gap: 16, width: w)
        let list = lossBoxes(width: w, body: font(DeviceApprovalDrawing.body, .body), action: action,
                             meta: font(DeviceApprovalDrawing.meta, .footnote))
        // With very large text the title alone could leave no room for the list,
        // so there it scrolls along.
        let scrollsTitle = layout.category.isAccessibilityCategory
        fill(heading, with: scrollsTitle ? [] : [title], width: w)
        headingSize = heading.subviews.first?.frame.size ?? .zero
        fill(scroll, with: (scrollsTitle ? [title] : []) + list, width: w)
        listSize = scroll.subviews.first?.frame.size ?? .zero
        scroll.contentSize = listSize

        let gaps = CGFloat(headingSize.height > 0 && listSize.height > 0 ? 16 : 0)
        let needed = max(300, 28 + headingSize.height + gaps + listSize.height + 16 + 2 * buttonHeight + 10 + 16)
        if needed != neededHeight {
            neededHeight = needed
            sheetPresentationController?.invalidateDetents()
        }
    }

    private func fill(_ host: UIView, with boxes: [MenuBox], width: CGFloat) {
        host.subviews.forEach { $0.removeFromSuperview() }
        guard !boxes.isEmpty else { return }
        let box = MenuBox.column(boxes, gap: 16, width: width)
        let content = box.make()
        host.addSubview(content)
        content.frame = CGRect(origin: .zero, size: box.size)
    }

    private func lossBoxes(width: CGFloat, body: UIFont, action: UIFont, meta: UIFont) -> [MenuBox] {
        var boxes: [MenuBox] = []
        let lines = RemovedPhonePresentation.lostLines(losses)
        if !lines.isEmpty {
            let inner = max(1, width - 28)
            let rows = [MenuBox.text(RemovedPhonePresentation.lostTitle, action, PaperPalette.warning, width: inner, header: true)]
                + lines.map { MenuBox.text($0, body, PaperPalette.ink, width: inner, lines: 1) }
            boxes.append(MenuBox.column(rows, gap: 4, width: inner).inset(x: 14, top: 12, bottom: 12, width: width).card(.lost))
        }
        if let line = RemovedPhonePresentation.onTheWayLine(losses) {
            boxes.append(MenuBox.text(line, meta, PaperPalette.inkSoft, width: width))
        }
        if isLastApprover {
            boxes.append(MenuBox.text(DeviceApprovalRemovePhonePresentation.lastApprover, action, PaperPalette.warning, width: width))
        }
        return boxes
    }

    private func finish(_ action: (() -> Void)?) {
        guard !finishing else { return }
        finishing = true
        dismiss(animated: true, completion: action)
    }
}

extension PaperSurface.Style {
    /// The amber box that says what is lost, or was.
    static let lost = Self(radius: 14, fill: PaperPalette.amberWash,
                           border: .init(width: 0.75, color: PaperPalette.amberLine), shadow: nil)
}
