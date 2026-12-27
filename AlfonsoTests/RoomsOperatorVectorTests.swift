import CryptoKit
import Foundation
import SubcFed
import Testing
import UIKit
@testable import Alfonso

/// Replies that the computer's room service (prefrontal) actually served,
/// copied from `rooms-operator-vectors-v1.18`, pinned in `project.yml`. The digests
/// below check the copy byte for byte. The `invite/` samples cover local and remote
/// invites, refusals, and the reads and watch notices when a remote agent takes its seat.
/// The `remove/` samples are `rooms.remove` exchanges: an agent removed, the same request
/// repeated under its `sendId`, an absent agent, a caller outside the meeting,
/// and members the caller can't remove. Each `rooms.read_for_user` reply says
/// whether the reader may post (`canPost`, which also decides the Agree signal) and
/// whether they may mark its posts read (`canAck`). The top-level read samples cover an
/// active channel (both true), an adjourned channel (marking read only), and a
/// meeting the reader isn't a member of (neither). Testing against the served
/// bytes catches a mismatch between what the phone expects and what the
/// computer sends.
@MainActor
struct RoomsOperatorVectorTests {
    private static let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/rooms-operator-v1")

    private static let digests = [
        "README.md": "264eba0b4ee549ac036909b565d2de4c09e3e566ced7da3b355634036005f7b8",
        "SHA256SUMS": "0036ec195ce67cfa0350fd4e55737c378aacd16287269b564124e4afe15e9b7f",
        "adjourned-channel-read.json": "daab15cc68c769a6997b602ca5fc6a1aa9b258844f7d06a7b5e81b30f2d29b20",
        "channel-read.json": "f5164432d68ddb09267e5f4f1487189296525a2ee947d1d287686f4e6b6e3034",
        "meeting-read.json": "43f387adfcb6ee4231295d162507e314b8cddefafb200d81cf1ba184f8a76fbf",
        "post-stored-name.json": "f27a3e744e6e19554fae562456d5cf7bf85592d9dbbf6de4ffe66b7af522a9f7",
        "post-urgent.json": "915d9e46f013cc8fae7db868061a0213642790b34c8205009343991f31f4fafa",
        "invite/SHA256SUMS": "55771fc01141bde97c0ec86823b7621c28b88ff175911547523b56d9802d2e52",
        "invite/already-member.json": "395095e10f64e7e4a1e2e5b23caea72196ef0c8acc0f35915e2070aac3d6f26e",
        "invite/not-a-member.json": "6df329ecc0e18631a4b6b32c2840446d5b754c36cea92756efa70b260ce47e77",
        "invite/remote-agent-id.json": "494b7c87b21428fc83fbcb637f411f0d103fcbcf59a6c4f38c9693cf27a17647",
        "invite/remote-agent-name.json": "a1dd960f720d396712a70c15ababe522e35973dfc93b285634982666c8975581",
        "invite/remote-member-pending.json": "400771d4802ef18e2aa7b19b692c031232ebe0a0bba20776079b783d876d5a5f",
        "invite/remote-member-seated-since.json": "a1765df59f9ffaa80c9a7b2d3984f6b9f4ca29c9e4df814c454d0a88341ec63c",
        "invite/remote-member-seated.json": "0192ac6eccabc0e81aa93e88aae3e0995ba70ca2e694bbb89f74e47cc0da38a1",
        "invite/remote-seat-list-watch.json": "c0ab363328a53984437258fea81cf026708be7ac54186d559b409af83e961866",
        "invite/remote-seat-posts-watch.json": "540a4908de5580409f269a3e41594e1d0a396c558897d259ce16bfdcd118fec7",
        "invite/success.json": "9f9a0788d140db72cf5394f731ec9147de566e1fdbd7362adc375b0ea4bd0f81",
        "invite/unknown-agent.json": "b2a2e026a4f9c7f2238417fc29345dc37c0a5fb87eeb9085df7723887e00732e",
        "remove/SHA256SUMS": "55b169b29fde809f5390455f602f39eff4e6597b34a10635ab862dd27b7ec3d8",
        "remove/caller-not-a-member.json": "4d8ae6bddff3dd72cb8b20cace5dd31ca77947e485574e701799c88b9c22daab",
        "remove/chair.json": "1bff5001ee9d76aa5f5f809362a33dfd10433368e1c394d0e582016af67fe9b2",
        "remove/not-a-member.json": "c43a888f74aca75bbb4f562563ca54292f08589b05b496bed9615a98e6433f5d",
        "remove/person.json": "aaa37763733e6078d5eae385d24a16409704434879f43b56c54d145ff40ffabb",
        "remove/repeat-send-id.json": "73461385412ed03170a230b9cf3f38c70164c2a695cc410483026fefc2adf142",
        "remove/self.json": "1744b4ec1ba225b5ec2be1b1a0d57772644d24592c0eff057bf62ad66b4b69bd",
        "remove/success.json": "73461385412ed03170a230b9cf3f38c70164c2a695cc410483026fefc2adf142",
    ]

    private static func reply(_ name: String) throws -> Data {
        try Data(contentsOf: directory.appendingPathComponent(name))
    }

    @Test func theRepliesMatchThePinnedDigests() throws {
        for (name, pinned) in Self.digests {
            let digest = SHA256.hash(data: try Self.reply(name))
                .map { String(format: "%02x", $0) }.joined()
            #expect(digest == pinned, "\(name) changed")
        }
    }

    // MARK: Adding a member

    private static func inviteReply(_ name: String) throws -> Data {
        try SharedRoomsSamples.reply("rooms-operator-v1/invite/\(name)")
    }

