import SignedKit
import UIKit

/// What the person decides about a computer's automations after that computer was brought back: they are all off until then.
///
/// Every sentence comes finished, in the person's language, from the Rust rules that all Alfonso apps share (SignedKit). A press
/// counts only for the review that stood on the screen, so what is pressed goes back to those rules with the key it was shown with.
struct AutomationReview: Equatable {
    typealias Rules = AutomationReviewRules

    struct Card: Equatable {
        let heading: String
        let lead: String?
        /// Nil when there are none, and then the row is missing.
        let canGoOn: Row?
        let toCheck: Row?
        let buttons: [Button]
        /// The buttons stay where they are while the computer is asked or gives no answer, but none can be pressed then.
        let canPress: Bool
        let footnote: String?
        /// The page that is open behind one of the two rows.
        let detail: Detail?
    }

    struct Row: Equatable {
        let title: String
        let count: Int
        let key: UInt64
    }

    struct Button: Equatable {
        let title: String
        let key: UInt64
        let choice: Rules.Choice
        let isPrimary: Bool
        /// This press is on its way to the computer.
        let isWorking: Bool
    }

    struct Detail: Equatable {
        let part: Part
        let lead: String
        /// How many automations the choice counts for, also those that the computer's list doesn't have. 0 for the reminders.
        var count = 0
        var reminders: [Reminder] = []
        /// Not every reminder has been read.
        var incomplete: String?
    }

    enum Part { case canGoOn, toCheck }

    struct Reminder: Equatable {
        let agentID: String?
        let title: String?
        let note: String?
        /// What the backup shows about it, never that it didn't come: the lost computer may have sent it after the backup.
        let outcome: String
    }

    struct Notice: Equatable {
        let text: String
        /// Something the person should look at before the next press.
        let isCaution: Bool
        let checkAgain: String?
    }

    /// An automation that this review holds back.
    struct Held: Equatable {
        /// It would go on with "Switch back on".
        let canGoOn: Bool
        let label: String?
        /// Why it would stay off.
        let reason: String?
    }

    let computerID: String
    /// Nil once the choice is made. The notice can stand a little longer.
    let card: Card?
    let notice: Notice?
}

@MainActor
struct AutomationReviewLayout {
    let layout: FlowBrowserLayout
    private var width: CGFloat { layout.width }
    private var inner: CGFloat { max(1, layout.width - 28) }

    struct Taps {
        let open: (AutomationReview.Part, AutomationReview.Row) -> Void
        let press: (AutomationReview.Button) -> Void
        let checkAgain: () -> Void
    }

    func card(_ review: AutomationReview, taps: Taps) -> MenuBox {
        guard let card = review.card else {
            return MenuBox.column(review.notice.map { notice($0, taps: taps) } ?? [], gap: 0, width: width)
                .inset(top: 14, bottom: 14, width: width).card(FlowBrowserLayout.panel)
        }
        var words = [MenuBox.text(card.heading, layout.titleFont, PaperPalette.ink, width: inner, header: true)]
        if let lead = card.lead { words.append(.text(lead, layout.bodyFont, PaperPalette.inkSoft, width: inner)) }
        var rows = [MenuBox.column(words, gap: 4).inset(x: 14, bottom: 8, width: width)]
        rows += review.notice.map { notice($0, taps: taps).map { $0.inset(bottom: 8, width: width) } } ?? []
        for (part, row) in [(AutomationReview.Part.canGoOn, card.canGoOn), (.toCheck, card.toCheck)] {
            guard let row else { continue }
            rows.append(line)
            rows.append(link(row) { taps.open(part, row) })
        }
        if card.canGoOn != nil || card.toCheck != nil { rows.append(line) }
        for button in card.buttons {
            rows.append(self.button(button, isEnabled: card.canPress) { taps.press(button) }.inset(x: 14, top: 10, width: width))
        }
        if let footnote = card.footnote {
            rows.append(MenuBox.text(footnote, layout.metaFont, PaperPalette.inkSoft, width: inner, alignment: .center)
                .inset(top: 10, width: width, centered: true))
        }
        return MenuBox.column(rows, gap: 0, width: width).inset(top: 14, bottom: 14, width: width).card(FlowBrowserLayout.panel)
    }

    private func notice(_ notice: AutomationReview.Notice, taps: Taps) -> [MenuBox] {
        var words = MenuBox.text(notice.text, notice.isCaution ? layout.badgeFont : layout.bodyFont,
                                 notice.isCaution ? PaperPalette.ink : PaperPalette.inkSoft, width: inner - (notice.isCaution ? 24 : 0))
        if notice.isCaution {
            words = words.inset(x: 12, top: 10, bottom: 10, width: inner)
                .card(.init(radius: 12, fill: PaperPalette.amberWash, border: .init(width: 1, color: PaperPalette.amberLine), shadow: nil))
                .combined(notice.text)
        }
        var boxes = [words.inset(x: 14, width: width)]
        if let again = notice.checkAgain {
            boxes.append(MenuBox.capsule(again, font: layout.badgeFont, width: inner, compact: true, perform: taps.checkAgain)
                .inset(x: 14, top: 10, width: width))
        }
        return boxes
    }

    private var line: MenuBox {
        MenuBox(size: CGSize(width: width, height: 1 / max(1, UITraitCollection.current.displayScale))) {
            let line = UIView()
            line.backgroundColor = PaperPalette.hairline
            line.accessibilityElementsHidden = true
            return line
        }
    }

