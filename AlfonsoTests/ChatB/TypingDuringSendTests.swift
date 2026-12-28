import Foundation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The composer can accept the next draft before transport finishes the first.
@MainActor
@Suite("typing during send", .serialized)
struct TypingDuringSendTests {
    @Test func aHeldSendLeavesTheNextDraftEditableAndSendable() async throws {
        let fixture = InstantSendTests()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let sender = InstantSendTestsHelpers.Sender()
        let screen = try await fixture.screen(session: UUID().uuidString,
            store: SentMessageStore(directory: directory), sender: sender)
        defer { fixture.finish(screen) }
        fixture.sendButton(in: screen.controller)?.sendActions(for: .touchUpInside)
        let entered = await fixture.eventually { await sender.calls == 1 }
        // Release even after a failed observation, so the held transport cannot leak.
        if entered {
            #expect(screen.field.isEditable)
            screen.field.text = "The next draft"
            screen.field.delegate?.textViewDidChange?(screen.field)
            #expect(await fixture.eventually {
                screen.field.isEditable && fixture.sendButton(in: screen.controller)?.isEnabled == true
            })
            #expect(screen.field.text == "The next draft")
        }
        await sender.finish()
        try #require(entered, "the first request never entered the held sender")
    }
}
