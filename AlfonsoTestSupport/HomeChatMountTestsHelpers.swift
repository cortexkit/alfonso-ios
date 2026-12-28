import Testing
import SwiftUI
import UIKit
@testable import Alfonso

@MainActor
enum HomeChatMountTestsHelpers {
    final class Page: UIViewController, HomeChatPage {
        var isInView = true { didSet { inViewTellings += 1 } }
        /// How many times the home screen told the page whether it shows.
        var inViewTellings = 0
        var paintsFirstPageGradually = false
        var hasFirstPaint = true
        private var paintActions: [() -> Void] = []

        func whenFirstPainted(_ action: @escaping () -> Void) {
            if hasFirstPaint { action() } else { paintActions.append(action) }
        }

        /// Draws what the page holds, as a chat does once it has read its
        /// saved copy and drawn its rows.
        func paint() {
            hasFirstPaint = true
            let actions = paintActions
            paintActions = []
            for action in actions { action() }
        }
    }

    /// Holds every rest-delay wait until the test ends it.
    @MainActor
    final class Rest {
        private var waiters: [CheckedContinuation<Void, Never>] = []
        var waiting: Int { waiters.count }

        func sleep(_ duration: Duration) async {
            await withCheckedContinuation { waiters.append($0) }
        }

        func end() {
            let ended = waiters
            waiters = []
            for waiter in ended { waiter.resume() }
        }
    }
}
