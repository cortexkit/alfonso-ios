import Foundation
import SubcFed
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Adding and removing the Fonso the person confirmed, and saying so only once
/// the room has decided it.
@MainActor @Suite
struct RoomMembersByIDTests {
    private static let roomID = "rm_example_channel"
    private static let computer = "computer-key"
    private static let cedar = "agent-cedar"
    private static let birch = "agent-birch"

    @Test func aRemovalNamesTheConfirmedFonsoEvenIfItsNameWentToAnother() async throws {
        let client = try Self.client(members: [Self.cedar, Self.birch])
        let creatures = Self.fleet()
        let model = Self.model(client, creatures: creatures)
        await model.openRoom(Self.roomID)
        let confirmed = try #require(model.memberRows.first { $0.removableName == "Cedar" })

        Self.giveCedarsNameToBirch(creatures)
        client.replies[.roomsRemove] = try Self.receipt("removal", .committed)
        #expect(await model.remove(confirmed) == .removed("Cedar was removed."))

        #expect(client.calls(.roomsRemove).map { $0.params["member"] as? [String: String] } == [["agent_id": Self.cedar]])
    }

    @Test func anInviteAndItsRetryAfterARelaunchNameTheConfirmedFonso() async throws {
        let journal = Self.temporaryJournal()
        defer { try? FileManager.default.removeItem(at: journal.deletingLastPathComponent()) }
        let client = try Self.client(members: [])
        let creatures = Self.fleet()
        let first = Self.model(client, creatures: creatures, journal: journal)
        await first.openRoom(Self.roomID)
        let confirmed = try #require(first.inviteCandidates.first { $0.name == "Cedar" })

        Self.giveCedarsNameToBirch(creatures)
        client.failures[.roomsInvite] = [ManagementCallError(message: "lost reply")]
        _ = await first.invite(confirmed)

        let second = Self.model(client, creatures: creatures, journal: journal)
        await second.openRoom(Self.roomID)
        let unanswered = try #require(second.unansweredInvites.first)
        client.replies[.roomsInvite] = try Self.receipt("invite", .committed)
        #expect(await second.invite(unanswered) == .added("Cedar was added."))

        let calls = client.calls(.roomsInvite)
        #expect(calls.map { $0.params["invitee"] as? [String: String] } == Array(repeating: ["agent_id": Self.cedar], count: 2))
        #expect(Set(calls.compactMap { $0.params["sendId"] as? String }).count == 1, "the retry got a new key")
    }

    @Test func anInviteSavedWithOnlyANameIsNotSentAndAsksForANewChoice() async throws {
        let journal = Self.temporaryJournal()
        defer { try? FileManager.default.removeItem(at: journal.deletingLastPathComponent()) }
        try Self.write([
            "kind": "invite", "roomId": Self.roomID, "agent": "Cedar", "sendId": "older-send",
        ], sendId: "older-send", to: journal)
        let client = try Self.client(members: [])
        let model = Self.model(client, journal: journal)
        await model.openRoom(Self.roomID)

        #expect(model.unansweredInvites.isEmpty, "Try again would send the name")
        let refusal = try #require(model.pendingLifecycleRefusals.first)
        #expect(refusal.status == "Cedar couldn't be added.")
        #expect(refusal.reasonLine == "Another Fonso may have this name by now. Choose the Fonso again.")
        await #expect(throws: RoomLifecycleUnresolved.self) {
            _ = try await model.lifecycle.perform(.init(kind: .invite, roomId: Self.roomID, agent: "Cedar", sendId: "older-send"),
                computer: Self.computer, client: client)
        }

