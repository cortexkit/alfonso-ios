import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Rooms from several paired computers. Each computer's prefrontal keeps its own
/// rooms, so the phone shows every computer's rooms as one list and sends a
/// room's reads, posts, signals and read marks to the computer that listed
/// it. One computer behaves exactly as before (`RoomsSurfaceTests`).
@MainActor
struct RoomsSeveralComputersTests: AsyncPredicateTestWaits {
    private static func row(_ id: String, head: UInt64, activity: Double? = nil) throws -> RoomsListRow {
        var row: [String: Any] = ["room": ["roomId": id, "title": id, "state": "active"], "headSeq": head]
        row["lastActivityAt"] = activity
        return try JSONDecoder().decode(RoomsListRow.self, from: JSONSerialization.data(withJSONObject: row))
    }


    // MARK: The merged list

    /// What the one list looks like is decided by the shared rules (`phone-merge` in alfonso-rules). A room that several computers list, as
    /// all of them do with a shared one, is there once, and its reads and posts go to the computer that serves it. That one stays the same
    /// while it answers, although the other one is a little further.
    @Test func aRoomThatSeveralComputersListStaysWithOne() async throws {
        let home = RoomComputer(rooms: [try Self.row("shared", head: 9, activity: 10), try Self.row("mine", head: 1, activity: 9)])
        let studio = RoomComputer(rooms: [try Self.row("shared", head: 5, activity: 8), try Self.row("ops", head: 1)])
        let joined = JoinedLists(clients: [home, studio])
        let model = RoomsViewModel(clients: [home, studio], joined: joined)
        // The one that answers first serves it.
        await studio.setFailing(true)
        await model.refreshRooms()
        await studio.setFailing(false)
        await model.refreshRooms()
        #expect(model.rooms.map(\.id) == ["shared", "mine", "ops"])
        await studio.advanceHead(to: 12)
        await model.refreshRooms()
        #expect(model.rooms.first { $0.id == "shared" }?.headSeq == 9)
        await model.openRoom("shared")
        #expect(await home.calls(for: "shared").contains("read"))
        #expect(await studio.calls(for: "shared").isEmpty)

        // The fleet has found the first computer silent.
        joined.hears([(0, .silent(1_000))])
        #expect(model.rooms.first { $0.id == "shared" }?.headSeq == 12)
    }

    /// One computer's list is used exactly as it served it, without sorting.
    @Test func oneComputersListIsKeptAsServed() async throws {
        let home = RoomComputer(rooms: [try Self.row("late", head: 1, activity: 1), try Self.row("early", head: 1, activity: 99)])
        let model = RoomsViewModel(clients: [home])
        await model.refreshRooms()
        #expect(model.rooms.map(\.id) == ["late", "early"])
    }

    // MARK: Routing

