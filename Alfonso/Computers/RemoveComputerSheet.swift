import Observation
import SignedKit
import SubcFed
import UIKit

/// Keeps the question and the removal's final page in one sheet, even when removing the last pairing changes the page underneath.
final class RemoveComputerSheet: UIViewController, UIScrollViewDelegate {
    private struct Layout: Equatable {
        let width: CGFloat
        let category: UIContentSizeCategory
        let page: RemovalRules.Page
        let others: [RemoveComputerVisit.Other]
        let hasKeysPage: Bool

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.width == rhs.width && lhs.category == rhs.category && lhs.others == rhs.others && lhs.hasKeysPage == rhs.hasKeysPage
                && lhs.page.title == rhs.page.title && lhs.page.text == rhs.page.text && lhs.page.cards == rhs.page.cards
                && lhs.page.lines == rhs.page.lines && lhs.page.button?.label == rhs.page.button?.label && lhs.page.close == rhs.page.close
        }
    }

    private(set) var visit: RemoveComputerVisit
    private let openEntry: (RemoveComputerVisit.Other) async -> RemoveComputerVisit?
    private let canOpenKeys: () -> Bool
    private let openKeys: () -> Void
    private let openKeyList: (String) -> Void
    var didClose: () -> Void = {}
    private let heading = UIView()
    private let scroll = UIScrollView()
    private let topFade = PaperScrollFade(edge: .top, color: PaperPalette.paper)
    private let bottomFade = PaperScrollFade(edge: .bottom, color: PaperPalette.paper)
    private let spinner = UIActivityIndicatorView(style: .medium)
    private var drawn: Layout?
    private var headingHeight: CGFloat = 0
    private var actionHeight: CGFloat = 38
    private var buttonHeight: CGFloat = 38
    private var neededHeight: CGFloat = 300
    private var openKeysLabel: SharedSentence?
    private var started = false
    private lazy var actionButton = DeviceApprovalCapsule("", destructive: true) { [weak self] in self?.visit.press() }
    private lazy var closeButton = DeviceApprovalCapsule("", destructive: false) { [weak self] in self?.finish() }
    private lazy var keysButton = DeviceApprovalCapsule("", destructive: false) { [weak self] in
        guard let self else { return }
        if visit.hasKeptKeyList {
            let key = visit.target.id
            finish { [openKeyList] in openKeyList(key) }
        } else if canOpenKeys() {
            finish(then: openKeys)
        }
    }

    init(visit: RemoveComputerVisit, openEntry: @escaping (RemoveComputerVisit.Other) async -> RemoveComputerVisit? = { _ in nil },
         canOpenKeys: @escaping () -> Bool = { false }, openKeys: @escaping () -> Void = {},
         openKeyList: @escaping (String) -> Void = { _ in }) {
        self.visit = visit
        self.openEntry = openEntry
        self.canOpenKeys = canOpenKeys
        self.openKeys = openKeys
        self.openKeyList = openKeyList
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .pageSheet
        sheetPresentationController?.detents = [.custom { [weak self] in
            min(self?.neededHeight ?? 300, $0.maximumDetentValue)
        }]
        sheetPresentationController?.prefersGrabberVisible = true
        followVisit()
    }

    required init?(coder: NSCoder) { nil }
    var canDismiss: Bool { !visit.isBusy }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = PaperPalette.paper
        view.accessibilityViewIsModal = true
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.delegate = self
        for part in [heading, scroll, topFade, bottomFade, actionButton, keysButton, closeButton] { view.addSubview(part) }
        actionButton.addSubview(spinner)
        spinner.isAccessibilityElement = false
        spinner.isUserInteractionEnabled = false
        spinner.color = PaperPalette.brick
        keysButton.backgroundColor = PaperPalette.ink
        keysButton.setTitleColor(PaperPalette.paper, for: .normal)
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (sheet: Self, _) in sheet.view.setNeedsLayout() }
        observeKeysPage()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !started else { return }
        started = true
        visit.start()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isBeingDismissed || presentingViewController == nil { _ = visit.close() }
    }

    func dismissedInteractively() { _ = visit.close() }

    override func accessibilityPerformEscape() -> Bool {
        guard canDismiss else { return false }
        finish()
        return true
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let safe = view.safeAreaLayoutGuide.layoutFrame
        let width = max(1, safe.width - 40)
        let x = safe.minX + 20
        let top = safe.minY + 28
        let layout = Layout(width: width, category: traitCollection.preferredContentSizeCategory,
                            page: visit.turn.page, others: visit.others, hasKeysPage: canOpenKeys())
        if drawn != layout { draw(layout) }
        updateButtons()
        closeButton.frame = CGRect(x: x, y: safe.maxY - 16 - buttonHeight, width: width, height: buttonHeight)
        let above = CGRect(x: x, y: closeButton.frame.minY - actionHeight - 10, width: width, height: actionHeight)
        actionButton.frame = above
        keysButton.frame = above
        spinner.center = CGPoint(x: actionButton.bounds.midX, y: actionButton.bounds.midY)
        heading.frame = CGRect(x: x, y: top, width: width, height: headingHeight)
        let listTop = headingHeight > 0 ? heading.frame.maxY + 16 : top
        let listBottom = (actionButton.isHidden && keysButton.isHidden ? closeButton.frame.minY : above.minY) - 16
        scroll.setFrameKeepingBounce(CGRect(x: x, y: listTop, width: width, height: max(0, listBottom - listTop)))
        let fade = CGSize(width: width, height: PaperScrollFade.height)
        topFade.frame = CGRect(origin: scroll.frame.origin, size: fade)
        bottomFade.frame = CGRect(origin: CGPoint(x: x, y: scroll.frame.maxY - fade.height), size: fade)
        updateFades()
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) { updateFades() }

    private func updateFades() {
        topFade.show(hidden: scroll.contentOffset.y)
        bottomFade.show(hidden: scroll.contentSize.height - scroll.bounds.maxY)
    }

    private func followVisit() {
        visit.changed = { [weak self] in
            guard let self else { return }
            isModalInPresentation = !canDismiss
            if isViewLoaded { view.setNeedsLayout() }
        }
        isModalInPresentation = !canDismiss
        if isViewLoaded { view.setNeedsLayout() }
    }

    private func observeKeysPage() {
        withObservationTracking { _ = canOpenKeys() } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.view.setNeedsLayout()
                self.observeKeysPage()
            }
        }
    }

    private func finish(then: (() -> Void)? = nil) {
        guard visit.close() else { return }
        let closed = didClose
        dismiss(animated: true) { closed(); then?() }
    }

    private func removeEntry(_ other: RemoveComputerVisit.Other) {
        guard canDismiss else { return }
        let current = visit
        Task { [weak self, openEntry] in
            guard let next = await openEntry(other), let self, visit === current,
                  presentingViewController != nil, !isBeingDismissed, visit.close() else { return }
            visit = next
            followVisit()
            next.start()
        }
    }

    private func draw(_ layout: Layout) {
        let changedQuestion = drawn?.page.title != layout.page.title
        drawn = layout
        let width = layout.width
        let says = PermissionSays(now: Date())
        let fonts = Fonts(category: layout.category)
        let page = layout.page
        var top = [line(page.title, fonts.title, width: width, header: true)]
        if let text = page.text { top.append(line(text, fonts.body, width: width)) }
        let title = MenuBox.column(top, gap: 8, width: width)
        let scrollsTitle = layout.category.isAccessibilityCategory
        headingHeight = fill(heading, with: scrollsTitle ? [] : [title], width: width)
        openKeysLabel = nil
        var list: [MenuBox] = scrollsTitle ? [title] : []
        list += page.cards.compactMap { card($0, width: width, fonts: fonts, layout: layout) }
        list += page.lines.map { line($0, fonts.action, color: PaperPalette.warning, width: width) }
        let height = fill(scroll, with: list, width: width)
        scroll.contentSize = CGSize(width: width, height: height)
        scroll.isHidden = height == 0
        if changedQuestion { scroll.contentOffset = .zero }

        func button(_ view: UIButton, _ words: SharedSentence) -> CGFloat {
            let label = says(words)
            view.setTitle(label.text, for: .normal)
            view.accessibilityLabel = label.text
            view.accessibilityLanguage = label.language
            view.titleLabel?.font = fonts.action
            view.titleLabel?.numberOfLines = 0
            view.titleLabel?.textAlignment = .center
            return max(38, ceil(PaperText.size(label.text, font: fonts.action, width: max(1, width - 32)).height) + 18)
        }
        buttonHeight = button(closeButton, page.close)
        actionHeight = if let action = page.button { button(actionButton, action.label) }
        else if let openKeysLabel { button(keysButton, openKeysLabel) }
        else { 0 }
        let needed = max(300, 28 + headingHeight + (headingHeight > 0 && height > 0 ? 16 : 0) + height + 16 + buttonHeight
                         + (actionHeight > 0 ? actionHeight + 10 : 0) + 16)
        if needed != neededHeight {
            neededHeight = needed
            sheetPresentationController?.invalidateDetents()
        }
        if changedQuestion, started { UIAccessibility.post(notification: .screenChanged, argument: nil) }
    }

    private func updateButtons() {
        let button = visit.turn.page.button
        let busy = button?.works == false && !visit.failed
        actionButton.isHidden = button == nil
        actionButton.isEnabled = button?.works == true && !visit.failed
        actionButton.setTitleColor(busy ? .clear : PaperPalette.brick, for: .disabled)
        if busy { spinner.startAnimating() } else { spinner.stopAnimating() }
        closeButton.setAvailable(canDismiss)
        keysButton.isHidden = openKeysLabel == nil
    }

    private func fill(_ host: UIView, with boxes: [MenuBox], width: CGFloat) -> CGFloat {
        host.subviews.forEach { $0.removeFromSuperview() }
        guard !boxes.isEmpty else { return 0 }
        let box = MenuBox.column(boxes, gap: 12, width: width)
        let body = box.make()
        host.addSubview(body)
        body.frame = CGRect(origin: .zero, size: box.size)
        return box.size.height
    }

    private func line(_ words: SharedSentence, _ font: UIFont, color: UIColor = PaperPalette.ink,
                      width: CGFloat, header: Bool = false) -> MenuBox {
        let text = PermissionSays(now: Date())(words)
        return MenuBox.text(text.text, font, color, width: width, header: header, bodyLeading: !header).speaking(text.language)
    }

    private func card(_ card: RemovalRules.Card, width: CGFloat, fonts: Fonts, layout: Layout) -> MenuBox? {
        let inner = max(1, width - 28)
        func box(_ rows: [MenuBox], amber: Bool = false) -> MenuBox {
            MenuBox.column(rows, gap: 5, width: inner).inset(x: 14, top: 12, bottom: 12, width: width)
                .card(amber ? .lost : .warm(radius: 14))
        }
        func heading(_ title: SharedSentence, amber: Bool = false) -> MenuBox {
            line(title, fonts.action, color: amber ? PaperPalette.warning : PaperPalette.ink, width: inner, header: true)
        }
        switch card {
        case let .list(title, points):
            let items = points.map { point in
                let bullet = MenuBox.text("•", fonts.body, PaperPalette.inkSoft, width: inner)
                return MenuBox.line([bullet, line(point, fonts.body, width: max(1, inner - bullet.size.width - 6))], gap: 6, centered: false)
            }
            return box([heading(title)] + items)
        case let .lost(title):
            guard !visit.losses.isEmpty else { return nil }
            let losses = visit.losses.map {
                MenuBox.text($0, fonts.body, PaperPalette.ink, width: inner, lines: layout.category.isAccessibilityCategory ? 0 : 1)
            }
            return box([heading(title, amber: true)] + losses, amber: true)
        case let .others(title, text, remove):
            guard !layout.others.isEmpty else { return nil }
            return box([heading(title), line(text, fonts.body, color: PaperPalette.inkSoft, width: inner)]
                       + layout.others.map { entry($0, remove: remove, width: inner, fonts: fonts) })
        case let .keys(title, text, names, open):
            let intro = [heading(title, amber: true), line(text, fonts.body, width: inner)]
            guard let names else {
                if layout.hasKeysPage { openKeysLabel = open }
                return box(intro, amber: true)
            }
            openKeysLabel = names.open
            let drawing = RemovedComputerKeyDrawing(category: layout.category)
            let divider = drawing.divider(width: inner, amber: true)
            var rows = intro + names.rows.flatMap { [divider, drawing.previewRow($0, width: inner)] }
            if let more = names.more {
                rows += [divider, drawing.line(more, width: inner, emphasized: true, color: PaperPalette.ink)]
            }
            rows += [divider, drawing.line(names.incomplete, width: inner)]
            return box(rows, amber: true)
        }
    }

    private func entry(_ other: RemoveComputerVisit.Other, remove: SharedSentence, width: CGFloat, fonts: Fonts) -> MenuBox {
        let row = other.row
        let button = PermissionSays(now: Date())(remove)
        let capsule = MenuBox.capsule(button.text, font: fonts.meta, width: width, compact: true, destructive: true) { [weak self] in
            self?.removeEntry(other)
        }.speaking(button.language)
        let action = MenuBox(size: capsule.size) {
            let control = capsule.make()
            control.accessibilityHint = VisibleCodes.display(other.name)
            return control
        }
        let stacked = fonts.category.isAccessibilityCategory || action.size.width > width * 0.4
        let w = stacked ? width : max(1, width - action.size.width - 8)
        var text = [MenuBox.text(VisibleCodes.display(other.name), fonts.action, PaperPalette.ink, width: w)]
        if let system = DeviceApprovalPlatform.displayName(row.platform) {
            let meta = if !row.online, let time = Int64(row.lastSeenMs), time > 0 {
                String(localized: .Computers.removalAppLastSeen(system: system, ago: BoardTime.relative(time)))
            } else { system }
            text.append(MenuBox.text(meta, fonts.meta, PaperPalette.inkSoft, width: w))
        }
        let labels = MenuBox.column(text, gap: 2, width: w)
        return stacked ? .column([labels, action], gap: 5, width: width) : .line([labels, action], gap: 8)
    }

    @MainActor private struct Fonts {
        let category: UIContentSizeCategory
        private func font(_ value: UIFont, _ style: UIFont.TextStyle) -> UIFont {
            UIFontMetrics(forTextStyle: style).scaledFont(for: value, compatibleWith: UITraitCollection(preferredContentSizeCategory: category))
        }
        var title: UIFont { font(DeviceApprovalDrawing.title, .title2) }
        var body: UIFont { font(DeviceApprovalDrawing.body, .body) }
        var action: UIFont { font(DeviceApprovalDrawing.action, .subheadline) }
        var meta: UIFont { font(DeviceApprovalDrawing.meta, .footnote) }
    }
}
