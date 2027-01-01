import SignedKit
import UIKit
import UIKit.UIGestureRecognizerSubclass

@MainActor
final class MailPageController: UIViewController, UIScrollViewDelegate, UITextFieldDelegate {
    let route: MailRoute
    private let send: (MailPage.Event) -> Void
    private let back: () -> Void
    private let clock = SendingClock()
    private let sheet: Bool
    private let scroll = UIScrollView()
    private let canvas = UIView()
    private let foot = UIView()
    private let keyboard = KeyboardEdge()
    private let search = UITextField()
    private let from = UITextField()
    private let subject = UITextField()
    private var fieldSlots: [(UITextField, UIView)] = []
    private var lastFrom: String?
    private var lastSubject: String?
    private var titleBar: PaperPageTopBar?
    private var titled: SharedSentence?
    private var page: MailPage.Page?
    private var help: [SharedSentence]?
    private var helpHeading: SharedSentence?
    private var pending: MailPage.Page?
    private var drawSize: CGSize?
    private var drawCategory: UIContentSizeCategory?
    private var footHeight: CGFloat = 0
    /// The button at the bottom. While the boxes haven't been seen, it leads to them.
    private var footBox: ((_ boxes: MailLayout.Scroll.Place) -> MenuBox?)?
    private var footShown: MailLayout.Scroll.Place?
    /// Its other words, also after they no longer count, so that it keeps its height.
    private var scrollWords: SharedSentence?
    private var fittedHeight: CGFloat = 300
    private var boxes: (number: UInt64, start: CGFloat, end: CGFloat)?
    /// The boxes whose beginning was in sight, and those of which the end was, too. New ones can come above what is in sight, while the person
    /// types further down.
    private var begunBoxes: UInt64?
    private var seenBoxes: UInt64?
    private var touching = false
    private var touchingPicker = false
    private var endedOnReturn = false

