import UIKit

/// How a long post opens and closes: its words keep their place, and its lower edge moves together with everything below it. Only
/// what is on the screen moves. Every view has its final frame from the start, so touches and VoiceOver never meet one on its way.
@MainActor
enum RoomFoldMotion {
    static let key = "fold"
    static let duration: TimeInterval = 0.3

    /// The view starts `distance` below its place.
    static func move(_ view: UIView, from distance: CGFloat) {
        guard distance != 0 else { return }
        add("transform.translation.y", from: distance, to: 0, on: view.layer)
    }

    /// The view starts with another frame. What is in it keeps its distance to the upper left corner.
    static func reshape(_ view: UIView, from frame: CGRect) {
        let layer = view.layer, anchor = layer.anchorPoint
        guard frame != view.frame else { return }
        add("bounds.size", from: frame.size, to: layer.bounds.size, on: layer)
        add("position", from: CGPoint(x: frame.minX + frame.width * anchor.x, y: frame.minY + frame.height * anchor.y),
            to: layer.position, on: layer)
    }

    private static func add<Value>(_ path: String, from: Value, to: Value, on layer: CALayer) {
        let animation = CABasicAnimation(keyPath: path)
        animation.preferredFrameRateRange = AppFrameRate.standard
        animation.fromValue = from
        animation.toValue = to
        animation.duration = duration
        animation.timingFunction = CAMediaTimingFunction(controlPoints: 0.25, 0.1, 0.25, 1)
        layer.add(animation, forKey: "\(key) \(path)")
    }

    /// Runs `after` when the movements that `body` starts are over.
    static func run(_ body: () -> Void, after: @escaping @MainActor () -> Void) {
        CATransaction.begin()
        CATransaction.setCompletionBlock { MainActor.assumeIsolated(after) }
        body()
        CATransaction.commit()
    }
}

/// The parts of a drawn post that take part when it opens or closes.
@MainActor
struct RoomFoldParts {
    let card: UIView
    /// The words above "Show more".
    let words: UIView
    /// "Show more" and what follows it in the card.
    let below: [UIView]
    /// What stands under the card in the same row.
    let after: [UIView]

    /// Nil when the row isn't a post that can be opened. `view` was made from `drawing`, so both have the same children.
    init?(_ drawing: RoomRowDrawing, in view: UIView) {
        let rows = Array(zip(drawing.children, view.subviews))
        for (child, inside) in rows {
            if let found = Self(child, card: inside, in: rows) ?? Self(child, in: inside) {
                self = found
                return
            }
        }
        return nil
    }

    /// Nil when `card` isn't the one that "Show more" stands in.
    private init?(_ child: RoomRowDrawing, card: UIView, in rows: [(RoomRowDrawing, UIView)]) {
        guard let stack = child.children.first, let stackView = card.subviews.first else { return nil }
        let parts = Array(zip(stack.children, stackView.subviews))
        guard let fold = parts.firstIndex(where: { $0.0.isFoldControl }), fold > 0 else { return nil }
        self.card = card
        words = parts[fold - 1].1
        below = parts[fold...].map(\.1)
        after = rows.map(\.1).filter { $0.frame.minY >= card.frame.maxY }
    }
}

private extension RoomRowDrawing {
    var isFoldControl: Bool {
        switch action {
        case .fold, .foldPending: true
        default: false
        }
    }
}
