import Foundation
import SubcFed
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// A room post receives the paired-computer facts from the phone's sending driver.
@MainActor @Suite
struct RoomPostsOfRemovedComputersTests {
    @Test func aRoomPostStopsWhenThePhoneStopsFollowingItsComputer() async throws {
        let rig = SendingRig()
        let room = "rm_shared_release"
        let client = SharedRoomsClient()
        client.replies[.roomsReadForUser] = try SharedRoomsSamples.desktop("rooms-read-shared-offline")
        let model = RoomsViewModel(clients: [client], computerKeys: ["studio"], outbox: rig.driver)
        await model.openRoom(room)
        let id = OutboxDriver.newID()
        try #require(await rig.driver.send(.init(id: id, to: .room(room: .init(computer: "studio", room: room),
            urgent: false, answers: nil), text: "Ship it", files: [], written: TurnedClock.begin), from: .init()) == .done(id: id))
        try #require(await rig.eventually { rig.studio.reaches > 0 })
        #expect(rig.driver.message(id)?.hasStopped == false)

        rig.computers.follow([rig.laptop])

        try #require(await rig.eventually {
            if case .stopped(why: .notPaired, code: _, since: _)? = rig.driver.message(id)?.state { true } else { false }
        })
        let row = try #require(model.pendingPosts.first { $0.write.sendId == id })
        #expect(row.write.text == "Ship it" && row.trouble?.offers(.delete) == true)
        #expect(rig.laptop.asked("rooms.post").isEmpty)
    }

    /// The person can be writing in the room already, so the words come back in front of what stands there.
    @Test func editPutsTheWordsOfAStoppedPostBackIntoTheOpenRoom() async throws {
        let rig = SendingRig()
        let room = "rm_shared_release"
        let client = SharedRoomsClient()
        client.replies[.roomsReadForUser] = try SharedRoomsSamples.desktop("rooms-read-shared-offline")
        let model = RoomsViewModel(clients: [client], computerKeys: ["studio"], outbox: rig.driver, savedDrafts: rig.drafts)
        await model.openRoom(room)
        rig.studio.answers("rooms.post", .refused("terminal"))
        rig.studio.comes()
        let id = OutboxDriver.newID()
        try #require(await rig.driver.send(.init(id: id, to: .room(room: .init(computer: "studio", room: room),
            urgent: false, answers: nil), text: "Ship it", files: [], written: TurnedClock.begin), from: .init()) == .done(id: id))
        try #require(await rig.eventually { rig.driver.message(id)?.hasStopped == true })
        model.composerText = "And then rest"

        let row = try #require(model.pendingPosts.first { $0.write.sendId == id })
        await model.carryOut(.edit, on: row)

        #expect(model.composerText == "Ship it\n\nAnd then rest")
        #expect(rig.driver.message(id) == nil)
    }
}
