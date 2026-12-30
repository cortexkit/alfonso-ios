import SignedKit
import UIKit

/// Says that a computer didn't take an answer to "Verify it's you", and why. It stays until the person closes it, and closing sends nothing.
final class PresenceNotCountedSheet: MenuScrollPage {
    private let notice: OperatorPresenceService.NotCounted
    private let closed: () -> Void
    private var measuredHeight: CGFloat = 260

    init(_ notice: OperatorPresenceService.NotCounted, closed: @escaping () -> Void) {
        self.notice = notice
        self.closed = closed
        super.init()
        PaperSheetStyle.apply(to: self, detents: [PaperSheetStyle.fittedDetent { [weak self] in self?.measuredHeight ?? 260 }])
        // On an iPad it stands as a form in the middle, whose height comes from `preferredContentSize` and not from the detent.
        modalPresentationStyle = .formSheet
        preferredContentSize = CGSize(width: Self.confirmationForm.width, height: measuredHeight)
    }

    required init?(coder: NSCoder) { nil }
    override var sides: CGFloat { 22 }
    override var topPadding: CGFloat { 30 }
    override var bottomPadding: CGFloat { 16 }
    override var scrollsUnderBottomSafeArea: Bool { false }

    override func viewDidLoad() {
        super.viewDidLoad()
        scroll.alwaysBounceVertical = false
        view.accessibilityIdentifier = "presence-not-counted"
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isBeingDismissed { closed() }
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
        let text = CauseText()
        let title = notice.words.heading.map(text.string) ?? VisibleCodes.display(notice.computerName)
        let body = PaperText.font(.subheadline, category: category)
        var boxes = [MenuBox.text(title, PaperSheetStyle.titleFont(category), PaperPalette.ink, width: width, header: true)]
        boxes += notice.words.lines.map { MenuBox.text(text.string($0), body, PaperPalette.ink, width: width).inset(top: 12) }
        let close = String(localized: .Presence.verifyClose), style = PaperButton.Style(kind: .primary)
        let height = max(44, PaperButton.height(for: close, width: width, category: category, style: style))
        boxes.append(MenuBox(size: CGSize(width: width, height: height)) { [weak self] in
            PaperButton(close, style: style) { self?.dismiss(animated: true) }
        }.inset(top: 22))
        return boxes
    }
}
