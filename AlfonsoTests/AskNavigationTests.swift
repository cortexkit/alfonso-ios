import Foundation
import Testing
@testable import Alfonso

/// Guards how the home screen opens an ask, which lives inside SwiftUI view
/// bodies that no unit test can evaluate: a destination is registered by TYPE,
/// and two screens in one stack registering the same type resolve to whichever
/// registration is outermost — silently, and with no compiler or runtime
/// complaint. The symptom is a wrong screen, not a crash.
///
/// So this reads the app's own sources instead, and first checks it found the
/// real files, so a moved or renamed file fails loudly rather than passing over
/// nothing. Which ask an agent page's lane opens is tested directly in
/// `AgentPagePresentationTests`.
struct AskNavigationTests {
    /// Registered exactly once in the home screen's stack. Two screens
    /// registering the same type collide silently, with the outer registration
    /// swallowing the inner one's values.
    @Test func theAskDestinationIsRegisteredExactlyOnce() throws {
        let root = try read("Alfonso/Navigation/RootRouter.swift")
        #expect(root.contains("enum RootRoute"), "the scan didn't reach the root router")
        #expect(
            root.components(separatedBy: "case let .ask(route)").count - 1
                == 1,
            "the root router must map AskRoute exactly once in its exhaustive switch")

        // The bell's list is a sheet with a stack of its own, so the reader
        // can open asks one after another inside it. That stack owns the
        // destination exactly once too.
        let list = try read("Alfonso/Navigation/AttentionSheetController.swift")
        #expect(list.contains("enum AttentionRoute"), "the scan didn't reach the bell's route map")
        #expect(list.contains("class AttentionSheetController: UINavigationController"), "the list no longer has a stack of its own")
        #expect(
            list.components(separatedBy: "case .ask(let ask):").count - 1
                == 1,
            "the bell's list must own the AskRoute destination exactly once in its own stack")
    }

    private func read(_ relativePath: String) throws -> String {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent(relativePath)
        return try String(contentsOf: url, encoding: .utf8)
    }
}
