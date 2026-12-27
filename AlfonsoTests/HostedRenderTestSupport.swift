import SwiftUI
import UIKit

/// Hosts a UIKit page in a SwiftUI view, for tests that look at it as a part of one.
@MainActor
final class LayoutNotifyingHostingController<Content: View>: UIHostingController<Content> {
    private struct NotRendered: Error, CustomStringConvertible {
        let description = "The hosted view did not render its expected content within 30 seconds."
    }

    /// Looks again and again, not only after a layout of this controller: a page inside can lay out a part of itself without it.
    func waitForRenderedContent(until condition: @MainActor () -> Bool) async throws {
        guard await WatchTestSupport.eventually(seconds: 30, condition) else { throw NotRendered() }
    }
}
