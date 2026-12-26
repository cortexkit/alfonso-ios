import Foundation
import SwiftUI
import Testing
import UIKit
@testable import Alfonso

/// A drag that takes the keyboard away leaves a short room's posts where the
/// finger has them.
///
/// The transcript keeps clear of the bar by a bottom margin that shrinks as
/// the keyboard goes. In a room whose posts don't fill the screen, the space
/// above the bar grows past the posts partway through the drag. SwiftUI's
/// bottom anchor then sets the posts at the bottom of that space by itself,
/// with a top inset and a new scroll position in one step, dropping the
/// stretch the finger was making: the posts jumped about 76 points.
@MainActor
@Suite(.serialized)
struct RoomKeyboardDragTests: RoomTestWaits {
    private static let roomID = "room_short"

    @Test func roomTitleArrivingAfterTheViewLoadsUpdatesTheNavigationBar() async throws {
        let client = VerifiedWordsClient(reply: try VerifiedWordsSamples.reply("rooms-read-for-user.json"))
        let cacheFolder = FileManager.default.temporaryDirectory.appendingPathComponent("room-title-\(UUID())")
        defer { try? FileManager.default.removeItem(at: cacheFolder) }
        let model = RoomsViewModel(clients: [client], computerKeys: ["room-title"],
            cache: RoomCacheStore(directory: cacheFolder), creatures: AgentCreatureDirectory())
        let roomID = "rm_verified_words"
        let room = RoomScreenController(model: model, roomId: roomID)
        let navigation = UINavigationController(rootViewController: room)
        navigation.loadViewIfNeeded()
        room.loadViewIfNeeded()
        #expect(model.snapshot == nil)
        #expect(navigation.navigationBar.topItem?.title == "Room")

        await model.openRoom(roomID)
        try #require(model.snapshot?.room.title == "Verified words sample")
        #expect(await eventually { navigation.navigationBar.topItem?.title == "Verified words sample" })
        #expect(room.navigationItem.rightBarButtonItem?.accessibilityIdentifier == "room-members")
    }

    #if DEBUG
    @Test func theNewestPostClearsTheBarAcrossKeyboardAndLayoutChanges() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let room = "room_transcript_work"
        let model = RoomsViewModel(client: LongMarkdownRoomClient(room: room))
        await model.openRoom(room)
        let clearance = RoomComposerClearance()
        clearance.resting = 88
        clearance.bottom = 88
        let host = RoomTranscriptController(model: model, roomId: room, clearance: clearance, followsRoom: false)
        let window = UIWindow(windowScene: scene)
        window.frame = scene.screen.bounds
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        try #require(await eventually { Self.scrollView(in: host.view)?.contentSize.height ?? 0 > 1000 })
        let scroll = try #require(Self.scrollView(in: host.view))
        try #require(await eventually { abs(scroll.contentOffset.y - Self.maximumOffset(of: scroll)) < 1 })

