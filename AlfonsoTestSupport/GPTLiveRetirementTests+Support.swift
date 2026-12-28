import Foundation
import SubcFed
import Synchronization
import Testing
@testable import Alfonso

/// Runs `work` on another thread while the main thread does nothing but wait.
/// False if it did not finish, which is what work that needs the main thread
/// would do.
@MainActor
func finishesWhileTheMainThreadWaits(_ work: @escaping @Sendable () -> Void) -> Bool {
    let done = DispatchSemaphore(value: 0)
    Thread.detachNewThread {
        work()
        done.signal()
    }
    return done.wait(timeout: .now() + 10) == .success
}