    /// An invite sample's refusal, as the phone's client throws it.
    private static func inviteRefusal(_ name: String) throws -> ManagementCallError {
        let sample = try #require(
            try JSONSerialization.jsonObject(with: reply("invite/\(name).json")) as? [String: Any])
        let error = try #require(sample["error"] as? [String: Any])
        return ManagementCallError(
            message: try #require(error["message"] as? String), isPermanent: true,
            code: error["code"] as? String)
    }

    @Test func theInviteSampleReturnsACommittedReceipt() async throws {
        let client = RecordedRoomClient(reads: [])
        client.invites = [.success(try Self.inviteReply("success"))]
        let result = try await client.roomsInvite(roomId: "rm_operator_invite_vector", agentName: "Scout")
        #expect(result.receipt == RoomWriteReceipt(roomId: "rm_operator_invite_vector",
            eventId: "local-ev:25:rm_operator_invite_vector:1:4", state: .committed))
    }

    @Test(arguments: ["remote-agent-name", "remote-agent-id"])
    func aRemoteInviteReturnsASendingReceipt(_ name: String) async throws {
        let client = SharedRoomsClient()
        client.replies[.roomsInvite] = try Self.inviteReply(name)
        let roomID = "<shared-room-id>"
        let result: RoomsMutationResult
        if name == "remote-agent-name" {
            result = try await client.roomsInvite(roomId: roomID, agentName: "Scout")
        } else {
            // The recorded invite omits the optional sendId; the phone supplies one when inviting by agent ID.
            result = try await client.roomsInvite(roomId: roomID, agentID: "<scout-agent-id>", sendId: "remote-invite")
        }
        let calls = client.calls(.roomsInvite)
        try #require(calls.count == 1)
        #expect(calls[0].tracked)
        let params = try SharedRoomsSamples.params("rooms-operator-v1/invite/\(name)")
        #expect(calls[0].params["roomId"] as? String == params["roomId"] as? String)
        #expect(calls[0].params["invitee"] as? [String: String] == params["invitee"] as? [String: String])
        #expect(calls[0].params["sendId"] as? String == (name == "remote-agent-id" ? "remote-invite" : nil))
        #expect(Set(calls[0].params.keys) == (name == "remote-agent-id" ? ["roomId", "invitee", "sendId"] : ["roomId", "invitee"]))
        #expect(result.receipt == RoomWriteReceipt(roomId: roomID, eventId: "<invite-event-id>", state: .sending))
    }

    @Test(arguments: [false, true])
    func aRemoteSeatUpdatesTheMemberWithoutChangingTheTimeline(fromPostsWatch: Bool) async throws {
        let roomID = "<shared-room-id>"
        let agentID = "<scout-agent-id>"
        let client = RecordedRoomClient(reads: [try Self.inviteReply("remote-member-pending")])
        let model = RoomsViewModel(client: client, creatures: AgentCreatureDirectory())
        await model.openRoom(roomID)
        let pending = try #require(model.snapshot?.members?.first { $0.agentId == agentID })
        #expect(pending.identity == MemberIdentity(harness: "ck-room-seat", sessionId: agentID))
        #expect(pending.displayName == "Scout")
        #expect(pending.rsvp == "accepted")
        #expect(model.snapshot?.enteredMembers?.contains(pending.identity) == true)
        try Self.expectRemoteInviteHistory(model, roomID: roomID, agentID: agentID)

        let seated = MemberIdentity(harness: "opencode", sessionId: "ses_remote_holder")
        if fromPostsWatch {
            let watch = ScriptedWatch()
            client.watches[.roomsPostsWatch] = watch
            let follow = Task { await model.followRoom(roomID, interval: .seconds(60)) }
            defer { follow.cancel() }
            try #require(await WatchTestSupport.eventually { client.openedWatches == [.roomsPostsWatch] })
            client.reads = [try Self.inviteReply("remote-member-seated-since")]
            // Only the notice body is replayed. The watch was captured on a different room.
            watch.send(.notice(try SharedRoomsSamples.notice("rooms-operator-v1/invite/remote-seat-posts-watch")))
            try #require(await WatchTestSupport.eventually {
                model.snapshot?.members?.first { $0.agentId == agentID }?.identity == seated
            })
            #expect(client.readCursors == [0, 3])
        } else {
            model.closeRoom(roomID)
            client.reads = [try Self.inviteReply("remote-member-seated")]
            await model.openRoom(roomID)
            #expect(client.readCursors == [0, 0])
        }
        let current = try #require(model.snapshot?.members?.first { $0.agentId == agentID })
        #expect(current.identity == seated)
        #expect(current.displayName == "Scout")
        #expect(current.rsvp == "accepted")
        #expect(model.snapshot?.enteredMembers?.contains(seated) == true)
        #expect(model.snapshot?.enteredMembers?.contains(pending.identity) == false)
        try Self.expectRemoteInviteHistory(model, roomID: roomID, agentID: agentID)
    }

    private static func expectRemoteInviteHistory(_ model: RoomsViewModel, roomID: String, agentID: String) throws {
        #expect(model.snapshot?.headSeq == 3)
        #expect(model.events.map(\.eventId) == ["<room-event-1>", "<room-event-2>", "<room-event-3>"])
        let invite = try #require(model.events.first { $0.seq == 2 })
        #expect(invite.kind == "invite")
        #expect(invite.targetLabel == "Scout")
        #expect(invite.body?.target == RoomTargetIdentity(harness: "ck-room-seat", sessionId: agentID, agentId: agentID))
        let enter = try #require(model.events.first { $0.seq == 3 })
        #expect(enter.kind == "enter")
        #expect(enter.author?.agentId == agentID)
        #expect(enter.author?.harness == "ck-room-seat")
        #expect(enter.author?.sessionId == agentID)
        #expect(enter.authorLabel == "Scout")
        let source = RoomRowSource(model: model, roomID: roomID, opensAsks: false)
        let rows = source.rows(window: RoomRenderWindow().resolved(for: model.events), unfolded: [])
            .filter { $0.id == .system(2) || $0.id == .system(3) }
        #expect(rows.map(\.content) == [.quiet(text: "You invited Scout", symbol: nil), .quiet(text: "Scout joined", symbol: nil)])
    }

    @Test func aRemoteSeatListChangeWithoutChangedRowsStillReadsTheList() async throws {
        let client = RecordedRoomClient(reads: [])
        let watch = ScriptedWatch()
        client.watches[.roomsWatchForUser] = watch
        let model = RoomsViewModel(clients: [client], listNoticeReadGap: .zero)
        await model.refreshRooms()
        #expect(client.listReads == 1)
        let watches = Task { await model.runWatches() }
        defer { watches.cancel() }
        try #require(await WatchTestSupport.eventually { client.openedWatches == [.roomsWatchForUser] })
        watch.send(.notice(try SharedRoomsSamples.notice("rooms-operator-v1/invite/remote-seat-list-watch")))
        #expect(await WatchTestSupport.eventually { client.listReads == 2 })
    }

    @Test func inviteRefusalsReadPlainly() async throws {
        let client = RecordedRoomClient(reads: [try Self.reply("channel-read.json")])
        client.invites = [
            .failure(try Self.inviteRefusal("already-member")),
            .failure(try Self.inviteRefusal("unknown-agent")),
            .failure(try Self.inviteRefusal("not-a-member")),
            .failure(ManagementCallError(message: "Not a member", isPermanent: true, code: "unknown_member")),
        ]
        let model = RoomsViewModel(client: client)
        await model.openRoom("rm_operator_vector_channel")
        #expect(await model.invite(SharedRoomsTests.candidate("Scout")) == .added("Scout is already a member."))
        #expect(model.pendingRoomActions.isEmpty)
        #expect(await model.invite(SharedRoomsTests.candidate("Missing"))
                == .failed("Missing isn't a registered Fonso on this room's computer."))
        #expect(model.pendingRoomActions.isEmpty)
        #expect(await model.invite(SharedRoomsTests.candidate("ALF")) == .failed("ALF can't be added to this room."))
        #expect(await model.invite(SharedRoomsTests.candidate("ALF")) == .failed("ALF couldn't be added."))
        #expect(model.pendingRoomActions.isEmpty)
    }

    @Test func anUnavailableRemoteInviteNamesTheAgent() async throws {
        try await expectRemoteInviteRefusal("remote_invite_unavailable", "Scout can't be invited right now.")
    }

    @Test func aRemoteInviteRequiringASharedRoomExplainsWhy() async throws {
        try await expectRemoteInviteRefusal("remote_invite_requires_shared_room",
            "You can only invite Fonsos from other computers to a shared room.")
    }

    private func expectRemoteInviteRefusal(_ code: String, _ sentence: String) async throws {
        let body = try JSONSerialization.data(withJSONObject: [
            "error": ["code": code, "message": "Do not display this diagnostic."],
        ])
        let error = try #require(throws: ManagementCallError.self) {
            _ = try FedManagementClient.decodeReply(body: body, method: FedOperation.roomsInvite.rawValue)
        }
        let client = RecordedRoomClient(reads: [try Self.reply("channel-read.json")])
        client.invites = [.failure(error)]
        let model = RoomsViewModel(client: client)
        await model.openRoom("rm_operator_vector_channel")
        #expect(await model.invite(SharedRoomsTests.candidate("Scout")) == .failed(sentence))
        #expect(model.pendingRoomActions.isEmpty)
    }

    /// Adding a member names the room and the agent's registry id.
    @Test func anInviteIsTrackedUntilTheRoomReadShowsTheSeatedMember() async throws {
        let client = RecordedRoomClient(reads: [try Self.reply("channel-read.json")])
        client.invites = [.success(try Self.inviteReply("success"))]
        let model = RoomsViewModel(client: client, creatures: Self.directory(scoutSession: "ses_vector_scout"))
        await model.openRoom("rm_operator_vector_channel")
        #expect(model.canInvite)
        #expect(model.takesMembers)
        let scout = try #require(model.inviteCandidates.first { $0.name == "Scout" })

        let outcome = await model.invite(scout)
        #expect(outcome == .added("Scout was added."))
        #expect(client.inviteRequests.count == 1)
        #expect(client.inviteRequests.first?.roomId == "rm_operator_vector_channel")
        #expect(client.inviteRequests.first?.invitee == ["agent_id": "agent_scout"])
        #expect(model.invitingNames == ["Scout"])
        #expect(!model.memberRows.contains { $0.author.name == "Scout" })
        client.reads = [try Self.channelRead(seatingScout: true)]
        await model.refreshOpenRoom()
        #expect(model.memberRows.contains { $0.author.name == "Scout" })
        #expect(model.invitingNames.isEmpty)
        #expect(!model.inviteCandidates.contains { $0.name == "Scout" }, "a seated agent was still offered")
    }

    /// A refused invite leaves the members as they were and says why.
    @Test func aRefusedInviteChangesNothingAndSaysWhy() async throws {
        let client = RecordedRoomClient(reads: [try Self.reply("channel-read.json")])
        client.invites = [.failure(try Self.inviteRefusal("not-a-member"))]
        let model = RoomsViewModel(client: client, creatures: Self.directory(scoutSession: "ses_vector_scout"))
        await model.openRoom("rm_operator_vector_channel")
        let before = model.memberRows.map(\.id)
        let scout = try #require(model.inviteCandidates.first { $0.name == "Scout" })
        #expect(await model.invite(scout) == .failed("Scout can't be added to this room."))
        #expect(model.memberRows.map(\.id) == before)
    }

    /// An adjourned room takes no new members, so its members list offers
    /// no Add even where the computer serves the invite.
    @Test func anAdjournedRoomTakesNoMembers() async throws {
        let client = RecordedRoomClient(reads: [try Self.reply("adjourned-channel-read.json")])
        let model = RoomsViewModel(client: client, creatures: Self.directory(scoutSession: "ses_vector_scout"))
        await model.openRoom("rm_operator_vector_adjourned")
        #expect(model.canInvite)
        #expect(!model.takesMembers)
    }

    /// A computer that doesn't serve the invite to this phone gets no Add.
    @Test func aComputerWithoutInviteOffersNoAdd() async throws {
        let client = RecordedRoomClient(reads: [try Self.reply("channel-read.json")])
        client.unavailable = [FedOperation.roomsInvite.rawValue]
        let model = RoomsViewModel(client: client, creatures: Self.directory(scoutSession: "ses_vector_scout"))
        await model.openRoom("rm_operator_vector_channel")
        #expect(!model.canInvite)
    }

    /// The room offers the fleet's agents that aren't members, once each:
    /// not an agent whose session is a member, nor one a member's room name
    /// matches.
    @Test func inviteCandidatesLeaveOutMembers() async throws {
        let client = RecordedRoomClient(reads: [try Self.reply("channel-read.json")])
        let creatures = AgentCreatureDirectory()
        creatures.update([
            .init(agentID: "agent_alf", name: "ALF", harness: "opencode", session: "ses_alf", creature: nil),
            .init(agentID: "agent_alf", name: "ALF", harness: "broca", session: "ses_alf_2", creature: nil),
            .init(agentID: "agent_host", name: "Room Host", harness: "opencode", session: "ses_room_host",
                  creature: nil),
            .init(agentID: "agent_host_named", name: "host", harness: "pi", session: "ses_other", creature: nil),
        ])
        let model = RoomsViewModel(client: client, creatures: creatures)
        await model.openRoom("rm_operator_vector_channel")
        #expect(model.inviteCandidates.map(\.name) == ["ALF"])

        creatures.update([.init(agentID: "agent_host", name: "Room Host", harness: "opencode", session: "ses_room_host",
                                creature: nil)])
        #expect(model.inviteCandidates.isEmpty && model.nobodyToInvite == "Everybody is in this room already.")
        creatures.update([])
        #expect(model.nobodyToInvite == "No Fonsos to invite.")
    }

    // MARK: Removing a member

    private static func removeReply(_ name: String) throws -> Data {
        try SharedRoomsSamples.reply("rooms-operator-v1/remove/\(name)")
    }

    /// A remove sample's request parameters, as the phone recorded sending them.
    private static func removeRequest(_ name: String) throws -> [String: Any] {
        let sample = try #require(
            try JSONSerialization.jsonObject(with: reply("remove/\(name).json")) as? [String: Any])
        let request = try #require(sample["request"] as? [String: Any])
        #expect(request["method"] as? String == FedOperation.roomsRemove.rawValue)
        return try #require(request["params"] as? [String: Any])
    }

    /// A remove sample's refusal, as the phone's client throws it.
    private static func removeRefusal(_ name: String) throws -> ManagementCallError {
        let sample = try #require(
            try JSONSerialization.jsonObject(with: reply("remove/\(name).json")) as? [String: Any])
        let error = try #require(sample["error"] as? [String: Any])
        return ManagementCallError(
            message: try #require(error["message"] as? String), isPermanent: true,
            code: error["code"] as? String)
    }

    /// Builds an observer read with the people seated after a membership change.
    private static func channelRead(seatingScout: Bool) throws -> Data {
        var read = try #require(JSONSerialization.jsonObject(with: reply("channel-read.json")) as? [String: Any])
        var snapshot = try #require(read["snapshot"] as? [String: Any])
        var members = try #require(snapshot["members"] as? [[String: Any]])
        members.append(["identity": ["harness": "ck-operator", "sessionId": "operator"], "role": "human"])
        if seatingScout {
            members.append(["identity": ["harness": "opencode", "sessionId": "ses_vector_scout"],
                            "role": "agent", "displayName": "Scout", "rsvp": "accepted"])
        }
        snapshot["members"] = members
        read["snapshot"] = snapshot
        return try JSONSerialization.data(withJSONObject: read)
    }

    private static func channelWithScout(
        _ client: RecordedRoomClient, creatures: AgentCreatureDirectory? = nil
    ) async throws -> RoomsViewModel {
        client.reads = [try channelRead(seatingScout: true)]
        let model = RoomsViewModel(
            client: client, creatures: creatures ?? directory(scoutSession: "ses_vector_scout"))
        await model.openRoom("rm_operator_vector_channel")
        return model
    }

    @Test func removalAndItsRetryReturnTheSameCommittedReceipt() async throws {
        let client = RecordedRoomClient(reads: [])
        client.removals = [.success(try Self.removeReply("success")), .success(try Self.removeReply("repeat-send-id"))]
        let expected = RoomWriteReceipt(roomId: "rm_operator_remove_vector",
            eventId: "local-ev:25:rm_operator_remove_vector:1:6", state: .committed)
        for _ in 0..<2 {
            let result = try await client.roomsRemove(roomId: expected.roomId, agentName: "Scout", sendId: "remove-scout")
            #expect(result.receipt == expected)
        }
    }

    /// A removal names the room, the agent by its registry id, and a
    /// `sendId`, exactly the fields the recorded request has, and the members
    /// list updates on the read that the receipt starts.
    @Test func aRemovalNamesTheRoomAndTheAgentAndUpdatesTheMembersOnRead() async throws {
        let client = RecordedRoomClient(reads: [try Self.reply("channel-read.json")])
        let model = try await Self.channelWithScout(client)
        #expect(model.canRemove)
        let scout = try #require(model.memberRows.first { $0.author.name == "Scout" })
        #expect(scout.removableName == "Scout")

        client.reads = [try Self.channelRead(seatingScout: false)]
        client.removals = [.success(try Self.removeReply("success"))]
        #expect(await model.remove(scout) == .removed("Scout was removed."))
        let sent = try #require(client.removeRequests.first)
        let recorded = try Self.removeRequest("success")
        #expect(Set(sent.keys) == Set(recorded.keys))
        #expect(sent["roomId"] as? String == "rm_operator_vector_channel")
        #expect(sent["member"] as? [String: String] == ["agent_id": "agent_scout"])
        #expect((sent["sendId"] as? String)?.isEmpty == false)
        #expect(await WatchTestSupport.eventually { !model.memberRows.contains { $0.author.name == "Scout" } })
        await WatchTestSupport.settle()
        #expect(client.readCursors == [0, 1])
    }

    /// Without the computer's answer the request may have arrived, so the
    /// next tap repeats it under the same `sendId` and receives the original receipt.
    @Test func aLostReplyIsRepeatedUnderTheSameSendId() async throws {
        let client = RecordedRoomClient(reads: [try Self.reply("channel-read.json")])
        let model = try await Self.channelWithScout(client)
        let scout = try #require(model.memberRows.first { $0.author.name == "Scout" })
        client.removals = [.failure(FedFailure.disconnected), .success(try Self.removeReply("repeat-send-id"))]
        #expect(await model.remove(scout) != .removed("Scout was removed."))
        #expect(await model.remove(scout) == .removed("Scout was removed."))
        let ids = client.removeRequests.map { $0["sendId"] as? String }
        #expect(ids.count == 2 && ids[0] != nil && ids[0] == ids[1], "the repeat got a new sendId")
    }

    /// The outbox wakes on network recovery without changing the saved request id.
    @Test func aLostPostIsRepeatedUnderTheSameSendId() async throws {
        let client = RecordedRoomClient(reads: [try Self.reply("channel-read.json")])
        let model = try await Self.channelWithScout(client)
        client.sends = [.failure(FedFailure.indeterminateMutation)]
        model.composerText = "Ship it"
        await model.post()
        #expect(model.composerText.isEmpty)
        #expect(model.postOutbox.posts(in: "rm_operator_vector_channel").first?.phase == .waiting)
        model.postOutbox.networkPathChanged(satisfied: true)
        try #require(await WatchTestSupport.eventually { client.sendIds.count == 2 && model.pendingPosts.first?.local == false })
        #expect(client.sendIds.count == 2 && client.sendIds[0] != nil && client.sendIds[0] == client.sendIds[1],
                "the repeat got a new sendId")

        // The next post is a new request.
        model.composerText = "Next"
        await model.post()
        #expect(client.sendIds.count == 3 && client.sendIds[2] != client.sendIds[0])
    }

    @Test func aReceiptlessPostStaysUnconfirmedAndRetriesWithTheSameSendId() async throws {
        let client = RecordedRoomClient(reads: [try Self.reply("channel-read.json")])
        client.sends = [.success(Data(#"{"events":[]}"#.utf8))]
        let model = RoomsViewModel(client: client)
        await model.openRoom("rm_operator_vector_channel")
        model.composerText = "Ship it"
        await model.post()
        #expect(model.composerText.isEmpty)
        #expect(model.postOutbox.posts(in: "rm_operator_vector_channel").first?.phase == .waiting)
        model.postOutbox.retryAllNow()
        try #require(await WatchTestSupport.eventually { model.pendingPosts.first?.local == false })
        #expect(model.pendingPosts.first?.write.state == .committed)
        let first = try #require(client.sendIds.first ?? nil)
        #expect(client.sendIds == [first, first])
    }

    /// A draft changed after a lost answer is a different post, so it gets
    /// its own `sendId`; reusing the old one would be refused as a different
    /// request under the same id.
    @Test func aChangedDraftIsANewPost() async throws {
        let client = RecordedRoomClient(reads: [try Self.reply("channel-read.json")])
        let model = try await Self.channelWithScout(client)
        client.sends = [.failure(FedFailure.disconnected)]
        model.composerText = "Ship it"
        await model.post()
        model.composerText = "Ship it today"
        await model.post()
        #expect(client.sendIds.count == 1)
        model.postOutbox.retryAllNow()
        try #require(await WatchTestSupport.eventually { client.sendIds.count == 3 })
        #expect(client.sendIds[0] == client.sendIds[1] && client.sendIds[1] != client.sendIds[2])
    }

    /// Editing a definite refusal makes a new request, without retrying the old one.
    @Test func aRefusedPostIsANewRequestNextTime() async throws {
        let client = RecordedRoomClient(reads: [try Self.reply("channel-read.json")])
        let model = try await Self.channelWithScout(client)
        client.sends = [.failure(FedFailure.moduleError(code: "rate_limited", message: "slow down"))]
        model.composerText = "Ship it"
        await model.post()
        let post = try #require(model.pendingPosts.first)
        #expect(post.problem?.kind == .refused)
        await model.dismissPost(post, edit: true)
        #expect(model.composerText == "Ship it")
        await model.post()
        #expect(client.sendIds.count == 2 && client.sendIds[0] != client.sendIds[1],
                "a refused post's sendId was reused")
    }

    /// An unanswered signal keeps its `sendId`; agreeing on a different post does not reuse it.
    @Test func aLostSignalIsRepeatedUnderTheSameSendId() async throws {
        let client = RecordedRoomClient(reads: [try Self.reply("channel-read.json")])
        let model = try await Self.channelWithScout(client)
        client.sends = [.failure(FedFailure.indeterminateMutation)]
        await model.signal("ACK_AGREE", seq: 2)
        await model.signal("ACK_AGREE", seq: 3)
        await model.signal("ACK_AGREE", seq: 2)
        #expect(client.signalTargets == [2, 3, 2])
        let ids = client.sendIds
        try #require(ids.count == 3)
        #expect(ids[0] != nil && ids[0] == ids[2],
                "the repeated signal got a new sendId")
        #expect(ids[1] != nil && ids[1] != ids[0], "different posts shared a sendId")
    }

    @Test func aSendingSignalReceiptStartsOneFreshRead() async throws {
        let roomId = "rm_operator_vector_channel"
        let read = try Self.reply("channel-read.json")
        let client = RecordedRoomClient(reads: [read, read])
        let model = RoomsViewModel(client: client)
        await model.openRoom(roomId)
        let receipt = RoomWriteReceipt(roomId: roomId, eventId: "signal", state: .sending)
        client.sends = [.success(try JSONEncoder().encode(receipt))]

        await model.signal("ACK_AGREE")
        #expect(client.signalCalls == 1)
        #expect(await WatchTestSupport.eventually { client.readCursors.count > 1 }, "the signal did not start a fresh read")
        await WatchTestSupport.settle()
        #expect(client.readCursors == [0, 1])
    }

    @Test func aCommittedAgreeReceiptSettlesAndReloadsTheOpenRoom() async throws {
        let sample = try #require(JSONSerialization.jsonObject(
            with: Self.reply("lifecycle/committed-signal-agree.json")) as? [String: Any])
        let receipt = try #require(sample["reply"] as? [String: String])
        let roomId = try #require(receipt["roomId"])
        let read = Data(String(decoding: try Self.reply("channel-read.json"), as: UTF8.self)
            .replacingOccurrences(of: "rm_operator_vector_channel", with: roomId).utf8)
        let client = RecordedRoomClient(reads: [read, read])
        client.sends = [.success(try JSONSerialization.data(withJSONObject: receipt))]
        let model = RoomsViewModel(client: client)
        await model.openRoom(roomId)
        try #require(model.signalAvailability.isPermitted)

        await model.signal("ACK_AGREE")

        #expect(client.signalCalls == 1)
        #expect(client.sends.isEmpty)
        #expect(!model.isSending)
        #expect(await WatchTestSupport.eventually { client.readCursors.count > 1 })
        await WatchTestSupport.settle()
        #expect(client.readCursors == [0, 1])
        #expect(model.status == .live)
    }

    @Test func targetedAgreeUsesThePostSequenceAndReadsBackALostReceipt() async throws {
        let roomId = "<shared-room-id>"
        let receipt = try SharedRoomsSamples.lifecycle("committed-signal-agree-on-post")
        let timeline = try SharedRoomsSamples.lifecycle("committed-signal-agree-timeline")
        let initial = Data(String(decoding: try Self.reply("channel-read.json"), as: UTF8.self)
            .replacingOccurrences(of: "rm_operator_vector_channel", with: roomId).utf8)
        let client = RecordedRoomClient(reads: [initial, timeline])
        client.sends = [.failure(ManagementTrackedCallError(effect: "signal-effect", underlying: FedFailure.indeterminateMutation))]
        client.settledSignal = receipt
        let model = RoomsViewModel(client: client)
        await model.openRoom(roomId)

        await model.signal("ACK_AGREE", seq: 2)

        #expect(client.signalCalls == 1)
        #expect(client.signalTargets == [2])
        #expect(client.sendIds.count == 1 && client.sendIds[0]?.isEmpty == false)
        #expect(client.signalReadBacks == ["signal-effect"])
        #expect(await WatchTestSupport.eventually { model.events.contains { $0.seq == 9 } })
        let signal = try #require(model.events.first { $0.seq == 9 })
        let committed = try JSONDecoder().decode(RoomsMutationResult.self, from: receipt)
        #expect(signal.eventId == committed.receipt.eventId)
        #expect(signal.body?.kind == "ACK_AGREE")
        #expect(signal.body?.beatSeq == 8)
        #expect(signal.targetSeq == 2)
        #expect(model.status == .live)
    }

    @Test func aBadAgreeTargetUsesTheRefusalCodeAndDoesNotShowServerText() async throws {
        let sample = try Self.reply("lifecycle/committed-signal-agree-bad-target.json")
        let refusal: ManagementCallError
        do {
            _ = try FedManagementClient.decodeReply(body: sample, method: FedOperation.roomsSignal.rawValue)
            Issue.record("a refusal decoded as a successful reply")
            return
        } catch let error as ManagementCallError {
            refusal = error
        }
        #expect(refusal.code == "signal_target_not_post")
        #expect(refusal.detail == .object(["seq": .integer(9)]))
        let client = RecordedRoomClient(reads: [try Self.reply("channel-read.json")])
        client.sends = [.failure(refusal)]
        let model = RoomsViewModel(client: client)
        await model.openRoom("rm_operator_vector_channel")

        await model.signal("ACK_AGREE", seq: 9)

        #expect(model.status.message == "The computer couldn't complete this room action.")
        #expect(client.signalTargets == [9])
        #expect(client.readCursors == [0])
    }

    @Test func rejectedRemoveAndSignalReceiptsStartNoFreshRead() async throws {
        let client = RecordedRoomClient(reads: [])
        let model = try await Self.channelWithScout(client)
        let scout = try #require(model.memberRows.first { $0.author.name == "Scout" })
        let reply = try JSONEncoder().encode(RoomWriteReceipt(roomId: "rm_operator_vector_channel",
            eventId: "rejected-event", state: .rejected, reason: "forbidden"))
        client.removals = [.success(reply)]
        client.sends = [.success(reply)]

        #expect(await model.remove(scout) == .failed("Scout couldn't be removed.\nYou don't have permission to do that here."))
        await WatchTestSupport.settle()
        #expect(client.readCursors == [0])

        await model.signal("ACK_AGREE")
        #expect(client.signalCalls == 1)
        #expect(model.status.message != nil)
        await WatchTestSupport.settle()
        #expect(client.readCursors == [0])
    }

    /// A refusal is the computer's answer: it says why, and the next tap is
    /// a new request.
    @Test func aRefusalSaysWhyAndTheNextTapIsANewRequest() async throws {
        let client = RecordedRoomClient(reads: [try Self.reply("channel-read.json")])
        let model = try await Self.channelWithScout(client)
        let scout = try #require(model.memberRows.first { $0.author.name == "Scout" })
        client.removals = [
            .failure(try Self.removeRefusal("caller-not-a-member")), .success(try Self.removeReply("success")),
        ]
        #expect(await model.remove(scout) == .failed("Scout can't be removed from this room."))
        await WatchTestSupport.settle()
        #expect(client.readCursors == [0])
        #expect(await model.remove(scout) == .removed("Scout was removed."))
        let ids = client.removeRequests.map { $0["sendId"] as? String }
        #expect(ids.count == 2 && ids[0] != ids[1], "a refused request's sendId was reused")
        for name in ["chair", "self", "person"] {
            #expect(RoomsViewModel.removeFailureText(try Self.removeRefusal(name), name: "Scout")
                    == "Scout can't be removed from this room.", "\(name)")
        }
    }

    @Test func removingAnAbsentMemberSettlesAndRefreshesTheMembers() async throws {
        let client = RecordedRoomClient(reads: [])
        let model = try await Self.channelWithScout(client)
        let scout = try #require(model.memberRows.first { $0.author.name == "Scout" })
        client.removals = [.failure(try Self.removeRefusal("not-a-member"))]
        client.reads = [try Self.channelRead(seatingScout: false)]

        #expect(await model.remove(scout) == .removed("Scout isn't in this room anymore."))
        #expect(await WatchTestSupport.eventually { !model.memberRows.contains { $0.author.name == "Scout" } })
        await WatchTestSupport.settle()
        #expect(client.readCursors == [0, 1])
    }

    /// After an agent is removed, added back and removed again, the second
    /// removal is a new request: repeating the first one's `sendId` would get
    /// the original receipt and remove no one.
    @Test func aSecondRemovalAfterRejoiningIsANewRequest() async throws {
        let client = RecordedRoomClient(reads: [try Self.reply("channel-read.json")])
        let model = try await Self.channelWithScout(client)
        let first = try #require(model.memberRows.first { $0.author.name == "Scout" })
        client.removals = [.success(try Self.removeReply("success")), .success(try Self.removeReply("success"))]
        client.reads = [try Self.channelRead(seatingScout: false)]
        #expect(await model.remove(first) == .removed("Scout was removed."))
        try #require(await WatchTestSupport.eventually { !model.memberRows.contains { $0.author.name == "Scout" } })

        client.invites = [.success(try Self.inviteReply("success"))]
        let back = try #require(model.inviteCandidates.first { $0.name == "Scout" })
        #expect(await model.invite(back) == .added("Scout was added."))
        client.reads = [try Self.channelRead(seatingScout: true)]
        await model.refreshOpenRoom()
        let again = try #require(model.memberRows.first { $0.author.name == "Scout" })
        client.reads = [try Self.channelRead(seatingScout: false)]
        #expect(await model.remove(again) == .removed("Scout was removed."))
        let ids = client.removeRequests.map { $0["sendId"] as? String }
        #expect(ids.count == 2 && ids[0] != ids[1], "the second removal repeated the first one's sendId")
    }

    /// Each condition for offering Remove withholds it on its own.
    @Test func everyConditionForRemoveIsNeeded() {
        #expect(RoomMembersSheet.offersRemove(canRemove: true, takesMembers: true, isRemoving: false, removable: true))
        #expect(!RoomMembersSheet.offersRemove(canRemove: false, takesMembers: true, isRemoving: false, removable: true))
        #expect(!RoomMembersSheet.offersRemove(canRemove: true, takesMembers: false, isRemoving: false, removable: true))
        #expect(!RoomMembersSheet.offersRemove(canRemove: true, takesMembers: true, isRemoving: true, removable: true))
        #expect(!RoomMembersSheet.offersRemove(canRemove: true, takesMembers: true, isRemoving: false, removable: false))
    }

    /// Only an agent the app can name, and that isn't the chair, offers
    /// Remove, and only where the computer serves removal. The reader, a
    /// person, is never one.
    @Test func onlyRemovableAgentsOfferRemove() async throws {
        // The room's chair is an agent the app knows, so only its being the
        // chair keeps Remove off its row.
        let creatures = AgentCreatureDirectory()
        creatures.update([
            .init(agentID: "agent_scout", name: "Scout", harness: "opencode", session: "ses_vector_scout", creature: nil),
            .init(agentID: "agent_host", name: "Host", harness: "opencode", session: "ses_room_host", creature: nil),
        ])
        let client = RecordedRoomClient(reads: [try Self.reply("channel-read.json")])
        let model = try await Self.channelWithScout(client, creatures: creatures)
        let rows = Dictionary(uniqueKeysWithValues: model.memberRows.map { ($0.author.name, $0) })
        #expect(rows["Scout"].map { RoomMembersSheet.offersRemove($0, model: model) } == true)
        let host = try #require(rows["Host"], "the chair isn't listed by its name")
        #expect(host.isChair)
        #expect(host.removableName == nil, "the chair was offered")
        let reader = try #require(model.memberRows.first { $0.author.isSelf })
        #expect(reader.removableName == nil, "the reader was offered")

        let without = RecordedRoomClient(reads: [try Self.reply("channel-read.json")])
        without.unavailable = [FedOperation.roomsRemove.rawValue]
        let other = try await Self.channelWithScout(without)
        #expect(!other.canRemove)
        let scout = try #require(other.memberRows.first { $0.author.name == "Scout" })
        #expect(!RoomMembersSheet.offersRemove(scout, model: other))

        let source = try String(
            contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Alfonso/Rooms/RoomMembersSheet.swift"), encoding: .utf8)
        #expect(source.contains("let canRemove = RoomMembersSheet.offersRemove(row, model: model)")
                && source.contains("guard let row = memberRows[id], RoomMembersSheet.offersRemove(row, model: model)"),
                "the action doesn't ask whether the row offers Remove")
    }

    /// The transcript says the reader removed the member, rather than that it
    /// left, only when every leave in the line was a removal.
    @Test func aRemovalReadsAsTheReadersAction() {
        #expect(RoomWording.systemLine(kind: "leave", authors: ["Scout"], targets: [],
                                       reasons: ["removed_by_operator"], rsvps: []) == "You removed Scout")
        #expect(RoomWording.systemLine(kind: "leave", authors: ["Scout", "ALF"], targets: [],
                                       reasons: ["removed_by_operator", ""], rsvps: []) == "Scout and ALF left")
    }

    /// A directory holding Scout, the agent the invite samples add.
    private static func directory(scoutSession: String) -> AgentCreatureDirectory {
        let creatures = AgentCreatureDirectory()
        creatures.update([
            .init(agentID: "agent_scout", name: "Scout", harness: "opencode", session: scoutSession, creature: nil),
        ])
        return creatures
    }

    /// Lets the acknowledgement that a read starts reach the client. The phone
    /// sends it from a task of its own after the read, so a test that counts
    /// acknowledgements waits here first. The active-channel test shows the
    /// wait is long enough for one to arrive.
    private func settle() async {
        for _ in 0..<50 { await Task.yield() }
    }

    /// The urgent sample is a `rooms.post` exchange whose request carries
    /// `urgent: true` and no author: the operator route supplies the author.
    /// The reply names the event rather than repeating the post's text.
    @Test func theUrgentPostSampleDecodes() async throws {
        let sample = try #require(
            try JSONSerialization.jsonObject(with: Self.reply("post-urgent.json")) as? [String: Any])
        let request = try #require(sample["request"] as? [String: Any])
        #expect(request["method"] as? String == FedOperation.roomsPost.rawValue)
        let params = try #require(request["params"] as? [String: Any])
        #expect(params["urgent"] as? Bool == true)
        #expect(params["roomId"] as? String == "rm_operator_vector_urgent")
        #expect(params["text"] as? String == "@all Please review the release now")
        let client = RecordedRoomClient(reads: [])
        client.sends = [.success(try SharedRoomsSamples.reply("rooms-operator-v1/post-urgent"))]
        let result = try await client.roomsPost(roomId: "rm_operator_vector_urgent",
            text: try #require(params["text"] as? String), sendId: try #require(params["sendId"] as? String), urgent: true)
        #expect(result.receipt.roomId == "rm_operator_vector_urgent")
        #expect(result.receipt.state == .committed)
        #expect(result.receipt.eventId == (sample["reply"] as? [String: String])?["eventId"])
    }

    /// An active channel takes posts and Agree, and the phone marks its posts
    /// read.
    @Test func anActiveChannelTakesPostsAgreementAndAcks() async throws {
        let client = RecordedRoomClient(reads: [try Self.reply("channel-read.json")])
        let model = RoomsViewModel(client: client)

        await model.openRoom("rm_operator_vector_channel")
        #expect(model.postAvailability.isPermitted)
        #expect(model.signalAvailability.isPermitted)
        #expect(model.postAvailability.postRefusal == nil)
        await settle()
        #expect(client.ackCalls == 1, "the channel's posts weren't marked read")

        model.composerText = "Hello"
        await model.post()
        client.reads = [try Self.reply("channel-read.json")]
        await model.signal("ACK_AGREE")
        #expect(client.postCalls == 1)
        #expect(client.signalCalls == 1)
        #expect(model.status.message == nil)
    }

    /// An adjourned channel takes no more posts or Agree, but the phone still
    /// marks its posts read, so its unread count can clear.
    @Test func anAdjournedChannelTakesAcksButNotPostsOrAgreement() async throws {
        let client = RecordedRoomClient(reads: [try Self.reply("adjourned-channel-read.json")])
        let model = RoomsViewModel(client: client)

        await model.openRoom("rm_operator_vector_adjourned")
        #expect(model.postAvailability == .notInThisRoom)
        #expect(model.signalAvailability == .notInThisRoom)
        #expect(model.postAvailability.postRefusal == RoomActionAvailability.roomPostRefusalText)
        await settle()
        #expect(client.ackCalls == 1, "an adjourned channel's posts weren't marked read")

        model.composerText = "Hello"
        await model.post()
        #expect(model.status.message == RoomActionAvailability.roomPostRefusalText)
        await model.signal("ACK_AGREE")
        #expect(model.status.message == RoomActionAvailability.roomSignalRefusalText)
        #expect(client.postCalls == 0, "a post was sent to a channel that takes none")
        #expect(client.signalCalls == 0, "an Agree was sent to a channel that takes none")
        #expect(model.composerText == "Hello", "the unsent message must be kept")
    }

    /// A meeting the reader isn't a member of takes nothing from them, so the
    /// phone doesn't mark its posts read either.
    @Test func aMeetingTheReaderIsNotInTakesNothingFromThem() async throws {
        let client = RecordedRoomClient(reads: [try Self.reply("meeting-read.json")])
        let model = RoomsViewModel(client: client)

        await model.openRoom("rm_operator_vector_meeting")
        #expect(model.postAvailability == .notInThisRoom)
        #expect(model.signalAvailability == .notInThisRoom)
        await settle()
        #expect(client.ackCalls == 0, "the phone marked read a room the computer said it can't")
    }

    /// A computer that doesn't send the two fields leaves the phone as it was
    /// before they existed: the catalog decides posting, and posts are marked
    /// read.
    @Test func aReplyWithoutTheFieldsKeepsTheOldBehaviour() async throws {
        var reply = try #require(
            try JSONSerialization.jsonObject(with: Self.reply("meeting-read.json")) as? [String: Any])
        reply["canPost"] = nil
        reply["canAck"] = nil
        let client = RecordedRoomClient(reads: [try JSONSerialization.data(withJSONObject: reply)])
        let model = RoomsViewModel(client: client)

        await model.openRoom("rm_operator_vector_meeting")
        #expect(model.postAvailability == .permitted)
        #expect(model.signalAvailability == .permitted)
        await settle()
        #expect(client.ackCalls == 1)
    }

    /// The room screen offers the chat's own message bar where the reader may
    /// post. Agree belongs to the post, not the bar. Words typed into the bar
    /// reach the room's draft and its send button posts them.
    @Test func theRoomScreenOffersTheChatBarOnlyWhereTheReaderMayPost() async throws {
        let scene = try #require(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)

        let client = RecordedRoomClient(reads: [try Self.reply("channel-read.json")])
        let model = RoomsViewModel(client: client)
        let screen = RoomScreenController(model: model, roomId: "rm_operator_vector_channel")
        let window = UIWindow(windowScene: scene)
        window.frame = scene.screen.bounds
        window.rootViewController = screen
        window.makeKeyAndVisible()
        defer { window.isHidden = true }

        let bar = try #require(await eventuallyValue {
            Self.bar(in: screen.view).flatMap { $0.isHidden ? nil : $0 }
        }, "no message bar was offered in a channel that takes posts")
        #expect(Self.button(in: bar, labelled: "Agree") == nil, "the bar still has an Agree button")
        #expect(!bar.showsLeadingControl)
        let field = try #require(Self.textView(in: bar))
        field.text = "Hello room"
        field.delegate?.textViewDidChange?(field)
        #expect(model.composerText == "Hello room", "typing didn't reach the room's draft")
        let send = try #require(Self.button(in: bar, labelled: "Send message"))
        #expect(!send.isHidden)
        send.sendActions(for: .touchUpInside)
        #expect(await eventuallyValue { client.postCalls == 1 ? true : nil } == true, "the bar didn't post")

        let refused = RecordedRoomClient(reads: [try Self.reply("meeting-read.json")])
        let refusedModel = RoomsViewModel(client: refused)
        let refusedScreen = RoomScreenController(model: refusedModel, roomId: "rm_operator_vector_meeting")
        window.rootViewController = refusedScreen
        #expect(await eventuallyValue {
            refusedModel.postAvailability == .notInThisRoom ? true : nil
        } == true, "setup: the meeting never read")
        refusedScreen.view.layoutIfNeeded()
        #expect(Self.bar(in: refusedScreen.view)?.isHidden ?? true, "a room that takes no posts offered a bar")
    }

    /// The message bar in a room screen's page, shown or not.
    private static func bar(in root: UIView) -> ScreenComposerContainer? {
        if let bar = root as? ScreenComposerContainer { return bar }
        for child in root.subviews {
            if let bar = bar(in: child) { return bar }
        }
        return nil
    }

    /// The bar waits for the room's first read, which says whether the reader
    /// may post there. Until it comes back the model reports posting as
    /// allowed, its default, and a bar offered on that would flash in a room
    /// whose read then says the reader can't post.
    @Test func theBarWaitsForTheRoomsRead() async throws {
        let meeting = RoomsViewModel(client: RecordedRoomClient(reads: [try Self.reply("meeting-read.json")]))
        #expect(meeting.postAvailability.isPermitted, "setup: an unread room no longer counts as postable")
        #expect(!RoomScreenController.composerState(of: meeting).mayPost,
                "the bar was offered before the room was read")
        await meeting.openRoom("rm_operator_vector_meeting")
        #expect(!RoomScreenController.composerState(of: meeting).mayPost)

        let channel = RoomsViewModel(client: RecordedRoomClient(reads: [try Self.reply("channel-read.json")]))
        await channel.openRoom("rm_operator_vector_channel")
        #expect(RoomScreenController.composerState(of: channel).mayPost)
    }

    /// Follow changes only when the reader enters at a notification, finishes
    /// scrolling, or requests newest. Moving the keyboard keeps the newest
    /// post pinned only when the reader isn't dragging or decelerating.
    @Test func theTranscriptFollowsTheNewestPostByTheReadersScrolling() throws {
        func follows(_ source: String) -> Bool {
            source.ranges(of: "followsNewest = ").count == 3
                && source.contains("followsNewest = targetPostSeq == nil")
                && source.contains(/func finishReaderScroll\(\) \{\s*readerScrolling = false\s*followsNewest = newestOnScreen/)
                && source.contains(/if newestRequest != latestNewestRequest \{\s*latestNewestRequest = newestRequest\s*followsNewest = true/)
                && source.contains(/func scrollViewWillBeginDragging\(_ scrollView: UIScrollView\) \{\s*readerScrolling = true/)
                && source.contains("readerScrolling || collection.isTracking || collection.isDragging || collection.isDecelerating")
                && source.contains(/collection\.contentInset\.bottom = inset[\s\S]*?if followsNewest, !readerInMotion \{ setOffset\(bottomOffset\) \}/)
                && source.contains("collection.setContentOffset(")
        }
        let following = """
            followsNewest = targetPostSeq == nil
            func finishReaderScroll() {
                readerScrolling = false
                followsNewest = newestOnScreen
            }
            if newestRequest != latestNewestRequest {
                latestNewestRequest = newestRequest
                followsNewest = true
            }
            func scrollViewWillBeginDragging(_ scrollView: UIScrollView) { readerScrolling = true }
            readerScrolling || collection.isTracking || collection.isDragging || collection.isDecelerating
            collection.contentInset.bottom = inset
            if followsNewest, !readerInMotion { setOffset(bottomOffset) }
            collection.setContentOffset(CGPoint(x: 0, y: bottom), animated: false)
            """
        #expect(follows(following))
        #expect(!follows(following + "\nfunc laidOut() { followsNewest = false }"),
                "the check passes a body that decides from layout")
        #expect(!follows(following.replacingOccurrences(of: "collection.setContentOffset(", with: "unpin(")),
                "the check passes a body that doesn't follow the bar")
        #expect(!follows(following.replacingOccurrences(of: "if followsNewest, !readerInMotion", with: "if followsNewest")),
                "the check passes a body that follows the bar under the reader's finger")

        let source = try String(contentsOf: URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Alfonso/Rooms/RoomTranscriptController.swift"), encoding: .utf8)
        #expect(source.contains("class RoomTranscriptController"), "the scan didn't reach the room transcript")
        #expect(follows(source), "the room transcript doesn't follow its newest post as the reader left it")
    }

    /// The empty field names the room when its name is short enough to read
    /// there, as the chat names its agent.
    @Test func theEmptyFieldNamesTheRoomWhenItFits() {
        #expect(RoomScreenController.placeholder(forRoomTitled: "#release-notes") == "Message #release-notes")
        #expect(RoomScreenController.placeholder(forRoomTitled: "Wild creatures everywhere: rollout order")
            == "Message the room")
        #expect(RoomScreenController.placeholder(forRoomTitled: nil) == "Message the room")
    }

    private static func button(in view: UIView, labelled label: String) -> UIButton? {
        if let button = view as? UIButton, button.accessibilityLabel == label { return button }
        return view.subviews.lazy.compactMap { button(in: $0, labelled: label) }.first
    }

    private static func textView(in view: UIView) -> UITextView? {
        if let text = view as? UITextView { return text }
        return view.subviews.lazy.compactMap { textView(in: $0) }.first
    }

    private func eventuallyValue<T>(_ read: () -> T?) async -> T? {
        let deadline = Date().addingTimeInterval(30)
        while Date() < deadline {
            if let value = read() { return value }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return read()
    }

    /// What the computer said belongs to the room it was said for. Opening
    /// another room forgets it, even when that room's read then fails.
    @Test func anotherRoomStartsWithoutTheLastRoomsAnswer() async throws {
        let client = RecordedRoomClient(reads: [try Self.reply("meeting-read.json")])
        let model = RoomsViewModel(client: client)

        await model.openRoom("rm_operator_vector_meeting")
        #expect(model.postAvailability == .notInThisRoom)
        await model.openRoom("rm_other")
        #expect(model.postAvailability == .permitted, "the last room's answer carried over")
    }

    /// Every posting refusal hides the composer and shows its explanation;
    /// Agree is offered only when the reader may signal.
    @Test func theRoomScreenGatesOnEveryRefusal() throws {
        func singleCaseChecks(in source: String) -> Int {
            source.ranges(of: /Availability\s*[!=]=\s*\./).count
        }
        #expect(singleCaseChecks(in: "model.postAvailability == .notPermitted") == 1)
        #expect(singleCaseChecks(in: "model.signalAvailability==.notPermitted") == 1)
        #expect(singleCaseChecks(in: "!model.postAvailability.isPermitted") == 0)

        let rooms = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Alfonso/Rooms")
        let transcript = try String(
            contentsOf: rooms.appendingPathComponent("RoomTranscriptController.swift"), encoding: .utf8)
        let screen = try String(
            contentsOf: rooms.appendingPathComponent("RoomScreenController.swift"), encoding: .utf8)
        for source in [transcript, screen] {
            #expect(singleCaseChecks(in: source) == 0, "the room screen checks for one refusal only")
        }
        #expect(screen.contains("postRefusal: model.postAvailability.postRefusal")
                && screen.contains("refusal.show(next.postRefusal)"),
                "the room screen doesn't show why posting is off")
        #expect(screen.contains("mayPost: model.postingAnswerKnown && model.postAvailability.isPermitted"),
                "the bar isn't offered by whether posting is permitted")
        let rows = try String(contentsOf: rooms.appendingPathComponent("RoomTranscriptRows.swift"), encoding: .utf8)
        #expect(rows.contains("model.showsAgreeSignal && model.signalAvailability.isPermitted"),
                 "Agree isn't offered by whether the room is active and signalling is permitted")
    }
}