    init(_ route: MailRoute, sheet: Bool = false, send: @escaping (MailPage.Event) -> Void, back: @escaping () -> Void) {
        self.route = route
        self.sheet = sheet
        self.send = send
        self.back = back
        super.init(nibName: nil, bundle: nil)
        if sheet {
            modalPresentationStyle = .pageSheet
            sheetPresentationController?.prefersGrabberVisible = true
            sheetPresentationController?.detents = [PaperSheetStyle.fittedDetent { [weak self] in self?.fittedHeight ?? 300 }]
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = PaperPalette.paper
        view.accessibilityViewIsModal = sheet
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.keyboardDismissMode = .interactive
        scroll.delaysContentTouches = false
        scroll.delegate = self
        view.addSubview(scroll)
        scroll.addSubview(canvas)
        foot.backgroundColor = PaperPalette.paper
        view.addSubview(foot)
        keyboard.follow(in: view)
        for field in [search, from, subject] {
            field.delegate = self
            field.autocorrectionType = .no
            field.spellCheckingType = .no
            field.smartQuotesType = .no
            field.smartDashesType = .no
            field.textColor = PaperPalette.ink
            field.returnKeyType = .done
            field.addTarget(self, action: #selector(typed), for: .editingChanged)
        }
        from.keyboardType = .emailAddress
        from.autocapitalizationType = .none
        from.semanticContentAttribute = .forceLeftToRight
        from.textAlignment = .left
        search.clearButtonMode = .whileEditing
        search.returnKeyType = .search
        let touch = MailTouchObserver { [weak self] in self?.touch($0) }
        view.addGestureRecognizer(touch)
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (page: Self, _) in page.invalidateDrawing() }
    }

    func show(_ next: MailPage.Page) {
        if touching || touchingPicker {
            pending = next
            return
        }
        guard page != next else { return }
        page = next
        invalidateDrawing()
    }

    func showHelp(_ paragraphs: [SharedSentence], heading: SharedSentence?) {
        help = paragraphs
        helpHeading = heading
        invalidateDrawing()
    }

    var helpTitle: SharedSentence? {
        if case .rule(let rule) = page { return rule.whatCounts.label }
        return nil
    }

    func clearText() {
        // A removed page must not submit its draft through the text-field delegate while being torn down.
        from.delegate = nil
        subject.delegate = nil
        search.delegate = nil
        viewIfLoaded?.endEditing(true)
        from.text = nil
        subject.text = nil
        search.text = nil
        lastFrom = nil
        lastSubject = nil
        page = nil
        pending = nil
        canvas.subviews.forEach { $0.removeFromSuperview() }
        foot.subviews.forEach { $0.removeFromSuperview() }
        footBox = nil
    }

    override func accessibilityPerformEscape() -> Bool { back(); return true }

    private func invalidateDrawing() {
        drawSize = nil
        viewIfLoaded?.setNeedsLayout()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let safe = view.safeAreaLayoutGuide.layoutFrame
        let category = traitCollection.preferredContentSizeCategory
        let bottom = keyboard.top > safe.minY ? min(keyboard.top, safe.maxY) : safe.maxY
        let width = max(1, min(640, safe.width - (sheet ? 40 : 32)))
        let top = safe.minY + (sheet && help == nil ? 20 : PaperPageTopBar.height(category: category))
        let frame = CGRect(x: safe.midX - width / 2, y: top, width: width, height: max(0, bottom - top))
        guard safe.width > 0 else { return }
        if drawSize != CGSize(width: width, height: 0) || drawCategory != category {
            drawSize = CGSize(width: width, height: 0)
            drawCategory = category
            draw(width: width, category: category)
        }
        titleBar?.frame = CGRect(x: safe.minX, y: safe.minY, width: safe.width, height: PaperPageTopBar.height(category: category))
        foot.frame = CGRect(x: frame.minX, y: frame.maxY - footHeight, width: width, height: footHeight)
        // The page runs on below the home indicator. What has to be read before the button works must not stand there.
        let below = footHeight == 0 && boxes == nil && bottom == safe.maxY ? view.bounds.maxY - safe.maxY : 0
        scroll.contentInset.bottom = below
        scroll.setFrameKeepingBounce(CGRect(x: frame.minX, y: frame.minY, width: width, height: max(0, frame.height - footHeight + below)))
        showFoot()
        checkBoxes()
    }

    private func draw(width: CGFloat, category: UIContentSizeCategory) {
        fieldSlots.removeAll()
        let layout = MailLayout(width: width, category: category, words: .init(now: clock.real(), steady: clock.steady()))
        let rendered: Drawing
        if let help {
            rendered = .init(title: helpHeading, rows: help.map { layout.text($0) })
        } else {
            rendered = drawing(layout)
        }
        if titled != rendered.title {
            titled = rendered.title
            titleBar?.removeFromSuperview()
            titleBar = rendered.title.map { sentence in
                let bar = PaperPageTopBar(title: layout.words.string(sentence), onBack: back)
                view.addSubview(bar)
                return bar
            }
        }
        let first = CGRect(origin: scroll.contentOffset, size: scroll.bounds.size)
        let content = MenuBox.column(rendered.rows, gap: 12, width: width)
        let mounted = content.make()
        mounted.frame = CGRect(origin: .zero, size: content.size)
        let prior = canvas.subviews
        canvas.addSubview(mounted)
        scroll.accessibilityElements = [mounted]
        view.accessibilityElements = [titleBar, scroll, foot].compactMap { $0 }
        prior.forEach { $0.removeFromSuperview() }
        let height = content.size.height + 16
        canvas.frame = CGRect(x: 0, y: 0, width: width, height: height)
        for field in [search, from, subject] {
            if let slot = fieldSlots.first(where: { $0.0 === field })?.1 {
                if field.superview == nil { scroll.addSubview(field) }
                field.frame = slot.convert(slot.bounds, to: scroll)
            } else {
                field.removeFromSuperview()
            }
        }
        scroll.contentSize = canvas.bounds.size
        if first.minY > 0 { scroll.contentOffset.y = min(first.minY, max(0, height + scroll.contentInset.bottom - first.height)) }
        footBox = rendered.foot
        footShown = nil
        footHeight = footBox?(.inSight).map { $0.size.height + 16 } ?? 0
        boxes = rendered.boxes.map { boxes in
            func bottom(of rows: Int) -> CGFloat { rendered.rows.prefix(rows).reduce(0) { $0 + $1.size.height } + CGFloat(max(0, rows - 1)) * 12 }
            return (boxes.number, boxes.rows.lowerBound == 0 ? 0 : bottom(of: boxes.rows.lowerBound) + 12, bottom(of: boxes.rows.upperBound))
        }
        if sheet, abs(fittedHeight - height - 38) > 0.5 {
            fittedHeight = height + 38
            sheetPresentationController?.invalidateDetents()
        }
    }

    private func showFoot() {
        let place = boxesPlace
        guard footShown != place else { return }
        footShown = place
        foot.subviews.forEach { $0.removeFromSuperview() }
        guard let button = footBox?(place) else { return }
        let view = button.make()
        view.frame = CGRect(x: 0, y: 8, width: button.size.width, height: button.size.height)
        foot.addSubview(view)
    }

    /// Where the part of the boxes is that still has to be seen.
    private var boxesPlace: MailLayout.Scroll.Place {
        guard let boxes, boxes.number != seenBoxes else { return .inSight }
        let top = scroll.contentOffset.y
        if boxes.end < top || (boxes.start < top && boxes.number != begunBoxes) { return .above }
        return boxes.end > top + scroll.bounds.height ? .below : .inSight
    }

    private func scrollToBoxes() {
        guard let boxes else { return }
        let bottom = max(0, scroll.contentSize.height - scroll.bounds.height)
        let target = boxesPlace == .above ? boxes.start - 12 : boxes.end + 12 - scroll.bounds.height
        scroll.setContentOffset(CGPoint(x: 0, y: min(bottom, max(0, target))), animated: true)
    }

    private func checkBoxes() {
        guard let boxes, boxes.number != seenBoxes, view.window != nil,
              navigationController?.topViewController === self, transitionCoordinator == nil, presentedViewController == nil else { return }
        let number = boxes.number, sight = scroll.contentOffset.y...(scroll.contentOffset.y + scroll.bounds.height)
        if sight.contains(boxes.start) { begunBoxes = number }
        guard !touching, begunBoxes == number, sight.contains(boxes.end) else { return }
        seenBoxes = number
        invalidateDrawing()
        Task { @MainActor [weak self] in self?.send(.sawEnd(boxes: number)) }
    }

    override func viewDidAppear(_ animated: Bool) { super.viewDidAppear(animated); checkBoxes() }
    func checkVisibleBoxes() { checkBoxes() }
    func scrollViewDidScroll(_ scrollView: UIScrollView) { checkBoxes(); showFoot() }
    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate: Bool) { if !willDecelerate { finishTouch() } }
    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { finishTouch() }

