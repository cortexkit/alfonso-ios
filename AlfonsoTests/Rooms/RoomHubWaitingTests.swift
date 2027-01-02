import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@Suite(.serialized) @MainActor
struct RoomHubWaitingTests {
    private static let roomID = "rm_shared_release"
    private static let computer = "Studio"
    private static let examples = [
        ("not_set_up", "Studio has no main computer yet. Shared rooms wait for one."),
        ("unreachable", "Studio can't reach your main computer. Shared rooms wait until it can."),
        ("moving", "Another computer is becoming your main computer. Shared rooms wait until that's done."),
    ]
    private static let waiting = "Waiting for your main computer"

    @Test func pinnedStatesReachTheListRoomAndPendingWrites() async throws {
        let client = SharedRoomsClient()
        let model = RoomsViewModel(clients: [client], computerNames: [Self.computer])
        for (state, sentence) in Self.examples {
            client.replies[.roomsListForUser] = try Self.reply("\(state)-list")
            client.replies[.roomsReadForUser] = try Self.reply("\(state)-read")
            await model.refreshRooms()
            await model.openRoom(Self.roomID)
            #expect(model.listHubLines.map(\.text) == [sentence])
            #expect(RoomScreenController.composerState(of: model).hubLine == sentence)
            #expect(RoomScreenController.composerState(of: model).mayPost)
            #expect(model.pendingPosts.first?.statusLine == Self.waiting)
            #expect(model.pendingCreations.first?.statusLine == Self.waiting)
            #expect(model.pendingPosts.first?.write.waiting?.rawValue == state)
            #expect(model.pendingCreations.first?.create.waiting?.rawValue == state)
        }
    }

    @Test func healthyAndUnknownStatesStayDistinct() async throws {
        let client = SharedRoomsClient()
        let model = RoomsViewModel(clients: [client], computerNames: [Self.computer])
        client.replies[.roomsReadForUser] = try Self.reply("healthy-read")
        await model.openRoom(Self.roomID)
        #expect(model.roomHubLine == nil)
        #expect(model.pendingPosts.first?.statusLine == "Sending…")
        client.replies[.roomsReadForUser] = try Self.reply("unknown-state-fixture")
        await model.refreshOpenRoom()
        #expect(model.roomHubLine == "Shared rooms are waiting for your main computer.")
        #expect(model.pendingPosts.first?.statusLine == Self.waiting)
        #expect(model.pendingPosts.first?.write.waiting?.rawValue == "fictional")

        let list = try Self.object(Self.reply("moving-list"))
        let unknown = try Self.object(Self.reply("unknown-state-fixture"))
        client.replies[.roomsListForUser] = try Self.bytes(list.merging(["hub": try #require(unknown["hub"])]) { _, hub in hub })
        await model.refreshRooms()
        #expect(model.listHubLines.map(\.text) == ["Shared rooms are waiting for your main computer."])
    }

    @Test func listLinesFollowPairedComputerOrderAndDoNotCarryIntoLocalRoom() async throws {
        let first = SharedRoomsClient()
        let second = SharedRoomsClient()
        let model = RoomsViewModel(clients: [first, second], computerNames: ["Studio", "Library"])
        first.replies[.roomsListForUser] = try Self.reply("unreachable-list")
        second.replies[.roomsListForUser] = try Self.reply("not_set_up-list")
        await model.refreshRooms()
        #expect(model.listHubLines.map(\.text) == [
            Self.examples[1].1, "Library has no main computer yet. Shared rooms wait for one.",
        ])
        let localID = "rm_local_hub_state"
        let local = try #require(model.rooms.first { $0.id == localID })
        let list = try Self.object(Self.reply("unreachable-list"))
        let rows = try #require(list["rooms"] as? [[String: Any]])
        let localRoom = try #require(rows.compactMap { $0["room"] as? [String: Any] }
            .first { $0["roomId"] as? String == local.id })
        // The list sample includes a local room, but does not capture its read.
        let read = try Self.bytes(["snapshot": ["room": localRoom, "headSeq": 1], "servedSeq": 1, "canPost": true])
        // Both list it, and the one that answered first serves it.
        first.replies[.roomsReadForUser] = read
        second.replies[.roomsReadForUser] = read
        await model.openRoom(local.id)
        #expect(model.snapshot?.room.roomId == localID)
        #expect(model.roomHubLine == nil)
        #expect(model.pendingPosts.isEmpty)
    }

