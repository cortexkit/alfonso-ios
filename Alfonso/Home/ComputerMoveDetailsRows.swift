import UIKit

/// The computer rows of the Runs on card: the computer the Fonso lives on, and the way to another one.
struct ComputerMoveRows {
    let name: String
    let canMove: Bool
    let open: () -> Void
}

/// What the Setup tab draws of a Fonso's computer and its move. Empty where the computer offers no move.
struct ComputerMoveDetailsContent: Equatable {
    var computer: String?
    var canMove = false
    /// The card with `ComputerMoveWords.nameMark` in place of the Fonso's name (`ComputerMoveWords.line`).
    var card: ComputerMoveCard?
    var isStopping = false
    var name = ""
    var creature: UIImage?

    init() {}

    @MainActor init(_ model: ComputerMoveModel, creature: UIImage?) {
        card = model.card(name: ComputerMoveWords.nameMark)
        guard model.offered || card != nil else { return }
        computer = model.computerName
        canMove = model.canChoose
        guard card != nil else { return }
        isStopping = model.isStopping
        name = model.shownName
        self.creature = creature
    }

    static func == (left: Self, right: Self) -> Bool {
        left.computer == right.computer && left.canMove == right.canMove && left.card == right.card
            && left.isStopping == right.isStopping && left.name == right.name && left.creature === right.creature
    }
}

extension DetailsTabRows {
    /// The card of a move under way or just ended. Its height is measured before it is placed.
    func computerMove(_ content: ComputerMoveDetailsContent, stop: @escaping () -> Void) -> MenuBox? {
        guard let card = content.card else { return nil }
        let edge: CGFloat = 16
        let inside = max(1, width - 2 * edge)
        let side = InlineCreature.scaled(InlineCreature.side, .subheadline, category)
        let body = PaperText.font(.subheadline, category: category)
        let small = PaperText.font(.caption1, category: category)
        func text(_ words: String, _ font: UIFont, _ color: UIColor, width: CGFloat) -> MenuBox {
            .text(ComputerMoveWords.line(words, name: content.name), font, color, width: width, side: side) { _ in content.creature }
        }
        var rows: [MenuBox] = []
        func add(_ box: MenuBox, after gap: CGFloat) { rows.append(rows.isEmpty ? box : box.inset(top: gap)) }
        func heading(_ words: String) {
            add(.text(words, PaperText.font(.subheadline, category: category, weight: .semibold), PaperPalette.ink, width: inside,
                      header: true), after: 0)
        }

        switch card {
        case let .moving(title, alert, steps, action, note):
            heading(title)
            if let alert { add(text(alert, body, PaperPalette.brick, width: inside), after: 8) }
            for (index, step) in steps.enumerated() { add(computerMoveStep(step, name: content.name, inside: inside, text: text), after: index == 0 ? 12 : 9) }
            switch action {
            case .stop: add(ComputerMoveStopButton.box(width: inside, category: category, enabled: !content.isStopping, stop: stop), after: 9)
            case .stopping: add(text(ComputerMoveWords.stopping, small, PaperPalette.inkSoft, width: inside), after: 12)
            case let .late(words), let .paused(words): add(text(words, small, PaperPalette.inkSoft, width: inside), after: 12)
            case nil: break
            }
            if let note { add(text(note, small, PaperPalette.brick, width: inside), after: 8) }
        case let .stuck(title, first, second), let .stopped(title, first, second):
            heading(title)
            add(text(first, body, PaperPalette.ink, width: inside), after: 8)
            add(text(second, body, PaperPalette.inkSoft, width: inside), after: 4)
        case let .done(title, banner, losses):
            heading(title)
            let mark = MenuBox.icon("checkmark.circle.fill", size: 15, color: PaperPalette.moss)
            let words = text(banner, body, PaperPalette.ink, width: inside - mark.size.width - 8)
            add(.positioned([(mark, CGPoint(x: 0, y: max(0, (body.lineHeight - mark.size.height) / 2))),
                             (words, CGPoint(x: mark.size.width + 8, y: 0))],
                            width: inside, height: max(mark.size.height, words.size.height)), after: 8)
            if let losses {
                let room = inside - 24
                let lines = MenuBox.column([
                    .text(ComputerMoveWords.losses, PaperText.font(.footnote, category: category, weight: .semibold), PaperPalette.warning, width: room),
                    text(losses, small, PaperPalette.inkSoft, width: room),
                ], gap: 3, width: room)
                add(lines.inset(x: 12, top: 10, bottom: 10, width: inside)
                    .card(MenuFurnitureLayout.edge(0, radius: 12, fill: PaperPalette.amberWash, shadow: false)), after: 12)
            }
        }
        return MenuBox.column(rows, gap: 0, width: inside).inset(x: edge, top: 14, bottom: 14, width: width).card(.paper)
    }

