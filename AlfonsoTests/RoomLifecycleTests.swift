import Foundation
import CryptoKit
import Testing
import SubcFed
@testable import Alfonso

@Suite @MainActor
struct RoomLifecycleTests {
    @Test func createCarriesOnlyThePublishedParameters() throws {
        let sample = try LifecycleSamples.sample("create")
        let request = try #require(sample["request"] as? [String: Any])
        let method = try #require(request["method"] as? String)
        var expected = try #require(request["params"] as? [String: Any])
        // Rooms have no member limit: the computer's room service ignores
        // the sample's member_cap, and the phone no longer sends it.
        expected["member_cap"] = nil
        let sent = try FedManagementClient.wireParams(
            ["title": "  Fleet  ", "join_policy": "invite_only", "sendId": "create-phone-1"],
            harness: "ck-app", sessionID: "ambient", callerDirectory: "/ambient", method: method).jsonData()
        #expect(try JSONSerialization.jsonObject(with: sent) as? NSDictionary == expected as NSDictionary)
    }
}

private enum LifecycleSamples {
    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/rooms-operator-v1/lifecycle")
    static func sample(_ name: String) throws -> [String: Any] {
        try JSONSerialization.jsonObject(with: Data(contentsOf: root.appendingPathComponent(name + ".json"))) as! [String: Any]
    }
}

