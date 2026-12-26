import Foundation

/// The part of a room's transcript the screen draws.
///
/// The transcript lays out every post it draws, in a plain stack rather than
/// a lazy one. A lazy stack measures only the posts near the screen and
/// estimates the rest, and on iOS 26 a room opened at its newest post could
/// settle below every post it drew, on blank paper, until a scroll made the
/// stack measure again. Measuring every post a room holds, 150 when it opens
/// and more with each earlier page, would make opening a room slow. So the
/// transcript draws the newest posts and adds older ones a block at a time as
/// the reader scrolls up to them. Only when every post the phone holds is
/// drawn does the transcript offer to read earlier posts from the computer.
///
/// The window is pinned by the sequence number of its oldest drawn event, not
/// by a count, so posts arriving at the bottom never push a drawn post off
/// the top.
struct RoomRenderWindow: Equatable, Sendable {
    /// The sequence number of the oldest drawn event, or nil before the first
    /// draw.
    private(set) var floorSeq: UInt64?

    /// How many of the newest posts a room draws when it opens: several
    /// screens, so the reader can scroll a while before more are added.
    static let initialPosts = 40
    /// How many older posts each arrival at the top adds.
    static let growthPosts = 40

    init() {}

    private init(floorSeq: UInt64) {
        self.floorSeq = floorSeq
    }

    /// The window for `events`. The first draw pins it at the newest
    /// `initialPosts` posts. A floor outside the events held, as when a newer
    /// page replaced the posts, pins it again the same way.
    func resolved(for events: [RoomEvent]) -> Self {
        guard let first = events.first, let last = events.last else { return self }
        if let floorSeq, floorSeq >= first.seq, floorSeq <= last.seq { return self }
        let start = Self.start(keepingPosts: Self.initialPosts, before: events.endIndex, in: events)
        return Self(floorSeq: events[start].seq)
    }

    /// The events drawn.
    func drawn(from events: [RoomEvent]) -> ArraySlice<RoomEvent> {
        events[startIndex(in: events)...]
    }

    /// Whether `events` holds events older than the oldest one the window
    /// draws.
    func hidesOlderEvents(in events: [RoomEvent]) -> Bool {
        startIndex(in: events) > 0
    }

    /// The window once the reader reaches the top of what it draws: up to
    /// `growthPosts` older posts more.
    func grown(in events: [RoomEvent]) -> Self {
        let start = startIndex(in: events)
        guard start > 0 else { return self }
        return Self(floorSeq: events[Self.start(keepingPosts: Self.growthPosts, before: start, in: events)].seq)
    }

    /// The window grown to draw the event numbered `seq`, as when the reader
    /// taps the quote of an older post to go to it.
    func including(_ seq: UInt64, in events: [RoomEvent]) -> Self {
        guard let floorSeq, seq < floorSeq, events.contains(where: { $0.seq == seq }) else { return self }
        return Self(floorSeq: seq)
    }

    /// Where the drawn events begin: the first event at or after the floor.
    private func startIndex(in events: [RoomEvent]) -> Int {
        guard let floorSeq else { return 0 }
        return events.firstIndex { $0.seq >= floorSeq } ?? events.count
    }

    /// The index at which `count` posts end at `end`, counting back from it:
    /// the index of the `count`th post before `end`, or 0 when fewer are held.
    private static func start(keepingPosts count: Int, before end: Int, in events: [RoomEvent]) -> Int {
        var posts = 0
        var index = end
        while index > 0 {
            index -= 1
            guard events[index].beat == .post else { continue }
            posts += 1
            if posts == count { return index }
        }
        return 0
    }
}
