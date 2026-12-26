import UIKit

/// Cards and tiled link drawing share the graph's model-space coordinates.
/// The outer scroll view zooms the entire canvas without laying it out again.
final class WorkGraphCanvas: UIView {
    static let cardWidth = WorkGraphGeometry.cardWidth
    static let cardHeight = WorkGraphGeometry.cardHeight
    static let columnGap = WorkGraphGeometry.columnGap
    static let layerGap = WorkGraphGeometry.layerGap
    static let tileSide = WorkGraphGeometry.tileSide

    private enum Item: Hashable {
        case group(Int), tile(Int), card(String)
    }

    private struct Placement {
        let item: Item
        let frame: CGRect
    }

    // One row of graph space beyond the viewport covers steps about to enter it.
    private static let overscan = cardHeight + layerGap
    private var drawing: WorkGraphDrawing?
    private var tint: CreatureTint = .neutral
    /// The creature of a Fonso a step names.
    var creature: (String) -> UIImage? = { _ in nil }
    private var step: (String) -> WorkGraphPresentation.Step? = { _ in nil }
    private var open: (String) -> (() -> Void)? = { _ in nil }
    private var placements: [Placement] = []
    private var lastViewport: CGRect?
    private var visiblePlacements: [Int] = []
    private var mounted: [Item: UIView] = [:]
    private var cards: [String: WorkGraphStepCard] = [:]
    private(set) var cardConfigurations = 0

    init() { super.init(frame: .zero) }

    convenience init(layout: WorkGraphLayout, tint: CreatureTint,
                     step: @escaping (String) -> WorkGraphPresentation.Step?,
                     open: @escaping (String) -> (() -> Void)?) {
        self.init()
        let drawing = WorkGraphDrawing(layout: layout)
        frame.size = drawing.size
        install(drawing, margin: 0, tint: tint, step: step, open: open)
        updateViewport(bounds)
    }

    required init?(coder: NSCoder) { nil }

    func install(_ drawing: WorkGraphDrawing, margin: CGFloat, tint: CreatureTint,
                 step: @escaping (String) -> WorkGraphPresentation.Step?,
                 open: @escaping (String) -> (() -> Void)?) {
        self.drawing = drawing
        self.tint = tint
        self.step = step
        self.open = open
        lastViewport = nil
        cards = cards.filter { drawing.origins[$0.key] != nil }
        for (item, view) in mounted {
            if case let .card(id) = item, cards[id] != nil { continue }
            view.removeFromSuperview()
            mounted.removeValue(forKey: item)
        }

        placements = drawing.layout.groups.enumerated().map { index, group in
            Placement(item: .group(index), frame: Self.frame(of: group, in: drawing.layout).offsetBy(dx: margin, dy: margin))
        }
        placements += drawing.tiles.enumerated().map { index, tile in
            Placement(item: .tile(index), frame: tile.frame.offsetBy(dx: margin, dy: margin))
        }
        for id in drawing.layout.layers.joined() {
            guard let origin = drawing.origins[id] else { continue }
            placements.append(Placement(item: .card(id), frame: CGRect(x: origin.x + margin, y: origin.y + margin,
                width: Self.cardWidth, height: Self.cardHeight)))
        }
    }

    /// The scroll view supplies this rectangle after applying its zoom and centring.
    func updateViewport(_ viewport: CGRect) {
        guard let drawing, !viewport.isEmpty, viewport != lastViewport else { return }
        let changedDrawing = lastViewport == nil
        lastViewport = viewport
        let area = viewport.insetBy(dx: -Self.overscan, dy: -Self.overscan)
        let next = placements.indices.filter { placements[$0].frame.intersects(area) }
        guard changedDrawing || next != visiblePlacements else { return }
        visiblePlacements = next
        let wanted = Set(next.map { placements[$0].item })
        for (item, view) in mounted where !wanted.contains(item) {
            view.removeFromSuperview()
            mounted.removeValue(forKey: item)
        }

        // Keep panels behind the links and cards, and card reading order the
        // same as the full drawing even when approaching it from below.
        var z = 0
        var accessible: [UIView] = []
        for index in next {
            let placement = placements[index]
            let existing = mounted[placement.item]
            let view: UIView
            if let existing, !changedDrawing {
                view = existing
            } else {
                guard let new = makeView(for: placement.item, drawing: drawing) else {
                    existing?.removeFromSuperview()
                    mounted.removeValue(forKey: placement.item)
                    continue
                }
                view = new
                view.frame = placement.frame
                insertSubview(view, at: z)
                mounted[placement.item] = view
            }
            z += 1
            if view.isAccessibilityElement { accessible.append(view) }
        }
        accessibilityElements = accessible
    }

