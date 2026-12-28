import SwiftUI
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Where the tool-activity chips break onto new lines.
///
/// Tested through `FlowLayout.rows` rather than the `Layout` protocol, because
/// `LayoutSubviews` cannot be constructed outside SwiftUI — so the protocol methods
/// are unreachable from a test. `rows` holds every decision that can be wrong.
struct FlowLayoutTests {

    /// Chips that fit share one line.
    ///
    /// The whole point of the layout: a tool name is a few characters, and giving
    /// each one a full row turns a burst of activity into a screen of scrolling that
    /// pushes the agent's words out of view.
    @Test func itemsThatFitShareOneRow() {
        let rows = FlowLayout.rows(sizes: sizes([40, 40, 40]), availableWidth: 200, spacing: 4)

        #expect(rows.count == 1, "expected one row, got \(rows.count)")
        #expect(rows.first?.indices == [0, 1, 2])
    }

    /// Chips that do not fit wrap onto the next line.
    @Test func itemsThatDoNotFitWrap() {
        let rows = FlowLayout.rows(sizes: sizes([120, 120]), availableWidth: 200, spacing: 4)

        #expect(rows.count == 2, "expected two rows, got \(rows.count)")
        #expect(rows.first?.indices == [0])
        #expect(rows.last?.indices == [1])
    }

    /// Spacing counts toward the fit.
    ///
    /// Two 98-wide items total 196 and would fit a 200-wide line on width alone; with
    /// the gap they need 200 and still fit, while at 199 they must wrap. Asserted
    /// because ignoring spacing is the natural mistake, and it overflows by exactly
    /// the gap — small enough to look like a rendering artefact.
    @Test func spacingIsCountedWhenDecidingAFit() {
        let exact = FlowLayout.rows(sizes: sizes([98, 98]), availableWidth: 200, spacing: 4)
        #expect(exact.count == 1, "98 + 4 + 98 == 200 fits exactly")

        let overBy1 = FlowLayout.rows(sizes: sizes([98, 98]), availableWidth: 199, spacing: 4)
        #expect(overBy1.count == 2, "spacing was ignored: 200 does not fit in 199")
    }

    /// An item wider than the line gets its own row rather than disappearing.
    ///
    /// Overflow is visible and debuggable; a dropped chip is neither, and it would
    /// make the record of what ran quietly incomplete.
    @Test func anOversizedItemStillGetsItsOwnRow() {
        let rows = FlowLayout.rows(sizes: sizes([40, 500]), availableWidth: 200, spacing: 4)

        #expect(rows.count == 2, "expected the oversized item on its own row")
        #expect(rows.last?.indices == [1], "the oversized item was dropped")
    }

    /// An oversized item at the START of the list does not produce an empty row.
    ///
    /// Distinct from the case above, and it is the only case that reaches the guard:
    /// when the oversized item follows something, the row is already occupied and the
    /// ordinary wrap handles it. First in the list, the row is empty — and wrapping an
    /// empty row emits a blank line before the chip, which renders as a gap the reader
    /// cannot account for.
    @Test func anOversizedFirstItemDoesNotEmitAnEmptyRow() {
        let rows = FlowLayout.rows(sizes: sizes([500, 40]), availableWidth: 200, spacing: 4)

        #expect(rows.allSatisfy { !$0.indices.isEmpty }, """
            an empty row was emitted, which renders as an unexplained blank line
            """)
        #expect(rows.first?.indices == [0], "the oversized item should start the first row")
    }

    /// Every item is placed exactly once.
    ///
    /// A row-splitting loop can lose or repeat the item at a boundary, and either
    /// shows as a plausible-looking screen: a missing tool call or a doubled one.
    @Test func everyItemIsPlacedExactlyOnce() {
        let widths: [CGFloat] = [30, 45, 90, 25, 140, 60, 200, 15]
        let rows = FlowLayout.rows(sizes: sizes(widths), availableWidth: 200, spacing: 4)

        let placed = rows.flatMap(\.indices)
        #expect(placed.sorted() == Array(widths.indices), """
            expected every index exactly once, got \(placed.sorted())
            """)
        #expect(placed == placed.sorted(), "items were placed out of order")
    }

    /// A row's height is the tallest item in it.
    @Test func aRowIsAsTallAsItsTallestItem() {
        let mixed = [CGSize(width: 40, height: 20), CGSize(width: 40, height: 32)]
        let rows = FlowLayout.rows(sizes: mixed, availableWidth: 200, spacing: 4)

        #expect(rows.first?.height == 32)
    }

    private func sizes(_ widths: [CGFloat]) -> [CGSize] {
        widths.map { CGSize(width: $0, height: 20) }
    }
}
