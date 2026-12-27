import Foundation
import Testing
import SubcFed
@testable import Alfonso

@Suite @MainActor
struct SharedRoomsTests {
    @Test func listRequiresAnObjectAndDecodesOptionalPendingCreatesThroughTheClient() async throws {
        let client = SharedRoomsClient()
        let ordinaryReply = try SharedRoomsSamples.lifecycle("list")
        client.replies[.roomsListForUser] = ordinaryReply
        let ordinary = try await client.roomsListResult()
        #expect(!ordinary.rooms.isEmpty)
        #expect(ordinary.pending.isEmpty)
        #expect(ordinary.rooms.allSatisfy { $0.hubFault == nil })

        for (file, state): (String, RoomWriteState) in [("list-create-sending", .sending), ("list-create-rejected", .rejected)] {
            client.replies[.roomsListForUser] = try SharedRoomsSamples.lifecycle(file)
            let list = try await client.roomsListResult()
            #expect(list.pending.first?.state == state)
            #expect(list.pending.first?.title.isEmpty == false)
        }

        let object = try #require(JSONSerialization.jsonObject(with: ordinaryReply) as? [String: Any])
        let bareRows = try #require(object["rooms"] as? [[String: Any]])
        client.replies[.roomsListForUser] = try JSONSerialization.data(withJSONObject: bareRows)
        await #expect(throws: DecodingError.self) { try await client.roomsListResult() }
    }

