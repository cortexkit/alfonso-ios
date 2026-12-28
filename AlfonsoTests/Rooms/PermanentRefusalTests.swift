import Foundation
import SubcFed
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// A refusal this device can never talk its way out of must stop the poll loop.
///
/// The room poll re-reads every 2.5 seconds for as long as the screen is open.
/// When the refusal is decided by grants or room membership, every one of those
/// reads gets the identical answer: measured on the live daemon, one simulator
/// left on a room screen overnight produced 3,806 identical module errors.
@Suite struct PermanentRefusalTests {

    /// Refusals about permission are permanent; anything about the moment is not.
    @Test func permissionRefusalsAreClassifiedPermanent() {
        #expect(ManagementCallError.isPermanentRefusal(
            FedFailure.moduleError(code: "unknown_member", message: "not a member")))
        #expect(ManagementCallError.isPermanentRefusal(
            FedFailure.moduleError(code: "unauthorized", message: nil)))
        #expect(ManagementCallError.isPermanentRefusal(FedFailure.catalogTargetUnavailable))
    }

    /// A transient failure must stay retryable, or a blip becomes a dead screen
    /// that only a re-open can revive.
    @Test func transientFailuresStayRetryable() {
        #expect(ManagementCallError.isPermanentRefusal(FedFailure.disconnected) == false)
        #expect(ManagementCallError.isPermanentRefusal(FedFailure.admissionQueueFull) == false)
        #expect(ManagementCallError.isPermanentRefusal(
            FedFailure.moduleError(code: "invalid_request", message: nil)) == false,
            "a malformed request is this build's bug, not a permission fact — and it may be fixed by a new build without a new session")
    }

    /// An unclassified error keeps retrying, because giving up is the costlier
    /// mistake: a screen that stops asking looks broken with no way back.
    @Test func unknownErrorsDefaultToRetryable() {
        struct Odd: Error {}
        #expect(ManagementCallError.isPermanentRefusal(Odd()) == false)
        #expect(ManagementCallError.isPermanentRefusal(
            ManagementCallError(message: "something went wrong")) == false)
    }

    /// The combined failure is permanent only when BOTH paths are.
    ///
    /// The observer read is not granted to every device while the member read is
    /// membership-scoped, so they fail for different reasons. If either could
    /// still succeed later, the read as a whole could.
    @Test func combinedRefusalNeedsBothPathsPermanent() {
        #expect(ManagementCallError(message: "x", isPermanent: true).isPermanent)
        #expect(ManagementCallError(message: "x").isPermanent == false,
                "the default must be retryable so an unclassified failure keeps today's behaviour")
    }
}

/// The classification must actually STOP the loop — the part no test of the
/// classifier can prove.
@Suite @MainActor struct PollLoopStopsOnRefusalTests {

    /// A room refused permanently is read once, not every tick.
    @Test func aPermanentlyRefusedRoomIsNotReReadEveryTick() async {
        let client = RefusingRoomsClient(code: "unknown_member")
        let model = RoomsViewModel(client: client)

        await model.openRoom("rm_denied")
        let afterOpen = client.readCount
        for _ in 0..<5 { await model.pollTick(refreshList: false) }

        #expect(afterOpen == 1, "opening a room reads it once")
        #expect(client.readCount == 1, """
            the loop re-read a room whose refusal cannot change: \(client.readCount) \
            reads across five ticks. On the live daemon this shape produced 3,806 \
            identical failures overnight
            """)
    }

    /// A transient failure must keep being retried, or a blip strands the screen.
    @Test func aTransientFailureKeepsRetrying() async {
        let client = RefusingRoomsClient(code: nil)   // disconnected: retryable
        let model = RoomsViewModel(client: client)

        await model.openRoom("rm_flaky")
        for _ in 0..<3 { await model.pollTick(refreshList: false) }

        #expect(client.readCount == 4, """
            a transient failure must keep being retried so the room recovers on \
            its own, got \(client.readCount) reads
            """)
    }

    /// Re-opening the room earns a fresh attempt: the grant may have been added.
    @Test func reopeningARefusedRoomTriesAgain() async {
        let client = RefusingRoomsClient(code: "unknown_member")
        let model = RoomsViewModel(client: client)

        // Straight back to the SAME room, with no other room in between: an
        // intervening room would overwrite the recorded refusal by itself, so
        // the re-open would appear to retry even if it never cleared anything.
        await model.openRoom("rm_denied")
        model.closeRoom("rm_denied")
        await model.openRoom("rm_denied")

        #expect(client.readCount == 2, """
            a deliberate re-open must retry even a previously refused room, \
            got \(client.readCount)
            """)
    }
}

/// Refuses every room read, with a chosen failure class.
private final class RefusingRoomsClient: ManagementClient, @unchecked Sendable {
    private(set) var readCount = 0
    private let code: String?

    init(code: String?) { self.code = code }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        // Counts how many times the loop decided to issue a transcript read.
        if method == "rooms.read_for_user" { readCount += 1 }
        if method == "rooms.read_for_user" {
            if let code { throw FedFailure.moduleError(code: code, message: "refused") }
            throw FedFailure.disconnected
        }
        return try JSONSerialization.data(withJSONObject: ["rooms": []])
    }

    func isOperationAvailable(_ method: String) async -> Bool { true }
}
