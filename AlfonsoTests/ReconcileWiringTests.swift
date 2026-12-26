import Foundation
import Testing

/// Notification cleanup is actually invoked.
///
/// `NotificationReconcile` decides which displayed notifications are stale, and
/// its rules are unit-tested. This asserts something the rules cannot: that the
/// app CALLS it. Without a call site the decision is never made, notifications
/// for withdrawn questions stay on the lock screen indefinitely, and nothing
/// anywhere reports a problem.
///
/// Asserted by scanning source because the call lives inside a poll loop that a
/// unit test cannot drive without a live client.
struct ReconcileWiringTests {
    static func source(_ relativePath: String) throws -> String {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent(relativePath)
        return try String(contentsOf: url, encoding: .utf8)
    }

    /// The scan reaches the real file.
    @Test func theViewModelSourceIsReachable() throws {
        let source = try Self.source("Alfonso/Projects/ProjectsViewModel.swift")
        #expect(source.contains("class ProjectsViewModel"))
        #expect(source.contains("func refresh"))
    }

    /// The refresh invokes reconciliation.
    @Test func theRefreshReconcilesNotifications() throws {
        let source = try Self.source("Alfonso/Projects/ProjectsViewModel.swift")
        #expect(source.contains("NotificationReconcileRunner.run"),
                "nothing clears notifications, so a withdrawn ask stays on the lock screen")
    }

    /// A failed ask read reports unavailable rather than a stale list.
    ///
    /// The runner removes any displayed notification not in the pending set, so
    /// passing last poll's list after a failed read would clear notifications
    /// for questions that may still be waiting — destroying the interruption the
    /// feature exists to deliver, on a network blip.
    @Test func aFailedReadDoesNotClearTheLockScreen() throws {
        let source = try Self.source("Alfonso/Projects/ProjectsViewModel.swift")
        // The COUPLING, not the presence of either half. Both names appear
        // elsewhere in this file — in the declaration, the assignment, and the
        // comments — so asserting each separately passes with the call site
        // hardcoded to `.known`, which is the mutant that matters.
        #expect(source.contains("pending: asksAreCurrent"), """
            the reconcile call does not depend on whether THIS read succeeded, so \
            a failed read passes the previous list as authoritative and clears \
            notifications for questions that may still be waiting
            """)
        #expect(source.contains(": .unavailable"),
                "the failed-read branch does not report unavailable")
        // asksEverLoaded stays true after the first success, so a guard written
        // against it would treat every later failure as a successful read.
        #expect(!source.contains("pending: asksEverLoaded"),
                "reconciliation is gated on asksEverLoaded, which cannot see a later failure")
    }
}