    @Test(arguments: [
        "rooms-operator-v1/post-stored-name", "desktop-operator-v1/rooms-post-as-person",
        "desktop-operator-v1/rooms-post-as-person-stored-name", "desktop-operator-v1/rooms-post-shared-sending",
        "desktop-operator-v1/rooms-post-shared-resend-committed",
    ])
    func postReceiptsDecodeThroughTheTrackedClient(path: String) async throws {
        let client = SharedRoomsClient()
        let bytes = try SharedRoomsSamples.reply(path)
        client.replies[.roomsPost] = bytes
        let params = try SharedRoomsSamples.params(path)
        let result = try await client.roomsPost(roomId: try #require(params["roomId"] as? String),
            text: try #require(params["text"] as? String), sendId: try #require(params["sendId"] as? String))
        let reply = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: String])
        #expect(result.receipt.roomId == reply["roomId"])
        #expect(result.receipt.eventId == reply["eventId"])
        #expect(result.receipt.state == (path.hasSuffix("shared-sending") ? .sending : .committed))
        #expect(client.calls(.roomsPost).first?.tracked == true)
    }

    /// A fresh leave after already leaving now comes back from the hub as a
    /// rejected receipt with reason `unknown_member` instead of a typed
    /// refusal. The producer's README says `unknown_member` on leave means the
    /// person has already left (or was never a member), and that no room event
    /// is appended. The phone should still treat the person as out of the room.
    @Test func anUnknownMemberLeaveReceiptSettlesAndRefreshesTheListWithANotice() async throws {
        let client = SharedRoomsClient()
        client.replies[.roomsReadForUser] = try SharedRoomsSamples.lifecycle("read")
        client.replies[.roomsListForUser] = try SharedRoomsSamples.lifecycle("list")
        let rejected = try SharedRoomsSamples.lifecycle("committed-leave-after-leaving")
        let receipt = try #require(try JSONSerialization.jsonObject(with: rejected) as? [String: String])
        client.replies[.roomsLeave] = rejected
        let model = RoomsViewModel(client: client)
        let roomId = "<empty-room-id>"
        await model.refreshRooms()
        try #require(model.rooms.contains { $0.id == roomId })
        await model.openRoom(roomId)
        #expect(!model.leftRooms.contains(roomId))
        client.replies[.roomsListForUser] = Data(#"{"rooms":[]}"#.utf8)
        let listsBeforeLeave = client.calls(.roomsListForUser).count
        let controls = RoomLifecycleControls(model: model, changed: {})
        controls.complete(.leave)
        #expect(await WatchTestSupport.eventually { !model.isFinishingRoom(.leave) && client.calls(.roomsLeave).count == 1 })
        await WatchTestSupport.settle()
        // The reply decodes as the hub's rejected receipt: no event was appended.
        let refusal = model.pendingLifecycleRefusals.first { $0.write.kind == "leave" }
        #expect(refusal?.write.state == .rejected)
        #expect(refusal?.write.reason == "unknown_member")
        #expect(refusal?.write.eventId == receipt["eventId"])
        #expect(refusal?.reasonLine == "You're no longer in this room.")
        // The row reads only that line: no "Couldn't leave the room." headline above it.
        #expect(refusal?.status == nil)
        #expect(model.pendingRoomActions.isEmpty)
        #expect(client.calls(.roomsLeave).first?.tracked == true)
        // README: `unknown_member` on leave means the person has already left, so
        // the phone should count the room as left and drop it from the list, as it
        // did for the typed refusal this receipt replaces.
        #expect(model.leftRooms.contains(roomId),
            "README: a leave rejected unknown_member means the person has already left the room")
        #expect(await WatchTestSupport.eventually { !model.rooms.contains { $0.id == roomId } },
            "README: the person has already left, so the room should leave the list after a refresh")
        #expect(controls.state.result == "You're no longer in this room.",
            "README: the leave answer for unknown_member is that the person is no longer in the room")
        #expect(client.calls(.roomsListForUser).count == listsBeforeLeave + 1)
    }

    /// Only unknown_member settles a rejected Leave as left. Any other reason
    /// keeps the room, shows the "Couldn't leave" row and no notice.
    @Test func aLeaveReceiptRejectedForAnotherReasonStillCouldNotLeave() async throws {
        let client = SharedRoomsClient()
        client.replies[.roomsReadForUser] = try SharedRoomsSamples.lifecycle("read")
        client.replies[.roomsListForUser] = try SharedRoomsSamples.lifecycle("list")
        let sample = try SharedRoomsSamples.lifecycle("committed-leave-after-leaving")
        client.replies[.roomsLeave] = Self.replacing("unknown_member", with: "forbidden", in: sample)
        let model = RoomsViewModel(client: client)
        let roomId = "<empty-room-id>"
        await model.refreshRooms()
        try #require(model.rooms.contains { $0.id == roomId })
        await model.openRoom(roomId)
        let listsBeforeLeave = client.calls(.roomsListForUser).count
        let controls = RoomLifecycleControls(model: model, changed: {})
        controls.complete(.leave)
        #expect(await WatchTestSupport.eventually { !model.isFinishingRoom(.leave) && client.calls(.roomsLeave).count == 1 })
        await WatchTestSupport.settle()
        let refusal = try #require(model.pendingLifecycleRefusals.first { $0.write.kind == "leave" })
        #expect(refusal.write.reason == "forbidden")
        #expect(refusal.status == "Couldn't leave the room.")
        #expect(refusal.reasonLine == "You don't have permission to do that here.")
        #expect(!model.leftRooms.contains(roomId))
        #expect(model.rooms.contains { $0.id == roomId })
        #expect(client.calls(.roomsListForUser).count == listsBeforeLeave)
        #expect(controls.state.result == nil)
    }

    /// Another device's Leave refused as unknown_member reaches the phone only
    /// through a room read. Its row says the person is no longer in the room,
    /// but only a Leave this phone sent settles the room as left.
    @Test func anotherDevicesUnknownMemberLeaveInAReadShowsTheLineButSettlesNothing() async throws {
        let client = SharedRoomsClient()
        client.replies[.roomsReadForUser] = try SharedRoomsSamples.readWithRejectedLeave(
            reason: "unknown_member", sendId: "leave-from-another-device")
        client.replies[.roomsListForUser] = try SharedRoomsSamples.lifecycle("list")
        let model = RoomsViewModel(client: client)
        let roomId = "<empty-room-id>"
        await model.refreshRooms()
        try #require(model.rooms.contains { $0.id == roomId })
        let listsBeforeOpening = client.calls(.roomsListForUser).count
        await model.openRoom(roomId)
        let controls = RoomLifecycleControls(model: model, changed: {})
        await WatchTestSupport.settle()
        let refusal = try #require(model.pendingLifecycleRefusals.first { $0.write.kind == "leave" })
        #expect(refusal.write.sendId == "leave-from-another-device")
        #expect(refusal.status == nil)
        #expect(refusal.reasonLine == "You're no longer in this room.")
        await model.refreshOpenRoom()
        await WatchTestSupport.settle()
        #expect(!model.leftRooms.contains(roomId))
        #expect(model.rooms.contains { $0.id == roomId })
        #expect(client.calls(.roomsListForUser).count == listsBeforeOpening)
        #expect(controls.state.result == nil)
        #expect(client.calls(.roomsLeave).isEmpty)
    }

    @Test func aRejectedCreateReceiptKeepsTheCreateReason() async throws {
        let client = SharedRoomsClient()
        client.replies[.roomsCreate] = try SharedRoomsSamples.lifecycle("create-rejected-retry")
        let model = RoomsViewModel(client: client)
        _ = try await model.createRoom(.init(title: "Room with rejected create"), computer: 0)
        let row = try #require(model.pendingCreations.first)
        #expect(row.create.reason == "already_exists")
        #expect(row.reasonLine == "It already exists with different settings.")
    }

    @Test func sharedPostMovesFromSendingFooterIntoTranscriptByEventId() async throws {
        let client = SharedRoomsClient()
        client.replies[.roomsReadForUser] = try SharedRoomsSamples.desktop("rooms-read-shared-offline")
        client.replies[.roomsPost] = try SharedRoomsSamples.desktop("rooms-post-shared-sending")
        let model = RoomsViewModel(client: client)
        await model.openRoom("rm_shared_release")
        let before = try #require(model.pendingPosts.first)
        #expect(before.write.sendId == "desk-offline")
        #expect(before.write.state == .sending)
        model.composerText = "From desktop while offline"
        await model.post()
        #expect(model.composerText.isEmpty)
        #expect(model.pendingPosts.map(\.id) == [before.id])
        client.replies[.roomsReadForUser] = try SharedRoomsSamples.desktop("rooms-read-shared-committed-a")
        await model.refreshOpenRoom()
        #expect(model.pendingPosts.isEmpty)
        #expect(model.events.contains { $0.eventId == before.id && $0.body?.sendId == "desk-offline" })
    }

    @Test func refusedPostEditAndDeleteUseOneTrackedDismissAndRestoreOnFailure() async throws {
        let client = SharedRoomsClient()
        client.replies[.roomsReadForUser] = try SharedRoomsSamples.desktop("rooms-read-rejected-post")
        let model = RoomsViewModel(client: client)
        await model.openRoom("rm_shared_release")
        let row = try #require(model.pendingPosts.first)
        #expect(row.reasonLine == "You posted too fast. Wait a moment, then send it again.")
        let refusalPath = "desktop-operator-v1/rooms-dismiss-rejected-invalid-params"
        let refusal = try SharedRoomsSamples.error(refusalPath)
        let computerSentence = try SharedRoomsSamples.recordedMessage(refusalPath)
        client.failures[.roomsDismissRejected] = [refusal]
        await model.dismissPost(row, edit: true)
        #expect(model.composerText == "Rate-limited operator post")
        #expect(model.pendingPosts.first?.id == row.id)
        #expect(model.pendingPosts.first?.removalFailure?.hasPrefix("Couldn't be removed.") == true)
        #expect(model.pendingPosts.first?.removalFailure?.contains(computerSentence) == false)
        await model.refreshOpenRoom()
        #expect(client.calls(.roomsDismissRejected).count == 1)
        client.replies[.roomsDismissRejected] = try SharedRoomsSamples.desktop("rooms-dismiss-rejected-gone")
        await model.dismissPost(row)
        #expect(model.pendingPosts.isEmpty)
        #expect(client.calls(.roomsDismissRejected).count == 2)
        #expect(client.calls(.roomsDismissRejected).first?.params["sendId"] as? String == "refused-post")
        #expect(client.untrackedWrites.isEmpty)
    }

    @Test func typedCreatePendingRetriesButNotFoundDoesNot() async throws {
        let client = SharedRoomsClient()
        client.replies[.roomsReadForUser] = try SharedRoomsSamples.lifecycle("read")
        client.failures[.roomsReadForUser] = [try SharedRoomsSamples.error("rooms-operator-v1/lifecycle/room-create-pending")]
        var waits: [Duration] = []
        let model = RoomsViewModel(client: client, sleep: { waits.append($0) })
        await model.openRoom("room")
        #expect(waits == [.milliseconds(500)])
        #expect(model.snapshot != nil)
        #expect(!model.waitingForCreate)

        let previouslyRead = client.calls(.roomsReadForUser).count
        client.failures[.roomsReadForUser] = [try SharedRoomsSamples.error("desktop-operator-v1/rooms-read-create-pending")]
        await model.openRoom("missing")
        #expect(waits == [.milliseconds(500)])
        #expect(model.snapshot == nil)
        #expect(client.calls(.roomsReadForUser).count == previouslyRead + 1)
        #expect(model.status.message == "The room no longer exists.")
        await model.refreshOpenRoom()
        #expect(client.calls(.roomsReadForUser).count == previouslyRead + 1)
    }

    /// The refusals recorded with a `detail` object read through the phone's
    /// reader with their code and detail intact: the two creates refused before
    /// the computer's hub link is ready, and a write to a room still being created.
    @Test func recordedRefusalsWithADetailKeepTheirCodeAndDetail() throws {
        for path in ["rooms-operator-v1/lifecycle/refused-create-hub-not-ready",
                     "rooms-operator-v1/lifecycle/refused-meeting-create-hub-not-ready"] {
            let refusal = try SharedRoomsSamples.error(path)
            #expect(refusal.code == "invalid_state", "\(path)")
            #expect(refusal.detail == .object(["retry_after_ms": .integer(1_000)]), "\(path)")
            #expect(refusal.hubNotReadyRetryDelay == .seconds(1), "\(path)")
        }
        let pending = try SharedRoomsSamples.error("rooms-operator-v1/lifecycle/room-create-pending")
        #expect(pending.code == "room_create_pending")
        #expect(pending.detail == .object(["retry_after_ms": .integer(250)]))
        #expect(pending.hubNotReadyRetryDelay == nil)
    }

    @Test func notFoundRetriesOnlyWhenTheSameRoomIsCreatingInTheList() async throws {
        let path = "rooms-operator-v1/lifecycle/rooms-read-create-pending"
        let params = try SharedRoomsSamples.params(path)
        let roomId = try #require(params["roomId"] as? String)
        let failure = try SharedRoomsSamples.error(path)
        let list = try SharedRoomsSamples.lifecycle("list-create-sending")
        let client = SharedRoomsClient()
        client.replies[.roomsListForUser] = Data(String(decoding: list, as: UTF8.self)
            .replacingOccurrences(of: "<empty-room-id>", with: roomId).utf8)
        client.replies[.roomsReadForUser] = try SharedRoomsSamples.lifecycle("read")
        client.failures[.roomsReadForUser] = [failure]
        var waits: [Duration] = []
        let model = RoomsViewModel(client: client, sleep: { waits.append($0) })
        await model.refreshRooms()
        #expect(model.pendingCreations.first?.create.roomId == roomId)
        await model.openRoom(roomId)
        #expect(waits == [.milliseconds(500)])
        #expect(model.snapshot != nil)

        client.failures[.roomsReadForUser] = [failure]
        await model.openRoom("not-listed-as-creating")
        #expect(waits == [.milliseconds(500)])
        #expect(model.status.message == "The room no longer exists.")
    }

    @Test func createWaitDoublesToThreeSecondsAndEndsAfterThirtySecondsWithApprovedWording() async {
        let client = SharedRoomsClient()
        client.failures[.roomsReadForUser] = Array(repeating: .init(message: "PRIVATE", code: "room_create_pending"), count: 13)
        var waits: [Duration] = []
        let model = RoomsViewModel(client: client, sleep: { waits.append($0) })
        await model.openRoom("creating")
        #expect(waits == [.milliseconds(500), .seconds(1), .seconds(2)]
            + Array(repeating: .seconds(3), count: 8) + [.milliseconds(2500)])
        #expect(client.calls(.roomsReadForUser).count == waits.count)
        #expect(model.status.message == "The room is still being created. Try again in a moment.")
        #expect(!model.waitingForCreate)
    }

    @Test func pendingCreatesStayIndependentAndAnAnsweredListSettlesTheJournal() async throws {
        let client = SharedRoomsClient()
        let sample = try SharedRoomsSamples.lifecycle("create")
        let pending = try SharedRoomsSamples.lifecycle("list-create-sending")
        client.replies[.roomsCreate] = sample
        client.replies[.roomsListForUser] = Data(#"{"rooms":[]}"#.utf8)
        let model = RoomsViewModel(client: client)
        let first = try await model.createRoom(.init(title: "Fleet"), computer: 0)
        #expect(model.pendingCreations.first?.create.roomId == first)
        #expect(model.pendingCreation(computer: 0) == nil)
        let secondBody = String(decoding: sample, as: UTF8.self)
            .replacingOccurrences(of: "<empty-room-id>", with: "second-room")
        client.replies[.roomsCreate] = Data(secondBody.utf8)
        _ = try await model.createRoom(.init(title: "Another"), computer: 0)
        #expect(model.pendingCreations.count == 2)
        client.replies[.roomsListForUser] = pending
        await model.refreshRooms()
        #expect(model.pendingCreations.count == 2)
        #expect(!model.lifecycle.savedCreates(computer: "computer 0").contains { $0.roomId == first })
        #expect(client.calls(.roomsCreate).count == 2)
    }

    @Test func aRefusedCreateDismissesOnTheComputerThatListedIt() async throws {
        let client = SharedRoomsClient()
        client.replies[.roomsListForUser] = try SharedRoomsSamples.lifecycle("list-create-rejected")
        let model = RoomsViewModel(client: client)
        await model.refreshRooms()
        let row = try #require(model.pendingCreations.first)
        #expect(row.create.state == .rejected)
        #expect(row.reasonLine == "It already exists with different settings.")
        client.replies[.roomsDismissRejected] = try SharedRoomsSamples.lifecycle("rooms-dismiss-rejected-create")
        await model.dismissCreation(row)
        #expect(model.pendingCreations.isEmpty)
        let call = try #require(client.calls(.roomsDismissRejected).first)
        #expect(call.tracked)
        #expect(call.params["roomId"] as? String == row.create.roomId)
        #expect(call.params["sendId"] as? String == row.create.sendId)
    }

    @Test func dismissalSamplesUseThePublishedRequestAndAcceptBothSuccessReplies() async throws {
        let client = SharedRoomsClient()
        for (name, expected) in [("post", true), ("create", true), ("gone", false)] {
            let file = "rooms-dismiss-rejected-\(name)"
            let params = try SharedRoomsSamples.params("desktop-operator-v1/\(file)")
            let roomId = try #require(params["roomId"] as? String)
            let sendId = try #require(params["sendId"] as? String)
            client.replies[.roomsDismissRejected] = try SharedRoomsSamples.desktop(file)
            #expect(try await client.roomsDismissRejected(roomId: roomId, sendId: sendId).dismissed == expected)
            let request = try #require(client.calls(.roomsDismissRejected).last)
            #expect(request.tracked)
            let wire = try FedManagementClient.wireParams(request.params, harness: "ck-app", sessionID: "ambient",
                callerDirectory: "/ambient", method: request.operation.rawValue).jsonData()
            #expect(try JSONSerialization.jsonObject(with: wire) as? NSDictionary == params as NSDictionary)
        }

        client.replies[.roomsListForUser] = try SharedRoomsSamples.desktop("rooms-list-after-dismiss")
        #expect(try await client.roomsListResult().pending.isEmpty)
        for sample in ["rooms-watch-after-dismiss", "rooms-posts-watch-after-dismiss"] {
            let notice = try SharedRoomsSamples.notice("desktop-operator-v1/\(sample)")
            #expect(try JSONDecoder().decode(CoreListWatchNotice.self, from: notice).isKnown)
        }
    }

    @Test func anAmbiguousPostSettlesBySendIdWithoutDispatchingAgain() async throws {
        let client = SharedRoomsClient()
        client.replies[.roomsReadForUser] = try SharedRoomsSamples.desktop("rooms-read-shared-offline")
        let model = RoomsViewModel(client: client)
        await model.openRoom("rm_shared_release")
        model.composerText = "Sent from this phone"
        client.failures[.roomsPost] = [.init(message: "transport lost the reply")]
        await model.post()
        #expect(model.composerText.isEmpty)
        #expect(model.postOutbox.posts(in: "rm_shared_release").first?.phase == .waiting)
        let call = try #require(client.calls(.roomsPost).first)
        let sendID = try #require(call.params["sendId"] as? String)
        let source = try SharedRoomsSamples.desktop("rooms-read-shared-offline")
        client.replies[.roomsReadForUser] = Data(String(decoding: source, as: UTF8.self)
            .replacingOccurrences(of: "desk-offline", with: sendID)
            .replacingOccurrences(of: "From desktop while offline", with: "Sent from this phone").utf8)
        await model.refreshOpenRoom()
        #expect(model.composerText.isEmpty)
        #expect(model.pendingPosts.first?.write.sendId == sendID)
        #expect(model.pendingPosts.first?.local == false)
        #expect(client.calls(.roomsPost).count == 1)
    }

    @Test func reasonCodesUseOnlyTheApprovedAppWording() {
        let examples: [(String?, SharedRoomWording.Action, String)] = [
            ("terminal", .other, "The room has closed."),
            ("unknown_member", .other, "You're no longer in this room."),
            ("forbidden", .other, "You don't have permission to do that here."),
            ("invalid_state", .other, "The room can't take that right now."),
            ("invalid_request", .post(reply: true), "The post it replies to is gone."),
            ("invalid_request", .post(reply: false), "Studio didn't accept it."),
            ("rate_limited", .post(reply: false), "You posted too fast. Wait a moment, then send it again."),
            ("stale_lease", .other, "The floor moved to someone else first."),
            ("validation", .leave(meeting: true), "That would leave the meeting unable to continue."),
            ("validation", .leave(meeting: false), "Studio didn't accept it."),
            ("driver_cap_exceeded", .other, "Try again shortly."),
            ("wrong_kind", .other, "That doesn't match this kind of room."),
            ("payload_too_large", .other, "The message is too long."),
            ("not_found", .other, "The room no longer exists."),
            ("room_repaired", .other, "Dropped when the room was repaired. Send it again if you still want it."),
            ("already_exists", .other, "It already exists with different settings."),
            ("private-producer-error", .other, "Studio didn't accept it."),
            (nil, .other, "Studio didn't accept it."),
        ]
        for (code, action, sentence) in examples {
            #expect(SharedRoomWording.reason(code, for: action, computer: "Studio") == sentence)
        }
    }

    @Test func twoInvitesCanBeSendingAndReadRefusalsCanBeDismissed() async throws {
        let client = SharedRoomsClient()
        client.replies[.roomsReadForUser] = try SharedRoomsSamples.lifecycle("read")
        let model = RoomsViewModel(clients: [client], computerNames: ["Tower"])
        await model.openRoom("<empty-room-id>")
        let invited = try SharedRoomsSamples.lifecycle("invite")
        client.replies[.roomsInvite] = invited
        #expect(await model.invite(Self.candidate("Dawn")) == .onItsWay)
        client.replies[.roomsInvite] = Data(String(decoding: invited, as: UTF8.self)
            .replacingOccurrences(of: ":1:l:1:4", with: ":1:l:1:5").utf8)
        #expect(await model.invite(Self.candidate("Dusk")) == .onItsWay)
        #expect(model.invitingNames == ["Dawn", "Dusk"])
        #expect(client.calls(.roomsInvite).count == 2)
        client.replies[.roomsReadForUser] = Data(String(decoding: try SharedRoomsSamples.lifecycle("read"), as: UTF8.self)
            .replacingOccurrences(of: "Scout", with: "Dawn").replacingOccurrences(of: "<scout-agent-id>", with: "Dawn").utf8)
        await model.refreshOpenRoom()
        #expect(model.invitingNames == ["Dusk"])
        #expect(model.memberNews == "Dawn was added.")
        client.replies[.roomsReadForUser] = try SharedRoomsSamples.lifecycle("read-lifecycle-rejected")
        await model.refreshOpenRoom()
        #expect(model.pendingLifecycleRefusals.map(\.status) == ["Scout couldn't be added.", "Couldn't leave the room."])
        #expect(model.pendingLifecycleRefusals.map(\.reasonLine) == Array(repeating: "The room has closed.", count: 2))
        client.replies[.roomsDismissRejected] = try SharedRoomsSamples.lifecycle("rooms-dismiss-rejected-post")
        let rows = model.pendingLifecycleRefusals
        for row in rows { await model.dismissLifecycleRefusal(row) }
        #expect(model.pendingLifecycleRefusals.isEmpty)
        #expect(client.calls(.roomsDismissRejected).count == 2)
    }

    @Test func damagedRoomDisablesPostingAndAllRepairOutcomesUseApprovedCopy() async throws {
        let client = SharedRoomsClient()
        client.replies[.roomsListForUser] = try SharedRoomsSamples.repair("gapped-list")
        let list = try await client.roomsListResult()
        #expect(list.rooms.first?.hubFault == .gapped)
        for (file, fault): (String, RoomHubFault) in [("collided-read", .collided), ("gapped-read", .gapped)] {
            client.replies[.roomsReadForUser] = try SharedRoomsSamples.repair(file)
            let read = try await client.roomsRead(roomId: "room", sinceSeq: 0)
            #expect(read.snapshot?.room.hubFault == fault)
            #expect(read.canPost == false)
        }
        let model = RoomsViewModel(clients: [client], computerNames: ["Tower"])
        await model.openRoom("room")
        #expect(!model.postAvailability.isPermitted)
        #expect(model.repairConfirmation == "Tower chooses how. It can keep the room on Tower only, for good, or copy the room again.")
        for (file, sentence) in [("kept-local", "Repaired. This room now lives only on Tower."),
                                 ("rebuilding-copy", "Repairing. Tower is copying the room again.")] {
            client.replies[.roomsRepair] = try SharedRoomsSamples.repair(file)
            await model.repairRoom()
            #expect(model.repairNotice == sentence)
        }
        for (file, sentence) in [("healthy-refusal", "This room doesn't need a repair."),
                                 ("in-progress", "A repair is already running.")] {
            model.closeRoom("room")
            await model.openRoom("room")
            client.failures[.roomsRepair] = [try SharedRoomsSamples.error("room-repair-v1/\(file)")]
            await model.repairRoom()
            #expect(model.repairNotice == sentence)
        }
        #expect(client.untrackedWrites.isEmpty)
    }

    @Test func unknownWriteStateKeepsTheListAndReadAndDrawsAsSending() async throws {
        let client = SharedRoomsClient()
        client.replies[.roomsListForUser] = Self.replacing("rejected", with: "new_state", in:
            try SharedRoomsSamples.lifecycle("list-create-rejected"))
        client.replies[.roomsReadForUser] = Self.replacing("rejected", with: "new_state", in:
            try SharedRoomsSamples.desktop("rooms-read-rejected-post"))
        let model = RoomsViewModel(client: client)
        await model.refreshRooms()
        let create = try #require(model.pendingCreations.first)
        #expect(!model.rooms.isEmpty)
        #expect(create.create.state.rawValue == "new_state")
        #expect(create.reasonLine == nil)
        await model.openRoom("rm_shared_release")
        let post = try #require(model.pendingPosts.first)
        #expect(model.snapshot != nil)
        #expect(post.write.state.rawValue == "new_state")
        #expect(post.statusLine == "Sending…")
        #expect(post.reasonLine == nil)
    }

    @Test func unknownHubFaultKeepsTheListAndReadAndStillStopsPosting() async throws {
        let client = SharedRoomsClient()
        client.replies[.roomsListForUser] = Self.replacing("gapped", with: "future_fault", in:
            try SharedRoomsSamples.repair("gapped-list"))
        client.replies[.roomsReadForUser] = Self.replacing("gapped", with: "future_fault", in:
            try SharedRoomsSamples.repair("gapped-read"))
        let model = RoomsViewModel(client: client)
        await model.refreshRooms()
        #expect(model.rooms.contains { $0.hubFault?.rawValue == "future_fault" })
        await model.openRoom("rm_gapped_copy")
        #expect(model.hubFault?.rawValue == "future_fault")
        #expect(model.offersRepair)
        #expect(!model.postAvailability.isPermitted)
    }

    @Test func unknownRepairOutcomeShowsNoLineAndRefreshesTheRoom() async throws {
        let client = SharedRoomsClient()
        client.replies[.roomsReadForUser] = try SharedRoomsSamples.repair("gapped-read")
        client.replies[.roomsRepair] = Self.replacing("kept_local", with: "future_repair", in:
            try SharedRoomsSamples.repair("kept-local"))
        let model = RoomsViewModel(client: client)
        await model.openRoom("rm_gapped_copy")
        #expect(model.offersRepair)
        client.replies[.roomsReadForUser] = try SharedRoomsSamples.lifecycle("read")
        let before = client.calls(.roomsReadForUser).count
        await model.repairRoom()
        #expect(client.calls(.roomsReadForUser).count > before)
        #expect(model.hubFault == nil)
        #expect(model.repairNotice == nil)
    }

    @Test(arguments: ["rebuilding-copy", "in-progress"])
    func confirmedRebuildKeepsRepairHiddenUntilTheRoomIsHealthyOrReopened(_ sample: String) async throws {
        let client = SharedRoomsClient()
        let damaged = try SharedRoomsSamples.repair("gapped-read")
        let roomId = "rm_gapped_copy"
        client.replies[.roomsReadForUser] = damaged
        let model = RoomsViewModel(client: client)
        await model.openRoom(roomId)
        #expect(model.offersRepair)
        func scriptOutcome() throws {
            if sample == "in-progress" {
                client.failures[.roomsRepair] = [try SharedRoomsSamples.error("room-repair-v1/\(sample)")]
            } else {
                client.replies[.roomsRepair] = try SharedRoomsSamples.repair(sample)
            }
        }
        try scriptOutcome()
        await model.repairRoom()
        await model.refreshOpenRoom()
        #expect(model.hubFault == .gapped)
        #expect(!model.offersRepair)
        #expect(model.repairNotice != nil)
        await model.repairRoom()
        #expect(client.calls(.roomsRepair).count == 1)

        model.closeRoom(roomId)
        await model.openRoom(roomId)
        #expect(model.offersRepair)
        try scriptOutcome()
        await model.repairRoom()
        #expect(!model.offersRepair)
        client.replies[.roomsReadForUser] = try SharedRoomsSamples.lifecycle("read")
        await model.refreshOpenRoom()
        #expect(model.hubFault == nil)
        #expect(model.repairNotice == nil)
        client.replies[.roomsReadForUser] = damaged
        await model.refreshOpenRoom()
        #expect(model.offersRepair)
    }

    @Test func aRejectedLeaveShowsTheFixedStatusAboveItsReason() async throws {
        let client = SharedRoomsClient()
        client.replies[.roomsReadForUser] = try SharedRoomsSamples.lifecycle("read-lifecycle-rejected")
        let model = RoomsViewModel(client: client)
        await model.openRoom("<forged-room-id>")
        let refusal = try #require(model.pendingLifecycleRefusals.first { $0.write.kind == "leave" })
        #expect(refusal.status == "Couldn't leave the room.")
        #expect(refusal.reasonLine == "The room has closed.")
    }

    @Test func aRejectedInviteWithoutADisplayNameStillShowsARefusal() async throws {
        let client = SharedRoomsClient()
        client.replies[.roomsReadForUser] = try SharedRoomsSamples.readWithNamelessInviteRefusal()
        let model = RoomsViewModel(client: client)
        await model.openRoom("<forged-room-id>")
        let refusal = try #require(model.pendingLifecycleRefusals.first { $0.write.kind == "invite" })
        #expect(refusal.status == "The Fonso couldn't be added.")
        #expect(refusal.reasonLine == "The room has closed.")
    }

    private static func replacing(_ token: String, with replacement: String, in sample: Data) -> Data {
        Data(String(decoding: sample, as: UTF8.self)
            .replacingOccurrences(of: "\"\(token)\"", with: "\"\(replacement)\"").utf8)
    }

    static func candidate(_ name: String) -> RoomsViewModel.InviteCandidate {
        .init(agentID: name, name: name, author: .init(name: name, creature: nil, tint: RoomStyle.tint(for: name), isSelf: false))
    }
}