    private func touch(_ active: Bool) {
        touching = active
        if active, route.step == .pick, !touchingPicker {
            touchingPicker = true
            send(.touching(touches: true))
        }
        if !active {
            // Let the control finish its touch-up before a new drawing can replace it.
            Task { @MainActor [weak self] in self?.finishTouch() }
        }
    }

    private func finishTouch() {
        guard !touching else { return }
        if touchingPicker {
            guard !scroll.isDragging, !scroll.isDecelerating else { return }
            touchingPicker = false
            send(.touching(touches: false))
        }
        if let pending { self.pending = nil; show(pending) }
        checkBoxes()
    }

    /// A press ends the field for senders, too, so that what was typed there stands among them.
    func press(_ event: MailPage.Event) {
        if case .rule(let rule) = page, rule.from != nil { send(.endedFrom) }
        send(event)
    }

    @objc private func typed(_ field: UITextField) {
        let text = field.text ?? ""
        if field === from {
            lastFrom = text
            send(.typedFrom(text: text))
        } else if field === subject {
            lastSubject = text
            send(.typedSubject(text: text))
        } else { send(.searched(text: text)) }
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        if textField === from {
            endedOnReturn = true
            send(.endedFrom)
        }
        textField.resignFirstResponder()
        endedOnReturn = false
        return false
    }

    func textFieldDidEndEditing(_ textField: UITextField) {
        if textField === from, !endedOnReturn { send(.endedFrom) }
    }

    private struct Drawing {
        var title: SharedSentence? = nil
        var rows: [MenuBox] = []
        var foot: ((_ boxes: MailLayout.Scroll.Place) -> MenuBox?)? = nil
        var boxes: (number: UInt64, rows: Range<Int>)? = nil
    }
}

extension MailPageController {
    private func drawing(_ layout: MailLayout) -> Drawing {
        switch page {
        case .list(let list): return drawList(list, layout)
        case .pick(let pick): return drawPick(pick, layout)
        case .rule(let rule): return drawRule(rule, layout)
        case .unassign(let sheet): return drawUnassign(sheet, layout)
        default: return .init()
        }
    }