        // The bar clearance can jump to the open or closed position on a tap, or move in
        // smaller steps with a drag, including a drag that reverses direction.
        let clearances: [CGFloat] = [389, 88, 148, 228, 308, 389, 308, 228, 148, 88]
        for bottom in clearances {
            clearance.bottom = bottom
            let barTop = window.bounds.maxY - bottom
            var insetChanges: [CGFloat] = []
            let observation = scroll.observe(\.contentInset, options: [.old, .new]) { _, change in
                MainActor.assumeIsolated {
                    if let next = change.newValue?.bottom, next != change.oldValue?.bottom {
                        insetChanges.append(next)
                    }
                }
            }
            defer { observation.invalidate() }
            for _ in 0..<4 {
                host.view.setNeedsLayout()
                host.view.layoutIfNeeded()
                scroll.setNeedsLayout()
                scroll.layoutIfNeeded()
                let maximum = Self.maximumOffset(of: scroll)
                scroll.setContentOffset(CGPoint(x: 0, y: maximum - 40), animated: false)
                scroll.setContentOffset(CGPoint(x: 0, y: maximum), animated: false)
                let end = scroll.convert(CGPoint(x: 0, y: scroll.contentSize.height), to: window).y
                #expect(end <= barTop + 1, "the end at \(end) is under the bar at \(barTop)")
                #expect(abs(scroll.adjustedContentInset.bottom - bottom) < 1)
                try await Task.sleep(for: .milliseconds(16))
            }
            #expect(insetChanges.isEmpty, "layout rewrote the inset while clearance stayed at \(bottom): \(insetChanges)")
        }
    }

    private static func maximumOffset(of scroll: UIScrollView) -> CGFloat {
        scroll.contentSize.height + scroll.adjustedContentInset.bottom - scroll.bounds.height
    }

    @Test func movingTheBarAndScrollingPastTheNewestMarkerDoNotRebuildPosts() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let room = "room_transcript_work"
        let model = RoomsViewModel(client: LongMarkdownRoomClient(room: room))
        await model.openRoom(room)
        try #require(model.events.count == 150)

        let clearance = RoomComposerClearance()
        clearance.resting = 88
        clearance.bottom = 88
        let control = RoomTranscriptControl()
        var postBuilds = 0
        control.postCardDidBuildForTesting = { postBuilds += 1 }
        let host = RoomTranscriptController(model: model, roomId: room, clearance: clearance,
            control: control, followsRoom: false)
        let window = UIWindow(windowScene: scene)
        window.frame = scene.screen.bounds
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        let found = await eventually { Self.scrollView(in: host.view)?.contentSize.height ?? 0 > 1000 }
        let scroll = try #require(found ? Self.scrollView(in: host.view) : nil)
        func newestOffset() -> CGFloat {
            scroll.contentSize.height + scroll.adjustedContentInset.bottom - scroll.bounds.height
        }
        try #require(await eventually { abs(scroll.contentOffset.y - newestOffset()) < 1 })
        try await Task.sleep(for: .milliseconds(100))
        try #require(postBuilds >= RoomRenderWindow.initialPosts, "the probe must see the initial post build")

        // Check the moving inset and the pinned post as well as the work count.
        let steps: [CGFloat] = [92, 96, 100, 104, 108, 104, 100, 96, 92, 88]
        for bottom in steps {
            postBuilds = 0
            clearance.bottom = bottom
            try #require(await eventually { abs(scroll.adjustedContentInset.bottom - bottom) < 1 })
            try await Task.sleep(for: .milliseconds(32))
            #expect(abs(scroll.contentOffset.y - newestOffset()) < 1,
                    "the newest post drifted from the bar at clearance \(bottom)")
            #expect(postBuilds == 0, "clearance \(bottom) rebuilt \(postBuilds) post cards")
        }

        for away in [true, false] {
            postBuilds = 0
            scroll.setContentOffset(CGPoint(x: 0, y: newestOffset() - (away ? 700 : 0)), animated: false)
            try #require(await eventually { control.awayFromNewest == away })
            try await Task.sleep(for: .milliseconds(32))
            #expect(postBuilds == 0, "a newest-marker visibility change rebuilt \(postBuilds) post cards")
        }
    }

    #endif

    /// The room opens with the keyboard down, its content at least as tall as
    /// the space above the bar. Then the keyboard's part of the clearance
    /// comes and goes in steps, as a drag takes it; the transcript neither
    /// gains a top inset nor changes its content height at any step.
    @Test func aShortRoomNeitherRealignsNorResizesAsTheKeyboardGoes() async throws {
        let scene = try #require(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let model = RoomsViewModel(client: ShortRoomClient(roomID: Self.roomID))
        await model.openRoom(Self.roomID)
        #expect(model.events.count == 4, "setup: the room's posts weren't read")

        let clearance = RoomComposerClearance()
        clearance.resting = 88
        clearance.bottom = 88
        let host = RoomTranscriptController(model: model, roomId: Self.roomID, clearance: clearance)
        let window = UIWindow(windowScene: scene)
        window.frame = scene.screen.bounds
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true }

        let found = await eventually { Self.scrollView(in: host.view)?.contentSize.height ?? 0 > 0 }
        let scrollView = try #require(found ? Self.scrollView(in: host.view) : nil, "setup: no transcript drawn")
        func visible() -> CGFloat {
            scrollView.bounds.height - scrollView.adjustedContentInset.top - scrollView.adjustedContentInset.bottom
        }
        let filled = await eventually { scrollView.contentSize.height >= visible() - 0.5 }
        #expect(filled, """
            with the keyboard down the room's content (\(scrollView.contentSize.height)) is shorter \
            than the space above the bar (\(visible())), so the bottom anchor places it
            """)

        // The keyboard rises, as a tap in the field raises it.
        clearance.bottom = 520
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(100))
        #expect(scrollView.contentSize.height > visible(),
                "setup: the room's posts must outgrow the space with the keyboard up")

        let insetAtStart = scrollView.adjustedContentInset.top
        let heightAtStart = scrollView.contentSize.height
        for bottom in stride(from: CGFloat(510), through: 88, by: -10) {
            clearance.bottom = bottom
            host.view.setNeedsLayout()
            host.view.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(16))
            #expect(scrollView.adjustedContentInset.top == insetAtStart,
                    "the transcript gained a top inset with \(bottom) points kept clear")
            #expect(scrollView.contentSize.height == heightAtStart,
                    "the transcript's height changed with \(bottom) points kept clear")
        }
    }

    /// A short room's posts are padded to the space above the bar as it is
    /// with the keyboard down. Check that the layout pads before the first
    /// row and gets its minimum space from the resting bar, not the moving one.
    @Test func aShortRoomIsPaddedToItsRestingSpace() throws {
        let frame = "var y = max(0, restingSpace - total)"
        let measure = "let space = max(0, collection.bounds.height - clearance.resting)"
        let apply = "restingSpace = space"
        func padded(_ source: String) -> Bool {
            source.contains(frame) && source.contains(measure) && source.contains(apply)
        }
        let body = [frame, measure, apply].joined(separator: "\n")
        #expect(padded(body))
        #expect(!padded(body.replacingOccurrences(of: frame, with: "")),
                "the check passes a body with no padding")
        #expect(!padded(body.replacingOccurrences(of: "clearance.resting", with: "clearance.bottom")),
                "the check passes a padding that follows the keyboard")

        let rooms = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Alfonso/Rooms")
        let source = try String(contentsOf: rooms.appendingPathComponent("RoomTranscriptController.swift"), encoding: .utf8)
        let layout = try String(contentsOf: rooms.appendingPathComponent("RoomTranscriptCell.swift"), encoding: .utf8)
        #expect(source.contains("class RoomTranscriptController"), "the scan didn't reach the room transcript")
        #expect(layout.contains("class RoomRowsLayout"), "the scan didn't reach the room row layout")
        #expect(padded(source + layout), "a short room's posts aren't padded to the space above the bar with the keyboard down")
    }

    /// A transcript pinned to the safe area or keyboard loses height as the
    /// keyboard moves. The transcript stays pinned to the view itself.
    @Test func theRoomScreenReachesTheBottomEdgeKeyboardOrNot() throws {
        let bottom = "surface.bottomAnchor.constraint(equalTo: view.bottomAnchor)"
        func reachesBottom(_ source: String) -> Bool {
            source.contains(bottom)
        }
        #expect(reachesBottom(bottom))
        for guide in ["safeAreaLayoutGuide", "keyboardLayoutGuide"] {
            #expect(!reachesBottom(bottom.replacingOccurrences(of: "view.bottomAnchor", with: "view.\(guide).bottomAnchor")))
        }

        let source = try String(contentsOf: URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Alfonso/Rooms/RoomScreenController.swift"), encoding: .utf8)
        #expect(source.contains("class RoomScreenController"), "the scan didn't reach the room screen")
        #expect(reachesBottom(source), "the room screen doesn't reach the bottom edge whether or not the keyboard is up")
    }

    private static func scrollView(in view: UIView) -> UIScrollView? {
        if let scroll = view as? UIScrollView { return scroll }
        for subview in view.subviews {
            if let found = scrollView(in: subview) { return found }
        }
        return nil
    }
}

#if DEBUG
private struct LongMarkdownRoomClient: ManagementClient {
    let room: String
    static let members = ["mason", "athena", "alfonso", "daedalus"]

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        let info: [String: Any] = ["roomId": room, "title": "#release-notes", "state": "active", "mode": "channel"]
        switch method {
        case FedOperation.roomsListForUser.rawValue:
            return try JSONSerialization.data(withJSONObject: ["rooms": [["room": info, "headSeq": 150]]])
        case FedOperation.roomsAck.rawValue:
            return Data("{}".utf8)
        case FedOperation.roomsReadForUser.rawValue:
            break
        default:
            throw ManagementCallError(message: "\(method): not served")
        }
        let members = Self.members
        let events: [[String: Any]] = (1...150).map { seq in
            let name = members[(seq / 3) % members.count]
            let text = """
                **Release update \(seq)** — @\(members[(seq + 1) % 4]) reviewed `composer.anchor` and `scroll_height`. The fleet has picked up the new build, but keep checking cold launches and resumes while the new records reach each phone.

                1. Check `frames/p95` on the first pass; the expected range is **4–8 ms** after the warmup.
                2. Verify the transcript still follows the newest post and reply chips scroll into view.
                3. Compare to `baseline.json`. Report anomalous runs on the board so the next reader has the full context.

                The current build held steady across watch reconnects. Repeat the run with Dynamic Type before we sign off, and keep the prior build pinned until the next cycle.

                ```swift
                coordinator.consume(snapshot: next)
                ```
                """
            return ["seq": seq, "kind": "post", "author": ["kind": "member", "harness": name, "sessionId": "agent-\(name)"],
                    "body": ["text": text], "createdAt": 1_790_000_000_000 + seq * 60_000]
        }
        let snapshot: [String: Any] = ["room": info, "headSeq": 150, "members": members.map {
            ["identity": ["harness": $0, "sessionId": "agent-\($0)"], "displayName": $0.capitalized, "role": "agent"]
        }]
        return try JSONSerialization.data(withJSONObject: ["snapshot": snapshot, "events": events, "servedSeq": 150])
    }
}
#endif

/// Serves one meeting with four short posts by two agents: taller than the
/// space above the bar with the keyboard up, shorter than it with the
/// keyboard down. Lists it and takes its read marks too, so no failed call
/// puts a banner over the transcript partway through a test.
private struct ShortRoomClient: ManagementClient {
    let roomID: String

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        switch method {
        case FedOperation.roomsReadForUser.rawValue:
            break
        case FedOperation.roomsListForUser.rawValue:
            return try JSONSerialization.data(withJSONObject: ["rooms": [
                ["room": ["roomId": roomID, "state": "active", "mode": "meeting"], "headSeq": 4],
            ]])
        case FedOperation.roomsAck.rawValue:
            return try JSONSerialization.data(withJSONObject: [String: Any]())
        default:
            throw ManagementCallError(message: "\(method): not served")
        }
        let mason: [String: Any] = ["kind": "member", "harness": "mason", "sessionId": "agent-mason"]
        let athena: [String: Any] = ["kind": "member", "harness": "athena", "sessionId": "agent-athena"]
        let now = Int64(Date().timeIntervalSince1970 * 1_000)
        let texts = [
            "The fix is verified and the canary has been quiet for two hours.",
            "Agreed. Ready to ship when the human signs off.",
            "The release notes are drafted and attached to the board.",
            "Rollback plan is the previous build, already pinned.",
        ]
        let events: [[String: Any]] = texts.enumerated().map { index, text in
            [
                "seq": index + 1,
                "kind": "post",
                "author": index % 2 == 0 ? mason : athena,
                "body": ["text": text],
                "createdAt": now - Int64(5 - index) * 60_000,
            ]
        }
        let reply: [String: Any] = [
            "snapshot": [
                "room": ["roomId": roomID, "title": "Release go/no-go", "state": "active", "mode": "meeting"],
                "members": [
                    ["identity": ["harness": "mason", "sessionId": "agent-mason"], "displayName": "Mason", "role": "agent"],
                    ["identity": ["harness": "athena", "sessionId": "agent-athena"], "displayName": "Athena", "role": "agent"],
                ],
                "headSeq": 4,
            ],
            "events": events,
            "servedSeq": 4,
        ]
        return try JSONSerialization.data(withJSONObject: reply)
    }
}