        await model.dismissLifecycleRefusal(refusal)
        #expect(model.pendingLifecycleRefusals.isEmpty)
        #expect(RoomLifecycleActions(storageURL: journal).pending.isEmpty)
        #expect(client.calls(.roomsInvite).isEmpty)
        #expect(client.calls(.roomsDismissRejected).isEmpty, "the computer has no such refusal")
    }

    @Test func aRemovalOnItsWayIsNotCalledDoneAndIsNotOfferedAgainAfterARelaunch() async throws {
        let journal = Self.temporaryJournal()
        defer { try? FileManager.default.removeItem(at: journal.deletingLastPathComponent()) }
        let client = try Self.client(members: [Self.cedar])
        client.replies[.roomsRemove] = try Self.receipt("removal", .sending)
        let sleep = HeldSleep()
        let first = Self.model(client, journal: journal, sleep: sleep)
        await first.openRoom(Self.roomID)
        let row = try #require(first.memberRows.first { $0.removableName == "Cedar" })
        #expect(await first.remove(row) == .onItsWay)

        let second = Self.model(client, journal: journal, sleep: sleep)
        await second.openRoom(Self.roomID)
        for model in [first, second] {
            let shown = try #require(model.memberRows.first { $0.removableName == "Cedar" })
            #expect(shown.removalStatus == "Removing Cedar…")
            #expect(!RoomMembersSheet.offersRemove(shown, model: model))
            #expect(await model.remove(shown) == nil)
            #expect(model.memberNews == nil)
        }
        #expect(client.calls(.roomsRemove).count == 1)

        client.replies[.roomsReadForUser] = try Self.read(members: [], events: [
            ["seq": 2, "kind": "leave", "eventId": "removal", "body": ["reason": "removed_by_operator"]],
        ])
        await second.refreshOpenRoom()
        #expect(second.memberNews == "Cedar was removed.")
        #expect(RoomLifecycleActions(storageURL: journal).pending.isEmpty)
    }

    @Test func aRemovalRejectedLaterIsToldAndKeepsItsKeyUntilThen() async throws {
        let client = try Self.client(members: [Self.cedar])
        client.replies[.roomsRemove] = try Self.receipt("removal", .sending)
        let sleep = HeldSleep()
        let model = Self.model(client, sleep: sleep)
        await model.openRoom(Self.roomID)
        let row = try #require(model.memberRows.first { $0.removableName == "Cedar" })
        #expect(await model.remove(row) == .onItsWay)
        try #require(await WatchTestSupport.eventually { await sleep.waiting(for: .seconds(5)) == 1 })

        client.replies[.roomsRemove] = try Self.receipt("removal", .rejected, reason: "forbidden")
        await sleep.end(.seconds(5))
        #expect(await WatchTestSupport.eventually { model.memberNews != nil })
        #expect(model.memberNews == "Cedar couldn't be removed.\nYou don't have permission to do that here.")
        let calls = client.calls(.roomsRemove)
        #expect(calls.count == 2)
        #expect(Set(calls.compactMap { $0.params["sendId"] as? String }).count == 1, "the question used a new key")
        #expect(model.memberRows.first { $0.removableName == "Cedar" }?.removalStatus == nil)
    }

    /// The computer would take the old key for a new removal by then.
    @Test func aRemovalOlderThanTheComputersMemoryIsNotRepeated() async throws {
        let journal = Self.temporaryJournal()
        defer { try? FileManager.default.removeItem(at: journal.deletingLastPathComponent()) }
        try Self.write([
            "kind": "remove", "roomId": Self.roomID, "agent": "Cedar", "agentID": Self.cedar, "sendId": "remove-old",
            "removalReceipt": ["roomId": Self.roomID, "eventId": "removal", "state": "sending"],
            "removalAskedAt": Date().timeIntervalSinceReferenceDate - 8 * 24 * 60 * 60,
        ], sendId: "remove-old", to: journal)
        let client = try Self.client(members: [Self.cedar])
        let sleep = HeldSleep()
        let model = Self.model(client, journal: journal, sleep: sleep)
        await model.openRoom(Self.roomID)
        #expect(model.memberRows.first { $0.removableName == "Cedar" }?.removalStatus == nil)
        await WatchTestSupport.settle()
        #expect(await sleep.requested.isEmpty)
    }

    @Test func anInviteOnItsWayIsNotCalledDoneUntilTheRoomHasTheFonso() async throws {
        let client = try Self.client(members: [])
        client.replies[.roomsInvite] = try Self.receipt("invite", .sending)
        let model = Self.model(client)
        await model.openRoom(Self.roomID)
        let candidate = try #require(model.inviteCandidates.first { $0.name == "Cedar" })
        #expect(await model.invite(candidate) == .onItsWay)
        #expect(model.invitingMembers.map(\.status) == ["Adding Cedar…"])
        #expect(!model.inviteCandidates.contains { $0.agentID == Self.cedar })
        #expect(await model.invite(candidate) == nil)
        #expect(model.memberNews == nil)

        client.replies[.roomsReadForUser] = try Self.read(members: [Self.cedar])
        await model.refreshOpenRoom()
        #expect(model.memberNews == "Cedar was added.")
        #expect(model.invitingMembers.isEmpty)
        #expect(client.calls(.roomsInvite).count == 1)
    }

    // MARK: The room, its fleet and its computer

    private static func fleet() -> AgentCreatureDirectory {
        let creatures = AgentCreatureDirectory()
        name(cedar: "Cedar", birch: "Birch", in: creatures)
        return creatures
    }

    private static func giveCedarsNameToBirch(_ creatures: AgentCreatureDirectory) {
        name(cedar: "Juniper", birch: "Cedar", in: creatures)
    }

    private static func name(cedar cedarName: String, birch birchName: String, in creatures: AgentCreatureDirectory) {
        creatures.update([
            .init(agentID: cedar, name: cedarName, harness: "opencode", session: "ses-\(cedar)", creature: nil),
            .init(agentID: birch, name: birchName, harness: "opencode", session: "ses-\(birch)", creature: nil),
        ])
    }

    private static func model(_ client: SharedRoomsClient, creatures: AgentCreatureDirectory? = nil, journal: URL? = nil,
                              sleep: HeldSleep = HeldSleep()) -> RoomsViewModel {
        RoomsViewModel(clients: [client], computerNames: ["Studio"], computerKeys: [computer], creatures: creatures ?? fleet(),
                       sleep: { await sleep.sleep($0) }, lifecycleActions: RoomLifecycleActions(storageURL: journal))
    }

    private static func client(members: [String]) throws -> SharedRoomsClient {
        let client = SharedRoomsClient()
        client.replies[.roomsReadForUser] = try read(members: members)
        return client
    }

    private static func read(members: [String], events: [[String: Any]] = []) throws -> Data {
        let host: [String: Any] = ["identity": ["harness": "opencode", "sessionId": "ses-host"], "role": "chair", "displayName": "Host"]
        let seated: [[String: Any]] = members.map { id in
            ["identity": ["harness": "opencode", "sessionId": "ses-\(id)"], "agentId": id, "role": "member", "rsvp": "accepted"]
        }
        let head = events.isEmpty ? 1 : 2
        let snapshot: [String: Any] = [
            "room": ["roomId": roomID, "state": "active", "mode": "channel"], "headSeq": head, "members": [host] + seated,
        ]
        let body: [String: Any] = [
            "snapshot": snapshot, "events": events, "servedSeq": head, "canPost": true, "canAck": true,
        ]
        return try JSONSerialization.data(withJSONObject: body)
    }

    private static func receipt(_ eventID: String, _ state: RoomWriteState, reason: String? = nil) throws -> Data {
        try JSONEncoder().encode(RoomWriteReceipt(roomId: roomID, eventId: eventID, state: state, reason: reason))
    }

    private static func temporaryJournal() -> URL {
        FileManager.default.temporaryDirectory.appending(path: UUID().uuidString).appending(path: "pending.json")
    }

    private static func write(_ action: [String: Any], sendId: String, to journal: URL) throws {
        try FileManager.default.createDirectory(at: journal.deletingLastPathComponent(), withIntermediateDirectories: true)
        let key = [computer, roomID, sendId].joined(separator: "\u{1}")
        try JSONSerialization.data(withJSONObject: [key: action]).write(to: journal)
    }
}