extension RoomLifecycleTests {
    @Test func lifecycleBytesMatchThePinnedManifest() throws {
        let manifest = try Data(contentsOf: LifecycleSamples.root.appendingPathComponent("SHA256SUMS"))
        func digest(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
        #expect(digest(manifest) == "8a239b1f23c88b1c2aae63cbbc178acd38d3f30f4f32e72c0da0a46dc441e0c4")
        let rows = try #require(String(data: manifest, encoding: .utf8)).split(whereSeparator: \.isNewline)
        #expect(rows.count == 54)
        for row in rows {
            let parts = row.split(separator: " ")
            let data = try Data(contentsOf: LifecycleSamples.root.appendingPathComponent(String(parts[1])))
            #expect(digest(data) == parts[0], "\(parts[1]) changed")
        }
    }

    @Test(arguments: [
        "create", "create-invitees", "create-retry", "create-committed", "create-rejected-retry", "forged-creator",
        "invite", "invite-retry", "invite-rejected-retry", "leave", "leave-retry", "leave-rejected-retry",
        "adjourn", "adjourn-retry", "committed-create", "committed-invite", "committed-leave", "committed-post",
        "committed-leave-after-leaving",
    ])
    func typedWritesMatchThePublishedRequestsAndReceipts(name: String) async throws {
        let sample = try LifecycleSamples.sample(name)
        let expected = try #require(sample["request"] as? [String: Any])
        let method = try #require(expected["method"] as? String)
        let params = try #require(expected["params"] as? [String: Any])
        let sendId = try #require(params["sendId"] as? String)
        let client = LifecycleRecordingClient(reply: try LifecycleSamples.reply(name))
        let result: RoomsMutationResult
        switch method {
        case FedOperation.roomsCreate.rawValue:
            result = try await client.roomsCreate(title: try #require(params["title"] as? String),
                joinPolicy: params["join_policy"] as? String,
                invitees: params["invitees"] as? [[String: String]] ?? [], sendId: sendId)
        case FedOperation.roomsInvite.rawValue:
            let roomId = try #require(params["roomId"] as? String)
            let invitee = try #require(params["invitee"] as? [String: String])
            if let agentID = invitee["agent_id"] {
                result = try await client.roomsInvite(roomId: roomId, agentID: agentID, sendId: sendId)
            } else {
                result = try await client.roomsInvite(roomId: roomId, agentName: try #require(invitee["agent"]), sendId: sendId)
            }
        case FedOperation.roomsLeave.rawValue:
            result = try await client.roomsLeave(roomId: try #require(params["roomId"] as? String), sendId: sendId)
        case FedOperation.roomsAdjourn.rawValue:
            result = try await client.roomsAdjourn(roomId: try #require(params["roomId"] as? String), sendId: sendId)
        case FedOperation.roomsPost.rawValue:
            result = try await client.roomsPost(roomId: try #require(params["roomId"] as? String),
                text: try #require(params["text"] as? String), sendId: sendId)
        default:
            Issue.record("Unexpected write \(method)")
            return
        }
        var expectedParams = params
        // Rooms have no member limit: the computer's room service ignores a
        // create's member_cap, and the phone no longer sends it.
        expectedParams["member_cap"] = nil
        if name == "forged-creator" {
            // This sample includes extra fields to exercise the daemon's forgery checks.
            expectedParams = ["sendId": sendId, "title": try #require(params["title"] as? String)]
        } else if method == FedOperation.roomsPost.rawValue {
            // Unlike lifecycle calls, posts still send the phone's harness, session and caller-directory
            // fields with the request.
            expectedParams["harness"] = "ck-app"
            expectedParams["sessionId"] = "ambient"
            expectedParams["session"] = "ambient"
            expectedParams["callerDirectory"] = "/ambient"
        }
        let request = try JSONSerialization.data(withJSONObject: ["method": method, "params": expectedParams], options: [.sortedKeys])
        #expect(client.requests == [request])
        let reply = try #require(sample["reply"] as? [String: String])
        #expect(result.receipt.roomId == reply["roomId"])
        #expect(result.receipt.eventId == reply["eventId"])
        #expect(result.receipt.state.rawValue == reply["state"])
        #expect(result.receipt.reason == reply["reason"])
    }

    @Test func lifecycleWriteRefusalsHaveTheirOwnSentences() throws {
        let sentences = [
            "title_empty": "Give the room a title.",
            "title_too_long": "Keep the title to 120 characters or fewer.",
            "operator_cannot_invite_external": "Only your own Fonsos can be invited.",
            "agent_unknown": "Unnamed computer doesn't know that Fonso.",
            "invalid_request": "The computer couldn't complete this room action.",
            "forbidden": "This action isn't available in this room.",
            "terminal": "This room has already ended.",
        ]
        var codes = Set<String>()
        // The hub-not-ready refusal is a wait, not a refusal with its own
        // sentence; its own test covers it.
        for name in try LifecycleSamples.names() where !name.hasSuffix("-hub-not-ready") {
            let sample = try LifecycleSamples.sample(name)
            let request = try #require(sample["request"] as? [String: Any])
            guard let method = request["method"] as? String,
                  [FedOperation.roomsCreate.rawValue, FedOperation.roomsAdjourn.rawValue].contains(method),
                  let refusal = sample["error"] as? [String: Any] else { continue }
            let code = try #require(refusal["code"] as? String)
            codes.insert(code)
            let error = ManagementCallError(message: "DO NOT DISPLAY: " + (refusal["message"] as? String ?? code), code: code)
            #expect(RoomLifecycleWording.failure(error) == sentences[code])
        }
        #expect(codes == Set(sentences.keys))
    }

    @Test(arguments: ["create", "invite", "post"])
    func phoneWritesKeepTheMixedProbeRefusalDetail(_ action: String) async throws {
        let sample = try LifecycleSamples.sample("\(action)-probe-room-mix")
        let request = try #require(sample["request"] as? [String: Any])
        let method = try #require(request["method"] as? String)
        let params = try #require(request["params"] as? [String: Any])
        let sendId = try #require(params["sendId"] as? String)
        let refusal = try #require(sample["error"])
        let envelope = try JSONSerialization.data(withJSONObject: ["error": refusal])
        let client = LifecycleRecordingClient(reply: envelope, decodesEnvelope: true)

        do {
            switch action {
            case "create":
                _ = try await client.roomsCreate(title: try #require(params["title"] as? String),
                    invitees: try #require(params["invitees"] as? [[String: String]]), sendId: sendId)
            case "invite":
                let invitee = try #require(params["invitee"] as? [String: String])
                _ = try await client.roomsInvite(roomId: try #require(params["roomId"] as? String),
                    agentName: try #require(invitee["agent"]), sendId: sendId)
            case "post":
                _ = try await client.roomsPost(roomId: try #require(params["roomId"] as? String),
                    text: try #require(params["text"] as? String), sendId: sendId)
            default:
                Issue.record("Unexpected phone write \(action)")
            }
            Issue.record("The mixed-probe \(method) returned a receipt instead of a refusal")
        } catch let error as ManagementCallError {
            #expect(error.managementCode == "forbidden")
            guard case let .object(detail)? = error.managementDetail else {
                Issue.record("Missing mixed-probe refusal detail for \(method)")
                return
            }
            #expect(detail["reason"] == .string("probe_room_mix"))
            #expect(detail["probe"] == .string("TRIALPROBE-B"))
            #expect(detail["probe_agent_id"] == .string("<probe-agent-id>"))
        }

        var wireParams = params
        if action == "post" {
            // The recorded post has no caller identity; the phone adds its harness, session and caller directory.
            wireParams["harness"] = "ck-app"
            wireParams["sessionId"] = "ambient"
            wireParams["session"] = "ambient"
            wireParams["callerDirectory"] = "/ambient"
        }
        let sent = try JSONSerialization.data(withJSONObject: ["method": method, "params": wireParams], options: [.sortedKeys])
        #expect(client.requests == [sent])
    }

    @Test func titleBoundsCountTrimmedUnicodeScalars() {
        #expect(NewRoomDraft(title: " \n ").titleRefusal == "Give the room a title.")
        #expect(NewRoomDraft(title: String(repeating: "界", count: 120)).titleRefusal == nil)
        #expect(NewRoomDraft(title: String(repeating: "界", count: 121)).titleRefusal == "Keep the title to 120 characters or fewer.")
        #expect(NewRoomDraft(title: String(repeating: "e\u{301}", count: 61)).titleRefusal != nil)
        #expect(NewRoomDraft(title: " Fleet \n").trimmedTitle == "Fleet")
    }

    @Test func aLostCreateReplySurvivesRelaunchAndOpensTheSameRoom() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let journal = folder.appendingPathComponent("pending.json")
        let first = RoomLifecycleActions(storageURL: journal)
        let client = LifecycleRecordingClient(reply: try LifecycleSamples.reply("create"))
        client.failure = ManagementCallError(message: "lost reply")
        let model = RoomsViewModel(clients: [client], computerKeys: ["computer-key"], lifecycleActions: first)
        let draft = NewRoomDraft(title: "Fleet")
        do { _ = try await model.createRoom(draft, computer: 0); Issue.record("a lost reply reported success") }
        catch { #expect(RoomLifecycleWording.failure(error).contains("hasn't been confirmed")) }
        let pending = try #require(first.pendingAction(computer: "computer-key"))
        #expect(pending.draft == draft)
        let relaunched = RoomLifecycleActions(storageURL: journal)
        let reopened = RoomsViewModel(clients: [client], computerKeys: ["computer-key"], lifecycleActions: relaunched)
        #expect(reopened.pendingCreation(computer: 0) == draft)
        client.failure = nil
        client.listReply = try LifecycleSamples.reply("list")
        let roomId = try await reopened.createRoom(draft, computer: 0)
        #expect(roomId == "<empty-room-id>")
        await reopened.refreshRooms()
        #expect(reopened.rooms.map(\.id) == ["<invited-room-id>", roomId, "rm_foreign_lifecycle"])
        #expect(client.requests.count == 2)
        #expect(client.requests[0] == client.requests[1])
        #expect(relaunched.pendingAction(computer: "computer-key") == nil)
        #expect(RoomLifecycleActions(storageURL: journal).savedCreates(computer: "computer-key").isEmpty)
    }

    @Test func differentCreatesCanRunWhileAnEarlierCreateIsUnanswered() async throws {
        let actions = RoomLifecycleActions()
        let client = LifecycleRecordingClient(reply: try LifecycleSamples.reply("create"))
        client.failure = ManagementCallError(message: "lost reply")
        do { _ = try await actions.perform(.init(kind: .create, draft: .init(title: "First")), computer: "c", client: client) }
        catch {}
        let first = try #require(actions.pendingAction(computer: "c"))
        client.failure = nil
        _ = try await actions.perform(.init(kind: .create, draft: .init(title: "Different")), computer: "c", client: client)
        #expect(actions.pendingAction(computer: "c") == first)
        #expect(client.requests.count == 2)
        #expect(client.requests.first != client.requests.last)
    }

    @Test func aBusyCreateRetriesTheSameBytes() async throws {
        let client = LifecycleRecordingClient(reply: try LifecycleSamples.reply("create"))
        client.busyReplies = 1
        let model = RoomsViewModel(client: client)
        let room = try await model.createRoom(.init(title: "Fleet"), computer: 0)
        #expect(room == "<empty-room-id>")
        #expect(client.requests.count == 2)
        #expect(client.requests[0] == client.requests[1])
    }

    /// The phone has no `rooms.join` call yet, so these replies only show how the
    /// phone's receipt decoder reads them: a committed `enter` receipt, and a
    /// hub rejection with reason `already_exists` when the person is already present.
    @Test(arguments: ["committed-join", "committed-join-already-present"])
    func sharedJoinReceiptsDecodeAsTheHubAnswered(name: String) throws {
        let reply = try #require(LifecycleSamples.sample(name)["reply"] as? [String: String])
        let result = try JSONDecoder().decode(RoomsMutationResult.self, from: try LifecycleSamples.reply(name))
        #expect(result.receipt.roomId == reply["roomId"])
        #expect(result.receipt.eventId == reply["eventId"])
        #expect(result.receipt.state == (name == "committed-join" ? .committed : .rejected))
        #expect(result.receipt.reason == (name == "committed-join" ? nil : "already_exists"))
    }

    /// Until the hub is serving, a shared-room create is refused `invalid_state`
    /// with the delay in `detail.retry_after_ms`, as `store_busy` carries it. The
    /// fixture README (`Fixtures/rooms-operator-v1/README.md`) says it creates
    /// nothing, isn't saved under its `sendId`, and a retry with the same
    /// `sendId` goes through once the hub serves. The phone creates no meetings,
    /// so the meeting sample only has to carry the same refusal.
    @Test func aHubNotReadyCreateRefusalCreatesNothingAndIsNotResentOnItsOwn() async throws {
        let sample = try LifecycleSamples.sample("refused-create-hub-not-ready")
        let error = try #require(sample["error"] as? [String: Any])
        #expect(error["code"] as? String == "invalid_state")
        #expect((error["detail"] as? [String: Any])?["retry_after_ms"] as? Int == 1_000)
        let meetingSample = try LifecycleSamples.sample("refused-meeting-create-hub-not-ready")
        let meeting = try #require(meetingSample["error"] as? [String: Any])
        #expect(meeting["code"] as? String == "invalid_state")
        #expect((meeting["detail"] as? [String: Any])?["retry_after_ms"] as? Int == 1_000)
        let refusal: [String: Any] = ["error": error]
        let client = LifecycleRecordingClient(reply: try JSONSerialization.data(withJSONObject: refusal), decodesEnvelope: true)
        let actions = RoomLifecycleActions()
        let model = RoomsViewModel(clients: [client], computerKeys: ["computer-key"], lifecycleActions: actions)
        let params = try #require((sample["request"] as? [String: Any])?["params"] as? [String: Any])
        let draft = NewRoomDraft(title: try #require(params["title"] as? String))
        do {
            let roomId = try await model.createRoom(draft, computer: 0)
            Issue.record("the hub-not-serving refusal was treated as created room \(roomId)")
        } catch {
            #expect(error.managementCode == "invalid_state")
        }
        #expect(model.rooms.isEmpty)
        #expect(model.pendingCreations.isEmpty)
        #expect(actions.savedCreates(computer: "computer-key").isEmpty)

        // Wait past the refusal's 1,000 ms delay: nothing may send the create again by itself.
        try await Task.sleep(for: .milliseconds(1_500))
        #expect(client.requests.count == 1)

        #expect(actions.pendingAction(computer: "computer-key")?.draft == draft,
            "README: the refused create keeps its sendId so it can be retried after the hub reconnects")
        // The person taps Create again: the README lets that retry reuse the same sendId.
        _ = try? await model.createRoom(draft, computer: 0)
        #expect(client.requests.count == 2)
        #expect(client.requests.first == client.requests.last,
            "README: a retry of the refused create may send the same sendId once the hub reconnects")
    }

    @Test func aStableRefusalSettlesTheActionWithoutShowingServerText() async throws {
        let actions = RoomLifecycleActions()
        let client = LifecycleRecordingClient(reply: try LifecycleSamples.reply("create"))
        client.failure = ManagementCallError(message: "internal details", code: "title_empty")
        do {
            _ = try await actions.perform(.init(kind: .create, draft: .init(title: "Fleet")), computer: "c", client: client)
            Issue.record("a refusal reported success")
        } catch { #expect(RoomLifecycleWording.failure(error) == "Give the room a title.") }
        #expect(actions.pendingAction(computer: "c") == nil)
    }

    /// Only `invalid_state` with a positive whole-number `detail.retry_after_ms`
    /// is the hub-not-ready wait; the refusal's message text is never read.
    @Test func onlyAnInvalidStateWithAPositiveRetryDelayIsTheHubNotReadyWait() throws {
        let hubNotReady = try LifecycleSamples.hubNotReadyError()
        #expect(hubNotReady.hubNotReadyRetryDelay == .seconds(1))
        #expect(RoomLifecycleWording.createFailure(hubNotReady, computer: "Studio")
            == "Shared rooms aren't ready on Studio yet. Try again in a moment.")
        let others: [ManagementCallError] = [
            ManagementCallError(message: "Shared rooms hub retry_after_ms=1000", code: "invalid_state"),
            ManagementCallError(message: "zero", code: "invalid_state", detail: .object(["retry_after_ms": .integer(0)])),
            ManagementCallError(message: "text", code: "invalid_state", detail: .object(["retry_after_ms": .string("1000")])),
            ManagementCallError(message: "other", code: "forbidden", detail: .object(["retry_after_ms": .integer(1_000)])),
        ]
        for error in others {
            #expect(error.hubNotReadyRetryDelay == nil, "\(error.code ?? "nil") \(String(describing: error.detail))")
            #expect(RoomLifecycleWording.createFailure(error) == RoomLifecycleWording.failure(error))
        }
        #expect(RoomLifecycleWording.createFailure(others[0]) == "The computer couldn't complete this room action.")
    }

    @Test func aHubNotReadyCreateStaysDisabledUntilItsDelayPassesThenRetriesTheSameSendId() async throws {
        let gate = RoomCreateSleepGate()
        let actions = RoomLifecycleActions(sleep: { await gate.sleep($0) })
        let client = LifecycleRecordingClient(reply: try LifecycleSamples.hubNotReadyEnvelope(), decodesEnvelope: true)
        let model = RoomsViewModel(clients: [client], computerKeys: ["computer-key"], lifecycleActions: actions)
        let draft = NewRoomDraft(title: "Channel before the hub")
        do {
            _ = try await model.createRoom(draft, computer: 0)
            Issue.record("the hub-not-ready refusal reported a room")
        } catch {
            #expect(RoomLifecycleWording.createFailure(error)
                == "Shared rooms aren't ready on Unnamed computer yet. Try again in a moment.")
        }
        #expect(model.isCreateWaiting(draft, computer: 0))
        #expect(model.hasPendingCreation(draft, computer: 0))
        await gate.untilAsked()
        #expect(gate.requested == [.seconds(1)])
        #expect(model.isCreateWaiting(draft, computer: 0), "Create was enabled before the delay passed")
        #expect(client.requests.count == 1)

        gate.release()
        await RoomCreateSleepGate.until { !model.isCreateWaiting(draft, computer: 0) }
        #expect(!model.isCreateWaiting(draft, computer: 0), "Create stayed disabled after the delay passed")
        #expect(client.requests.count == 1, "the create was resent without a tap")

        _ = try? await model.createRoom(draft, computer: 0)
        #expect(client.requests.count == 2)
        #expect(client.requests.first == client.requests.last)
        #expect(model.isCreateWaiting(draft, computer: 0), "a second refusal starts a new wait")
    }

    @Test func anInvalidStateWithoutARetryDelaySettlesAsAPlainRefusal() async throws {
        let gate = RoomCreateSleepGate()
        let actions = RoomLifecycleActions(sleep: { await gate.sleep($0) })
        let client = LifecycleRecordingClient(reply: try LifecycleSamples.reply("create"))
        client.failure = ManagementCallError(message: "DO NOT DISPLAY: no machine id", code: "invalid_state")
        let model = RoomsViewModel(clients: [client], computerKeys: ["computer-key"], lifecycleActions: actions)
        let draft = NewRoomDraft(title: "Fleet")
        do {
            _ = try await model.createRoom(draft, computer: 0)
            Issue.record("a refusal reported success")
        } catch {
            #expect(RoomLifecycleWording.createFailure(error) == "The computer couldn't complete this room action.")
        }
        #expect(actions.pendingAction(computer: "computer-key") == nil)
        #expect(!model.isCreateWaiting(draft, computer: 0))
        #expect(gate.requested.isEmpty)

        _ = try? await model.createRoom(draft, computer: 0)
        #expect(client.requests.count == 2)
        let sendIds = try client.requests.map(LifecycleSamples.sendId)
        #expect(sendIds[0] != sendIds[1], "the next tap reused the refused create's sendId")
    }

    /// The hub-not-ready refusal is saved with the pending create, so after a
    /// relaunch it still reads as not created, with Create enabled because the
    /// in-memory wait is gone. A successful retry clears it.
    @Test func aHubNotReadyRefusalOutlastsARelaunchAndASuccessfulRetryClearsIt() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let journal = folder.appendingPathComponent("pending.json")
        let gate = RoomCreateSleepGate()
        let first = RoomLifecycleActions(storageURL: journal, sleep: { await gate.sleep($0) })
        let client = LifecycleRecordingClient(reply: try LifecycleSamples.reply("create"))
        client.failure = ManagementCallError(message: "DO NOT DISPLAY", code: "invalid_state",
            detail: .object(["retry_after_ms": .integer(1_000)]))
        let model = RoomsViewModel(clients: [client], computerKeys: ["computer-key"], lifecycleActions: first)
        let draft = NewRoomDraft(title: "Fleet")
        _ = try? await model.createRoom(draft, computer: 0)
        #expect(first.pendingAction(computer: "computer-key")?.hubNotReady == true)
        #expect(model.isCreateHubNotReady(draft, computer: 0))
        #expect(model.isCreateWaiting(draft, computer: 0))

        let relaunched = RoomLifecycleActions(storageURL: journal)
        let reopened = RoomsViewModel(clients: [client], computerKeys: ["computer-key"], lifecycleActions: relaunched)
        #expect(relaunched.pendingAction(computer: "computer-key")?.hubNotReady == true)
        #expect(reopened.pendingCreation(computer: 0) == draft)
        #expect(reopened.isCreateHubNotReady(draft, computer: 0))
        #expect(!reopened.isCreateWaiting(draft, computer: 0), "Create stayed disabled after a relaunch")
        #expect(RoomLifecycleWording.pending(relaunched.pendingAction(computer: "computer-key"))
            == "Shared rooms aren't ready on Unnamed computer yet. Try again in a moment.")

        client.failure = nil
        let roomId = try await reopened.createRoom(draft, computer: 0)
        #expect(roomId == "<empty-room-id>")
        #expect(client.requests.count == 2)
        #expect(client.requests.first == client.requests.last)
        #expect(!reopened.isCreateHubNotReady(draft, computer: 0))
        #expect(!reopened.isCreateWaiting(draft, computer: 0))
        #expect(relaunched.pendingAction(computer: "computer-key") == nil)
        #expect(relaunched.pending.values.allSatisfy { $0.hubNotReady == nil }, "the retry kept the refusal after it sent")
        #expect(RoomLifecycleActions(storageURL: journal).pending.values.allSatisfy { $0.hubNotReady == nil })
        gate.release()
    }

    @Test func lifecycleCopyUsesTheRoomComputerRatherThanTheFirstPairedComputer() {
        let model = RoomsViewModel(clients: [LifecycleRecordingClient(reply: Data()), LifecycleRecordingClient(reply: Data())],
                                   computerNames: ["Home", "Studio"])
        #expect(RoomLifecycleWording.refusal("agent_unknown", computer: model.lifecycleComputerName(1))
            == "Studio doesn't know that Fonso.")
    }

    @Test func aPendingCreateSavedWithoutTheHubFlagDecodesAsBefore() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let journal = folder.appendingPathComponent("pending.json")
        let saved: [String: Any] = ["computer-key\u{1}new-room\u{1}older-send": [
            "kind": "create", "sendId": "older-send",
            "draft": ["title": "Fleet", "joinPolicy": "invite_only", "invitees": [Any]()],
        ]]
        try JSONSerialization.data(withJSONObject: saved).write(to: journal)
        let actions = RoomLifecycleActions(storageURL: journal)
        let action = try #require(actions.pendingAction(computer: "computer-key"))
        #expect(action.sendId == "older-send")
        #expect(action.draft == NewRoomDraft(title: "Fleet"))
        #expect(action.hubNotReady == nil)
        #expect(!action.isHubNotReady)
        #expect(RoomLifecycleWording.pending(action) == RoomLifecycleWording.pendingCreation(title: "Fleet"))
    }
}

/// Stands in for the wait after a hub-not-ready refusal: it records each
/// delay asked for and returns only when the test releases it.
@MainActor
final class RoomCreateSleepGate {
    private(set) var requested: [Duration] = []
    private var released = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func sleep(_ delay: Duration) async {
        requested.append(delay)
        guard !released else { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func release() {
        released = true
        waiters.forEach { $0.resume() }
        waiters = []
    }

    /// Holds every delay asked for from now on until the next `release()`.
    /// Without it a released gate lets each later delay pass at once, so a
    /// test can't watch a second wait while it is still running.
    func hold() {
        released = false
    }

    /// Lets the wait task start; it asks for its delay on a later main-actor turn.
    func untilAsked() async { await Self.until { !self.requested.isEmpty } }

    /// Polls briefly while main-actor work catches up; never waits out a real delay.
    static func until(_ condition: () -> Bool) async {
        for _ in 0..<200 where !condition() { try? await Task.sleep(for: .milliseconds(5)) }
    }
}

private extension LifecycleSamples {
    static func names() throws -> [String] {
        try String(contentsOf: root.appendingPathComponent("SHA256SUMS"), encoding: .utf8)
            .split(whereSeparator: \.isNewline).map { String($0.split(separator: " ").last!).replacingOccurrences(of: ".json", with: "") }
    }
    static func reply(_ name: String) throws -> Data {
        try JSONSerialization.data(withJSONObject: try #require(sample(name)["reply"]))
    }
    /// The recorded refusal of a create sent before the hub link is ready, as the computer's reply envelope.
    static func hubNotReadyEnvelope() throws -> Data {
        try JSONSerialization.data(withJSONObject: ["error": try #require(sample("refused-create-hub-not-ready")["error"])])
    }
    static func hubNotReadyError() throws -> Error {
        do {
            _ = try FedManagementClient.decodeReply(body: try hubNotReadyEnvelope(), method: FedOperation.roomsCreate.rawValue)
        } catch { return error }
        throw ManagementCallError(message: "the recorded refusal decoded as a reply")
    }
    static func sendId(_ request: Data) throws -> String {
        let envelope = try #require(try JSONSerialization.jsonObject(with: request) as? [String: Any])
        return try #require((envelope["params"] as? [String: Any])?["sendId"] as? String)
    }
}

@MainActor
private final class LifecycleRecordingClient: ManagementClient {
    var reply: Data
    var listReply = Data(#"{"rooms":[]}"#.utf8)
    var requests: [Data] = []
    var failure: ManagementCallError?
    var busyReplies = 0
    private let decodesEnvelope: Bool
    init(reply: Data, decodesEnvelope: Bool = false) {
        self.reply = reply
        self.decodesEnvelope = decodesEnvelope
    }
    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        if method == FedOperation.roomsListForUser.rawValue { return listReply }
        let wire = try FedManagementClient.wireParams(params, harness: "ck-app", sessionID: "ambient", callerDirectory: "/ambient", method: method).jsonData()
        let envelope: [String: Any] = ["method": method, "params": try JSONSerialization.jsonObject(with: wire)]
        requests.append(try JSONSerialization.data(withJSONObject: envelope, options: [.sortedKeys]))
        if busyReplies > 0 {
            busyReplies -= 1
            throw FedManagementClient.moduleSource(for: method).attributing(
                ManagementCallError(message: "busy", code: "store_busy"))
        }
        if let failure { throw failure }
        if decodesEnvelope { return try FedManagementClient.decodeReply(body: reply, method: method) }
        return reply
    }
}

extension RoomLifecycleTests {
    @Test func creationUsesRegistryIdsAndGrowsTheCapWithTheSelection() async throws {
        let client = LifecycleRecordingClient(reply: try LifecycleSamples.reply("create"))
        let model = RoomsViewModel(client: client)
        _ = try await model.createRoom(.init(title: "  Fleet  ", invitees: [
            .init(agentID: "head-1", name: "A friendly label"),
            .init(agentID: "head-2", name: "Another label"),
            .init(agentID: "head-3", name: "Third label"),
            .init(agentID: "head-4", name: "Fourth label"),
        ]), computer: 0)
        let bytes = try #require(client.requests.first)
        let request = try #require(try JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        let params = try #require(request["params"] as? [String: Any])
        #expect(params["title"] as? String == "Fleet")
        // Rooms have no member limit, so a new room sends none.
        #expect(params["member_cap"] == nil)
        #expect(params["invitees"] as? [[String: String]] == [
            ["agent_id": "head-1"], ["agent_id": "head-2"], ["agent_id": "head-3"], ["agent_id": "head-4"],
        ])
    }

    @Test(arguments: [RoomLifecycleActions.Action.Kind.invite, .leave, .adjourn])
    func unansweredRoomActionsRetainTheirExactRequestAfterRelaunch(kind: RoomLifecycleActions.Action.Kind) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let journal = folder.appendingPathComponent("pending.json")
        let client = LifecycleRecordingClient(reply: try LifecycleSamples.reply(kind.rawValue))
        let action = RoomLifecycleActions.Action(kind: kind, roomId: "room",
            agent: kind == .invite ? "Scout" : nil, agentID: kind == .invite ? "scout-agent-id" : nil)
        client.failure = ManagementCallError(message: "lost reply")
        do { _ = try await RoomLifecycleActions(storageURL: journal).perform(action, computer: "c", client: client) }
        catch {}
        let restored = RoomLifecycleActions(storageURL: journal)
        #expect(restored.pendingAction(computer: "c", roomId: "room")?.sendId == action.sendId)
        client.failure = nil
        _ = try await restored.perform(.init(kind: kind, roomId: "room", agent: action.agent, agentID: action.agentID), computer: "c", client: client)
        #expect(client.requests.count == 2)
        #expect(client.requests[0] == client.requests[1])
        #expect(restored.pendingAction(computer: "c", roomId: "room") == nil)
    }

    @Test func anUnreadableJournalIsDiscardedAndANewActionRuns() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let journal = folder.appendingPathComponent("pending.json")
        try Data("not a journal".utf8).write(to: journal)
        let client = LifecycleRecordingClient(reply: try LifecycleSamples.reply("create"))
        let actions = RoomLifecycleActions(storageURL: journal)
        #expect(!FileManager.default.fileExists(atPath: journal.path))
        #expect(actions.pending.isEmpty)
        let reply = try await actions.perform(.init(kind: .create, draft: .init(title: "Fleet")), computer: "c", client: client)
        guard case let .mutation(result) = reply else { Issue.record("the new creation returned no room"); return }
        #expect(result.receipt.roomId == "<empty-room-id>")
        #expect(client.requests.count == 1)
        #expect(actions.pendingAction(computer: "c") == nil)
    }
}

extension RoomLifecycleTests {
    @Test(arguments: [RoomLifecycleActions.Action.Kind.create, .invite, .leave, .adjourn])
    func reusingTheSameSendIdWithDifferentContentNamesTheOriginalActionAndItsRetry(kind: RoomLifecycleActions.Action.Kind) async throws {
        let actions = RoomLifecycleActions()
        let client = LifecycleRecordingClient(reply: try LifecycleSamples.reply(kind.rawValue))
        let original = RoomLifecycleActions.Action(kind: kind, roomId: kind == .create ? nil : "room",
            draft: kind == .create ? .init(title: "  Fleet  ") : nil, agent: kind == .invite ? "Scout" : nil,
            agentID: kind == .invite ? "scout-agent-id" : nil)
        client.failure = ManagementCallError(message: "lost reply")
        do { _ = try await actions.perform(original, computer: "c", client: client) }
        catch {}
        let changed = RoomLifecycleActions.Action(kind: kind == .create ? .create : kind == .leave ? .adjourn : .leave,
            roomId: original.roomId, draft: kind == .create ? .init(title: "Different") : nil,
            sendId: original.sendId)
        let expected: String
        switch kind {
        case .create: expected = "Creating “Fleet” isn't confirmed yet. Tap Try again in New room to check."
        case .invite: expected = "Inviting Scout isn't confirmed yet. Tap Try again in Invite Fonsos to check."
        case .leave: expected = "Leaving this room isn't confirmed yet. Tap Leave room again to check."
        case .adjourn: expected = "Adjourning this room isn't confirmed yet. Tap Adjourn room again to check."
        case .remove: Issue.record("removing a member has its own test"); return
        }
        do {
            _ = try await actions.perform(changed, computer: "c", client: client)
            Issue.record("the different action replaced the pending action")
        } catch {
            let unresolved = try #require(error as? RoomLifecycleUnresolved)
            #expect(unresolved.action == original)
            #expect(RoomLifecycleWording.failure(error) == expected)
        }
        #expect(actions.pendingAction(computer: "c", roomId: original.roomId) == original)
        #expect(client.requests.count == 1)
        #expect(RoomLifecycleWording.retryTitle(for: .leave) == "Leave room")
        #expect(RoomLifecycleWording.retryTitle(for: .adjourn) == "Adjourn room")
    }
}