    private func drawList(_ list: MailPage.List, _ layout: MailLayout) -> Drawing {
        var rows = [list.told, list.limit, list.reading, list.note, list.full].compactMap { $0 }.map { layout.note($0) }
        if !list.rows.isEmpty {
            rows.append(layout.card(list.rows.enumerated().map { index, row in
                let address = layout.address(row.address, source: row.source, lines: row.lines, arrow: row.open.works)
                let cell = layout.row(address, divider: row.actions.isEmpty && index < list.rows.count - 1)
                    .action(layout.words.string(row.address), value: row.lines.map { layout.words.string($0.text) }.joined(separator: "\n"),
                            enabled: row.open.works && !row.open.waits) { [weak self] in self?.press(.pressed(button: row.open.number)) }
                guard !row.actions.isEmpty else { return cell }
                return .column([cell] + row.actions.compactMap { button($0, layout, style: .link) }, gap: 0, width: layout.width)
            }))
        }
        if let empty = list.empty { rows.append(layout.note(empty)) }
        rows += [list.checkAgain, list.tryAgain, list.assign].compactMap { button($0, layout) }
        return .init(title: list.title, rows: rows)
    }

    private func drawPick(_ pick: MailPage.Pick, _ layout: MailLayout) -> Drawing {
        let height = max(44, ceil(layout.font(.body).lineHeight) + 12)
        if !search.isFirstResponder { search.text = pick.query }
        search.font = layout.font(.body)
        search.placeholder = layout.words.string(pick.search)
        search.accessibilityLabel = search.placeholder
        search.accessibilityLanguage = pick.search.language
        let glass = MenuBox.icon("magnifyingglass", size: 15, color: PaperPalette.inkSoft)
        let query = MenuBox.positioned([(glass, CGPoint(x: 14, y: (height - glass.size.height) / 2)),
                                       (field(search, width: layout.width - 50, height: height), CGPoint(x: 36, y: 0))],
                                      width: layout.width, height: height)
            .card(.init(radius: height / 2, fill: PaperPalette.card, border: .hairline))
        var rows = [query]
        if !pick.rows.isEmpty {
            rows.append(layout.card(pick.rows.enumerated().map { index, row in
                let address = layout.address(row.address, source: row.source, arrow: row.canPick, available: row.canPick)
                let text = row.line.map { layout.note($0, at: max(1, layout.inside - 46)) }
                let cell = text.map { MenuBox.column([address, $0.inset(x: 46, width: layout.inside)], gap: 2) } ?? address
                let fitted = layout.row(cell, divider: index < pick.rows.count - 1)
                let name = layout.words.string(row.address)
                let reason = row.line.map(layout.words.string)
                if !row.canPick { return fitted.combined(([name] + (reason.map { [$0] } ?? [])).joined(separator: "\n")) }
                return fitted.action(name, value: reason) { [weak self] in self?.press(.picked(address: row.number)) }
            }))
        }
        rows += ([pick.noMatch].compactMap { $0 } + pick.below).map { layout.note($0) }
        if let connect = button(pick.connect, layout) { rows.append(connect) }
        if let add = pick.addThere { rows.append(layout.note(add)) }
        return .init(title: pick.title, rows: rows)
    }

    private func drawRule(_ rule: MailPage.Rule, _ layout: MailLayout) -> Drawing {
        var rows = [layout.address(rule.address, source: rule.source, header: true).inset(x: 4, width: layout.width)]
        if let status = rule.notCounted { rows.append(layout.heading(status)) }
        rows += rule.status.map { layout.line($0) }
        rows += rule.actions.compactMap { button($0, layout, style: .link) }
        let firstBox = rows.count
        if let moved = rule.movesFrom { rows.append(layout.warning([layout.text(moved, at: layout.inside, weight: .semibold)])) }
        if let limit = rule.limit {
            rows.append(layout.warning([layout.text(limit.bold, at: layout.inside, weight: .semibold), layout.note(limit.text, at: layout.inside)]))
        }
        let boxes = rule.boxes.map { (number: $0, rows: firstBox..<rows.count) }
        let receiving = layout.text(rule.receiving, at: layout.large ? layout.width : layout.width / 2,
                                    weight: .semibold, heading: true)
        if let counts = button(rule.whatCounts, layout, style: .link, width: layout.large ? layout.width : layout.width / 2,
                               side: layout.large ? .leading : .trailing) {
            rows.append(layout.large ? .column([receiving, counts], gap: 0) : .line([receiving.inset(width: layout.width / 2), counts], gap: 0))
        } else { rows.append(receiving) }
        var fields: [MenuBox] = []
        if let values = rule.from { fields.append(fromRow(values, layout, edits: rule.edits, divider: rule.subject != nil || rule.addRule != nil)) }
        if let value = rule.subject { fields.append(subjectRow(value, layout, edits: rule.edits, divider: rule.addRule != nil)) }
        if let add = rule.addRule {
            let menu = UIMenu(children: rule.missing.map { choice in
                UIAction(title: layout.words.string(choice.label)) { [weak self] _ in self?.press(.addRule(field: choice.field)) }
            })
            let row = layout.row(layout.text(add, color: PaperPalette.info), divider: false)
            fields.append(row.action(layout.words.string(add), enabled: rule.edits && !rule.missing.isEmpty, menu: menu))
        }
        if !fields.isEmpty { rows.append(layout.card(fields)) }
        rows += ([rule.means] + rule.below + [rule.note].compactMap { $0 }).map { layout.note($0) }
        if let again = button(rule.checkAgain, layout) { rows.append(again) }
        if let unassign = button(rule.unassign, layout, style: .destructiveLink) { rows.append(unassign) }
        if let words = rule.scroll { scrollWords = words }
        let other = scrollWords
        return .init(title: rule.title, rows: rows, foot: { [weak self] place in
            let scroll = MailLayout.Scroll(words: other, place: rule.scroll == nil ? .inSight : place) { self?.scrollToBoxes() }
            return self?.button(rule.main, layout, style: .primary, scroll: scroll)
        }, boxes: boxes)
    }

