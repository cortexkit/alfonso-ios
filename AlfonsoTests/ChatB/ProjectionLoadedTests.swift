import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// An empty ask list means "none waiting" only after a read has succeeded.
///
/// On the first read of a launch there is no previous list, so a failed read
/// and a genuine absence both arrive as an empty array. The fleet model
/// records which it was, and diffs only after a successful read.
@MainActor
struct ProjectionLoadedTests {

    /// Nothing is claimed loaded before the first read.
    @Test func asksStartUnloaded() {
        let model = ProjectsViewModel(client: ProjectsFixtureClient())

        #expect(model.asksEverLoaded == false)
    }

    /// A successful read marks the asks loaded.
    @Test func aSuccessfulReadMarksTheAsksLoaded() async {
        let model = ProjectsViewModel(client: ProjectsFixtureClient())

        await model.refresh()

        #expect(model.asksEverLoaded)
    }

    /// A failed ask read leaves the asks unloaded, and a later success clears
    /// that, so a transient failure is not remembered for the whole launch.
    @Test func aRecoveredReadMarksTheAsksLoaded() async {
        let client = ProjectsFixtureClient()
        await client.failMethod("ask.list_pending_for_user")
        let model = ProjectsViewModel(client: client)
        await model.refresh()
        #expect(model.asksEverLoaded == false, "asks were never read successfully")

        await client.clearFailures()
        await model.refresh()

        #expect(model.asksEverLoaded, "the asks recovered and must read as loaded")
    }
}