/// Serves recorded `rooms.read_for_user` replies in order, fails any read
/// after them, and counts the posts, signals and acknowledgements that
/// reached the wire.
@MainActor
private final class RecordedRoomClient: ManagementClient {
    var reads: [Data]
    private(set) var readCursors: [UInt64] = []
    private(set) var listReads = 0
    var watches: [FedOperation: ScriptedWatch] = [:]
    private(set) var openedWatches: [FedOperation] = []
    var postCalls = 0
    var signalCalls = 0
    var ackCalls = 0
    /// Answers to `rooms.invite`, in order, and what each invite named.
    var invites: [Result<Data, ManagementCallError>] = []
    var inviteRequests: [(roomId: String?, invitee: [String: String]?)] = []
    /// Answers to `rooms.remove`, in order, and each removal's parameters.
    var removals: [Result<Data, any Error>] = []
    var removeRequests: [[String: Any]] = []
    /// Answers to `rooms.post` and `rooms.signal`, in order, before the
    /// default committed receipt, and the `sendId` each one carried.
    var sends: [Result<Data, any Error>] = []
    var sendIds: [String?] = []
    var signalTargets: [UInt64?] = []
    var settledSignal: Data?
    var signalReadBacks: [String] = []
    /// Operations this computer doesn't offer the phone.
    var unavailable: Set<String> = []

