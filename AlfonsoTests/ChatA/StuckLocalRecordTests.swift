import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// A local record can always be got rid of, and a confirmed one is retired by
/// the turn it became however long that takes.
///
/// The optimistic record is written before the network is touched and taken back
/// when a send is refused, so one that survives without a delivery came from a
/// send that neither confirmed nor retracted. There is no landed turn to retire
/// it, so it sits at the end of the conversation across relaunches looking
/// exactly like a message that was sent.
@Suite("stuck local records")
struct StuckLocalRecordTests {
    private func chatSource() throws -> String {
        try AlfonChatSource.read()
    }

    private actor DeliveringSender: AlfonChatSender {
        func availability() async -> AlfonChatAvailability { .available }
        func send(
            _ message: String, _ attachments: [MessageAttachment], clientMessageID _: String
        ) async throws -> EnqueueMessageOutcome { .delivered }
    }

    /// When a message is delivered, the outbox, which sends it, sets the
    /// local record's `deliveredAt` in the conversation's store. That is how a
    /// confirmed record is told apart from one abandoned on its way.
    @MainActor
    @Test func deliveryIsRecordedOnTheLocalRecord() async throws {
        let session = "ses_stuck_\(UUID().uuidString)"
        let store = SentMessageStore(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent("stuck-records-\(UUID().uuidString)"))
        let outbox = MessageOutbox()
        defer { outbox.stop() }
        let record = SentMessage(text: "hello")
        await store.append(record, forSession: session)
        outbox.enqueue(
            record: record, session: session, computer: nil, attachments: [],
            sender: DeliveringSender(), store: store)

        var delivered: Date?
        let deadline = ContinuousClock.now.advanced(by: .seconds(30))
        while delivered == nil, ContinuousClock.now < deadline {
            delivered = await store.messages(forSession: session).first?.deliveredAt
            if delivered == nil { try await Task.sleep(for: .milliseconds(10)) }
        }
        #expect(delivered != nil, """
            delivery is not recorded on the local record, so a confirmed record \
            cannot be told from one abandoned in flight
            """)
    }


    /// A local record can be removed by the reader.
    @Test func aLocalRecordCanBeRemoved() throws {
        let source = try chatSource()
        let menu = try #require(source.range(of: "func messageMenu(for entry"))
        let body = source[menu.upperBound...].prefix(2400)

        #expect(body.contains("removalTitle(record)"), """
            the menu is offered without asking whether the message may go, so a \
            reader can hide a turn that is still in the conversation everywhere \
            else
            """)
        #expect(body.contains("onRemoveMessage"), """
            the menu does not offer removal, which is the only way out for a \
            record no landed turn will ever retire
            """)

        // The callback is only a request; the screen that owns the records has to
        // act on it. Asserting the menu alone would pass with nothing wired.
        #expect(source.contains("controller.onRemoveMessage = {"), """
            nothing acts on the removal request, so the menu item is present and \
            does nothing when tapped
            """)
    }
}