    private func drawUnassign(_ sheet: MailPage.Unassign, _ layout: MailLayout) -> Drawing {
        var rows = [layout.text(sheet.title, style: .title2, weight: .bold, heading: true)]
        rows += sheet.texts.map { layout.text($0, color: PaperPalette.inkSoft) }
        if let heading = sheet.notCounted { rows.append(layout.heading(heading)) }
        if let note = sheet.note { rows.append(layout.note(note)) }
        rows += [button(sheet.checkAgain, layout), button(sheet.unassign, layout, style: .destructive), button(sheet.cancel, layout)].compactMap { $0 }
        return .init(rows: rows)
    }

    private func field(_ field: UITextField, width: CGFloat, height: CGFloat) -> MenuBox {
        // The text field stays in the scroll view while the measured cards are replaced around it.
        .init(size: CGSize(width: max(1, width), height: height)) { [weak self] in
            let slot = UIView()
            slot.isUserInteractionEnabled = false
            // VoiceOver reaches the field here, among its neighbours, and not behind everything else.
            slot.accessibilityElements = [field]
            self?.fieldSlots.append((field, slot))
            return slot
        }
    }

    private func fromRow(_ row: MailPage.Rule.From, _ layout: MailLayout, edits: Bool, divider: Bool) -> MenuBox {
        from.font = layout.font(.body)
        from.isEnabled = edits
        from.accessibilityLabel = layout.words.string(row.label)
        from.accessibilityLanguage = row.label.language
        from.placeholder = layout.words.string(row.placeholder)
        apply(row.typed, lastSent: lastFrom, to: from)
        let height = max(44, ceil(layout.font(.body).lineHeight) + 10)
        let chips = row.addresses.map { address -> MenuBox in
            let text = layout.text(address.label, at: max(1, layout.inside - 55), style: .footnote, weight: .medium, address: true)
            let sign = MenuBox.icon("xmark", size: 9, weight: .semibold, color: PaperPalette.inkSoft)
            let label = MenuBox.line([text, sign], gap: 7).inset(x: 11, top: 7, bottom: 7)
            let chip = label.card(.init(radius: 16, fill: PaperPalette.paper, border: .hairline))
            return chip.inset(top: max(0, (44 - chip.size.height) / 2), bottom: max(0, (44 - chip.size.height) / 2))
                .action(layout.words.string(address.remove), enabled: edits) { [weak self] in self?.press(.removeFrom(address: address.address)) }
        }
        let width = layout.inside - (edits ? Self.removalWidth : 0)
        let chipRow = wrap(chips, input: { field(from, width: $0, height: height) }, width: width,
                           minimumInput: min(width, max(120, PaperText.size(from.placeholder ?? "", font: layout.font(.body),
                                                                                 width: width).width + 8)))
        let content = MenuBox.column([layout.note(row.label, at: width), chipRow]
                                     + (row.issue.map { [layout.note($0, at: layout.inside, color: PaperPalette.brick)] } ?? []), gap: 3)
        return removable(layout.row(content, divider: divider), row.remove, .from, layout, edits: edits)
    }

