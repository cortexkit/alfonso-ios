import Observation
import SignedKit
import UIKit

/// The sheet in which the person updates several computers: first the ticks, then how far each one is. It can be closed at any time. The round
/// belongs to `UpdateRound` and goes on without it.
@MainActor
final class ComputerUpdateSheet: HiringSheet {
    private weak var round: UpdateRound?
    private let check: () -> DeviceOwnerCheck
    private let now: () -> Date
    private var heading = ""
    private let closed: () -> Void

    init(round: UpdateRound, check: @escaping () -> DeviceOwnerCheck = DeviceOwnerCheck.current, now: @escaping () -> Date = Date.init,
         closed: @escaping () -> Void = {}) {
        self.round = round
        self.check = check
        self.now = now
        self.closed = closed
        let words = CauseText(now: now())
        Self.openTicksIfAsked(round)
        super.init(title: (round.window?.title ?? round.stand?.title).map(words.string) ?? "")
        follow()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        guard isBeingDismissed || presentingViewController == nil else { return }
        round?.close()
        closed()
    }

    private func follow() {
        withObservationTracking {
            _ = (round?.window, round?.stand, round?.isConfirming, round?.problem)
        } onChange: { [weak self] in
            Task { @MainActor in self?.changed() }
        }
    }

    private func changed() {
        follow()
        guard let round, let title = round.window?.title ?? round.stand?.title else {
            if presentingViewController != nil { dismiss(animated: true) }
            return
        }
        Self.openTicksIfAsked(round)
        redraw(heading: CauseText(now: now()).string(round.window?.title ?? title))
    }

    /// If the rules ask for another confirmation, the ticks come back, with the reason above them.
    private static func openTicksIfAsked(_ round: UpdateRound) {
        if round.window == nil, case .askAgain? = round.stand?.next { round.open() }
    }

    override func boxes(_ layout: HiringLayout) -> (content: MenuBox, footer: MenuBox) {
        guard let round else { return (.empty(0), .empty(0)) }
        let words = CauseText(now: now())
        if let window = round.window { return ticks(window, round, layout, words) }
        if let stand = round.stand { return lines(stand, round, layout, words) }
        return (.empty(0), .empty(0))
    }

    // MARK: The ticks

    private func ticks(_ window: AllComputers.UpdateWindow, _ round: UpdateRound, _ layout: HiringLayout,
                       _ words: CauseText) -> (content: MenuBox, footer: MenuBox) {
        var boxes: [MenuBox] = []
        if case .askAgain(_, let says)? = round.stand?.next {
            boxes.append(sentence(says, layout, words, color: PaperPalette.ink))
        }
        boxes.append(sentence(window.whatHappens, layout, words))
        boxes.append(layout.group(window.rows.map { tick($0, round, layout, words) }, ruleStart: layout.cardInset, padded: false))
        if let problem = problem(round, layout) { boxes.append(problem) }
        let cancel = layout.button(String(localized: .Shared.cancelAction)) { [weak self] in self?.closePressed() }
        guard let button = window.button else { return (.column(boxes, gap: 14, width: layout.width), cancel) }
        // The signature is for what stands here, so the press carries it along.
        let press = PaperButton(words.string(button), symbol: check().symbol, style: .init(kind: .primary)) { [weak round] in round?.confirm(window) }
        press.isWorking = round.isConfirming
        press.traitOverrides.preferredContentSizeCategory = layout.category
        let pressed = layout.box(press, width: layout.width, height: press.measuredSize(width: layout.width, category: layout.category).height)
        return (.column(boxes, gap: 14, width: layout.width), .column([pressed.speaking(button.language), cancel], gap: 8, width: layout.width))
    }

    private func tick(_ row: AllComputers.TickRow, _ round: UpdateRound, _ layout: HiringLayout, _ words: CauseText) -> MenuBox {
        let canBeTicked = row.planDigest != nil, refusal = round.stand?.refusal(of: row.id)
        let mark = MenuBox.icon(row.isTicked ? "checkmark.circle.fill" : "circle", size: 20,
                                color: row.isTicked ? PaperPalette.ink : PaperPalette.inkFaint)
        // How many updates it has stands at the end of the line. Why it can't be ticked needs a line of its own.
        let box = body(row.name, row.says, quote: row.quote, refusal: refusal, note: row.asksFirst, leading: mark, layout, words,
                       color: canBeTicked ? PaperPalette.ink : PaperPalette.inkSoft, saysAtTheEnd: canBeTicked)
        return layout.touchRow(box).action(words.string(row.name), value: spoken([row.says, row.asksFirst, refusal], words),
                                           enabled: canBeTicked && !round.isConfirming, selected: row.isTicked) { [weak round] in
            round?.toggle(row.id)
        }
    }

