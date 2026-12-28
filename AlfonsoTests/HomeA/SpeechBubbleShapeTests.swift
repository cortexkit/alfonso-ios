import UIKit
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The agent page's status bubble, with the tail that points back at the
/// speaking creature.
struct SpeechBubbleShapeTests {
    /// The bubble and its tail are one closed outline, so the hairline drawn
    /// around them runs along a single edge. Drawn as two outlines laid over
    /// each other, the bubble's own side showed as a line across the tail's
    /// base.
    @Test func theBubbleAndItsTailAreOneOutline() {
        let path = SpeechBubbleShape().outline(in: CGRect(x: 0, y: 0, width: 240, height: 80))
        var parts = 0
        path.applyWithBlock { element in
            if element.pointee.type == .moveToPoint { parts += 1 }
        }
        #expect(parts == 1, "the outline is drawn in \(parts) separate parts")
        // The tail still reaches out past the bubble's leading edge.
        #expect(path.boundingBoxOfPath.minX < 0)
    }
}
