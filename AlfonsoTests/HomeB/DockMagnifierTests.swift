import Testing
import Foundation
@testable import Alfonso
@testable import AlfonsoTestSupport

@Suite("The lens of the dock")
struct DockMagnifierTests {
    @Test func lensIsFullAtFocusAndRestingPastReach() {
        let reach = DockMagnifier.reach
        #expect(DockMagnifier.scale(atDistance: 0) == DockMagnifier.peakScale)
        #expect(DockMagnifier.scale(atDistance: reach) == 1)
        #expect(DockMagnifier.scale(atDistance: 5) == 1)
        // Monotone falloff between focus and reach.
        #expect(DockMagnifier.scale(atDistance: reach * 0.25) > DockMagnifier.scale(atDistance: reach * 0.5))
        #expect(DockMagnifier.scale(atDistance: reach * 0.5) > DockMagnifier.scale(atDistance: reach * 0.75))
        #expect(DockMagnifier.scale(atDistance: reach * 0.75) > 1)
    }

    @Test func displacementIsSymmetricAndGrowsWithMagnification() {
        let itemWidth: CGFloat = 44
        let reach = DockMagnifier.reach
        let right = DockMagnifier.displacement(atDistance: reach * 0.75, itemWidth: itemWidth)
        let left = DockMagnifier.displacement(atDistance: -reach * 0.75, itemWidth: itemWidth)
        #expect(right > 0)
        #expect(left == -right)
        // An avatar past the lens reach is displaced by the whole lens growth,
        // and further avatars gain nothing more.
        let atReach = DockMagnifier.displacement(atDistance: reach * 1.25, itemWidth: itemWidth)
        let far = DockMagnifier.displacement(atDistance: reach * 2, itemWidth: itemWidth)

        // Continuity is the property the lens lives on: a slow one-pixel scroll
        // moves every avatar by a correspondingly small amount. The discrete
        // neighbour-sum this replaced passed every point assertion above while
        // teleporting avatars ~20pt whenever a distance crossed a neighbour
        // boundary, so this sweep is the assertion that would have caught it.
        var previous = DockMagnifier.displacement(atDistance: -3.0, itemWidth: itemWidth)
        var worstStep: CGFloat = 0
        var d: CGFloat = -3.0
        while d < 3.0 {
            d += 0.01
            let current = DockMagnifier.displacement(atDistance: d, itemWidth: itemWidth)
            worstStep = max(worstStep, abs(current - previous))
            previous = current
        }
        // A 0.01-item-width scroll step may move an avatar at most about one
        // point at this item width; a whole-term teleport is 20x larger.
        #expect(worstStep < 1.5)
        #expect(abs(far - atReach) < itemWidth * 0.35)
        #expect(far > right)
    }
}
