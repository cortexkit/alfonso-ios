import UIKit

final class NoticeMuteSheet: UIViewController {
    private let row: LocatedNotice
    private let senderName: String
    private let store: NoticeStore
    private var scope: NoticeMuteScope
    private var duration: NoticeMuteDuration = .day
    private var fittedHeight: CGFloat = 300
    private let scroll = UIScrollView()
    private var layout: LayoutKey?

    init(row: LocatedNotice, senderName: String, store: NoticeStore, fitsContent: Bool = true) {
        self.row = row
        self.senderName = senderName
        self.store = store
        scope = row.notice.muteScopes.first ?? .sender
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .formSheet
        preferredContentSize = CGSize(width: 580, height: 640)
        if fitsContent {
            sheetPresentationController?.detents = [PaperSheetStyle.fittedDetent { [weak self] in self?.fittedHeight ?? 300 }]
            sheetPresentationController?.prefersGrabberVisible = true
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Constructed with a notice") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = AgentPagePalette.UIColors.paper
        view.accessibilityViewIsModal = true
        scroll.contentInsetAdjustmentBehavior = .never
        view.addSubview(scroll)
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (controller: Self, _) in
            controller.view.setNeedsLayout()
        }
    }

    private struct LayoutKey: Equatable {
        let width: CGFloat
        let category: UIContentSizeCategory
        let scope: NoticeMuteScope
        let duration: NoticeMuteDuration
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        scroll.setFrameKeepingBounce(view.safeAreaLayoutGuide.layoutFrame)
        let width = scroll.bounds.width
        guard width > 40 else { return }
        let category = traitCollection.preferredContentSizeCategory
        let key = LayoutKey(width: width, category: category, scope: scope, duration: duration)
        guard key != layout else { return }
        layout = key
        let inner = width - 40
        scroll.subviews.forEach { $0.removeFromSuperview() }
        var y: CGFloat = 28
        let titleFont = PaperSheetStyle.titleFont(category)
        let titleSize = BellDrawing.size(String(localized: .Notices.noticesMuteLike), titleFont, inner)
        scroll.addSubview(BellDrawing.label(String(localized: .Notices.noticesMuteLike), font: titleFont,
            frame: CGRect(origin: CGPoint(x: 20, y: y), size: titleSize)))
        y += titleSize.height + 20
        let body = PaperText.font(.body, category: category)
        for option in row.notice.muteScopes {
            let text = title(option)
            let selected = scope == option
            let glyph = selected ? "checkmark.circle.fill" : "circle"
            let icon = BellDrawing.image(glyph, font: body)
            let iconWidth = (icon?.size.width ?? 20) + 8
            let size = BellDrawing.size(text, body, inner - iconWidth)
            let height = max(size.height, icon?.size.height ?? 0)
            let inset = body.pointSize / 13
            let line = BellDrawing.line(body)
            let button = BellDrawing.labelledSymbolButton(text, font: body, color: AgentPagePalette.UIColors.ink,
                frame: CGRect(x: 20 + inset, y: y, width: iconWidth + size.width - inset, height: height), symbol: glyph,
                iconFrame: CGRect(x: -inset, y: 0, width: iconWidth - 8, height: max(line, icon?.size.height ?? 0)),
                titleFrame: CGRect(x: iconWidth - inset, y: 0, width: inner - iconWidth, height: height),
                multiline: size.height > line) { [weak self] in
                guard let self, scope != option else { return }
                Haptics.play(.selection)
                scope = option
                view.setNeedsLayout()
            }
            button.accessibilityTraits = selected ? [.button, .selected] : .button
            scroll.addSubview(button)
            y += height + 12
        }
        if !row.notice.muteScopes.isEmpty { y -= 12 }
        y += 20
        var x: CGFloat = 20
        var lineHeight: CGFloat = 0
        for option in NoticeMuteDuration.allCases {
            var size = PaperChip.size(for: option.title, width: inner, category: category)
            size.height = BellDrawing.line(PaperText.font(.footnote, category: category, weight: .semibold, design: .rounded)) + 16
            if x > 20, x + size.width > width - 20 {
                x = 20
                y += lineHeight + 8
                lineHeight = 0
            }
            let chip = PaperChip(option.title, selected: duration == option) { [weak self] in
                guard let self, duration != option else { return }
                Haptics.play(.selection)
                duration = option
                view.setNeedsLayout()
            }
            chip.frame = CGRect(origin: CGPoint(x: x, y: y), size: size)
            scroll.addSubview(chip)
            x += size.width + 8
            lineHeight = max(lineHeight, size.height)
        }
        y += lineHeight + 20
        let mute = PaperButton(String(localized: .Notices.noticesMute), style: .init(kind: .primary)) { [weak self] in self?.confirm() }
        let cancel = PaperButton(String(localized: .Notices.cancel)) { [weak self] in self?.dismiss(animated: true) }
        for button in [mute, cancel] {
            let height = button.measuredSize(width: inner, category: category).height
            button.frame = CGRect(x: 20, y: y, width: inner, height: height)
            scroll.addSubview(button)
            y += height + 20
        }
        fittedHeight = y - 20 + 16
        scroll.contentSize = CGSize(width: width, height: fittedHeight)
        sheetPresentationController?.invalidateDetents()
    }

    private func title(_ option: NoticeMuteScope) -> String {
        NoticeMuteCopy.scope(option, notice: row.notice, senderName: senderName)
    }

    private func confirm() {
        let prompt = PaperConfirmationContent.Prompt(title: String(localized: .Notices.noticesMuteQuestion), message: "\(title(scope)). \(duration.title).",
                                                     confirmTitle: String(localized: .Notices.noticesMute), kind: .primary)
        let scope = scope
        let duration = duration
        present(PaperConfirmationController(prompt) { [weak self] in
            guard let self else { return }
            Task {
                await store.mute(row.id, scope: scope, duration: duration)
                dismiss(animated: true)
            }
        }, animated: true)
    }
}