    private func makeView(for item: Item, drawing: WorkGraphDrawing) -> UIView? {
        switch item {
        case let .group(index): return WorkGraphGroupPanel(title: drawing.layout.groups[index].title)
        case let .tile(index): return WorkGraphLinkTile(tile: drawing.tiles[index])
        case let .card(id):
            guard let step = step(id) else { return nil }
            let action = open(id)
            // A card keeps its identity while detached, but may have a newer
            // presentation or transcript action by the time it is seen again.
            if let card = cards[id] {
                if card.configure(step, open: action, creature: picture(for: step)) { cardConfigurations += 1 }
                return card
            }
            let card = WorkGraphStepCard(step: step, tint: tint, open: action, creature: picture(for: step))
            cards[id] = card
            cardConfigurations += 1
            return card
        }
    }

    private func picture(for step: WorkGraphPresentation.Step) -> UIImage? {
        step.stateNames.first.flatMap { creature($0.agentID) }
    }

    /// The mounted step card for `id`, when it is in the viewport's mount area.
    func cardView(for id: String) -> UIView? { mounted[.card(id)] }

    func updateSteps(_ step: @escaping (String) -> WorkGraphPresentation.Step?) {
        self.step = step
        guard lastViewport != nil else { return }
        for (item, view) in mounted {
            guard case let .card(id) = item, let card = view as? WorkGraphStepCard, let step = step(id) else { continue }
            if card.configure(step, open: card.open, creature: picture(for: step)) { cardConfigurations += 1 }
        }
    }

    static func origin(of position: WorkGraphLayout.Position) -> CGPoint {
        CGPoint(x: position.x * (cardWidth + columnGap), y: CGFloat(position.layer) * (cardHeight + layerGap))
    }

    static func origin(of position: WorkGraphLayout.Position, in layout: WorkGraphLayout) -> CGPoint {
        WorkGraphGeometry.origin(of: position, in: layout)
    }

    static func frame(of group: WorkGraphGroupRegion, in layout: WorkGraphLayout) -> CGRect {
        WorkGraphGeometry.frame(of: group, in: layout)
    }

    static func size(of layout: WorkGraphLayout) -> CGSize { WorkGraphDrawing(layout: layout).size }

    static func topCentre(of layout: WorkGraphLayout) -> CGFloat {
        layout.topCentre * (cardWidth + columnGap) + cardWidth / 2 + (layout.groups.isEmpty ? 0 : 10)
    }

    static func tiles(for size: CGSize) -> [CGRect] {
        guard size.width > 0, size.height > 0 else { return [] }
        return stride(from: CGFloat.zero, to: size.height, by: tileSide).flatMap { y in
            stride(from: CGFloat.zero, to: size.width, by: tileSide).map { x in
                CGRect(x: x, y: y, width: min(tileSide, size.width - x), height: min(tileSide, size.height - y))
            }
        }
    }
}

private final class WorkGraphLinkTile: UIView {
    private let tile: WorkGraphDrawing.Tile

    init(tile: WorkGraphDrawing.Tile) {
        self.tile = tile
        super.init(frame: .zero)
        isOpaque = false
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true
        registerForTraitChanges(UITraitCollection.systemTraitsAffectingColorAppearance) { (view: Self, _) in view.setNeedsDisplay() }
    }

    required init?(coder: NSCoder) { nil }

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        context.translateBy(x: -tile.frame.minX, y: -tile.frame.minY)
        context.setStrokeColor(AgentPagePalette.UIColors.inkFaint.resolvedColor(with: traitCollection).withAlphaComponent(0.7).cgColor)
        context.setLineWidth(1.2)
        context.setLineCap(.round)
        for link in tile.links {
            let a = link.from, b = link.to
            context.setLineDash(phase: 0, lengths: link.dashed ? [3, 4] : [])
            context.move(to: a)
            context.addCurve(to: b, control1: CGPoint(x: a.x, y: a.y + link.bend), control2: CGPoint(x: b.x, y: b.y - link.bend))
            context.strokePath()
        }
    }
}

private final class WorkGraphGroupPanel: UIView {
    private let title = UILabel()

    init(title text: String) {
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        isAccessibilityElement = true
        accessibilityLabel = text
        title.text = text
        title.font = PaperText.font(11, weight: .semibold, design: .rounded)
        title.textColor = AgentPagePalette.UIColors.inkSoft
        addSubview(title)
        layer.cornerRadius = 16
        layer.cornerCurve = .continuous
        layer.borderWidth = 1
        backgroundColor = AgentPagePalette.UIColors.inkFaint.withAlphaComponent(0.045)
        registerForTraitChanges(UITraitCollection.systemTraitsAffectingColorAppearance) { (view: Self, _) in view.setNeedsLayout() }
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.borderColor = AgentPagePalette.UIColors.hairline.resolvedColor(with: traitCollection).cgColor
        title.frame = CGRect(x: 10, y: 6, width: max(0, bounds.width - 20), height: 14)
    }
}
