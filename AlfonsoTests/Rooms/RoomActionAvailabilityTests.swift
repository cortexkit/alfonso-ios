import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// A room action the daemon does not offer this device must not reach the wire.
///
/// A phone observes rooms it is not a member of, so reading and writing are
/// separate grants: on the live daemon this device is granted the room READ and
/// not the post, and every post it has ever attempted was refused. Offering a
/// composer in that state loses the message and reports a transport error, which
/// reads as "try again later" for something that can never work.
///
/// These assert the call NEVER REACHED THE WIRE, not merely that an error came
/// back: an implementation that posts and then reports a refusal would pass any
/// weaker check.
@MainActor
struct RoomActionAvailabilityTests {

    /// Posting is not attempted when the daemon does not offer it.
    @Test func aPostIsNotSentWhenTheOperationIsNotOffered() async {
        let client = RoomActionClient(offers: [])
        let model = RoomsViewModel(client: client, outbox: RoomSendingFixture([client]).outbox)

        await model.openRoom("rm_1")
        model.composerText = "hello"
        await model.post()

        #expect(client.postCalls == 0, """
            a post reached the daemon on a device it does not accept posts from: \
            \(client.postCalls) call(s)
            """)
        #expect(model.composerText == "hello", "the unsent message must be kept, not cleared")
    }

    /// Signalling is gated separately, because it is a separate grant.
    @Test func aSignalIsNotSentWhenOnlyPostingIsOffered() async {
        let client = RoomActionClient(offers: ["rooms.post"])
        let model = RoomsViewModel(client: client)

        await model.openRoom("rm_1")
        await model.signal("ACK_AGREE")

        #expect(client.signalCalls == 0, "a signal was sent though only posting is offered")
        #expect(model.postAvailability == .permitted)
        #expect(model.signalAvailability == .notPermitted)
    }

    /// When the daemon does offer the action, it goes through unchanged.
    @Test func aPostIsSentWhenTheOperationIsOffered() async {
        let client = RoomActionClient(offers: ["rooms.post", "rooms.signal"])
        let model = RoomsViewModel(client: client, outbox: RoomSendingFixture([client]).outbox)

        await model.openRoom("rm_1")
        model.composerText = "hello"
        await model.post()

        #expect(await WatchTestSupport.eventually { client.postCalls == 1 })
        #expect(model.composerText.isEmpty, "a sent message clears the composer")
    }

    /// An unresolvable catalog must not disable an action that works.
    ///
    /// Availability is a local lookup, but if it ever cannot be determined the
    /// answer is "allowed": the daemon is still the authority and refuses at the
    /// wire, whereas guessing "not allowed" would disable a working composer
    /// during an ordinary reconnect.
    @Test func anUnknownAvailabilityStillAllowsTheAction() {
        #expect(RoomActionAvailability.unknown.isPermitted)
        #expect(RoomActionAvailability.permitted.isPermitted)
        #expect(RoomActionAvailability.notPermitted.isPermitted == false)
    }

    /// A grant added on the computer takes effect on the next room open, without a
    /// new build — which is the whole reason availability is re-read rather than
    /// resolved once at launch.
    @Test func aGrantAddedLaterIsPickedUpOnTheNextOpen() async {
        let client = RoomActionClient(offers: [])
        let model = RoomsViewModel(client: client)

        await model.openRoom("rm_1")
        #expect(model.postAvailability == .notPermitted)

        client.offers = ["rooms.post"]
        await model.openRoom("rm_2")

        #expect(model.postAvailability == .permitted, """
            a grant added on the computer was not picked up, so the composer would \
            stay disabled until the app was reinstalled
            """)
    }
}

/// Offers exactly the named operations, and counts what reached the wire.
@MainActor
private final class RoomActionClient: ManagementClient {
    var offers: Set<String>
    var postCalls = 0
    var signalCalls = 0

    init(offers: Set<String>) { self.offers = offers }

    nonisolated func isOperationAvailable(_ method: String) async -> Bool {
        await MainActor.run { offers.contains(method) }
    }

    nonisolated func call(method: String, params: [String: any Sendable]) async throws -> Data {
        try await MainActor.run {
            switch method {
            case "rooms.post":
                postCalls += 1
                return try JSONEncoder().encode(RoomWriteReceipt(roomId: params["roomId"] as? String ?? "",
                    eventId: "post", state: .committed))
            case "rooms.signal":
                signalCalls += 1
                return try JSONEncoder().encode(RoomWriteReceipt(roomId: params["roomId"] as? String ?? "",
                    eventId: "signal", state: .committed))
            case "rooms.read_for_user":
                return try JSONSerialization.data(withJSONObject: ["events": [], "servedSeq": 0])
            default:
                return try JSONSerialization.data(withJSONObject: ["rooms": []])
            }
        }
    }
}
