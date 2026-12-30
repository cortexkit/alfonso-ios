import SignedKit
import UIKit

final class KeyEditPage: MenuScrollPage, GuardedPageDismissal {
    private let visit: KeyEditVisit
    private let goBack: () -> Void
    private let footer = UIView()
    private var footerHeight: CGFloat = 0
    private var fieldRows: [UUID: WebsiteRow] = [:]
    private weak var focused: UITextField?
    private var focusAddedField = false

    init(visit: KeyEditVisit, close: @escaping () -> Void) {
        self.visit = visit
        goBack = close
        super.init()
        self.close = { [weak self] in self?.attemptedGuardedDismissal() }
    }

    required init?(coder: NSCoder) { nil }
    override var sides: CGFloat { 18 }
    override var topPadding: CGFloat { 10 }
    override var bottomPadding: CGFloat { 20 }
    override var scrollsUnderBottomSafeArea: Bool { false }

    override func viewDidLoad() {
        super.viewDidLoad()
        setBar(PermissionSays(now: now)(visit.page.title).text)
        scroll.rowGap = 11
        scroll.keyboardDismissMode = .interactive
        footer.backgroundColor = view.backgroundColor
        view.addSubview(footer)
        view.accessibilityElements?.append(footer)
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardMoved),
            name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
        visit.open()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let safe = view.safeAreaLayoutGuide.layoutFrame
        footer.frame = CGRect(x: safe.minX, y: bottom(safe) - footerHeight, width: safe.width, height: footerHeight)
        var frame = scroll.frame
        frame.size.height = max(0, footer.frame.minY - frame.minY)
        scroll.setFrameKeepingBounce(frame)
        revealField()
    }

    private func bottom(_ safe: CGRect) -> CGFloat {
        let keyboardTop = view.keyboardLayoutGuide.layoutFrame.minY
        return keyboardTop > 0 ? min(safe.maxY, keyboardTop) : safe.maxY
    }

    override func scrollFrame(in content: CGRect) -> CGRect {
        CGRect(x: content.minX, y: content.minY, width: content.width,
               height: max(0, bottom(content) - footerHeight - content.minY))
    }

    @objc private func keyboardMoved() { view.setNeedsLayout() }

    private func revealField() {
        guard let focused, focused.isFirstResponder else { return }
        scroll.scrollRectToVisible(focused.convert(focused.bounds, to: scroll).insetBy(dx: 0, dy: -10), animated: false)
    }

    override func didMove(toParent parent: UIViewController?) {
        super.didMove(toParent: parent)
        if parent == nil { visit.close() }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isBeingDismissed || navigationController?.isBeingDismissed == true { visit.close() }
    }

    func attemptedGuardedDismissal() {
        guard presentedViewController == nil else { return }
        if needsDiscardQuestion {
            UnsavedForm.confirmDiscard(from: self) { [weak self] in
                self?.leave()
            }
        } else { leave() }
    }

    override func accessibilityPerformEscape() -> Bool {
        attemptedGuardedDismissal()
        return true
    }

    private var needsDiscardQuestion: Bool { visit.hasWebsiteInput && !visit.page.saveWebsites.underWay && !visit.page.closed }

    private func leave() {
        visit.close()
        goBack()
    }

    override func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        let page = visit.page
        let drawing = KeyEditDrawing(style: SecretLayout(category: category))
        isModalInPresentation = needsDiscardQuestion
        mountFooter(drawing, width: width)
        var rows: [MenuBox] = []
        if let missing = page.missing { rows.append(drawing.line(missing, width: width)) }
        rows.append(drawing.line(page.labels.websites, font: .section, width: width, heading: true))
        rows.append(websiteCard(drawing, width: width))
        if let current = page.currentWebsites {
            rows.append(MenuBox.column([drawing.line(page.labels.currentWebsites, width: width, heading: true)]
                + current.map { drawing.style.text($0, .detail, width: width) }, gap: 4, width: width))
        }
        rows += page.websiteHints.map { drawing.line($0, width: width) }
        rows += drawing.notes(page.saveWebsites, width: width)
        rows.append(drawing.line(page.labels.key, font: .section, width: width, heading: true))
        rows.append(keyCard(drawing, width: width))
        if !page.replaceOpen { rows += page.replaceKey.lines.map { drawing.line($0, width: width) } }
        return rows
    }

    private func websiteCard(_ drawing: KeyEditDrawing, width: CGFloat) -> MenuBox {
        let page = visit.page
        let ids = visit.websiteIDs
        fieldRows = fieldRows.filter { ids.contains($0.key) }
        var rows: [MenuBox] = []
        for (index, id) in ids.enumerated() {
            let row = fieldRows[id] ?? WebsiteRow()
            if fieldRows[id] == nil {
                fieldRows[id] = row
                row.input.addAction(UIAction { [weak self, weak row] _ in
                    guard let self, let index = visit.websiteIDs.firstIndex(of: id) else { return }
                    visit.changeWebsite(index, to: row?.input.text ?? "")
                }, for: .editingChanged)
                row.input.addAction(UIAction { [weak self] _ in
                    guard let self, let index = visit.websiteIDs.firstIndex(of: id) else { return }
                    visit.leaveWebsite(index)
                }, for: .editingDidEnd)
                row.input.addAction(UIAction { [weak self, weak row] _ in
                    self?.focused = row?.input
                    self?.revealField()
                }, for: .editingDidBegin)
            }
            if index > 0 { rows.append(drawing.style.divider(width: width)) }
            let field = page.websites[index]
            let remove = page.canRemove ? drawing.button(page.labels.remove, kind: .destructive, width: width - 28,
                compact: true, enabled: page.canType,
                value: field.text.isEmpty ? SentenceValues().count(index + 1) : field.text) { [weak self] in
                    guard let self, let index = visit.websiteIDs.firstIndex(of: id) else { return }
                    visit.removeWebsite(index)
                } : nil
            rows.append(row.box(field, label: drawing.says(page.labels.websites), remove: remove, enabled: page.canType,
                                drawing: drawing, width: width).retainingView(for: id))
        }
        if focusAddedField, let id = ids.last {
            focusAddedField = false
            Task { @MainActor [weak self] in self?.fieldRows[id]?.input.becomeFirstResponder() }
        }
        if !page.closed, page.kind != nil {
            if !rows.isEmpty { rows.append(drawing.style.divider(width: width)) }
            rows.append(drawing.button(page.labels.add, kind: .plain, width: width - 28, enabled: page.canAdd) { [weak self] in
                guard let self else { return }
                focusAddedField = true
                visit.addWebsite()
            }.inset(x: 14, width: width))
        }
        return .scrollGroup(rows, width: width, top: 0, style: .paper)
    }

    private func keyCard(_ drawing: KeyEditDrawing, width: CGFloat) -> MenuBox {
        let page = visit.page
        let inner = max(1, width - 28)
        let replace = page.offerReplace ? drawing.button(page.labels.replace, kind: .secondary, width: inner, compact: true) { [weak self] in
            guard let self, presentedViewController == nil else { return }
            visit.openReplace()
            guard visit.page.replaceOpen else { return }
            present(KeyReplaceSheet(visit: visit, width: view.bounds.width), animated: true)
        } : nil
        let inline = !drawing.style.category.isAccessibilityCategory && (replace?.size.width ?? 0) < inner * 0.53
        let wordsWidth = inline ? max(1, inner - (replace.map { $0.size.width + 10 } ?? 0)) : inner
        let words = MenuBox.column([drawing.line(page.labels.saved, font: .row, color: KeyEditDrawing.Palette.ink, width: wordsWidth),
                                    drawing.line(page.labels.neverShown, font: .meta, width: wordsWidth)], gap: 4, width: wordsWidth)
        let items = [words] + [replace].compactMap { $0 }
        let content = inline ? MenuBox.line(items, gap: 10) : .column(items, gap: 8, width: inner)
        return content.inset(x: 14, top: 13, bottom: 13, width: width).card(.paper)
    }

    private func mountFooter(_ drawing: KeyEditDrawing, width: CGFloat) {
        let page = visit.page
        let busy = page.saveWebsites.underWay
        let button = drawing.button(page.labels.saveWebsites, kind: .primary, width: width, fullWidth: true,
            enabled: page.saveWebsites.blocked == nil, busy: busy, holdsMark: true) { [weak self] in
                self?.view.endEditing(true)
                self?.visit.press(.websites)
            }
        let cancel = drawing.button(page.labels.cancel, kind: .plain, width: width, fullWidth: true,
                                    enabled: page.canType) { [weak self] in
            self?.view.endEditing(true)
            self?.visit.cancelWebsites()
        }
        let buttons = MenuBox.column((visit.hasWebsiteInput ? [cancel] : []) + [button], gap: 4, width: width)
            .inset(x: sides, top: 6, bottom: 10)
        footer.subviews.forEach { $0.removeFromSuperview() }
        let content = buttons.make()
        content.frame = CGRect(origin: .zero, size: buttons.size)
        footer.addSubview(content)
        if footerHeight != buttons.size.height {
            footerHeight = buttons.size.height
            view.setNeedsLayout()
        }
    }
}

