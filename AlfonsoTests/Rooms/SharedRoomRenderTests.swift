import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@Suite(.serialized) @MainActor
struct SharedRoomRenderTests {
    @Test func healthyRoomDoesNotBuildNoticeButtonsUntilNeeded() async throws {
        let client = SharedRoomsClient()
        let model = RoomsViewModel(clients: [client], computerNames: ["Studio"])
        let roomID = "rm_damaged_owner"
        let gapped = try SharedRoomsSamples.repair("gapped-read")
        client.replies[.roomsReadForUser] = try Self.healthyCopy(gapped)
        await model.openRoom(roomID)
        let room = RoomScreenController(model: model, roomId: roomID)
        room.loadViewIfNeeded()

        func buttonTitles(in view: UIView) -> [String] {
            let title = (view as? UIButton)?.configuration?.title
            return [title].compactMap { $0 } + view.subviews.flatMap { buttonTitles(in: $0) }
        }
        #expect(buttonTitles(in: room.view).filter { $0 == "Repair" || $0 == "Dismiss" }.isEmpty,
            "Attaching a hidden button does the same construction work as attaching a visible one")

        var damaged = try #require(JSONSerialization.jsonObject(with: gapped) as? [String: Any])
        let refusal = try SharedRoomsSamples.lifecycle("read-lifecycle-rejected")
        let rejected = try #require(JSONSerialization.jsonObject(with: refusal) as? [String: Any])
        damaged["pending"] = rejected["pending"]
        client.replies[.roomsReadForUser] = try JSONSerialization.data(withJSONObject: damaged)
        await model.refreshOpenRoom()
        #expect(await WatchTestSupport.eventually {
            let shown = Self.controls(in: room.view).compactMap { ($0 as? UIButton)?.configuration?.title }
            return shown.contains("Repair") && shown.contains("Dismiss")
        })
    }

    @Test func sharedRoomsInBothAppearancesOnTheRunningDevice() async throws {
        guard let folder = try TestRenders.folder("shared-rooms") else { return }
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let device = scene.traitCollection.userInterfaceIdiom == .pad ? "ipad" : "phone"
        let size = scene.screen.bounds.size
        do {
            for style in [UIUserInterfaceStyle.light, .dark] {
                let appearance = style == .light ? "light" : "dark"
                let window = UIWindow(windowScene: scene)
                window.frame = CGRect(origin: .zero, size: size)
                window.overrideUserInterfaceStyle = style
                defer { window.isHidden = true; window.rootViewController = nil }

                func save(_ name: String) async throws {
                    try await Task.sleep(for: .milliseconds(250))
                    window.layoutIfNeeded()
                    let format = UIGraphicsImageRendererFormat()
                    format.scale = 1
                    let image = UIGraphicsImageRenderer(size: size, format: format).image { _ in
                        window.drawHierarchy(in: CGRect(origin: .zero, size: size), afterScreenUpdates: true)
                    }
                    let data = try #require(image.pngData())
                    #expect(data.count > 4_000)
                    try data.write(to: folder.appendingPathComponent("\(name)-\(device)-\(appearance).png"))
                }

                func show(_ controller: UIViewController) {
                    window.rootViewController = controller
                    window.makeKeyAndVisible()
                    controller.view.frame = window.bounds
                    controller.view.layoutIfNeeded()
                }

                func showList(_ model: RoomsViewModel) {
                    let list = RoomsListController(model: model, isTabVisible: false)
                    list.title = "Rooms"
                    let navigation = UINavigationController(rootViewController: list)
                    navigation.navigationBar.prefersLargeTitles = true
                    show(navigation)
                }

                func tap(_ control: UIControl, event: UIControl.Event = .touchUpInside) {
                    let center = control.convert(CGPoint(x: control.bounds.midX, y: control.bounds.midY), to: window)
                    let hit = window.hitTest(center, with: nil)
                    #expect(hit === control || hit?.isDescendant(of: control) == true,
                        "a tap at \(center) cannot reach \(control.accessibilityLabel ?? "the control")")
                    control.sendActions(for: event)
                }

                func dismiss(_ controller: UIViewController) async {
                    await withCheckedContinuation { continuation in
                        controller.dismiss(animated: false) { continuation.resume() }
                    }
                }

                let client = SharedRoomsClient()
                let model = RoomsViewModel(clients: [client], computerNames: ["Studio"])
                let roomID = "rm_shared_release"
                client.replies[.roomsReadForUser] = try SharedRoomsSamples.desktop("rooms-read-shared-committed-a")
                await model.openRoom(roomID)
                let room = RoomScreenController(model: model, roomId: roomID)
                room.title = model.snapshot?.room.title
                show(UINavigationController(rootViewController: room))
                try await save("today-room")

                model.closeRoom(roomID)
                let committed = try Self.withoutFinalPost(SharedRoomsSamples.desktop("rooms-read-shared-committed-a"))
                client.replies[.roomsReadForUser] = try Self.pendingOverTranscript(
                    SharedRoomsSamples.desktop("rooms-read-shared-offline"), transcript: committed)
                await model.openRoom(roomID)
                #expect(model.pendingPosts.first?.write.state == .sending)
                try await save("sending-post")
                client.replies[.roomsReadForUser] = try Self.pendingOverTranscript(
                    SharedRoomsSamples.desktop("rooms-read-rejected-post"), transcript: committed)
                await model.refreshOpenRoom()
                #expect(model.pendingPosts.first?.write.state == .rejected)
                try await save("refused-post")

                client.replies[.roomsListForUser] = try SharedRoomsSamples.lifecycle("list-create-sending")
                await model.refreshRooms()
                showList(model)
                try await save("creating-room")
                let creating = try #require(Self.controls(in: window).first {
                    $0.accessibilityLabel?.hasSuffix(SharedRoomWording.creating) == true
                })
                tap(creating)
                let alert = try #require(window.rootViewController?.presentedViewController as? UIAlertController)
                #expect(alert.title == SharedRoomWording.creatingRoom)
                await dismiss(alert)
                client.replies[.roomsListForUser] = try SharedRoomsSamples.lifecycle("list-create-rejected")
                await model.refreshRooms()
                try await save("refused-create")
                client.replies[.roomsDismissRejected] = try SharedRoomsSamples.lifecycle("rooms-dismiss-rejected-create")
                let dismissCreate = try #require(Self.controls(in: window).first { $0.accessibilityLabel == "Dismiss" })
                tap(dismissCreate)
                #expect(await WatchTestSupport.eventually { model.pendingCreations.isEmpty })

                client.replies[.roomsReadForUser] = try SharedRoomsSamples.lifecycle("read")
                await model.openRoom("<empty-room-id>")
                client.replies[.roomsInvite] = try SharedRoomsSamples.lifecycle("invite")
                _ = await model.invite(SharedRoomsTestsHelpers.candidate("ALE"))
                #expect(model.invitingNames == ["ALE"])
                #expect(model.invitingMembers.first?.author.name == "ALE")
                show(RoomMembersSheet(model: model))
                try await save("inviting-agent")

                client.replies[.roomsListForUser] = try SharedRoomsSamples.repair("gapped-list")
                await model.refreshRooms()
                showList(model)
                try await save("damaged-room-list")

                let leaveHost = RoomMembersSheet(model: model)
                show(leaveHost)
                RoomLifecycleControls.confirmation(kind: .leave, title: model.snapshot?.room.title ?? "Fleet").present(from: leaveHost)
                try await Task.sleep(for: .milliseconds(350))
                try await save("leave-confirmation")
                let leave = try #require(leaveHost.presentedViewController)
                let leaveFrame = leave.view.convert(leave.view.bounds, to: window)
                await dismiss(leave)

                client.replies[.roomsReadForUser] = try SharedRoomsSamples.readWithNamelessInviteRefusal()
                await model.openRoom("<forged-room-id>")
                show(RoomMembersSheet(model: model))
                try await save("refused-invite-and-leave")
                let dismissRefusals = Self.controls(in: window).filter { $0.accessibilityLabel == "Dismiss" }
                try #require(dismissRefusals.count == 2)
                client.replies[.roomsDismissRejected] = try SharedRoomsSamples.desktop("rooms-dismiss-rejected-post")
                for control in dismissRefusals { tap(control) }
                #expect(await WatchTestSupport.eventually { model.pendingLifecycleRefusals.isEmpty })

                client.replies[.roomsReadForUser] = try SharedRoomsSamples.repair("gapped-read")
                await model.openRoom("rm_gapped_copy")
                let damagedRoom = RoomScreenController(model: model, roomId: "rm_gapped_copy")
                damagedRoom.title = model.snapshot?.room.title
                show(UINavigationController(rootViewController: damagedRoom))
                try await save("damaged-room-banner")

                let repair = try #require(Self.repairButton(in: damagedRoom.view))
                tap(repair, event: .primaryActionTriggered)
                try await Task.sleep(for: .milliseconds(350))
                try await save("repair-confirmation")
                let confirmation = try #require(window.rootViewController?.presentedViewController ?? damagedRoom.presentedViewController)
                if device == "ipad" {
                    let repairFrame = confirmation.view.convert(confirmation.view.bounds, to: window)
                    #expect(abs(repairFrame.width - leaveFrame.width) <= 1, "Repair \(repairFrame), Leave \(leaveFrame)")
                    #expect(abs(repairFrame.midX - leaveFrame.midX) <= 1, "Repair \(repairFrame), Leave \(leaveFrame)")
                    #expect(abs(repairFrame.maxY - leaveFrame.maxY) <= 1, "Repair \(repairFrame), Leave \(leaveFrame)")
                }
                await dismiss(confirmation)
                #expect(window.rootViewController?.presentedViewController == nil)
                for file in ["kept-local", "rebuilding-copy", "healthy-refusal", "in-progress"] {
                    client.replies[.roomsReadForUser] = try SharedRoomsSamples.repair("gapped-read")
                    model.closeRoom("rm_gapped_copy")
                    await model.openRoom("rm_gapped_copy")
                    if file == "kept-local" || file == "healthy-refusal" {
                        client.replies[.roomsReadForUser] = try Self.healthyCopy(SharedRoomsSamples.repair("gapped-read"))
                    }
                    if file == "kept-local" || file == "rebuilding-copy" {
                        client.replies[.roomsRepair] = try SharedRoomsSamples.repair(file)
                    } else {
                        client.failures[.roomsRepair] = [try SharedRoomsSamples.error("room-repair-v1/\(file)")]
                    }
                    await model.repairRoom()
                    try await save("repair-\(file)")
                    if file == "rebuilding-copy" || file == "in-progress" {
                        #expect(Self.repairButton(in: damagedRoom.view)?.isHidden == true)
                    }
                }
            }
        }
    }

    private static func controls(in view: UIView) -> [UIControl] {
        guard !view.isHidden else { return [] }
        return [view as? UIControl].compactMap { $0 } + view.subviews.flatMap { controls(in: $0) }
    }

    private static func repairButton(in view: UIView) -> UIButton? {
        if let button = view as? UIButton, button.configuration?.title == "Repair" { return button }
        return view.subviews.lazy.compactMap { repairButton(in: $0) }.first
    }

    private static func withoutFinalPost(_ data: Data) throws -> [[String: Any]] {
        let reply = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let events = try #require(reply["events"] as? [[String: Any]])
        return Array(events.dropLast())
    }

    private static func pendingOverTranscript(_ data: Data, transcript: [[String: Any]]) throws -> Data {
        var reply = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        reply["events"] = transcript
        return try JSONSerialization.data(withJSONObject: reply)
    }

    private static func healthyCopy(_ data: Data) throws -> Data {
        var reply = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        var snapshot = try #require(reply["snapshot"] as? [String: Any])
        var room = try #require(snapshot["room"] as? [String: Any])
        room["hubFault"] = nil
        snapshot["room"] = room
        reply["snapshot"] = snapshot
        reply["canPost"] = true
        reply["canAck"] = true
        return try JSONSerialization.data(withJSONObject: reply)
    }
}
