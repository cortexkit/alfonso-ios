import Foundation
import SubcFed
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Posts that were on their way through a computer this phone isn't paired
/// with any more, while another computer still has the same shared room.
@MainActor @Suite
struct RoomPostsOfRemovedComputersTests {
    private static let roomID = "rm_shared_release"
    private static let removed = "removed-computer"

    @MainActor private final class Pairings {
        var stillPaired = true
    }

    @Test func aPostWaitsForAnAwayComputerButIsHeldOnceTheComputerIsRemoved() async throws {
        let directory = Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let pairings = Pairings()
        let sleep = HeldSleep()
        let client = SharedRoomsClient()
        let (model, outbox) = try await Self.room(client, pairings: pairings, sleep: sleep, directory: directory)
        let sendId = try Self.enqueue(in: outbox)
        try #require(await WatchTestSupport.eventually { await sleep.waiting(for: .seconds(5)) == 1 })
        #expect(outbox.posts(in: Self.roomID).first?.phase == .queued, "a computer that is only away must be waited for")

        pairings.stillPaired = false
        await sleep.end(.seconds(5))
        #expect(await WatchTestSupport.eventually { outbox.posts(in: Self.roomID).first?.phase == .held })
        let row = try #require(model.pendingPosts.first { $0.id == sendId })
        #expect(row.problem?.title == "Computer no longer paired")
        #expect(row.write.text == "Ship it")
        #expect(RoomTranscriptController.problemActions(for: row) == [.edit, .copy, .delete])
        await WatchTestSupport.settle()
        #expect(await sleep.waiting(for: .seconds(5)) == 0, "the post still looks for its computer")
        #expect(client.calls(.roomsPost).isEmpty, "the post went to another computer by itself")

        await model.dismissPost(row)
        #expect(outbox.posts(in: Self.roomID).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: directory.appending(path: sendId).path))
    }

    @Test(arguments: [true, false])
    func thePostInTheRoomReadFromAnotherComputerEndsTheCopyOnThePhone(stillPaired: Bool) async throws {
        let directory = Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let pairings = Pairings()
        pairings.stillPaired = stillPaired
        let client = SharedRoomsClient()
        let (model, outbox) = try await Self.room(client, pairings: pairings, sleep: HeldSleep(), directory: directory)
        let sendId = try Self.enqueue(in: outbox)
        #expect(outbox.posts(in: Self.roomID).first?.phase == (stillPaired ? .queued : .held))

        // Somebody else's post says nothing about this one.
        client.replies[.roomsReadForUser] = try SharedRoomsSamples.desktop("rooms-read-shared-committed-a")
        await model.refreshOpenRoom()
        #expect(outbox.posts(in: Self.roomID).map(\.id) == [sendId])

        client.replies[.roomsReadForUser] = Data(String(
            decoding: try SharedRoomsSamples.desktop("rooms-read-shared-committed-a"), as: UTF8.self)
            .replacingOccurrences(of: "desk-offline", with: sendId)
            .replacingOccurrences(of: "\"seq\":4", with: "\"seq\":5").utf8)
        await model.refreshOpenRoom()
        #expect(outbox.posts(in: Self.roomID).isEmpty)
        #expect(model.pendingPosts.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: directory.appending(path: sendId).path))
        #expect(client.calls(.roomsPost).isEmpty)
    }

    @Test func onlyAReadableListWithoutTheComputerMeansThatItWasRemoved() throws {
        let suite = "removed-computer-posts-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = SharedPreferences(shared: nil, legacy: defaults)
        let kept = String(repeating: "ab", count: 32)
        let gone = String(repeating: "cd", count: 32)

        #expect(RoomPostOutbox.isPaired(gone, preferences: preferences))
        defaults.set(try JSONEncoder().encode([PairedComputer(peerPublicKeyHex: kept, name: "Studio")]),
                     forKey: PairedComputerList.defaultsKey)
        #expect(RoomPostOutbox.isPaired(kept.uppercased(), preferences: preferences))
        #expect(!RoomPostOutbox.isPaired(gone, preferences: preferences))
        defaults.set(Data("unreadable".utf8), forKey: PairedComputerList.defaultsKey)
        #expect(RoomPostOutbox.isPaired(gone, preferences: preferences))
    }

    /// The room open on a second computer, and an outbox that has no
    /// connection to the first.
    private static func room(_ client: SharedRoomsClient, pairings: Pairings, sleep: HeldSleep,
                             directory: URL) async throws -> (RoomsViewModel, RoomPostOutbox) {
        let outbox = RoomPostOutbox(directory: directory, sleep: { await sleep.sleep($0) },
                                    isPaired: { key in key != Self.removed || pairings.stillPaired }) { key in
            key == Self.removed ? nil : .init(client: client, name: "Library")
        }
        client.replies[.roomsReadForUser] = try SharedRoomsSamples.desktop("rooms-read-shared-offline")
        let model = RoomsViewModel(clients: [client], computerNames: ["Library"], computerKeys: ["library"], postOutbox: outbox)
        await model.openRoom(roomID)
        return (model, outbox)
    }

    private static func enqueue(in outbox: RoomPostOutbox) throws -> String {
        let request = RoomPostOutbox.Request(destination: .init(computer: removed, roomId: roomID),
                                             sendId: UUID().uuidString, text: "Ship it", urgent: false)
        _ = try outbox.enqueue(request)
        return request.sendId
    }

    private static func temporaryDirectory() -> URL {
        FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    }
}
