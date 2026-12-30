import Foundation
import SubcFed
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor @Suite(.serialized)
struct RoomPostOutboxTests {
    private let roomID = "room_fixture_channel"

    @Test func aReadReplacesTheLocalPostWithoutChangingItsRowID() async throws {
        let client = Client()
        let sending = RoomSendingFixture([client])
        let model = RoomsViewModel(client: client, outbox: sending.outbox)
        await model.openRoom(roomID)
        model.composerText = "Ship it"
        await model.post()
        try #require(await WatchTestSupport.eventually { await client.reply.waiting(for: .seconds(99)) == 1 })
        let id = try #require(client.sendIDs.first)
        let source = RoomRowSource(model: model, roomID: roomID, opensAsks: false)
        let before = source.rows(window: .init().resolved(for: model.events), unfolded: [])
        #expect(before.filter { $0.id == .sentPost(id) }.count == 1)
        #expect(model.pendingPosts.first { $0.id == id }?.local == true)

        await model.refreshOpenRoom()
        await client.reply.end(.seconds(99))
        try #require(await WatchTestSupport.eventually { model.pendingPosts.isEmpty })
        let after = source.rows(window: .init().resolved(for: model.events), unfolded: [])
        #expect(after.filter { $0.id == .sentPost(id) }.count == 1)
        #expect(model.events.filter { $0.body?.sendId == id }.count == 1)
    }

    @Test func aDiskFailureLeavesTheDraftAndSendsNothing() async throws {
        let client = Client()
        let sending = RoomSendingFixture([client], beforeDiskChange: { step in
            if case .beforeCommit = step { throw CocoaError(.fileWriteOutOfSpace) }
        })
        let model = RoomsViewModel(client: client, outbox: sending.outbox)
        await model.openRoom(roomID)
        model.composerText = "Keep this in the box"

        await model.post()

        #expect(model.composerText == "Keep this in the box")
        #expect(model.status.message == "Couldn't save this post on the phone. Try again.")
        #expect(model.pendingPosts.isEmpty)
        #expect(client.sendIDs.isEmpty)
    }

    @MainActor private final class Client: ManagementClient {
        private let fixture = RoomsFixtureClient()
        private var echoedSendIDs: [String: String] = [:]
        private(set) var sendIDs: [String] = []
        let reply = HeldSleep()

        func call(method: String, params: [String: any Sendable]) async throws -> Data {
            let response = try await fixture.call(method: method, params: params)
            guard method == FedOperation.roomsReadForUser.rawValue, !echoedSendIDs.isEmpty,
                  var read = try JSONSerialization.jsonObject(with: response) as? [String: Any],
                  var events = read["events"] as? [[String: Any]] else { return response }
            for index in events.indices {
                guard let eventId = events[index]["eventId"] as? String, let sendId = echoedSendIDs[eventId],
                      var body = events[index]["body"] as? [String: Any] else { continue }
                body["sendId"] = sendId
                events[index]["body"] = body
            }
            read["events"] = events
            return try JSONSerialization.data(withJSONObject: read)
        }

        func callTracked(method: String, params: [String: any Sendable]) async throws -> ManagementTrackedReply {
            guard method == FedOperation.roomsPost.rawValue else {
                return .init(body: try await call(method: method, params: params), effect: nil)
            }
            let sendId = try #require(params["sendId"] as? String)
            sendIDs.append(sendId)
            let body = try await call(method: method, params: params)
            let receipt = try JSONDecoder().decode(RoomWriteReceipt.self, from: body)
            echoedSendIDs[receipt.eventId] = sendId
            await reply.sleep(.seconds(99))
            return .init(body: body, effect: nil)
        }
    }
}
