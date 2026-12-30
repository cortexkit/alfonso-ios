import SignedKit
import UIKit

/// What a tap on a permission leads to: the question before it's removed, or everything that is signed when one is confirmed or allowed again.
///
/// The shared rules say all of it and what comes next (`PermissionDriver.asking`). The sheet draws that and goes when nothing is asked any
/// more. What the person has read is what they say yes to: if anything about it changes, the rules put another question in its place, with
/// another number, and the button of the old one does nothing.
final class PermissionAskSheet: MenuScrollPage {
    typealias Rules = PermissionRules

    private let driver: PermissionDriver
    private let ownerCheck: DeviceOwnerCheck
    private var measuredHeight: CGFloat = 400
    private var shown: Rules.Asking?
    /// What the person has picked, and in which question.
    private var chosen: (question: UInt64, choice: Int)?
    /// Why this phone can't sign the sheet with this number, once that's known.
    private var blocked: (sheet: UInt64, why: Rules.Blocked?)?
    private var looking: Task<Void, Never>?
    private var closing = false
    fileprivate var closed: (() -> Void)?

    init(driver: PermissionDriver, ownerCheck: DeviceOwnerCheck = .current()) {
        (self.driver, self.ownerCheck) = (driver, ownerCheck)
        super.init()
    }

    required init?(coder: NSCoder) { nil }
    override var sides: CGFloat { 22 }
    override var topPadding: CGFloat { 28 }
    override var bottomPadding: CGFloat { 16 }
    override var scrollsUnderBottomSafeArea: Bool { false }

    func present(from presenter: UIViewController, animated: Bool = true) {
        PaperSheetStyle.applyFittedForm(to: self, width: Self.confirmationForm.width) { [weak self] in self?.measuredHeight ?? 400 }
        presenter.present(self, animated: animated)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        scroll.alwaysBounceVertical = false
        // The question stands alone, also for VoiceOver and on an iPad, where the page stays in sight behind the form.
        view.accessibilityViewIsModal = true
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        looking?.cancel()
        // A request that was sent goes on without the sheet. A question without an answer ends with it. When the sheet closes because there's
        // no question any more, nothing has to end, and a new question can have come while it was closing.
        if !closing { driver.tell(.dismiss) }
        closed?()
    }

    override func refresh() {
        super.refresh()
        if case let .sheet(sheet) = shown { look(whether: sheet) }
        if shown == nil, !closing {
            closing = true
            dismiss(animated: true)
        }
        let height = scroll.contentSize.height
        guard height > 0, abs(height - measuredHeight) > 0.5 else { return }
        measuredHeight = height
        preferredContentSize.height = height
        sheetPresentationController?.invalidateDetents()
    }