    private func link(_ row: AutomationReview.Row, open: @escaping () -> Void) -> MenuBox {
        let chevron = MenuBox.icon("chevron.forward", size: 12, weight: .semibold)
        let number = SentenceValues().count(row.count)
        let count = MenuBox.text(number, layout.bodyFont, PaperPalette.inkSoft, width: 90)
        let trailing = count.size.width + 10 + chevron.size.width
        let title = MenuBox.text(row.title, layout.font(15, .body, weight: .medium), PaperPalette.ink, width: inner - trailing - 12)
        let height = max(44, title.size.height + 22)
        func middle(_ box: MenuBox) -> CGFloat { (height - box.size.height) / 2 }
        return MenuBox.positioned([
            (title, CGPoint(x: 14, y: middle(title))),
            (count, CGPoint(x: width - 14 - trailing, y: middle(count))),
            (chevron, CGPoint(x: width - 14 - chevron.size.width, y: middle(chevron))),
        ], width: width, height: height).action(row.title, value: number, perform: open)
    }

    private func button(_ button: AutomationReview.Button, isEnabled: Bool, press: @escaping () -> Void) -> MenuBox {
        let style = PaperButton.Style(kind: button.isPrimary ? .primary : .quiet)
        let height = max(44, PaperButton.height(for: button.title, width: inner, category: layout.category, style: style))
        return MenuBox(size: CGSize(width: inner, height: height)) {
            let control = PaperButton(button.title, style: style, action: press)
            control.isWorking = button.isWorking
            control.isEnabled = isEnabled || button.isWorking
            return control
        }
    }

    func reminder(_ reminder: AutomationReview.Reminder, avatar: (String?) -> UIImage?) -> MenuBox {
        let image = avatar(reminder.agentID)
        let words = max(1, inner - 40)
        var lines: [MenuBox] = []
        if let title = reminder.title { lines.append(.text(title, layout.titleFont, PaperPalette.ink, width: words)) }
        if let note = reminder.note { lines.append(.text(note, layout.bodyFont, PaperPalette.inkSoft, width: words)) }
        let dot = MenuBox.dot(6, color: PaperPalette.amber).inset(top: max(4, (layout.metaFont.lineHeight - 6) / 2))
        lines.append(.line([dot, .text(reminder.outcome, layout.metaFont, PaperPalette.inkSoft, width: words - 13)], gap: 7, centered: false))
        let creature = MenuBox(size: CGSize(width: 30, height: 30)) {
            guard let image else { return FlowIcons.box("clock").inset(x: 4, top: 4).make() }
            let view = UIImageView(image: image)
            view.contentMode = .scaleAspectFit
            view.isAccessibilityElement = false
            return view
        }
        return MenuBox.line([creature, .column(lines, gap: 4, width: words)], gap: 10, centered: false)
            .inset(x: 14, top: 12, bottom: 13, width: width).card(FlowBrowserLayout.panel)
            .combined([reminder.title, reminder.note, reminder.outcome].compactMap(\.self).joined(separator: ", "))
    }
}

/// The page behind one of the two rows. It follows the review: a list that has changed while somebody reads it is drawn anew, and
/// the choice itself is made only on the card.
final class AutomationReviewPage: FlowChildPage {
    private let part: AutomationReview.Part
    private let review: () -> AutomationReview?
    /// The automations that would go on, as the computer names them for this review.
    private let canGoOn: () -> [LocatedFlow]
    /// What stands below the list when it has fewer than all of them. It gets both numbers.
    private let notListed: (_ listed: Int, _ count: Int) -> String?
    private let name: String
    private var last: AutomationReview.Detail?

    init(_ part: AutomationReview.Part, title: String, browser: FlowBrowserData, clock: MenuPageClock,
         review: @escaping () -> AutomationReview?, canGoOn: @escaping () -> [LocatedFlow],
         notListed: @escaping (Int, Int) -> String?) {
        self.part = part
        name = title
        self.review = review
        self.canGoOn = canGoOn
        self.notListed = notListed
        super.init(browser: browser, clock: clock)
    }

    required init?(coder: NSCoder) { nil }
    override var sides: CGFloat { 18 }
    override var topPadding: CGFloat { 8 }
    override var bottomPadding: CGFloat { 40 }

    override func viewDidLoad() {
        super.viewDidLoad()
        scroll.rowGap = 10
        setBar(name)
    }

    override func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        // Once the choice is made there's no review any more. The page keeps what it showed until the person goes back.
        if let now = review()?.card?.detail, now.part == part { last = now }
        let layout = FlowBrowserLayout(width: width, category: category)
        func text(_ words: String?) -> [MenuBox] {
            words.map { [MenuBox.text($0, layout.bodyFont, PaperPalette.inkSoft, width: width - 8).inset(x: 4, bottom: 4, width: width)] } ?? []
        }
        switch part {
        case .toCheck:
            return text(last?.lead) + (last?.reminders ?? []).map { AutomationReviewLayout(layout: layout).reminder($0, avatar: browser.avatar) }
                + text(last?.incomplete)
        case .canGoOn:
            let lookup = browser.lookup(now: now)
            let copies = canGoOn()
            return text(last?.lead) + copies.map { copy in
                layout.copy(copy, lookup: lookup, personaName: browser.personaName, style: .group, now: now,
                            showComputer: false, avatar: browser.avatar) { [weak self] in
                    guard let self else { return }
                    browser.open(copy, from: self)
                }
            } + text(last.flatMap { notListed(copies.count, $0.count) })
        }
    }
}
