import Foundation
import Testing

@testable import Alfonso

/// The keyboard's height is reserved once for the conversation, not twice.
///
/// The controller sets the collection's keyboard inset; the navigation
/// container must not also remove the space occupied by the keyboard.
@Suite("keyboard reserved once")
struct KeyboardReservedOnceTests {
    private func read(_ path: String) throws -> String {
        try String(
            contentsOf: URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent(path),
            encoding: .utf8)
    }

    @Test func navigationDoesNotAlsoInsetForTheKeyboard() throws {
        let screen = try read("Alfonso/Projects/ConversationScreenController.swift")
        #expect(screen.contains("body.bottomAnchor.constraint(equalTo: view.bottomAnchor)"))
        #expect(!screen.contains("keyboardLayoutGuide"))
        #expect(!screen.contains("additionalSafeAreaInsets"))
        #expect(!screen.contains("UIHostingController"))
    }

}