    @Test func aWatchTriggeredReadClearsEachHubLineAndPendingLabel() async throws {
        let client = HubWatchClient()
        let model = RoomsViewModel(clients: [client], computerNames: [Self.computer], listNoticeReadGap: .zero)
        client.replies[.roomsListForUser] = try Self.reply("unreachable-list")
        client.replies[.roomsReadForUser] = try Self.reply("unreachable-read")
        var healthyList = try Self.object(Self.reply("unreachable-list"))
        try Self.removeWaiting(from: &healthyList)
        let healthyRead = try Self.reply("healthy-read")
        var listNotice = try Self.object(SharedRoomsSamples.notice("rooms-operator-hub-v1/unreachable-list-watch"))
        var postsNotice = try Self.object(SharedRoomsSamples.notice("rooms-operator-hub-v1/unreachable-read-watch"))
        try Self.removeWaiting(from: &listNotice)
        try Self.removeWaiting(from: &postsNotice)
        let listRecovery = try Self.bytes(listNotice)
        let postsRecovery = try Self.bytes(postsNotice)
        await model.refreshRooms()
        await model.openRoom(Self.roomID)
        #expect(model.listHubLines.map(\.text) == [Self.examples[1].1])
        #expect(model.roomHubLine == Self.examples[1].1)
        let listWatch = Task { await model.runWatches() }
        let postsWatch = Task { await model.followRoom(Self.roomID, interval: .seconds(60)) }
        defer { listWatch.cancel(); postsWatch.cancel() }
        try #require(await WatchTestSupport.eventually { client.watchesOpened == [.roomsWatchForUser, .roomsPostsWatch] })
        client.replies[.roomsListForUser] = try Self.bytes(healthyList)
        client.replies[.roomsReadForUser] = healthyRead
        client.list.send(.notice(listRecovery))
        client.posts.send(.notice(postsRecovery))
        #expect(await WatchTestSupport.eventually {
            model.listHubLines.isEmpty && model.roomHubLine == nil
                && model.pendingPosts.first?.statusLine == "Sending…"
                && model.pendingCreations.first?.statusLine == "Creating…"
        })
        listWatch.cancel()
        postsWatch.cancel()
        await listWatch.value
        await postsWatch.value
    }

    @Test func inviteAndLeaveReturnToSendingAndLeaveOnlySucceedsAfterCommit() async throws {
        let client = SharedRoomsClient()
        let model = RoomsViewModel(clients: [client], computerNames: [Self.computer])
        client.replies[.roomsReadForUser] = try Self.withLifecycleWrites(waiting: nil, includeLeave: false)
        client.replies[.roomsLeave] = try Self.bytes(["roomId": Self.roomID, "eventId": "leave-hub", "state": "sending"])
        await model.openRoom(Self.roomID)
        let lifecycle = RoomLifecycleControls(model: model, changed: {})
        lifecycle.complete(.leave)
        try #require(await WatchTestSupport.eventually { model.pendingLeaveStatus == "Sending…" })
        #expect(lifecycle.state.result == nil)
        client.replies[.roomsReadForUser] = try Self.withLifecycleWrites(waiting: "unreachable")
        await model.refreshOpenRoom()
        #expect(model.pendingLeaveStatus == Self.waiting)
        #expect(model.invitingMembers.first?.status == "Adding ALE · Waiting for your main computer")
        #expect(lifecycle.state.result == nil)
        client.replies[.roomsReadForUser] = try Self.withLifecycleWrites(waiting: nil)
        await model.refreshOpenRoom()
        #expect(model.pendingLeaveStatus == "Sending…")
        #expect(model.invitingMembers.first?.status == "Adding ALE…")
        #expect(lifecycle.state.result == nil)
        var committed = try Self.object(Self.reply("healthy-read"))
        committed["events"] = [["seq": 2, "kind": "leave", "eventId": "leave-hub", "createdAt": 1]]
        committed["servedSeq"] = 2
        client.replies[.roomsReadForUser] = try Self.bytes(committed)
        await model.refreshOpenRoom()
        #expect(model.pendingLeaveStatus == nil)
        #expect(lifecycle.state.result == "You left the room.")
    }

    @Test func hubLinesRenderWithoutClippingOrBlockingTaps() async throws {
        let folder = try TestRenders.folder("hub-waiting")
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: scene.screen.bounds.size)
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }

        let client = SharedRoomsClient()
        let model = RoomsViewModel(clients: [client], computerNames: [Self.computer])
        let waitingRead = try Self.reply("unreachable-read")
        var roomOnly = try Self.object(waitingRead)
        roomOnly["pending"] = [] as [Any]
        var combined = roomOnly
        var snapshot = try #require(combined["snapshot"] as? [String: Any])
        var room = try #require(snapshot["room"] as? [String: Any])
        room["hubFault"] = "gapped"
        snapshot["room"] = room
        combined["snapshot"] = snapshot
        client.replies[.roomsListForUser] = try Self.reply("unreachable-list")
        await model.refreshRooms()

        for (style, appearance) in [(UIUserInterfaceStyle.light, "light"), (.dark, "dark")] {
            window.overrideUserInterfaceStyle = style
            for (category, size) in [(UIContentSizeCategory.large, "default"), (.accessibilityExtraExtraExtraLarge, "axxxl")] {
                window.traitOverrides.preferredContentSizeCategory = category
                func show(_ controller: UIViewController) async throws {
                    window.rootViewController = UINavigationController(rootViewController: controller)
                    window.makeKeyAndVisible()
                    try await Task.sleep(for: .milliseconds(100))
                    window.layoutIfNeeded()
                }
                func check(_ screen: String) throws {
                    let name = "\(screen)-\(appearance)-\(size)"
                    #expect(UIKitComparison.truncations(in: window).isEmpty, "\(name): \(UIKitComparison.truncations(in: window).map(\.description))")
                    if let folder {
                        let capture = try UIKitComparison.capture(window)
                        try capture.png.write(to: folder.appendingPathComponent("\(name).png"))
                    }
                }
                func showRoom(_ data: Data) async throws {
                    client.replies[.roomsReadForUser] = data
                    await model.openRoom(Self.roomID)
                    try await show(RoomScreenController(model: model, roomId: Self.roomID))
                }
                func updateRoom(_ data: Data, until isShown: () -> Bool) async throws {
                    client.replies[.roomsReadForUser] = data
                    await model.refreshOpenRoom()
                    try #require(await WatchTestSupport.eventually {
                        window.layoutIfNeeded()
                        return isShown()
                    }, "the room didn't show its new reading")
                }
                func label(_ text: String) throws -> UILabel {
                    try #require(Self.views(UILabel.self, in: window).first { $0.text == text }, "missing \(text)")
                }

                var opened: String?
                let list = RoomsListController(model: model, isTabVisible: false, openRoom: { opened = $0.roomID })
                list.title = "Rooms"
                try await show(list)
                let listLine = try label(Self.examples[1].1)
                let card = try #require(Self.views(RoomCardView.self, in: window).first)
                #expect(listLine.convert(listLine.bounds, to: window).maxY < card.convert(card.bounds, to: window).minY)
                let cardHit = Self.hit(card, in: window)
                #expect(cardHit === card || cardHit?.isDescendant(of: card) == true)
                card.sendActions(for: .touchUpInside)
                #expect(opened != nil)
                try check("list")

                try await showRoom(Self.bytes(roomOnly))
                let roomLine = try label(Self.examples[1].1)
                let editor = try #require(Self.views(ComposerTextField.self, in: window).first)
                #expect(editor.isEditable)
                #expect(roomLine.convert(roomLine.bounds, to: window).maxY < editor.convert(editor.bounds, to: window).minY)
                let fieldHit = Self.hit(editor, in: window)
                #expect(fieldHit === editor || fieldHit?.isDescendant(of: editor) == true)
                if category == .accessibilityExtraExtraExtraLarge {
                    #expect(roomLine.font.pointSize > 18)
                    #expect(listLine.font.pointSize > 18)
                }
                try check("room")

                try await updateRoom(waitingRead) {
                    UIKitComparison.accessibility(in: window).contains { $0.label?.contains(Self.waiting) == true }
                }
                try check("post")

                try await updateRoom(Self.bytes(combined)) {
                    Self.views(UILabel.self, in: window).contains { $0.text == "This room stopped syncing with your other computers." }
                }
                let bottom = try label(Self.examples[1].1)
                let top = try label("This room stopped syncing with your other computers.")
                #expect(top.convert(top.bounds, to: window).maxY < bottom.convert(bottom.bounds, to: window).minY)
                #expect(Self.views(ComposerTextField.self, in: window).isEmpty)
                try check("out-of-sync")

                let membersClient = SharedRoomsClient()
                membersClient.replies[.roomsReadForUser] = try Self.withLifecycleWrites(waiting: "unreachable")
                let membersModel = RoomsViewModel(clients: [membersClient], computerNames: [Self.computer])
                await membersModel.openRoom(Self.roomID)
                #expect(membersModel.pendingLeaveStatus == Self.waiting)
                try await show(RoomMembersSheet(model: membersModel))
                #expect(Self.views(UILabel.self, in: window).contains { $0.text == Self.waiting })
                try check("leave")
            }
        }
    }

    private static func hit(_ view: UIView, in window: UIWindow) -> UIView? {
        window.hitTest(view.convert(CGPoint(x: view.bounds.midX, y: view.bounds.midY), to: window), with: nil)
    }

    private static func views<T: UIView>(_ type: T.Type, in view: UIView) -> [T] {
        guard !view.isHidden else { return [] }
        return [view as? T].compactMap { $0 } + view.subviews.flatMap { views(type, in: $0) }
    }

    private static func reply(_ name: String) throws -> Data {
        try SharedRoomsSamples.reply("rooms-operator-hub-v1/\(name)")
    }

    private static func object(_ data: Data) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private static func bytes(_ value: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: value)
    }

    private static func removeWaiting(from body: inout [String: Any]) throws {
        body["hub"] = nil
        var pending = try #require(body["pending"] as? [[String: Any]])
        for i in pending.indices { pending[i]["waiting"] = nil }
        body["pending"] = pending
    }

    private static func withLifecycleWrites(waiting: String?, includeLeave: Bool = true) throws -> Data {
        var body = try object(reply(waiting == nil ? "healthy-read" : "unreachable-read"))
        var invite: [String: Any] = ["eventId": "invite-hub", "kind": "invite", "state": "sending",
                                    "invitee": ["displayName": "ALE"]]
        var leave: [String: Any] = ["eventId": "leave-hub", "kind": "leave", "state": "sending"]
        invite["waiting"] = waiting
        leave["waiting"] = waiting
        body["pending"] = includeLeave ? [invite, leave] : [invite]
        return try bytes(body)
    }
}

@MainActor
private final class HubWatchClient: ManagementClient {
    var replies: [FedOperation: Data] = [:]
    let list = ScriptedWatch()
    let posts = ScriptedWatch()
    private(set) var watchesOpened: Set<FedOperation> = []

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        if let operation = FedOperation(rawValue: method), let reply = replies[operation] { return reply }
        throw ManagementCallError(message: "No fixture for \(method)")
    }

    func watch(method: String, params: [String: any Sendable]) async throws -> any ManagementWatch {
        switch FedOperation(rawValue: method) {
        case .roomsWatchForUser: watchesOpened.insert(.roomsWatchForUser); return list
        case .roomsPostsWatch: watchesOpened.insert(.roomsPostsWatch); return posts
        default: throw ManagementWatchEnd(reason: ManagementWatchEnd.notWatch)
        }
    }
}
