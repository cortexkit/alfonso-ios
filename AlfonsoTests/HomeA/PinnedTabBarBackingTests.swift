import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The paper band behind the details page's tab bar once it pins under the
/// title row (`AgentDetailsPinnedBacking`).
@MainActor
struct PinnedTabBarBackingTests {
    /// The band is hidden while the bar sits lower on the page, so the page's
    /// own header above the bar shows; it fades in over the bar's last
    /// `reveal` points of travel and is whole once the bar is pinned.
    @Test func theBandShowsOnlyAsTheBarPins() {
        let reveal = AgentDetailsPinnedBacking.reveal
        #expect(AgentDetailsPinnedBacking.shown(headerTop: 200) == 0)
        #expect(AgentDetailsPinnedBacking.shown(headerTop: reveal) == 0)
        #expect(AgentDetailsPinnedBacking.shown(headerTop: reveal / 2) == 0.5)
        #expect(AgentDetailsPinnedBacking.shown(headerTop: 0) == 1)
        // A pinned header can report a little above its resting place while
        // the list bounces.
        #expect(AgentDetailsPinnedBacking.shown(headerTop: -4) == 1)
    }

    /// The band takes no touches. It reaches from the header up to the top of
    /// the screen, over the page's own header while the bar isn't pinned, and
    /// drawn content takes touches even where it is see-through, so a band
    /// that took them would swallow taps and drags at the top of the page.
    @Test func theBandTakesNoTouches() throws {
        let band = AgentDetailsPinnedBacking(frame: CGRect(x: 0, y: 0, width: 402, height: 100))
        band.layoutIfNeeded()
        #expect(band.layer.backgroundColor != nil, "the band no longer draws the page's paper")
        #expect(band.hitTest(CGPoint(x: 201, y: 50), with: nil) == nil, "the band behind the pinned tab bar takes touches")
    }
}
