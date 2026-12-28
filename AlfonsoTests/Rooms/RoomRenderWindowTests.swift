import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Which of a room's posts the transcript draws: the newest forty when it
/// opens, forty more each time the reader reaches the top of them, pinned by
/// sequence number so new posts never push drawn ones off the top.
struct RoomRenderWindowTests {
    private static func posts(_ seqs: ClosedRange<Int>) -> [RoomEvent] {
        seqs.map { RoomEvent(seq: UInt64($0), kind: "post") }
    }

    private static func drawnSeqs(_ window: RoomRenderWindow, _ events: [RoomEvent]) -> [UInt64] {
        window.drawn(from: events).map(\.seq)
    }

    @Test func aRoomOpensDrawingItsNewestFortyPosts() {
        let events = Self.posts(1...150)
        let window = RoomRenderWindow().resolved(for: events)
        #expect(Self.drawnSeqs(window, events) == Array(111...150))
        #expect(window.hidesOlderEvents(in: events))
    }

    /// Reactions and room events don't count toward the forty: the window
    /// counts posts, the rows that take room on screen.
    @Test func onlyPostsCountTowardTheWindow() {
        var events: [RoomEvent] = []
        for seq in 1...120 {
            events.append(RoomEvent(seq: UInt64(seq), kind: seq.isMultiple(of: 2) ? "post" : "signal"))
        }
        let drawn = RoomRenderWindow().resolved(for: events).drawn(from: events)
        #expect(drawn.filter { $0.beat == .post }.count == RoomRenderWindow.initialPosts)
        #expect(drawn.first?.seq == 42, "the window began at \(drawn.first?.seq ?? 0), not at its 40th post")
    }

    @Test func newPostsArriveWithoutPushingDrawnOnesOff() {
        let opened = Self.posts(1...150)
        let window = RoomRenderWindow().resolved(for: opened)
        let later = Self.posts(1...160)
        #expect(window.resolved(for: later) == window, "a new post moved the window")
        #expect(Self.drawnSeqs(window.resolved(for: later), later) == Array(111...160))
    }

    @Test func reachingTheTopDrawsFortyOlderPosts() {
        let events = Self.posts(1...150)
        let opened = RoomRenderWindow().resolved(for: events)
        let grown = opened.grown(in: events)
        #expect(Self.drawnSeqs(grown, events) == Array(71...150))
        let all = grown.grown(in: events).grown(in: events)
        #expect(Self.drawnSeqs(all, events) == Array(1...150))
        #expect(!all.hidesOlderEvents(in: events), "a window drawing every held post still hides some")
        #expect(all.grown(in: events) == all, "growing past the first post moved the window")
    }

    @Test func aRoomWithFewPostsDrawsThemAll() {
        let events = Self.posts(1...12)
        let window = RoomRenderWindow().resolved(for: events)
        #expect(Self.drawnSeqs(window, events) == Array(1...12))
        #expect(!window.hidesOlderEvents(in: events))
    }

    /// A newer page replacing posts more than a page behind starts above the
    /// floor; drawing all of it would measure every post at once.
    @Test func aNewerPageReplacingThePostsPinsTheWindowAgain() {
        let window = RoomRenderWindow().resolved(for: Self.posts(1...150))
        let replaced = Self.posts(501...650)
        #expect(Self.drawnSeqs(window.resolved(for: replaced), replaced) == Array(611...650))
    }

    /// A floor beyond every event held, as when the room's log started over
    /// with lower numbers, would draw nothing.
    @Test func aFloorBeyondEveryHeldEventPinsTheWindowAgain() {
        let window = RoomRenderWindow().resolved(for: Self.posts(901...1_000))
        let restarted = Self.posts(1...60)
        #expect(Self.drawnSeqs(window.resolved(for: restarted), restarted) == Array(21...60))
    }

    /// An earlier page read from the computer arrives above the drawn posts
    /// and stays hidden until the reader scrolls up to it.
    @Test func anEarlierPageArrivesAboveTheDrawnPosts() {
        let window = RoomRenderWindow().resolved(for: Self.posts(151...300))
        let withEarlier = Self.posts(1...300)
        let resolved = window.resolved(for: withEarlier)
        #expect(Self.drawnSeqs(resolved, withEarlier) == Array(261...300))
        #expect(resolved.hidesOlderEvents(in: withEarlier))
    }

    @Test func aQuotedOlderPostIsDrawnFromIt() {
        let events = Self.posts(1...150)
        let window = RoomRenderWindow().resolved(for: events)
        #expect(Self.drawnSeqs(window.including(30, in: events), events) == Array(30...150))
        #expect(window.including(120, in: events) == window, "a drawn post moved the window")
        let partial = Self.posts(51...150)
        let partialWindow = RoomRenderWindow().resolved(for: partial)
        #expect(partialWindow.including(10, in: partial) == partialWindow,
                "a post the phone doesn't hold moved the window")
    }
}
