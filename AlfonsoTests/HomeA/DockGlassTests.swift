import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The creature strip's glass and what it holds: a capsule band with a round
/// lens at its centre, a zoom that stays inside that lens, and badges that
/// ride their creatures without ever showing outside the glass. Positions
/// are in the strip's own coordinates.
@MainActor
struct DockGlassTests {
    /// A strip as wide as the phone and tall enough for the lens.
    let bounds = CGRect(x: 0, y: 0, width: 402, height: 110)
    let badge = CGSize(width: 14, height: 14)

    @Test func theLensIsACircleStandingOutOfTheBandOnBothEdges() {
        let band = AlfonsoDockView.bandFrame(in: bounds)
        let lens = AlfonsoDockView.lensFrame(in: bounds)
        #expect(lens.width == lens.height, "the lens is \(lens.size), not a circle")
        #expect(lens.midX == bounds.midX && lens.midY == band.midY)
        #expect(lens.minY < band.minY && band.minY - lens.minY == lens.maxY - band.maxY,
                "the lens doesn't stand out of the band equally at the top and the bottom")
    }

    /// The zoom belongs to the lens: the focused creature fits inside it, and
    /// a creature resting in the band beside it, one slot away, keeps its
    /// size. Halfway between two slots a creature has only begun to grow.
    @Test func theZoomStaysInsideTheLens() {
        let lens = AlfonsoDockView.lensFrame(in: bounds)
        #expect(DockMagnifier.peakScale * AlfonsoDockView.restingDiameter <= lens.width - 8,
                "the focused creature doesn't fit inside the lens")
        #expect(DockMagnifier.scale(atDistance: 1) == 1, "the creature beside the lens is zoomed")
        #expect(DockMagnifier.scale(atDistance: -1) == 1, "the creature beside the lens is zoomed")
        let halfway = DockMagnifier.scale(atDistance: 0.5) - 1
        #expect(halfway < (DockMagnifier.peakScale - 1) * 0.1,
                "a creature halfway to the lens centre is already \(halfway * 100)% larger")
    }

    /// A badge's place beside its creature follows the creature's zoom alone:
    /// it moves out sideways as the creature grows and keeps the height every
    /// badge has.
    @Test func aBadgeKeepsItsHeightAndMovesOutOnlyAsItsCreatureGrows() {
        let resting = AlfonsoDockView.badgeOffset(scale: 1, badgeSize: badge)
        let zoomed = AlfonsoDockView.badgeOffset(scale: DockMagnifier.peakScale, badgeSize: badge)
        #expect(zoomed.y == resting.y, "the zoomed creature's badge sits at another height")
        #expect(zoomed.x > resting.x, "the zoomed creature's badge didn't move out with it")
    }

    /// A creature carried from one end of the strip to the other in small
    /// scroll steps, through the lens: at every step, no part of its badge
    /// that the strip still draws lies outside the glass, and the badge never
    /// jumps.
    @Test func aBadgeCarriedAcrossTheWholeStripIsNeverCutAndNeverJumps() {
        let itemWidth = AlfonsoDockView.itemWidth
        let stops = AlfonsoDockView.edgeFadeStops(in: bounds)
        var previous: CGPoint?
        var worstStep: CGFloat = 0
        var drawn = 0
        var distance = -bounds.midX / itemWidth
        while distance <= bounds.midX / itemWidth {
            let creatureX = bounds.midX + distance * itemWidth
                + DockMagnifier.displacement(atDistance: distance, itemWidth: itemWidth)
            let offset = AlfonsoDockView.badgeOffset(
                scale: DockMagnifier.scale(atDistance: distance), badgeSize: badge)
            let center = CGPoint(x: creatureX + offset.x, y: bounds.midY + offset.y)
            #expect(drawnOutsideGlass(center: center, size: badge, stops: stops, in: bounds) == nil,
                    "\(distance) slots from the lens, part of the badge shows outside the glass")
            if fadeOpacity(atX: center.x, stops: stops) > 0 { drawn += 1 }
            if let previous {
                worstStep = max(worstStep, hypot(center.x - previous.x, center.y - previous.y))
            }
            previous = center
            distance += 0.01
        }
        #expect(drawn > 0, "the badge was never drawn, so this tests nothing")
        #expect(worstStep < 1, "a badge jumped \(worstStep) points in one small scroll step")
    }
}

