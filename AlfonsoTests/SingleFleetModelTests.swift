import Foundation
import Testing

@testable import Alfonso

/// Exactly one fleet model exists, so the pipeline talks to the one on screen.
///
/// The live-update pipeline keeps a reference to the ask engine it was handed
/// and applies settles to it. A second fleet model brings a second ask engine
/// and registers that instead, and the pipeline then updates an object no
/// screen is observing: a withdrawn ask raises its toast while the dead screen
/// stays open with its options still tappable. Measured before the fix as two
/// distinct objects — 0x107221900 on screen, 0x10ae07ac0 in the pipeline.
///
/// Scanned rather than exercised because the fault is in view construction:
/// SwiftUI re-running a builder is not something a unit test can provoke.
@Suite("single fleet model")
struct SingleFleetModelTests {
    private func read(_ path: String) throws -> String {
        try String(
            contentsOf: URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent(path),
            encoding: .utf8)
    }

    /// No view constructs the fleet model.
    ///
    /// A view body is re-evaluated whenever SwiftUI decides to, so anything
    /// built there is built repeatedly. Ownership belongs to the container,
    /// which outlives evaluation entirely — @State cannot stand in for it,
    /// because assigning during a body pass is not a write that reliably
    /// sticks, which is how the first attempt at this fix failed.
    @Test func noViewBuildsItsOwnFleetModel() throws {
        for path in [
            "Alfonso/Navigation/RootViewController.swift",
            "Alfonso/Navigation/RootRouter.swift",
            "Alfonso/Home/HomeShellLiveHost.swift",
            "Alfonso/Home/AttentionListView.swift",
            "Alfonso/Home/AgentPageSource.swift",
            "Alfonso/Home/AgentBoardPageController.swift",
        ] {
            let source = try read(path)
            #expect(!source.contains("ProjectsViewModel("), """
                \(path) constructs a fleet model. Every construction registers a \
                fresh ask engine with the pipeline, which keeps the most recent, \
                so a settle lands on an engine no screen is watching
                """)
        }
    }

    /// The container owns it, and hands out the one it already made.
    @Test func theContainerOwnsTheFleetModel() throws {
        let source = try read("Alfonso/AppEnvironment.swift")

        #expect(source.contains("var projects: ProjectsViewModel"), """
            the container no longer offers a fleet model, so whoever needs one \
            must build it — and a builder that runs twice breaks the pipeline
            """)
        #expect(source.contains("if let projectsInstance { return projectsInstance }"), """
            the container builds a new fleet model on every access rather than \
            returning the one it already holds
            """)
    }
}
