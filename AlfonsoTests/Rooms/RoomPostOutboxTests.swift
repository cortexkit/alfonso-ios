import Foundation
import SubcFed
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor @Suite(.serialized)
struct RoomPostOutboxTests {
    private let roomID = "room_fixture_channel"
    private let computer = "computer 0"
    private let offline = UndispatchedCallError(ManagementCallError(message: "no route"))

    @Test func waitingPostsRetryInFiveSecondsAndShowTheMarkAfterSix() async throws {
        let client = Client()
        client.failures = [offline, offline]
        let clock = OutboxTestClock()
        let sleep = HeldSleep()
        let model = makeModel(client, clock: clock, sleep: sleep)
        await model.openRoom(roomID)
        model.composerText = "Write once"
        await model.post()

        let id = try #require(model.pendingPosts.first?.id)
        #expect(model.pendingPosts.first?.problem == nil)
        try #require(await WatchTestSupport.eventually {
            let retry = await sleep.waiting(for: .seconds(5))
            let mark = await sleep.waiting(for: .seconds(6))
            return retry == 1 && mark == 1
        })
        clock.now += 5
        await sleep.end(.seconds(5))
        try #require(await WatchTestSupport.eventually { client.attempts.count == 2 })
        #expect(client.sendIDs == [id, id])
        #expect(model.pendingPosts.first?.problem == nil)

        clock.now += 1
        await sleep.end(.seconds(6))
        try #require(await WatchTestSupport.eventually { model.pendingPosts.first?.problem?.title == "Can't reach Studio" })
        let input = try #require(RoomRowSource(model: model, roomID: roomID, opensAsks: false)
            .rows(window: .init().resolved(for: model.events), unfolded: []).last)
        let rows = PreparedRoomRow.prepare([input], width: 390, category: .large, retaining: [:])
        let drawing = try #require(rows.first?.drawing)
        #expect(Self.hasProblemMark(drawing, for: id))

        model.postOutbox.networkPathChanged(satisfied: true)
        try #require(await WatchTestSupport.eventually { model.pendingPosts.first?.local == false })
        #expect(client.sendIDs == [id, id, id])
    }

    @Test func transientRefusalsRespectTheirRetryHintEvenOnAWake() async throws {
        for (hint, delay) in [(2_000, 30), (41_000, 41)] {
            let client = Client()
            client.failures = [ManagementCallError(message: "service starting", code: "starting",
                detail: .object(["class": .string("transient"), "retryAfterMs": .integer(UInt64(hint))]),
                moduleSource: .init(moduleID: "pf", prefrontalModuleID: "pf"))]
            let clock = OutboxTestClock()
            let sleep = HeldSleep()
            let model = makeModel(client, clock: clock, sleep: sleep)
            await model.openRoom(roomID)
            model.composerText = "Wait for prefrontal"
            await model.post()
            try #require(await WatchTestSupport.eventually { await sleep.waiting(for: .seconds(delay)) == 1 })
            model.postOutbox.retryAllNow()
            #expect(client.attempts.count == 1)
            clock.now += 6
            await sleep.end(.seconds(6))
            try #require(await WatchTestSupport.eventually { model.pendingPosts.first?.problem?.title == "Studio isn't ready" })
            let row = try #require(model.pendingPosts.first)
            model.resendPost(row)
            try #require(await WatchTestSupport.eventually { await sleep.waiting(for: .seconds(delay - 6)) == 1 })
            #expect(client.attempts.count == 1)
            clock.now += Double(delay - 6)
            await sleep.end(.seconds(delay - 6))
            try #require(await WatchTestSupport.eventually { model.pendingPosts.first?.local == false })
            #expect(client.sendIDs == [row.id, row.id])
        }
    }

    @Test func aWaitingPostRestartsWithExactlyTheSameRequest() async throws {
        let directory = temporaryOutbox()
        defer { try? FileManager.default.removeItem(at: directory) }
        let client = Client()
        client.failures = [offline]
        let sleep = HeldSleep()
        var old: RoomsViewModel? = makeModel(client, sleep: sleep, directory: directory)
        await old?.openRoom(roomID)
        old?.composerText = "@all\nKeep all forty lines on the phone.\n\(String(repeating: "One more line\n", count: 39))"
        old?.composerUrgent = true
        await old?.post()
        let first = try #require(client.attempts.first)
        #expect(first["urgent"] as? Bool == true)
        let sendId = try #require(first["sendId"] as? String)
        let folder = directory.appending(path: sendId)
        #expect(FileManager.default.fileExists(atPath: folder.appending(path: "post.json").path))
        old = nil

        let relaunched = makeModel(client, directory: directory)
        try #require(await WatchTestSupport.eventually { client.attempts.count == 2 })
        let second = try #require(client.attempts.last)
        #expect(try JSONSerialization.data(withJSONObject: first, options: .sortedKeys)
            == JSONSerialization.data(withJSONObject: second, options: .sortedKeys))
        try #require(await WatchTestSupport.eventually { !FileManager.default.fileExists(atPath: folder.path) })
        #expect(relaunched.postOutbox.posts(in: roomID).isEmpty)
    }

    @Test func aRefusalIsHeldForEditOrDeleteAndDoesNotRetry() async throws {
        let directory = temporaryOutbox()
        defer { try? FileManager.default.removeItem(at: directory) }
        let client = Client()
        let model = makeModel(client, directory: directory)
        await model.openRoom(roomID)
        client.failures = [ManagementCallError(message: "internal reason", code: "invalid_state")]
        model.composerText = "A refused post"
        await model.post()
        let row = try #require(model.pendingPosts.first)
        #expect(row.problem?.title == "Couldn't be sent")
        #expect(row.problem?.explanation == "The room can't take that right now.")
        #expect(SendProblemCard.ActionKind.offered(for: .refused, sendingAgainAllowed: true) == [.edit, .delete])
        model.postOutbox.retryAllNow()
        model.resendPost(row)
        await WatchTestSupport.settle()
        #expect(client.attempts.count == 1)

        model.composerText = "New draft"
        await model.dismissPost(row, edit: true)
        #expect(model.composerText == "New draft\nA refused post")
        #expect(model.pendingPosts.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: directory.appending(path: row.id).path))
        #expect(client.dismissals == 0)
    }

    @Test func aLostReplyIsReadBackBeforeRetryingUnderTheSameSendId() async throws {
        for settles in [true, false] {
            let client = Client()
            client.effect = "effect-of-post"
            client.failures = [FedFailure.indeterminateMutation]
            if settles {
                client.settlement = .success(try JSONEncoder().encode(RoomWriteReceipt(
                    roomId: roomID, eventId: "saved-event", state: .committed)))
            }
            let clock = OutboxTestClock()
            let sleep = HeldSleep()
            let retryReply = HeldSleep()
            if !settles { client.holdSuccessfulReply = retryReply }
            let model = makeModel(client, clock: clock, sleep: sleep)
            await model.openRoom(roomID)
            model.composerText = "Awaiting an answer"
            await model.post()
            let sendId = try #require(client.sendIDs.first)
            #expect(client.settledEffects == ["effect-of-post"])
            #expect(client.settledMethods == [FedOperation.roomsPost.rawValue])
            #expect(client.settlementTimeouts == [.seconds(20)])
            let row = try #require(model.pendingPosts.first)
            #expect(row.local == !settles)
            #expect(row.problem == nil)
            #expect(client.sendIDs == [sendId])
            if settles {
                model.postOutbox.networkPathChanged(satisfied: true)
                await WatchTestSupport.settle()
                #expect(client.sendIDs == [sendId])
            } else {
                try #require(await WatchTestSupport.eventually {
                    let retry = await sleep.waiting(for: .seconds(5))
                    let mark = await sleep.waiting(for: .seconds(6))
                    return retry == 1 && mark == 1
                })
                clock.now += 5
                await sleep.end(.seconds(5))
                #expect(await WatchTestSupport.eventually { await retryReply.waiting(for: .seconds(99)) == 1 })
                #expect(client.sendIDs == [sendId, sendId])
                clock.now += 1
                await sleep.end(.seconds(6))
                #expect(await WatchTestSupport.eventually {
                    model.pendingPosts.first?.problem?.title == "Connection dropped"
                })
                #expect(model.pendingPosts.first?.problem?.kind == .waiting)
                #expect(model.pendingPosts.first?.problem?.explanation ==
                    "The connection dropped while this post was sending. Your phone keeps trying, and the post won't appear twice.")
                await retryReply.end(.seconds(99))
                try #require(await WatchTestSupport.eventually { model.pendingPosts.first?.local == false })
            }
        }
    }

    @Test func anInterruptedSendRetriesOnLaunchAndAReadReplacesItsLocalRow() async throws {
        let directory = temporaryOutbox()
        defer { try? FileManager.default.removeItem(at: directory) }
        let client = Client()
        let replyGate = HeldSleep()
        client.holdSuccessfulReply = replyGate
        var old: RoomPostOutbox? = makeOutbox(client, directory: directory)
        let request = RoomPostOutbox.Request(destination: .init(computer: computer, roomId: roomID),
            sendId: UUID().uuidString, text: "Sent before the app stopped", urgent: false)
        try old?.enqueue(request)
        try #require(await WatchTestSupport.eventually { await replyGate.waiting(for: .seconds(99)) == 1 })
        old = nil

        let retryGate = HeldSleep()
        client.holdSuccessfulReply = retryGate
        let model = makeModel(client, directory: directory)
        model.prepareRoom(roomID)
        let local = try #require(model.pendingPosts.first)
        #expect(local.problem == nil)
        #expect(local.statusLine == "Sending…")
        let source = RoomRowSource(model: model, roomID: roomID, opensAsks: false)
        let optimistic = try #require(source.rows(window: .init(), unfolded: []).last)
        #expect(optimistic.id == .sentPost(request.sendId))

        #expect(await WatchTestSupport.eventually { await retryGate.waiting(for: .seconds(99)) == 1 })
        #expect(client.sendIDs == [request.sendId, request.sendId])
        await model.openRoom(roomID)
        #expect(model.pendingPosts.isEmpty)
        await retryGate.end(.seconds(99))
        let committed = try #require(source.rows(window: .init().resolved(for: model.events), unfolded: []).last)
        #expect(committed.id == optimistic.id)
        #expect(model.events.last?.body?.sendId == request.sendId)
        #expect(model.events.filter { $0.body?.sendId == request.sendId }.count == 1)
        #expect(!FileManager.default.fileExists(atPath: directory.appending(path: request.sendId).path))
    }

    @Test func relaunchReadsBackARecordedEffectBeforeResending() async throws {
        let directory = temporaryOutbox()
        defer { try? FileManager.default.removeItem(at: directory) }
        let client = Client()
        client.effect = "saved-post-effect"
        client.failures = [FedFailure.indeterminateMutation]
        let lookup = HeldSleep()
        client.holdSettlement = lookup
        var old: RoomPostOutbox? = makeOutbox(client, directory: directory)
        let request = RoomPostOutbox.Request(destination: .init(computer: computer, roomId: roomID),
            sendId: UUID().uuidString, text: "Find the receipt", urgent: false)
        try old?.enqueue(request)
        try #require(await WatchTestSupport.eventually { await lookup.waiting(for: .seconds(99)) == 1 })
        old = nil

        client.holdSettlement = nil
        client.settlement = .success(try JSONEncoder().encode(RoomWriteReceipt(
            roomId: roomID, eventId: "saved-event", state: .committed)))
        let model = makeModel(client, directory: directory)
        try #require(await WatchTestSupport.eventually { model.postOutbox.posts(in: roomID).isEmpty })
        #expect(client.settledEffects == ["saved-post-effect", "saved-post-effect"])
        #expect(client.sendIDs == [request.sendId])
    }

    @Test func anUnreachableComputerDoesNotHoldUpTheOtherRooms() async throws {
        let unavailable = Client()
        unavailable.failures = [offline]
        let working = Client()
        let sleep = HeldSleep()
        let outbox = RoomPostOutbox(sleep: { await sleep.sleep($0) }) { key in
            switch key {
            case "first": .init(client: unavailable, name: "Studio")
            case "second": .init(client: working, name: "Library")
            default: nil
            }
        }
        let model = RoomsViewModel(clients: [unavailable, working], computerKeys: ["first", "second"], postOutbox: outbox)
        model.notePushOrigin(roomID: roomID, computer: 0)
        await model.openRoom(roomID)
        model.composerText = "First room"
        await model.post()
        let sendId = try #require(model.pendingPosts.first?.id)
        let otherRoom = "room_fixture_meeting"
        model.notePushOrigin(roomID: otherRoom, computer: 1)
        await model.openRoom(otherRoom)
        model.composerText = "Other room"
        await model.post()
        #expect(model.pendingPosts.first?.local == false)
        #expect(unavailable.sendIDs == [sendId])
        #expect(working.attempts.first?["text"] as? String == "Other room")
        outbox.retryAllNow()
        try #require(await WatchTestSupport.eventually { unavailable.sendIDs.count == 2 })
        #expect(unavailable.sendIDs == [sendId, sendId])
        #expect(unavailable.attempts.last?["roomId"] as? String == roomID)
        #expect(working.attempts.count == 1)
    }

    @Test func aDiskFailureLeavesTheDraftAndSendsNothing() async throws {
        let directory = temporaryOutbox()
        defer { try? FileManager.default.removeItem(at: directory) }
        try Data().write(to: directory) // A file cannot hold the record directory.
        let client = Client()
        let model = makeModel(client, directory: directory)
        await model.openRoom(roomID)
        model.composerText = "Keep this in the box"
        await model.post()
        #expect(model.composerText == "Keep this in the box")
        #expect(model.status.message == "Couldn't save this post on the phone. Try again.")
        #expect(model.pendingPosts.isEmpty)
        #expect(client.attempts.isEmpty)
    }

    @Test func accountDeletionKeepsTheWordsButFencesDispatchAcrossRelaunch() async throws {
        let directory = temporaryOutbox()
        defer { try? FileManager.default.removeItem(at: directory) }
        let oldClient = Client()
        oldClient.failures = [offline]
        var old: RoomsViewModel? = makeModel(oldClient, directory: directory)
        await old?.openRoom(roomID)
        old?.composerText = "Keep these words"
        await old?.post()
        try old?.postOutbox.refuseDeletedAccount()
        old = nil

        let nextClient = Client()
        let model = makeModel(nextClient, directory: directory)
        await model.openRoom(roomID)
        let held = try #require(model.pendingPosts.first)
        #expect(held.write.text == "Keep these words")
        #expect(held.problem?.isAccountDeleted == true)
        #expect(held.problem?.explanation == "This account was deleted.")
        model.postOutbox.networkPathChanged(satisfied: true)
        model.resendPost(held)
        await WatchTestSupport.settle()
        #expect(nextClient.sendIDs.isEmpty)
        await model.dismissPost(held)
        #expect(model.pendingPosts.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: directory.appending(path: held.id).path))
    }

    private func temporaryOutbox() -> URL {
        FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    }

    private func makeModel(_ client: Client, clock: OutboxTestClock = .init(), sleep: HeldSleep = .init(),
                           directory: URL? = nil) -> RoomsViewModel {
        RoomsViewModel(client: client, postOutbox: makeOutbox(client, clock: clock, sleep: sleep, directory: directory))
    }

    private func makeOutbox(_ client: Client, clock: OutboxTestClock = .init(), sleep: HeldSleep = .init(),
                            directory: URL? = nil) -> RoomPostOutbox {
        RoomPostOutbox(directory: directory, now: { clock.now }, sleep: { await sleep.sleep($0) }) { key in
            key == computer ? .init(client: client, name: "Studio") : nil
        }
    }

    private static func hasProblemMark(_ drawing: RoomRowDrawing, for id: String) -> Bool {
        if case .sendProblem(let postID, _) = drawing.graphic { return postID == id }
        return drawing.children.contains { hasProblemMark($0, for: id) }
    }

    @MainActor private final class Client: ManagementClient {
        private let fixture = RoomsFixtureClient()
        var failures: [any Error] = []
        var effect: String?
        var settlement: Result<Data, any Error> = .failure(FedFailure.indeterminateMutation)
        var holdSuccessfulReply: HeldSleep?
        var holdSettlement: HeldSleep?
        private(set) var attempts: [[String: any Sendable]] = []
        private(set) var settledEffects: [String] = []
        private(set) var settledMethods: [String] = []
        private(set) var settlementTimeouts: [Duration] = []
        private(set) var dismissals = 0
        private var echoedSendIDs: [String: String] = [:]
        private var receipts: [String: Data] = [:]
        var sendIDs: [String] { attempts.compactMap { $0["sendId"] as? String } }

        func call(method: String, params: [String: any Sendable]) async throws -> Data {
            let reply = try await fixture.call(method: method, params: params)
            guard method == FedOperation.roomsReadForUser.rawValue, !echoedSendIDs.isEmpty,
                  var read = try JSONSerialization.jsonObject(with: reply) as? [String: Any],
                  var events = read["events"] as? [[String: Any]] else { return reply }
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
            if method == FedOperation.roomsDismissRejected.rawValue { dismissals += 1 }
            guard method == FedOperation.roomsPost.rawValue else {
                return .init(body: try await call(method: method, params: params), effect: nil)
            }
            attempts.append(params)
            if !failures.isEmpty { throw ManagementTrackedCallError(effect: effect, underlying: failures.removeFirst()) }
            let sendId = try #require(params["sendId"] as? String)
            let body: Data
            if let original = receipts[sendId] {
                body = original
            } else {
                body = try await call(method: method, params: params)
                // The live read echoes the request id even if the caller
                // never got the receipt. The generic fixture only has event ids.
                let receipt = try JSONDecoder().decode(RoomWriteReceipt.self, from: body)
                echoedSendIDs[receipt.eventId] = sendId
                receipts[sendId] = body
            }
            await holdSuccessfulReply?.sleep(.seconds(99))
            return .init(body: body, effect: nil)
        }

        func settledOutcome(ofEffect effect: String, method: String, timeout: Duration) async throws -> Data {
            settledEffects.append(effect)
            settledMethods.append(method)
            settlementTimeouts.append(timeout)
            await holdSettlement?.sleep(.seconds(99))
            return try settlement.get()
        }
    }
}