/// The real strip, laid out with a creature in the lens and others running
/// off its right end: every badge is drawn at its resting size, where its
/// creature's zoom alone puts it, at the one height all badges share, and no
/// drawn part of it lies outside the glass.
@MainActor
struct DockBadgePlacementTests {
    @Test func everyBadgeRidesItsCreatureAtItsRestingSizeInsideTheGlass() throws {
        let bounds = CGRect(x: 0, y: 0, width: 402, height: 110)
        let dock = AlfonsoDockView(frame: bounds)
        dock.setItems((0..<9).map {
            DockItem(agentID: "\($0)", displayName: "\($0)", avatar: nil,
                     waitingCount: 1, isBlocking: false)
        }, focusedID: "1")
        dock.layoutIfNeeded()

        let badges = labels(in: dock).filter { !$0.isHidden && $0.text == "1" }
        #expect(badges.count == 9)
        let stops = AlfonsoDockView.edgeFadeStops(in: bounds)
        var heights: Set<CGFloat> = []
        var zoomed = 0
        for badge in badges {
            let item = try #require(badge.superview)
            let creature = item.convert(item.bounds, to: dock)
            let scale = creature.width / AlfonsoDockView.itemWidth
            let frame = badge.convert(badge.bounds, to: dock)
            #expect(abs(frame.width - 14) < 0.01 && abs(frame.height - 14) < 0.01,
                    "a badge is drawn at \(frame.size), not at its resting 14 points")
            let expected = AlfonsoDockView.badgeOffset(scale: scale, badgeSize: frame.size)
            #expect(abs(frame.midX - creature.midX - expected.x) < 0.01
                        && abs(frame.midY - creature.midY - expected.y) < 0.01,
                    "a badge sits away from where its creature's zoom puts it")
            let center = CGPoint(x: frame.midX, y: frame.midY)
            #expect(drawnOutsideGlass(center: center, size: frame.size, stops: stops, in: bounds) == nil,
                    "part of a badge at \(center) shows outside the glass")
            heights.insert((frame.midY * 100).rounded() / 100)
            if scale > 1.2 { zoomed += 1 }
        }
        #expect(heights.count == 1, "badges sit at \(heights.count) different heights")
        #expect(zoomed == 1, "no creature sat zoomed in the lens, so its badge wasn't checked")
    }

    private func labels(in view: UIView) -> [UILabel] {
        view.subviews.flatMap { ($0 as? UILabel).map { [$0] } ?? labels(in: $0) }
    }
}

/// How opaque the strip draws its avatars at `x`, given its fade stops:
/// clear beyond the outer stops, fully drawn between the inner ones.
private func fadeOpacity(atX x: CGFloat, stops: [CGFloat]) -> CGFloat {
    if x <= stops[0] || x >= stops[3] { return 0 }
    if x < stops[1] { return (x - stops[0]) / (stops[1] - stops[0]) }
    if x > stops[2] { return (stops[3] - x) / (stops[3] - stops[2]) }
    return 1
}

/// Whether a point lies inside the band or the lens.
@MainActor
private func insideGlass(_ point: CGPoint, in bounds: CGRect) -> Bool {
    let shapes = [AlfonsoDockView.bandFrame(in: bounds), AlfonsoDockView.lensFrame(in: bounds)]
    return shapes.contains { capsule in
        let half = capsule.height / 2
        let nearestX = min(max(point.x, capsule.minX + half), capsule.maxX - half)
        return hypot(point.x - nearestX, point.y - capsule.midY) <= half + 0.001
    }
}

/// The first point of a badge's outline, a capsule of the badge's size, that
/// the strip still draws but that lies outside the glass; nil if there is
/// none. A point the fade has made fully clear can't be seen, so it may lie
/// outside.
@MainActor
private func drawnOutsideGlass(
    center: CGPoint, size: CGSize, stops: [CGFloat], in bounds: CGRect
) -> CGPoint? {
    let radius = size.height / 2
    let straight = (size.width - size.height) / 2
    for step in 0..<64 {
        let angle = CGFloat(step) / 64 * 2 * .pi
        let point = CGPoint(
            x: center.x + (cos(angle) >= 0 ? straight : -straight) + radius * cos(angle),
            y: center.y + radius * sin(angle))
        if fadeOpacity(atX: point.x, stops: stops) > 0, !insideGlass(point, in: bounds) {
            return point
        }
    }
    return nil
}
