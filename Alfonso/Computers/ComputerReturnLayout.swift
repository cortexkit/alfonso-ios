import UIKit

/// Draws a computer's return on its page: the card with the restore, the sheet with its parts, and the list of what is left to do.
@MainActor
struct ComputerReturnLayout {
    let width: CGFloat
    let category: UIContentSizeCategory
    private let headline: UIFont
    private let detail: UIFont
    private let state: UIFont
    private static let style = PaperSurface.Style.warm(radius: 18)
    private var inner: CGFloat { max(1, width - 32) }

    init(width: CGFloat, category: UIContentSizeCategory) {
        self.width = width
        self.category = category
        headline = PaperText.font(.subheadline, category: category, weight: .semibold, design: .rounded)
        detail = PaperText.font(.footnote, category: category)
        state = PaperText.font(.footnote, category: category, weight: .medium)
    }

    /// The whole card opens the sheet with the parts, if the computer has named any.
    func card(_ run: ComputerReturn.Run, open: @escaping () -> Void) -> MenuBox {
        let opens = !run.parts.isEmpty
        let sign = MenuBox.icon("arrow.trianglehead.counterclockwise", size: headline.pointSize, weight: .semibold,
                                color: run.hasStopped ? PaperPalette.amber : PaperPalette.ink)
        let chevron = opens ? MenuBox.icon("chevron.forward", size: 11, weight: .semibold) : nil
        // At the largest sizes the words need the whole width, so the sign stands above them.
        let stacked = category.isAccessibilityCategory
        let trailing = chevron.map { $0.size.width + 10 } ?? 0
        let words = max(1, inner - (stacked ? 0 : sign.size.width + 10) - trailing)
        var rows = [MenuBox.text(run.heading, headline, PaperPalette.ink, width: words)]
        rows += run.lines.map { .text($0, detail, PaperPalette.inkSoft, width: words, bodyLeading: true) }
        if let progress = run.progress { rows.append(bar(progress, width: words).inset(top: 6, bottom: 2)) }
        if let wayOn = run.wayOn { rows.append(.text(wayOn, detail, PaperPalette.ink, width: words, bodyLeading: true).inset(top: 4)) }
        let column = MenuBox.column(rows, gap: 4, width: words)
        let height = max(column.size.height, sign.size.height) + (stacked ? sign.size.height + 6 : 0)
        let top = stacked ? sign.size.height + 6 : 0
        var pieces = [(sign, CGPoint(x: 0, y: stacked ? 0 : max(0, (headline.lineHeight - sign.size.height) / 2))),
                      (column, CGPoint(x: stacked ? 0 : sign.size.width + 10, y: top))]
        if let chevron {
            pieces.append((chevron, CGPoint(x: inner - chevron.size.width, y: top + max(0, (headline.lineHeight - chevron.size.height) / 2))))
        }
        let panel = MenuBox.positioned(pieces, width: inner, height: height)
            .inset(x: 16, top: 16, bottom: 16, width: width).card(Self.style)
        let spoken = ([run.heading] + run.lines + [run.wayOn].compactMap(\.self)).joined(separator: " ")
        let percent = run.progress.map { SentenceValues().percent(Self.share($0) * 100) }
        return opens ? panel.action(spoken, value: percent, perform: open) : panel.combined(spoken)
    }

    /// The parts in the order in which they come back.
    func parts(_ run: ComputerReturn.Run) -> [MenuBox] {
        var rows = [MenuBox.text(run.heading, PaperText.font(.title3, category: category, weight: .semibold, design: .rounded),
                                 PaperPalette.ink, width: width, header: true)]
        if let lead = run.partsLead { rows.append(.text(lead, detail, PaperPalette.inkSoft, width: width, bodyLeading: true)) }
        return rows + run.parts.enumerated().map { part($1, isFirst: $0 == 0) }
    }

    private func part(_ part: ComputerReturn.Part, isFirst: Bool) -> MenuBox {
        let color = part.isBack ? PaperPalette.moss : PaperPalette.inkSoft
        let stacked = category.isAccessibilityCategory
        // A long name wraps before the state does: the state is one short word or two.
        let said = part.state.map { MenuBox.text($0, state, color, width: stacked ? width : width * 0.45) }
        let beside = stacked ? 0 : said.map { $0.size.width + 12 } ?? 0
        var words = [MenuBox.text(part.name, headline, PaperPalette.ink, width: max(1, width - beside))]
        if let detail = part.detail { words.append(.text(detail, self.detail, PaperPalette.inkSoft, width: max(1, width - beside), bodyLeading: true)) }
        if stacked, let said { words.append(said) }
        let column = MenuBox.column(words, gap: 3)
        var pieces = [(column, CGPoint(x: 0, y: 12))]
        if !stacked, let said {
            pieces.append((said, CGPoint(x: width - said.size.width, y: 12 + max(0, (headline.lineHeight - state.lineHeight) / 2))))
        }
        let height = max(column.size.height, stacked ? 0 : said?.size.height ?? 0) + 24
        if !isFirst { pieces.append((line(width: width), .zero)) }
        return MenuBox.positioned(pieces, width: width, height: height)
            .combined([part.name, part.state, part.detail].compactMap(\.self).joined(separator: ", "))
    }