enum SharedRoomsSamples {
    private static func load(_ path: String) throws -> [String: Any] {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/\(path).json")
        return try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }

    static func reply(_ path: String) throws -> Data {
        let sample = try load(path)
        let reply = try #require(sample["reply"])
        let value = (reply as? [String: Any])?["result"] ?? reply
        return try JSONSerialization.data(withJSONObject: value)
    }

    static func lifecycle(_ name: String) throws -> Data { try reply("rooms-operator-v1/lifecycle/\(name)") }
    static func desktop(_ name: String) throws -> Data { try reply("desktop-operator-v1/\(name)") }
    static func repair(_ name: String) throws -> Data { try reply("room-repair-v1/\(name)") }

    /// A recorded refusal as the phone reads it: the recorded body goes through
    /// the same reply decoder a computer's answer does, so a refusal carrying a
    /// `detail` object arrives with its code and detail as the app sees them.
    /// Most samples record the refusal under `error`, as the computer's reply
    /// envelope; a recorded desktop error frame records it as the whole `reply`,
    /// a top-level code and message, which the decoder reads as well.
    static func error(_ path: String) throws -> ManagementCallError {
        let sample = try load(path)
        let request = try #require(sample["request"] as? [String: Any])
        let method = try #require(request["method"] as? String)
        let recorded = try refusal(in: sample)
        let code = try #require(recorded["code"] as? String)
        let body: [String: Any] = sample["error"] == nil ? recorded : ["error": recorded]
        do {
            _ = try FedManagementClient.decodeReply(body: JSONSerialization.data(withJSONObject: body), method: method)
        } catch let refusal as ManagementCallError {
            try #require(refusal.code == code, "\(path) was read with another code: \(String(describing: refusal.code))")
            return refusal
        }
        throw ManagementCallError(message: "\(path) was read as a reply, not a refusal")
    }