    @Test func aLateCatalogAndAckCannotChangeTheNewlyOpenedRoom() async throws {
        let a = RoomComputer(rooms: [try Self.row("a", head: 500)])
        let b = RoomComputer(rooms: [try Self.row("b", head: 12)],
                             available: [FedOperation.roomsPost.rawValue, FedOperation.roomsAck.rawValue])
        let model = RoomsViewModel(clients: [a, b])
        await model.refreshRooms()
        await a.holdAck()
        await model.openRoom("a")
        #expect(await eventually { await a.waitingAck })
        await a.holdGrant()
        let grants = Task { await model.refreshActionAvailability() }
        #expect(await eventually { await a.waitingGrant })

        await model.openRoom("b")
        #expect(await eventually { await b.calls(for: "b").filter { $0 == "ack" }.count == 1 })
        #expect(!model.signalAvailability.isPermitted)
        await a.releaseHeldCalls()
        await grants.value
        await WatchTestSupport.settle()
        #expect(!model.signalAvailability.isPermitted, "room A's catalog was applied to room B")
        await b.advanceHead(to: 13)
        await model.refreshOpenRoom()
        #expect(await eventually { await b.calls(for: "b").filter { $0 == "ack" }.count == 2 },
                "room A's high ack cursor suppressed room B's next ack")
    }

    /// Opening a room reads it from the computer that listed it, and its
    /// posts, signals and read marks go there too; the other computer is
    /// never asked about it.
    @Test func aRoomsReadsAndWritesGoToTheComputerThatListedIt() async throws {
        let home = RoomComputer(rooms: [try Self.row("kitchen", head: 3, activity: 50)])
        let studio = RoomComputer(rooms: [try Self.row("ops", head: 12, activity: 60)])
        let model = RoomsViewModel(clients: [home, studio], sleep: { _ in }, outbox: RoomSendingFixture([home, studio]).outbox)
        await model.refreshRooms()
        #expect(model.rooms.map(\.id) == ["ops", "kitchen"])

        await model.openRoom("ops")
        model.composerText = "hello"
        await model.post()
        await model.signal("ACK_AGREE")
        // The read mark and the signal's follow-up read run in separate tasks.
        #expect(await eventually { await studio.calls(for: "ops").count >= 5 })
        #expect(await studio.calls(for: "ops").sorted() == ["ack", "post", "read", "read", "signal"])
        #expect(await home.calls(for: "ops").isEmpty, "the computer that doesn't hold the room was asked about it")
    }

    /// Whether the reader may post in a room is asked of the room's computer:
    /// a grant on the other computer doesn't open the composer.
    @Test func postingIsOfferedByTheRoomsOwnComputer() async throws {
        let home = RoomComputer(rooms: [try Self.row("kitchen", head: 3)])
        let studio = RoomComputer(rooms: [try Self.row("ops", head: 3)], available: [])
        let model = RoomsViewModel(clients: [home, studio], sleep: { _ in })
        await model.refreshRooms()
        await model.openRoom("ops")
        #expect(!model.postAvailability.isPermitted, "the home computer's grant opened the studio room's composer")
        await model.openRoom("kitchen")
        #expect(model.postAvailability.isPermitted)
    }

    // MARK: A computer that can't be reached

    /// A computer that can't be read keeps its rooms listed as last read, the
    /// list stays live, and a quiet note names the computer.
    @Test func anUnreachableComputerKeepsItsRooms() async throws {
        let home = RoomComputer(rooms: [try Self.row("kitchen", head: 3, activity: 50)])
        let studio = RoomComputer(rooms: [try Self.row("ops", head: 3, activity: 60)])
        let model = RoomsViewModel(clients: [home, studio], computerNames: ["Home", "Studio"], sleep: { _ in })
        await model.refreshRooms()
        await studio.setFailing(true)
        await model.refreshRooms()
        #expect(model.rooms.map(\.id) == ["ops", "kitchen"])
        #expect(model.status == .live)
        #expect(model.unreachableComputers == [1])
        #expect(model.unreachableNote == .init(
            title: "Can't reach Studio", detail: "Its rooms show as they were last seen."))

        await studio.setFailing(false)
        await model.refreshRooms()
        #expect(model.unreachableNote == nil)
    }

    /// When no computer can be read, the list reports the failure as before
    /// and keeps the rooms it had.
    @Test func noReachableComputerFailsTheList() async throws {
        let home = RoomComputer(rooms: [try Self.row("kitchen", head: 3)])
        let studio = RoomComputer(rooms: [try Self.row("ops", head: 3)])
        let model = RoomsViewModel(clients: [home, studio], sleep: { _ in })
        await model.refreshRooms()
        await home.setFailing(true)
        await studio.setFailing(true)
        await model.refreshRooms()
        #expect(model.status.message != nil)
        #expect(Set(model.rooms.map(\.id)) == ["kitchen", "ops"])
    }

    @Test func theNoteNamesEveryUnreachableComputer() {
        typealias Model = RoomsViewModel
        #expect(Model.unreachableNote(names: ["Studio"])
                == .init(title: "Can't reach Studio", detail: "Its rooms show as they were last seen."))
        #expect(Model.unreachableNote(names: ["Studio", "Laptop"])
                == .init(title: "Can't reach Studio or Laptop", detail: "Their rooms show as they were last seen."))
        #expect(Model.unreachableNote(names: [" "])
                == .init(title: "Can't reach the computer", detail: "Its rooms show as they were last seen."))
        #expect(Model.unreachableNote(names: []) == nil)
    }

    // MARK: Wiring

    /// The rooms list must draw `unreachableNote`, the line naming a computer
    /// it couldn't reach. That happens in a SwiftUI view body, which no unit
    /// test can run, so the list's source is checked instead. Before reading
    /// it, the check runs on a sample that draws the note, which must pass,
    /// and on one that only reads it, which must fail.
    @Test func theListShowsTheUnreachableNote() throws {
        func drawsNote(_ source: String) -> Bool {
            source.contains("if let note = model.unreachableNote {") && source.contains(".unreachable(note)")
        }
        #expect(drawsNote("if let note = model.unreachableNote { add(\"unreachable\", .unreachable(note)) }"))
        #expect(!drawsNote("let note = model.unreachableNote"))
        let source = try String(
            contentsOf: TestFolders.repository
                .appendingPathComponent("Alfonso/Rooms/RoomsListView.swift"),
            encoding: .utf8)
        #expect(source.contains("class RoomsListController"), "the scan didn't reach the rooms list")
        #expect(drawsNote(source), "the rooms list doesn't name a computer it couldn't reach")
    }
}