    /// The phone's key can still be on its way to that computer, so this asks until it's there.
    private func look(whether sheet: Rules.Sheet) {
        guard looking == nil || blocked?.sheet != sheet.id else { return }
        looking?.cancel()
        blocked = (sheet.id, .preparing)
        looking = Task { [weak self, driver] in
            while !Task.isCancelled {
                let why = await driver.blocked(on: sheet.computer)
                guard let self, !Task.isCancelled else { return }
                if blocked?.why != why {
                    blocked = (sheet.id, why)
                    refresh()
                }
                guard why == .preparing else { return }
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    // MARK: Drawing

    override func renderToken() -> MenuRenderToken {
        struct Drawn: Equatable { let asking: Rules.Asking?, choice: Int?, minute: Int }
        // `blocked` may be about an earlier sheet. The rules get it only for the one that they show.
        let asking = driver.asking()
        if case let .sheet(sheet) = asking, let blocked, blocked.sheet == sheet.id { shown = driver.asking(cannotSign: blocked.why) } else { shown = asking }
        return MenuRenderToken(Drawn(asking: shown, choice: chosen?.choice, minute: Int(now.timeIntervalSince1970 / 60)))
    }

    override func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        let layout = Layout(width: width, category: category, says: PermissionSays(now: now))
        switch shown {
        case let .question(question):
            isModalInPresentation = false
            return self.question(question, layout)
        case let .sheet(sheet):
            // The person can't close it while the system asks who they are.
            isModalInPresentation = sheet.underWay
            return self.sheet(sheet, layout)
        case let .status(status):
            isModalInPresentation = false
            return self.status(status, layout)
        case .other, nil: return []
        }
    }

    private func question(_ question: Rules.QuestionWords, _ layout: Layout) -> [MenuBox] {
        let index = chosen.flatMap { $0.question == question.id && question.choices.indices.contains($0.choice) ? $0.choice : nil } ?? 0
        var boxes = [layout.title(question.title), layout.soft(question.whom, top: 10)]
        if let identity = question.identity { boxes.append(layout.exact(identity)) }
        boxes += question.paragraphs.map { layout.reading($0) }
        if question.choices.count > 1 {
            let rows = question.choices.indices.map { row in
                layout.choice(question.choices[row].label, isChosen: row == index, isFirst: row == 0) { [weak self] in
                    guard let self, row != index else { return }
                    chosen = (question.id, row)
                    refresh()
                }
            }
            boxes.append(MenuBox.column(rows, gap: 0, width: layout.width).card(.paper).inset(top: 16))
        }
        // What else ends goes with the choice above it.
        if question.choices.indices.contains(index), let also = question.choices[index].alsoEnds { boxes.append(layout.alsoEnds(also)) }
        boxes += question.afterwards.map { layout.soft($0, top: 12) }
        boxes += ([question.silent].compactMap(\.self) + question.elsewhere).map(layout.warning)
        if question.choices.indices.contains(index) {
            let choice = question.choices[index]
            boxes.append(layout.destructive(choice.button) { [driver] in driver.tell(.confirm(id: question.id, choice: choice.id)) }.inset(top: 20))
        }
        return boxes + [cancel(layout)]
    }

    private func sheet(_ sheet: Rules.Sheet, _ layout: Layout) -> [MenuBox] {
        var boxes = [layout.title(sheet.title), layout.soft(sheet.whom, top: 10)]
        if let identity = sheet.identity { boxes.append(layout.exact(identity)) }
        boxes += sheet.parts.enumerated().map { layout.part($1).inset(top: $0 == 0 ? 16 : 10) }
        boxes += ([sheet.some].compactMap(\.self) + sheet.afterwards).map { layout.soft($0, top: 12) }
        boxes += sheet.notKnown.map(layout.notKnown)
        boxes += sheet.leftOut.map(layout.leftOut)
        boxes += [sheet.notSigned, sheet.blocked].compactMap(\.self).map(layout.problem)
        if let words = sheet.button {
            boxes.append(layout.primary(words, symbol: sheet.underWay ? nil : ownerCheck.symbol, enabled: sheet.blocked == nil && !sheet.underWay) { [weak self] in
                self?.sign(sheet, layout)
            }.inset(top: 20))
        }
        return boxes + [cancel(layout, enabled: !sheet.underWay)]
    }

    private func sign(_ sheet: Rules.Sheet, _ layout: Layout) {
        let reason = [sheet.title, sheet.whom].map { layout.says($0).text }.joined(separator: "\n")
        Task { [driver] in await driver.sign(sheet, reason: reason) }
    }

    private func status(_ status: Rules.Status, _ layout: Layout) -> [MenuBox] {
        var boxes: [MenuBox] = []
        if status.reading {
            let spinner = MenuBox.spinner(PaperPalette.inkSoft, category: layout.category)
            let words = status.words.map { layout.plain($0, width: layout.width - spinner.size.width - 8) }
            boxes.append(.line([spinner, words].compactMap(\.self), gap: 8))
        } else if let words = status.words {
            boxes.append(layout.plain(words, width: layout.width, ink: true))
        }
        boxes += TroubleNote.of(status.reasons).map(layout.reason)
        boxes += status.leftOut.map(layout.leftOut)
        if status.again {
            boxes.append(layout.primary(String(localized: .Permissions.tryAgain)) { [driver] in driver.tell(.again) }.inset(top: 20))
        }
        return boxes + [cancel(layout, title: status.reading || status.again ? nil : String(localized: .Permissions.verifyClose), top: status.again ? 10 : 20)]
    }

    private func cancel(_ layout: Layout, title: String? = nil, enabled: Bool = true, top: CGFloat = 10) -> MenuBox {
        layout.button(title ?? String(localized: .Permissions.cancel), enabled: enabled) { [weak self] in self?.dismiss(animated: true) }.inset(top: top)
    }
}

/// Opens the sheet for a page, after a tap on it, and once more when the rules ask by themselves: a computer can answer to "Allow again" that
/// this needs a signature.
@MainActor
final class PermissionAsking {
    private weak var page: UIViewController?
    private let driver: PermissionDriver
    private weak var sheet: PermissionAskSheet?

    init(on page: UIViewController, driver: PermissionDriver) { (self.page, self.driver) = (page, driver) }

    /// The question comes when the lists are read, and the sheet waits for it.
    func ask(_ press: PermissionRules.Event) {
        guard let page, page.presentedViewController == nil, sheet == nil else { return }
        driver.tell(press)
        open()
    }

    /// To be called after each change.
    func follow() {
        guard let page, page.viewIfLoaded?.window != nil, page.presentedViewController == nil, sheet == nil, driver.asking() != nil else { return }
        open()
    }

    /// For a page that has told the driver of the tap by itself.
    func open() {
        guard let page else { return }
        let sheet = PermissionAskSheet(driver: driver)
        self.sheet = sheet
        // UIKit still names the sheet as the page's while it calls this, so the next one waits for a moment.
        sheet.closed = { [weak self] in Task { self?.sheet = nil; self?.follow() } }
        sheet.present(from: page)
    }
}

private extension PermissionAskSheet {
    @MainActor
    struct Layout {
        private static let padding: CGFloat = 16
        let width: CGFloat
        let category: UIContentSizeCategory
        let says: PermissionSays
        private var inside: CGFloat { max(1, width - 2 * Self.padding) }

        private func font(_ style: UIFont.TextStyle, _ weight: UIFont.Weight = .regular) -> UIFont { PaperText.font(style, category: category, weight: weight) }
        private func text(_ text: PermissionText, _ font: UIFont, _ color: UIColor, width: CGFloat? = nil) -> MenuBox {
            MenuBox.text(text.text, font, color, width: width ?? self.width).speaking(text.language)
        }

        func title(_ words: SharedSentence) -> MenuBox {
            let title = says(words)
            return MenuBox.text(title.text, PaperSheetStyle.titleFont(category), PaperPalette.ink, width: width, header: true).speaking(title.language)
        }

        func soft(_ words: SharedSentence, top: CGFloat) -> MenuBox { text(says(words), font(.subheadline), PaperPalette.inkSoft).inset(top: top) }
        func plain(_ words: SharedSentence, width: CGFloat, ink: Bool = false) -> MenuBox {
            text(says(words), font(.subheadline), ink ? PaperPalette.ink : PaperPalette.inkSoft, width: width)
        }
        func warning(_ words: SharedSentence) -> MenuBox { text(says(words), font(.footnote), PaperPalette.amber).inset(top: 12) }
        func problem(_ words: SharedSentence) -> MenuBox { text(says(words), font(.subheadline, .semibold), PaperPalette.brick).inset(top: 14) }

        /// What isn't known of a computer now, so that the sentences above can't be all of it.
        func notKnown(_ note: PermissionRules.Heading) -> MenuBox {
            let words = [note.title, note.text].compactMap(\.self).map { text(says($0), font(.footnote), PaperPalette.amber) }
            return MenuBox.column(words + TroubleNote.of(note.reasons).map(reason), gap: 2).inset(top: 12)
        }

        /// Why the computer says so, below the sentence that it explains.
        func reason(_ note: TroubleNote) -> MenuBox {
            note.box(.footnote, PaperPalette.inkSoft, width: width, category: category) { MenuBox.text($0, font(.footnote), PaperPalette.inkSoft, width: width) }
                .inset(top: 6)
        }

        /// An id or a folder that tells two equal names apart.
        func exact(_ words: SharedSentence) -> MenuBox {
            text(says(words), .monospacedSystemFont(ofSize: font(.footnote).pointSize, weight: .regular), PaperPalette.inkSoft).inset(top: 4)
        }

        func reading(_ reading: PermissionRules.Reading) -> MenuBox {
            MenuBox.column(says(reading).map { text($0, font(.subheadline), PaperPalette.inkSoft) }, gap: 6).inset(top: 10)
        }

        /// What ends together with the permission, as a list.
        func alsoEnds(_ also: PermissionRules.AlsoEnds) -> MenuBox {
            let ends = also.ends.map { end -> MenuBox in
                let dot = MenuBox.dot(5, color: PaperPalette.inkFaint)
                let inner = width - dot.size.width - 9
                let words = says(end.words).map { text($0, font(.subheadline), PaperPalette.ink, width: inner) }
                    + (end.places.map { [text(says($0), font(.footnote), PaperPalette.inkSoft, width: inner)] } ?? [])
                let column = MenuBox.column(words, gap: 2, width: inner)
                return .positioned([(dot, CGPoint(x: 0, y: (font(.subheadline).lineHeight - dot.size.height) / 2)), (column, CGPoint(x: dot.size.width + 9, y: 0))], width: width, height: column.size.height)
            }
            return MenuBox.column([text(says(also.heading), font(.subheadline), PaperPalette.inkSoft)] + ends, gap: 6, width: width).inset(top: 14)
        }

        /// One permission that is signed, with where it counts and until when.
        func part(_ part: PermissionRules.Part) -> MenuBox {
            let rows = part.paragraphs.flatMap { says($0) }.map { text($0, font(.subheadline), PaperPalette.ink, width: inside) }
                + [part.where, part.ends].compactMap(\.self).map { text(says($0), font(.footnote), PaperPalette.inkSoft, width: inside) }
            return MenuBox.column(rows, gap: 5, width: inside).inset(x: Self.padding, top: 14, bottom: 14, width: width).card(.paper)
        }

        /// A row that isn't part of it, and why.
        func leftOut(_ one: PermissionRules.LeftOut) -> MenuBox {
            let rows = says(one.subject).map { text($0, font(.footnote, .semibold), PaperPalette.ink) }
                + one.scope.map { text(says($0), font(.footnote), PaperPalette.inkSoft) } + [text(says(one.reason), font(.footnote), PaperPalette.brick)]
            return MenuBox.column(rows, gap: 2).inset(top: 14)
        }

        func choice(_ label: PermissionRules.Heading, isChosen: Bool, isFirst: Bool, choose: @escaping () -> Void) -> MenuBox {
            let mark = MenuBox.icon(isChosen ? "largecircle.fill.circle" : "circle", size: font(.title3).pointSize,
                                    color: isChosen ? PaperPalette.ink : PaperPalette.inkFaint)
            // At the largest sizes the circle stands above the words, which then have room for "computers" in one piece.
            let isStacked = category.isAccessibilityCategory
            let textWidth = isStacked ? inside : max(1, inside - mark.size.width - 12)
            let title = says(label.title), detail = label.text.map { says($0) }
            let words = MenuBox.column([text(title, font(.body, .semibold), PaperPalette.ink, width: textWidth)]
                + (detail.map { [text($0, font(.footnote), PaperPalette.inkSoft, width: textWidth)] } ?? []), gap: 2)
            let content = (isStacked ? MenuBox.column([mark, words], gap: 6) : MenuBox.line([mark, words], gap: 12, centered: false))
                .inset(x: 16, top: 12, bottom: 12, width: width)
            let button = content.action(title.text, value: detail?.text, perform: choose)
            return MenuBox(size: button.size) { [inside] in
                let view = button.make()
                if isChosen { view.accessibilityTraits.insert(.selected) }
                guard !isFirst else { return view }
                let line = UIView(frame: CGRect(x: 16, y: 0, width: inside, height: 1 / max(1, UITraitCollection.current.displayScale)))
                line.backgroundColor = PaperPalette.hairline.withAlphaComponent(0.55)
                line.isUserInteractionEnabled = false
                view.addSubview(line)
                return view
            }
        }

        func destructive(_ words: SharedSentence, perform: @escaping () -> Void) -> MenuBox {
            // White on the light theme's red, and the reverse on the dark theme's paler one.
            let title = says(words)
            let content = MenuBox.text(title.text, font(.body, .semibold), PaperPalette.onAmber, width: width - 36, alignment: .center)
                .inset(top: 14, bottom: 14, width: width, centered: true)
            return content.card(.init(radius: content.size.height / 2, fill: PaperPalette.brick, border: .init(width: 0, color: .clear), shadow: nil))
                .action(title.text, perform: perform)
        }

        func primary(_ words: SharedSentence, symbol: String?, enabled: Bool, perform: @escaping () -> Void) -> MenuBox {
            button(says(words).text, primary: true, symbol: symbol, enabled: enabled, perform: perform)
        }
        func primary(_ title: String, perform: @escaping () -> Void) -> MenuBox { button(title, primary: true, perform: perform) }

        func button(_ title: String, primary: Bool = false, symbol: String? = nil, enabled: Bool = true, perform: @escaping () -> Void) -> MenuBox {
            let style = PaperButton.Style(kind: primary ? .primary : .quiet)
            let height = max(44, PaperButton.height(for: title, width: width, category: category, style: style, symbol: symbol))
            return MenuBox(size: CGSize(width: width, height: height)) {
                let button = PaperButton(title, symbol: symbol, style: style, action: perform)
                button.isEnabled = enabled
                return button
            }
        }
    }
}