    /// The computer's own sentence in a recorded refusal, before the phone's
    /// reader prefixes it with the method and code.
    static func recordedMessage(_ path: String) throws -> String {
        try #require(try refusal(in: load(path))["message"] as? String)
    }

    private static func refusal(in sample: [String: Any]) throws -> [String: Any] {
        let recorded = try #require((sample["error"] ?? sample["reply"]) as? [String: Any])
        _ = try #require(recorded["message"] as? String)
        return recorded
    }

    static func params(_ path: String) throws -> [String: Any] {
        let sample = try load(path)
        let request = try #require(sample["request"] as? [String: Any])
        return try #require(request["params"] as? [String: Any])
    }

    static func notice(_ path: String) throws -> Data {
        let sample = try load(path)
        return try JSONSerialization.data(withJSONObject: try #require(sample["notice"]))
    }

    /// The ordinary room read with one rejected Leave in its pending writes, as
    /// another of the person's devices would leave it.
    static func readWithRejectedLeave(reason: String, sendId: String) throws -> Data {
        var body = try #require(try JSONSerialization.jsonObject(with: try lifecycle("read")) as? [String: Any])
        body["pending"] = [[
            "createdAt": 1_800_000_004_000, "eventId": "ev:leave-from-another-device", "kind": "leave",
            "reason": reason, "sendId": sendId, "state": "rejected",
        ]]
        return try JSONSerialization.data(withJSONObject: body)
    }

    static func readWithNamelessInviteRefusal() throws -> Data {
        let sample = try lifecycle("read-lifecycle-rejected")
        var body = try #require(try JSONSerialization.jsonObject(with: sample) as? [String: Any])
        var rows = try #require(body["pending"] as? [[String: Any]])
        let invite = try #require(rows.firstIndex { $0["kind"] as? String == "invite" })
        rows[invite]["invitee"] = ["agentId": "unnamed-agent"]
        body["pending"] = rows
        return try JSONSerialization.data(withJSONObject: body)
    }
}

@MainActor
final class SharedRoomsClient: ManagementClient {
    struct Request {
        let operation: FedOperation
        let params: [String: any Sendable]
        let tracked: Bool
    }