    /// What the person still has to do, with a box to tick for each and the way there where this app has one.
    func tasks(_ page: ComputerReturn, tick: @escaping (ComputerReturn.Task, Bool) -> Void,
               open: @escaping (TroublePlace) -> Void) -> [MenuBox] {
        guard !page.tasks.isEmpty else { return [] }
        var rows: [MenuBox] = []
        for (index, task) in page.tasks.enumerated() {
            if index > 0 { rows.append(line(width: inner).inset(x: 16, width: width)) }
            rows.append(row(task, tick: tick, open: open))
        }
        let left = page.tasks.count { !$0.isDone }
        let title = MenuBox.section(page.tasksTitle, width: width, category: category, scales: true, header: true)
        let count = MenuBox.text(SentenceValues().count(left), detail, PaperPalette.inkSoft, width: 60)
        let heading = left == 0 ? title : MenuBox.line([title, count], gap: 8)
        var result = [heading.inset(x: 6, top: 6, width: width),
                      MenuBox.column(rows, gap: 0, width: width).inset(top: 4, bottom: 4, width: width).card(Self.style)]
        if let refused = page.refusedTick {
            result.append(.text(refused, detail, PaperPalette.brick, width: width - 12, bodyLeading: true).inset(x: 6, width: width))
        }
        return result
    }

    private func row(_ task: ComputerReturn.Task, tick: @escaping (ComputerReturn.Task, Bool) -> Void,
                     open: @escaping (TroublePlace) -> Void) -> MenuBox {
        // The box is as wide as a finger needs, and its circle stands in line with the page's other cards.
        let side = max(44, headline.lineHeight + 20)
        let words = max(1, width - side - 16)
        let title = title(task, width: words)
        let top = max(12, (side - headline.lineHeight) / 2)
        let titled = MenuBox.positioned([(circle(task.isDone, side: side), .zero), (title, CGPoint(x: side, y: top))],
                                        width: width, height: max(side, top + title.size.height + 12))
        let line = MenuBox(size: titled.size) {
            ComputerTaskControl(content: titled.make(), title: task.title, isDone: task.isDone, isEnabled: task.canTick) { tick(task, $0) }
        }
        guard let place = task.place, !task.isDone else { return line }
        let link = MenuBox.text(place.title, state, PaperPalette.info, width: words)
        let height = max(44, link.size.height + 16)
        let way = MenuBox.positioned([(link, CGPoint(x: side, y: 0))], width: width, height: height)
            .action(place.title) { open(place) }
        // The link belongs to its sentence, so it starts right below it although its area for the finger is taller.
        return .positioned([(line, .zero), (way, CGPoint(x: 0, y: titled.size.height - 8))],
                           width: width, height: titled.size.height - 8 + height - 8)
    }

    private func title(_ task: ComputerReturn.Task, width: CGFloat) -> MenuBox {
        let box = MenuBox.text(task.title, headline, task.isDone ? PaperPalette.inkFaint : PaperPalette.ink, width: width)
        guard task.isDone else { return box }
        return MenuBox(size: box.size) {
            let view = box.make()
            guard let label = view as? UILabel, let text = label.attributedText else { return view }
            let struck = NSMutableAttributedString(attributedString: text)
            struck.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: NSRange(location: 0, length: struck.length))
            label.attributedText = struck
            return label
        }
    }

    private func circle(_ isDone: Bool, side: CGFloat) -> MenuBox {
        let sign = MenuBox.icon(isDone ? "checkmark.circle.fill" : "circle", size: headline.pointSize + 5, weight: .regular,
                                color: isDone ? PaperPalette.moss : PaperPalette.inkFaint)
        return .positioned([(sign, CGPoint(x: (side - sign.size.width) / 2, y: (side - sign.size.height) / 2))], width: side, height: side)
    }

    private func bar(_ progress: Double, width: CGFloat) -> MenuBox {
        MenuBox(size: CGSize(width: width, height: 4)) { ComputerReturnBar(Self.share(progress)) }
    }

    private func line(width: CGFloat) -> MenuBox {
        MenuBox(size: CGSize(width: width, height: 1 / max(1, UITraitCollection.current.displayScale))) {
            let line = UIView()
            line.backgroundColor = PaperPalette.hairline
            line.accessibilityElementsHidden = true
            return line
        }
    }

    private static func share(_ progress: Double) -> Double { progress.isFinite ? min(1, max(0, progress)) : 0 }
}

private final class ComputerReturnBar: UIView {
    private let filled = UIView()
    private let share: Double

    init(_ share: Double) {
        self.share = share
        super.init(frame: .zero)
        backgroundColor = PaperPalette.sunken
        filled.backgroundColor = PaperPalette.moss
        clipsToBounds = true
        accessibilityElementsHidden = true
        addSubview(filled)
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = bounds.height / 2
        let length = bounds.width * share
        filled.frame = CGRect(x: effectiveUserInterfaceLayoutDirection == .rightToLeft ? bounds.width - length : 0, y: 0,
                              width: length, height: bounds.height)
    }
}

/// One line of the list, ticked by a tap anywhere on it. VoiceOver reads it as a switch.
private final class ComputerTaskControl: UIControl {
    private let content: UIView

    init(content: UIView, title: String, isDone: Bool, isEnabled: Bool, tick: @escaping (Bool) -> Void) {
        self.content = content
        super.init(frame: .zero)
        content.isUserInteractionEnabled = false
        content.accessibilityElementsHidden = true
        addSubview(content)
        self.isEnabled = isEnabled
        isAccessibilityElement = true
        accessibilityLabel = title
        accessibilityTraits = isEnabled ? [.toggleButton, .button] : [.toggleButton, .button, .notEnabled]
        accessibilityValue = isDone ? "1" : "0"
        addAction(UIAction { _ in
            Haptics.play(.light)
            tick(!isDone)
        }, for: .touchUpInside)
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        content.frame = bounds
    }
}