    // MARK: The round

    private func lines(_ stand: AllComputers.RoundStand, _ round: UpdateRound, _ layout: HiringLayout,
                       _ words: CauseText) -> (content: MenuBox, footer: MenuBox) {
        var boxes = stand.isOver ? [] : [sentence(stand.above, layout, words)]
        boxes.append(layout.group(stand.lines.map { line in
            body(line.name, line.says, quote: line.quote, refusal: line.refusal, leading: Self.sign(line.state), layout, words)
        }, ruleStart: layout.cardInset))
        if let problem = problem(round, layout) { boxes.append(problem) }
        let close = layout.button(String(localized: .Computers.doneCommand)) { [weak self] in self?.closePressed() }
        if let stop = stand.stop {
            let button = layout.button(words.string(stop.label)) { [weak round] in round?.stopAfter(stand) }.speaking(stop.label.language)
            return (.column(boxes, gap: 14, width: layout.width), .column([button, close], gap: 8, width: layout.width))
        }
        guard case .askToGoOn(_, _, let says, let button) = stand.next else {
            return (.column(boxes, gap: 14, width: layout.width), close)
        }
        boxes.append(sentence(says, layout, words, color: PaperPalette.amber))
        let goOn = layout.button(.init(title: words.string(button), kind: .primary) { [weak round] in round?.goOn(stand) }).speaking(button.language)
        // Closing the sheet leaves the question open, and nothing else begins as long as it is.
        return (.column(boxes, gap: 14, width: layout.width), .column([goOn, close], gap: 8, width: layout.width))
    }

    static func sign(_ state: AllComputers.RunState) -> MenuBox {
        switch state {
        case .starts, .working, .restarting, .busy: .spinner()
        case .updated: .icon("checkmark.circle.fill", size: 20, color: PaperPalette.moss)
        case .trouble, .nothingChanged, .notFinished, .away, .doesntStart, .allowThere: .icon("exclamationmark.circle.fill", size: 20, color: PaperPalette.amber)
        case .waits, .offNow, .notStarted, .other: .icon("circle", size: 20, color: PaperPalette.inkFaint)
        }
    }

    // MARK: Pieces

    private func problem(_ round: UpdateRound, _ layout: HiringLayout) -> MenuBox? {
        let words: String
        switch round.problem {
        case nil: return nil
        case .notSigned?: words = VerificationWords.incomplete
        case .notSaved?: words = String(localized: .Computers.updatesNotSaved)
        }
        return layout.note(words, color: PaperPalette.amber)
    }

    private func sentence(_ text: SharedSentence, _ layout: HiringLayout, _ words: CauseText, color: UIColor = PaperPalette.inkSoft) -> MenuBox {
        layout.note(words.string(text), color: color).speaking(text.language)
    }

    private func body(_ name: SharedSentence, _ says: SharedSentence, quote: String?, refusal: SharedSentence?, note: SharedSentence? = nil, leading: MenuBox,
                      _ layout: HiringLayout, _ words: CauseText, color: UIColor = PaperPalette.ink, saysAtTheEnd: Bool = false) -> MenuBox {
        // Every sign has the same room, so that a line doesn't move when its computer begins or is done.
        let room: CGFloat = 24
        let sign = MenuBox.positioned([(leading, CGPoint(x: (room - leading.size.width) / 2, y: (room - leading.size.height) / 2))], width: room, height: room)
        return layout.row(leading: sign) { width in
            let title = layout.words(words.string(name), width: width, weight: .semibold, color: color).speaking(name.language)
            let below = layout.note(words.string(says), width: width).speaking(says.language)
            let first = saysAtTheEnd && title.size.width + 12 + below.size.width <= width ? [Self.line(title, below, width: width)] : [title, below]
            let more = [note.map { layout.note(words.string($0), width: width).speaking($0.language) },
                        refusal.map { layout.note(words.string($0), width: width, color: PaperPalette.amber).speaking($0.language) },
                        quote.map { layout.note("“\($0)”", width: width).speaking("en") }].compactMap { $0 }
            return .column(first + more, gap: 2, width: width)
        }
    }

    private static func line(_ start: MenuBox, _ end: MenuBox, width: CGFloat) -> MenuBox {
        let height = max(start.size.height, end.size.height)
        return .positioned([(start, CGPoint(x: 0, y: (height - start.size.height) / 2)),
                            (end, CGPoint(x: width - end.size.width, y: (height - end.size.height) / 2))], width: width, height: height)
    }

    private func spoken(_ sentences: [SharedSentence?], _ words: CauseText) -> String {
        sentences.compactMap { $0.map(words.string) }.joined(separator: ", ")
    }
}