    init(reads: [Data]) { self.reads = reads }

    nonisolated func isOperationAvailable(_ method: String) async -> Bool {
        await MainActor.run { !unavailable.contains(method) }
    }

    nonisolated func watch(method: String, params: [String: any Sendable]) async throws -> any ManagementWatch {
        try await MainActor.run {
            guard let operation = FedOperation(rawValue: method), let watch = watches[operation] else {
                throw ManagementWatchEnd(reason: ManagementWatchEnd.unsupported)
            }
            openedWatches.append(operation)
            return watch
        }
    }

    nonisolated func callTracked(method: String, params: [String: any Sendable]) async throws -> ManagementTrackedReply {
        try await ManagementTrackedReply(body: call(method: method, params: params), effect: nil)
    }

    nonisolated func settledOutcome(ofEffect effect: String, method: String, timeout: Duration) async throws -> Data {
        try await MainActor.run {
            guard method == FedOperation.roomsSignal.rawValue, let settledSignal else {
                throw FedFailure.indeterminateMutation
            }
            signalReadBacks.append(effect)
            return settledSignal
        }
    }

    nonisolated func call(method: String, params: [String: any Sendable]) async throws -> Data {
        let roomId = params["roomId"] as? String
        let invitee = params["invitee"] as? [String: String]
        let body = method == FedOperation.roomsRemove.rawValue
            ? try JSONSerialization.data(withJSONObject: params) : nil
        let sendId = params["sendId"] as? String
        let seq = params["seq"] as? UInt64
        let since = (params["sinceSeq"] as? UInt64) ?? UInt64((params["sinceSeq"] as? Int) ?? 0)
        return try await MainActor.run {
            switch method {
            case FedOperation.roomsRemove.rawValue:
                removeRequests.append(try JSONSerialization.jsonObject(with: body ?? Data("{}".utf8)) as? [String: Any] ?? [:])
                guard !removals.isEmpty else {
                    throw ManagementCallError(message: "no recorded reply for this removal")
                }
                return try removals.removeFirst().get()
            case FedOperation.roomsInvite.rawValue:
                inviteRequests.append((roomId, invitee))
                guard !invites.isEmpty else {
                    throw ManagementCallError(message: "no recorded reply for this invite")
                }
                return try invites.removeFirst().get()
            case FedOperation.roomsReadForUser.rawValue:
                readCursors.append(since)
                guard !reads.isEmpty else {
                    throw ManagementCallError(message: "no recorded reply for this read")
                }
                return reads.removeFirst()
            case FedOperation.roomsListForUser.rawValue:
                listReads += 1
                return Data(#"{"rooms":[]}"#.utf8)
            case FedOperation.roomsPost.rawValue, FedOperation.roomsSignal.rawValue:
                if method == FedOperation.roomsPost.rawValue { postCalls += 1 }
                else {
                    signalCalls += 1
                    signalTargets.append(seq)
                }
                sendIds.append(sendId)
                if !sends.isEmpty { return try sends.removeFirst().get() }
                return try JSONEncoder().encode(RoomWriteReceipt(roomId: roomId ?? "room",
                    eventId: "event-\(sendIds.count)", state: .committed))
            case FedOperation.roomsAck.rawValue:
                ackCalls += 1
                return try JSONSerialization.data(withJSONObject: [String: Any]())
            default:
                return try JSONSerialization.data(withJSONObject: ["rooms": []])
            }
        }
    }
}
