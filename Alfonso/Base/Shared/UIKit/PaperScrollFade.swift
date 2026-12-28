import UIKit

/// A soft edge in the page's color, laid over the place where a scrolling list
/// goes under something pinned, so its rows aren't cut off there.
package final class PaperScrollFade: UIView {
    package enum Edge { case top, bottom }

    package static let height: CGFloat = 28
    package override class var layerClass: AnyClass { CAGradientLayer.self }
    private let color: UIColor

    package init(edge: Edge, color: UIColor) {
        self.color = color
        super.init(frame: .zero)
        alpha = 0
        isUserInteractionEnabled = false
        guard let gradient = layer as? CAGradientLayer else { return }
        gradient.startPoint = CGPoint(x: 0.5, y: edge == .top ? 0 : 1)
        gradient.endPoint = CGPoint(x: 0.5, y: edge == .top ? 1 : 0)
        gradient.locations = [0, 0.35, 0.7, 1]
        colorEdge()
        registerForTraitChanges(UITraitCollection.systemTraitsAffectingColorAppearance) { (view: Self, _) in view.colorEdge() }
    }

    @available(*, unavailable)
    package required init?(coder: NSCoder) { fatalError("Not used") }

    /// It grows with the part of the list that is hidden behind it, so the
    /// first and the last row are never veiled when they are in full view.
    package func show(hidden: CGFloat) { alpha = min(1, max(0, hidden / Self.height)) }

    private func colorEdge() {
        let edge = color.resolvedColor(with: traitCollection)
        (layer as? CAGradientLayer)?.colors = [1, 0.7, 0.2, 0].map { edge.withAlphaComponent($0).cgColor }
    }
}
