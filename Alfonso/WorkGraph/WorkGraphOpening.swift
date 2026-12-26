import UIKit

/// Where the chart of a run opens and when its "What's running" button shows,
/// worked out from the graph and the viewport alone, with no view state.
enum WorkGraphOpening {
    /// Whether a step is running or waiting for an answer right now. Steps
    /// waiting on research or for review, paused steps and steps not started
    /// yet neither run nor wait for an answer. This matches the state a card
    /// draws (`WorkGraphPresentation.step`).
    static func isRunningOrWaitingForAnswer(_ node: WorkGraphNode) -> Bool {
        guard node.state == .running else { return false }
        switch node.runState?.activity {
        case .paused, .waiting, .research: return false
        case .running, .answer, nil: return true
        }
    }

    /// The id of the topmost step that runs or waits for an answer: the first
    /// layer that holds one, and in it the leftmost such step. Nil when none does.
    static func topmostRunningStep(in layout: WorkGraphLayout, nodes: [WorkGraphNode]) -> String? {
        let deduplicated = WorkGraph.deduplicated(nodes)
        let byID = Dictionary(deduplicated.map { ($0.id, $0) }, uniquingKeysWith: { _, later in later })
        for row in layout.layers {
            if let id = row.first(where: { byID[$0].map(isRunningOrWaitingForAnswer) ?? false }) {
                return id
            }
        }
        return nil
    }

    /// The canvas frame (unscaled, including `margin`) of step `id`'s card.
    static func cardFrame(id: String, in drawing: WorkGraphDrawing, margin: CGFloat) -> CGRect? {
        guard let origin = drawing.origins[id] else { return nil }
        return CGRect(x: origin.x + margin, y: origin.y + margin,
                      width: WorkGraphGeometry.cardWidth, height: WorkGraphGeometry.cardHeight)
    }

    /// The canvas frames of every step that runs or waits for an answer, in
    /// top-to-bottom order, for the button's visibility check.
    static func runningCardFrames(in drawing: WorkGraphDrawing, margin: CGFloat) -> [CGRect] {
        drawing.layout.layers.joined().compactMap { id in
            guard let node = drawing.stepByID[id], isRunningOrWaitingForAnswer(node) else { return nil }
            return cardFrame(id: id, in: drawing, margin: margin)
        }
    }

    /// Whether the "What's running" button should show: at least one step runs
    /// or waits for an answer, and none of those steps has any part inside
    /// `visibleRect` (the visible viewport in canvas coordinates).
    static func showsWhatsRunning(runningFrames: [CGRect], visibleRect: CGRect) -> Bool {
        guard !runningFrames.isEmpty, visibleRect.width > 0, visibleRect.height > 0 else { return false }
        return !runningFrames.contains { frame in
            let overlap = frame.intersection(visibleRect)
            return !overlap.isNull && overlap.width > 0 && overlap.height > 0
        }
    }

    /// The content offset that brings `target` (a card frame in canvas
    /// coordinates) into the upper third of the viewport at `zoom`, or opens at
    /// the top when `target` is nil.
    ///
    /// The card's top is placed a quarter of the viewport's height below the
    /// viewport's top edge: inside its upper third, with room above for a group
    /// title. The result is clamped to the scroll range, so a graph smaller
    /// than the screen stays at the top and a target near the end doesn't
    /// scroll past the end. `baseOffset` supplies the sideways position, kept
    /// when the whole card already fits horizontally there and otherwise
    /// centred on the card within the scroll range. `contentSize` is at `zoom`.
    static func contentOffset(for target: CGRect?, viewportSize: CGSize, zoom: CGFloat,
                              contentSize: CGSize, insets: UIEdgeInsets = .zero,
                              baseOffset: CGPoint = .zero) -> CGPoint {
        let scale = zoom > 0 ? zoom : 1
        let minX = -insets.left
        let maxX = max(minX, contentSize.width - viewportSize.width + insets.right)
        let minY = -insets.top
        let maxY = max(minY, contentSize.height - viewportSize.height + insets.bottom)
        func clamp(_ value: CGFloat, _ lower: CGFloat, _ upper: CGFloat) -> CGFloat {
            min(max(value, lower), upper)
        }

        guard let target, viewportSize.width > 0, viewportSize.height > 0 else {
            return CGPoint(x: clamp(baseOffset.x, minX, maxX), y: minY)
        }
        let wantedY = target.minY * scale - viewportSize.height / 4
        let y = clamp(wantedY, minY, maxY)
        let baseX = clamp(baseOffset.x, minX, maxX)
        let cardMinX = target.minX * scale
        let cardMaxX = target.maxX * scale
        let fitsSideways = cardMinX >= baseX && cardMaxX <= baseX + viewportSize.width
        let wantedX = fitsSideways ? baseX : target.midX * scale - viewportSize.width / 2
        return CGPoint(x: clamp(wantedX, minX, maxX), y: y)
    }
}