    private func subjectRow(_ row: MailPage.Rule.Subject, _ layout: MailLayout, edits: Bool, divider: Bool) -> MenuBox {
        subject.font = layout.font(.body)
        subject.isEnabled = edits
        subject.accessibilityLabel = layout.words.string(row.label)
        subject.accessibilityLanguage = row.label.language
        apply(row.typed, lastSent: lastSubject, to: subject)
        let height = max(44, ceil(layout.font(.body).lineHeight) + 10)
        let width = layout.inside - (edits ? Self.removalWidth : 0)
        let content = MenuBox.column([layout.note(row.label, at: width), field(subject, width: width, height: height)]
                                     + (row.issue.map { [layout.note($0, at: layout.inside, color: PaperPalette.brick)] } ?? []), gap: 3)
        return removable(layout.row(content, divider: divider), row.remove, .subject, layout, edits: edits)
    }

    private func apply(_ value: String, lastSent: String?, to field: UITextField) {
        guard Self.replacesDraft(current: field.text, with: value, lastSent: lastSent,
                                 editing: field.isFirstResponder, composing: field.markedTextRange != nil) else { return }
        field.text = value
    }

    static func replacesDraft(current: String?, with value: String, lastSent: String?, editing: Bool, composing: Bool) -> Bool {
        current != value && (!editing || (!composing && lastSent != value))
    }

    /// Beside a field of the rule, so that the whole button for taking it away can be pressed and not the text field.
    private static let removalWidth: CGFloat = 28

    /// The field with a small cross in its corner that takes it out of the rule. The words of the cross are for VoiceOver.
    private func removable(_ row: MenuBox, _ sentence: SharedSentence, _ field: MailPage.Field, _ layout: MailLayout, edits: Bool) -> MenuBox {
        guard edits else { return row }
        let sign = MenuBox.icon("xmark", size: 11, weight: .semibold, color: PaperPalette.inkSoft), side: CGFloat = 44
        let cross = MenuBox.positioned([(sign, CGPoint(x: (side - sign.size.width) / 2, y: (side - sign.size.height) / 2))], width: side, height: side)
            .action(layout.words.string(sentence)) { [weak self] in self?.press(.removeRule(field: field)) }
        // The cross ends where the card's other contents end.
        let x = row.size.width - 16 - (side + sign.size.width) / 2
        return .positioned([(row, .zero), (cross, CGPoint(x: x, y: 0))], width: row.size.width, height: row.size.height)
    }

    private func wrap(_ chips: [MenuBox], input: (CGFloat) -> MenuBox, width: CGFloat, minimumInput: CGFloat) -> MenuBox {
        var lines: [MenuBox] = []
        var line: [MenuBox] = []
        var used: CGFloat = 0
        let gap: CGFloat = 6
        func add(_ box: MenuBox) {
            used += (line.isEmpty ? 0 : gap) + box.size.width
            line.append(box)
        }
        func advance() {
            if !line.isEmpty { lines.append(.line(line, gap: gap)) }
            line.removeAll()
            used = 0
        }
        for chip in chips {
            if !line.isEmpty, used + gap + chip.size.width > width { advance() }
            add(chip)
        }
        if !line.isEmpty, width - used - gap < minimumInput { advance() }
        add(input(width - used - (line.isEmpty ? 0 : gap)))
        advance()
        return .column(lines, gap: 2, width: width)
    }

    private func button(_ button: MailPage.Button?, _ layout: MailLayout, style: MailLayout.ButtonStyle = .secondary,
                        width: CGFloat? = nil, side: MailLayout.Side = .middle, scroll: MailLayout.Scroll? = nil) -> MenuBox? {
        guard let button else { return nil }
        return layout.control(button, style: style, at: width, side: side, scroll: scroll) { [weak self] in self?.press($0) }
    }
}

/// Observes touches without taking them from a scroll view, control or the edge-back gesture.
@MainActor
private final class MailTouchObserver: UIGestureRecognizer, UIGestureRecognizerDelegate {
    private var fingers = Set<UITouch>()
    private let changed: (Bool) -> Void

    init(changed: @escaping (Bool) -> Void) {
        self.changed = changed
        super.init(target: nil, action: nil)
        delegate = self
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        let first = fingers.isEmpty
        fingers.formUnion(touches)
        if first { changed(true) }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) { remove(touches) }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { remove(touches) }

    override func reset() {
        super.reset()
        if !fingers.isEmpty { fingers.removeAll(); changed(false) }
    }

    private func remove(_ touches: Set<UITouch>) {
        fingers.subtract(touches)
        if fingers.isEmpty { changed(false); state = .failed }
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
}
