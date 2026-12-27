import UIKit

struct HarnessMoveDetailsContent: Equatable, Sendable {
    var harness: String?
    var model: String?
    var canStart = false
    var move: HarnessMoveRecord?
    var canStop = false
    var canRetry = false
    var notice: String?
}

extension AgentDetailsRowPreparer {
    func harnessRows(_ content: HarnessMoveDetailsContent, name: String, width w: CGFloat,
                     textSize: String, now: Date) -> [Row] {
        let title: Font = .harnessMove(size: 16, strong: true, category: textSize)
        let body: Font = .harnessMove(size: 15, strong: false, category: textSize)
        let small: Font = .harnessMove(size: 13, strong: false, category: textSize)
        var rows: [Row] = []
        if let move = content.move {
            let inset: CGFloat = 16
            var y = inset
            var pieces: [Piece] = []
            func text(_ words: String, _ font: Font, _ ink: Ink, spacing: CGFloat = 0) {
                let piece = label(words, font, ink, inset, y, w - 2 * inset, lines: 0)
                pieces.append(piece)
                y = piece.frame.maxY + spacing
            }
            func action(_ words: String, _ action: Row.Action, _ ink: Ink) {
                let width = min(w - 2 * inset, natural(words, small) + 32)
                let caption = label(words, small, ink, inset + 16, y + 10, width - 32, lines: 0)
                let height = max(32, caption.frame.height + 20)
                pieces += [shape(.card, inset, y, width, height, radius: height / 2, stroke: ink, strokeAlpha: 0.55),
                           caption, control(box(inset, y - 5, max(44, width), max(44, height + 10)), words, action)]
                y += height + 4
            }

            switch move.state {
            case "done": text(HarnessMoveWords.done(name: name, harness: move.to.harness), title, .normal)
            case "aborted":
                text(HarnessMoveWords.stopped(name: name), title, .normal)
                if let reason = HarnessMoveWords.stoppedReason(move, name: name) { y += 6; text(reason, body, .soft) }
            case "stuck":
                text(HarnessMoveWords.stuck(name: name), title, .normal)
                if let reason = HarnessMoveWords.stoppedReason(move, name: name) { y += 6; text(reason, body, .soft) }
                y += 10
                if content.canRetry { action(HarnessMoveWords.retry, .retryHarnessMove, .normal) }
            default:
                text(HarnessMoveWords.moving(to: move.to.harness), title, .normal, spacing: 12)
                for step in move.steps {
                    let words = HarnessMoveWords.step(step, name: name, harness: move.to.harness)
                    let (icon, ink, meaning): (String, Ink, String)
                    switch step.state {
                    case "done": (icon, ink, meaning) = ("checkmark.circle.fill", .moss, String(localized: .Home.moveStepDone))
                    case "running": (icon, ink, meaning) = ("progress.indicator", .soft, String(localized: .Home.moveStepRunning))
                    case "waiting": (icon, ink, meaning) = ("clock", .amber, String(localized: .Home.moveStepWaiting))
                    case "failed": (icon, ink, meaning) = ("exclamationmark.circle.fill", .brick, String(localized: .Home.moveStepFailed))
                    default: (icon, ink, meaning) = ("circle", .faint, String(localized: .Home.moveStepNotStarted))
                    }
                    let x = inset + 28
                    let width = w - x - inset
                    let detail = HarnessMoveWords.stepDetail(step, now: now)
                    let side = detail.map { natural($0, small) + 2 } ?? 0
                    let fits = detail != nil && natural(words, body) + side + 10 <= width
                        && !UIContentSizeCategory(rawValue: textSize).isAccessibilityCategory
                    var stepLabel = label(words, body, icon == "circle" ? .soft : .normal, x, y,
                                          width - (fits ? side + 10 : 0), lines: 0)
                    stepLabel.accessibilityLabel = "\(words), \(meaning)"
                    let mark = step.state == "running"
                        ? Piece(frame: box(inset, y, 18, lineHeight(body)), content: .spinner)
                        : symbol(icon, 14, ink, inset, y, 18, lineHeight(body))
                    pieces += [mark, stepLabel]
                    if let detail, fits {
                        pieces.append(label(detail, small, .soft, w - inset - side, y + 1, side, lines: 0))
                    }
                    y = stepLabel.frame.maxY
                    if let detail, !fits {
                        let trailing = label(detail, small, .soft, x, y + 1, width, lines: 0)
                        pieces.append(trailing)
                        y = trailing.frame.maxY
                    }
                    y += 7
                }
                if content.canStop { y += 6; action(HarnessMoveWords.stop, .stopHarnessMove, .brick) }
            }
            rows.append(Row(id: .harnessMove, width: w, bodyHeight: y + inset, after: 10,
                            pieces: pieces, card: .whole, radius: 22))
            if let notice = content.notice {
                let piece = label(notice, small, .soft, 2, 0, w - 4, lines: 0)
                rows.append(Row(id: .heading("harness-move-notice"), width: w, bodyHeight: piece.frame.height,
                                after: 10, pieces: [piece]))
            }
        }
        return rows
    }
}
