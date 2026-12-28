import Foundation
import Testing
@testable import Alfonso

enum SharedSocketTestsHelpers {
    /// Holds an open in progress until released.
    actor Gate {
        private var waiters: [CheckedContinuation<Void, Never>] = []
        private var released = false

        var isWaiting: Bool { !waiters.isEmpty }

        func wait() async {
            if released { return }
            await withCheckedContinuation { waiters.append($0) }
        }

        func release() {
            released = true
            for waiter in waiters { waiter.resume() }
            waiters = []
        }
    }
}