/// A test stand-in for one paired computer's rooms: it lists fixed rooms and
/// records each read, post, signal and read mark by room.
private actor RoomComputer: ManagementClient {
    private let rooms: [RoomsListRow]
    private let available: Set<String>
    private var failing = false
    private var log: [String: [String]] = [:]
    private var headOverride: UInt64?
    private var holdsAck = false
    private var holdsGrant = false
    private var ackWaiter: CheckedContinuation<Void, Never>?
    private var grantWaiter: CheckedContinuation<Void, Never>?

    init(rooms: [RoomsListRow], available: Set<String> = Set(FedOperation.allCases.map(\.rawValue))) {
        self.rooms = rooms
        self.available = available
    }

    func setFailing(_ value: Bool) { failing = value }
    func calls(for roomId: String) -> [String] { log[roomId] ?? [] }

    var waitingAck: Bool { ackWaiter != nil }
    var waitingGrant: Bool { grantWaiter != nil }
    func holdAck() { holdsAck = true }
    func holdGrant() { holdsGrant = true }
    func advanceHead(to seq: UInt64) { headOverride = seq }
    func releaseHeldCalls() {
        holdsAck = false
        holdsGrant = false
        ackWaiter?.resume()
        grantWaiter?.resume()
        ackWaiter = nil
        grantWaiter = nil
    }

    func isOperationAvailable(_ method: String) async -> Bool {
        if method == FedOperation.roomsPost.rawValue, holdsGrant {
            await withCheckedContinuation { grantWaiter = $0 }
        }
        return available.contains(method)
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        let roomId = params["roomId"] as? String ?? params["room_id"] as? String ?? ""
        switch method {
        case FedOperation.roomsListForUser.rawValue:
            if failing { throw URLError(.networkConnectionLost) }
            let list = try JSONEncoder().encode(["rooms": rooms])
            guard let headOverride, var reply = try JSONSerialization.jsonObject(with: list) as? [String: [[String: Any]]] else { return list }
            for index in rooms.indices { reply["rooms"]?[index]["headSeq"] = headOverride }
            return try JSONSerialization.data(withJSONObject: reply)
        case FedOperation.roomsReadForUser.rawValue:
            log[roomId, default: []].append("read")
            let head = headOverride ?? rooms.first { $0.id == roomId }?.headSeq ?? 0
            return try JSONSerialization.data(withJSONObject: [
                "events": [], "servedSeq": head, "canPost": true, "canAck": true,
            ])
        case FedOperation.roomsPost.rawValue:
            log[roomId, default: []].append("post")
            return try JSONEncoder().encode(RoomWriteReceipt(roomId: roomId, eventId: "post", state: .committed))
        case FedOperation.roomsSignal.rawValue:
            log[roomId, default: []].append("signal")
            return try JSONEncoder().encode(RoomWriteReceipt(roomId: roomId, eventId: "signal", state: .committed))
        case FedOperation.roomsAck.rawValue:
            log[roomId, default: []].append("ack")
            if holdsAck { await withCheckedContinuation { ackWaiter = $0 } }
            return try JSONSerialization.data(withJSONObject: [String: Any]())
        default:
            throw ManagementCallError(message: "\(method) isn't served here")
        }
    }
}
