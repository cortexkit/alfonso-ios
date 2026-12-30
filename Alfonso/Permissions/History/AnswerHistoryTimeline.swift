import UIKit

/// Keeps the row at the top of the viewport when the rules insert late answers above it.
@MainActor
struct AnswerHistoryTimeline {
    struct Row {
        let key: String
        let top: CGFloat
        let bottom: CGFloat
    }

    private(set) var rows: [Row] = []

    /// Only the day cards are scroll groups; each child is one rule row, in the same order.
    init(keys: [String] = [], boxes: [MenuBox] = [], top: CGFloat = 0) {
        var pending = keys[...], y = top
        for box in boxes {
            defer { y += box.size.height }
            guard let group = box.group else { continue }
            var top = y + group.top
            for row in group.rows {
                guard let key = pending.popFirst() else { return }
                rows.append(.init(key: key, top: top, bottom: top + row.size.height))
                top += row.size.height
            }
        }
    }

    func firstVisible(at offset: CGFloat) -> Row? { rows.first { $0.bottom > offset } }

    func displacement(of anchor: Row) -> CGFloat? { rows.first { $0.key == anchor.key }.map { $0.top - anchor.top } }
}