    private func computerMoveStep(_ step: ComputerMoveCard.Step, name: String, inside: CGFloat,
                                  text: (String, UIFont, UIColor, CGFloat) -> MenuBox) -> MenuBox {
        let body = PaperText.font(.subheadline, category: category)
        let mark: MenuBox, meaning: String
        switch step.mark {
        case .done: (mark, meaning) = (.icon("checkmark.circle.fill", size: 15, color: PaperPalette.moss), String(localized: .Home.moveStepDone))
        case .running: (mark, meaning) = (.spinner(category: category), String(localized: .Home.moveStepRunning))
        case .waiting: (mark, meaning) = (.icon("clock", size: 15, color: PaperPalette.warning), String(localized: .Home.moveStepWaiting))
        case .failed: (mark, meaning) = (.icon("exclamationmark.circle.fill", size: 15, color: PaperPalette.brick), String(localized: .Home.moveStepFailed))
        case .notStarted: (mark, meaning) = (.icon("circle", size: 15), String(localized: .Home.moveStepNotStarted))
        }
        // Every mark stands in the same column, so the words don't move when a step goes on.
        let column = max(20, MenuBox.spinner(category: category).size.width)
        let x = column + 8
        var lines = [text(step.words, body, step.mark == .notStarted ? PaperPalette.inkSoft : PaperPalette.ink, inside - x)]
        if let note = step.note {
            lines.append(text(note, PaperText.font(.caption1, category: category),
                              step.mark == .failed ? PaperPalette.brick : PaperPalette.warning, inside - x))
        }
        let words = MenuBox.column(lines, gap: 1, width: inside - x)
        let top = max(0, (mark.size.height - body.lineHeight) / 2)
        let box = MenuBox.positioned([
            (mark, CGPoint(x: (column - mark.size.width) / 2, y: top + (body.lineHeight - mark.size.height) / 2)),
            (words, CGPoint(x: x, y: top)),
        ], width: inside, height: max(mark.size.height, top + words.size.height))
        // One element to VoiceOver: what the step is, how it stands and why it waits.
        return box.combined([step.words, meaning, step.note].compactMap { $0 }.joined(separator: ", ")
            .replacingOccurrences(of: ComputerMoveWords.nameMark, with: name))
    }
}

/// "Stop the move" as a small capsule that can be pressed in a full row's height.
private final class ComputerMoveStopButton: UIView {
    private static let style = PaperButton.Style(kind: .danger, compact: true)
    private let button: PaperButton
    private let size: CGSize

    static func box(width: CGFloat, category: UIContentSizeCategory, enabled: Bool, stop: @escaping () -> Void) -> MenuBox {
        let size = PaperButton.size(for: ComputerMoveWords.stop, width: width, category: category, style: style)
        return MenuBox(size: CGSize(width: size.width, height: max(44, size.height))) {
            ComputerMoveStopButton(size: size, enabled: enabled, stop: stop)
        }
    }

    private init(size: CGSize, enabled: Bool, stop: @escaping () -> Void) {
        self.size = size
        button = PaperButton(ComputerMoveWords.stop, style: Self.style, action: stop)
        super.init(frame: .zero)
        button.isEnabled = enabled
        addSubview(button)
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        button.frame = CGRect(x: 0, y: (bounds.height - size.height) / 2, width: size.width, height: size.height)
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        bounds.contains(point) && button.isEnabled ? button : super.hitTest(point, with: event)
    }
}