/// A row is retained by its field's identity even when another row is added, removed or has a problem.
private final class WebsiteRow: UIView {
    let input = SecretTextField(prompt: "", secure: false, form: true)
    private var decorations: [UIView] = []

    init() {
        super.init(frame: .zero)
        input.keyboardType = .URL
        addSubview(input)
    }

    required init?(coder: NSCoder) { nil }

    func box(_ field: KeyEditRules.Field, label: PermissionText, remove: MenuBox?, enabled: Bool,
             drawing: KeyEditDrawing, width: CGFloat) -> MenuBox {
        input.formLabel = label.text
        input.accessibilityLanguage = label.language
        input.accessibilityHint = field.problem.map { drawing.says($0).text }
        input.font = SecretTypography.field.font(drawing.style.category)
        if input.text != field.text { input.text = field.text }
        input.isEnabled = enabled
        decorations.forEach { $0.removeFromSuperview() }
        decorations.removeAll(keepingCapacity: true)
        let inner = max(1, width - 28)
        let inline = (remove?.size.width ?? 0) < inner * 0.45 && !drawing.style.category.isAccessibilityCategory
        let fieldHeight = max(44, ceil(input.font?.lineHeight ?? 20) + 10)
        input.frame = CGRect(x: 14, y: 0, width: inline ? inner - (remove.map { $0.size.width + 8 } ?? 0) : inner, height: fieldHeight)
        var height = fieldHeight
        if let problem = field.problem {
            let line = drawing.line(problem, font: .meta, color: KeyEditDrawing.Palette.brick, width: inner)
            mount(line, x: 14, y: height)
            height += line.size.height + 8
        }
        if let remove {
            mount(remove, x: width - 14 - remove.size.width, y: inline ? max(0, (fieldHeight - remove.size.height) / 2) : height)
            if !inline { height += remove.size.height + 6 }
        }
        accessibilityElements = [input] + decorations
        return MenuBox(size: CGSize(width: width, height: height)) { [self] in self }
    }

    private func mount(_ box: MenuBox, x: CGFloat, y: CGFloat) {
        let node = box.make()
        node.frame = CGRect(origin: CGPoint(x: x, y: y), size: box.size)
        addSubview(node)
        decorations.append(node)
    }
}