    var replies: [FedOperation: Data] = [:]
    var failures: [FedOperation: [ManagementCallError]] = [:]
    private var requests: [Request] = []

    var untrackedWrites: [Request] {
        requests.filter { !$0.tracked && $0.operation != .roomsListForUser && $0.operation != .roomsReadForUser }
    }

    func calls(_ operation: FedOperation) -> [Request] { requests.filter { $0.operation == operation } }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        try serve(method, params: params, tracked: false)
    }

    func callTracked(method: String, params: [String: any Sendable]) async throws -> ManagementTrackedReply {
        do {
            return ManagementTrackedReply(body: try serve(method, params: params, tracked: true), effect: nil)
        } catch {
            throw ManagementTrackedCallError(effect: nil, underlying: error)
        }
    }

    private func serve(_ method: String, params: [String: any Sendable], tracked: Bool) throws -> Data {
        let operation = try #require(FedOperation(rawValue: method))
        requests.append(Request(operation: operation, params: params, tracked: tracked))
        if failures[operation]?.isEmpty == false, let failure = failures[operation]?.removeFirst() { throw failure }
        if let reply = replies[operation] { return reply }
        if operation == .roomsMarkRead {
            return try JSONSerialization.data(withJSONObject: ["roomId": params["roomId"] as? String ?? "room"])
        }
        if operation == .roomsAck { return Data("{}".utf8) }
        throw ManagementCallError(message: "No fixture for \(method)")
    }
}
