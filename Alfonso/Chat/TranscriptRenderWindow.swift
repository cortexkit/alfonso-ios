import Foundation

/// The part of a long conversation the chat screen draws.
///
/// The screen measures every row it draws before it shows any of them, and a
/// conversation held on the phone can run to hundreds of rows. Measuring them
/// all took about 400 ms on the main thread. The home screen builds a chat
/// just after the dock comes to rest, so the reader's next flick stuttered.
/// A chat therefore draws its newest rows first and adds older ones a block at
/// a time as the reader scrolls up to them. Once few held rows remain above
/// the drawn ones, the computer is asked for older messages, so its page is
/// back before the reader reaches the top.
///
/// The window is pinned by its oldest row, not by a count: by the row itself
/// while the rows still hold it, and by its time once they don't. While the
/// reader is scrolled up, new rows arriving at the bottom never push a drawn
/// row off the top, and a row that goes away, as when the reader hides tool
/// calls, doesn't lose the window's place. The row itself comes first because
/// rows' times needn't follow their order: a call line carries its call's
/// start, which can be earlier than the messages above it, and the first row
/// at or after such a time can be the conversation's first.
///
/// When the chat redraws every row for a reader following the newest, as for
/// a new level, the window can start again from the newest `initialCount` rows
/// once it holds more than `followingCount` (`resolved(for:followingNewest:)`).
/// Every drawn row costs each later update of the list, and a level that shows
/// more rows per message would keep every row since the floor: several times
/// as many. Rows that far above the screen are kept only for a scroll the
/// reader hasn't started, and scrolling up to them draws them again a block at
/// a time.
struct TranscriptRenderWindow: Equatable, Sendable {
    /// When the oldest drawn row was written, or nil before the first draw.
    private(set) var floorMs: Int64?
    /// The oldest drawn row, while the window is pinned to one.
    private var floorRow: FloorRow?
    /// Whether every row is drawn, including older ones the computer sends later.
    private(set) var drawsEverything = false

    /// How many of the newest rows a chat draws when it opens. Enough to fill
    /// several screens, so the reader can scroll a while before more are added.
    static let initialCount = 40
    /// How many older rows each arrival at the top adds.
    static let growthCount = 40
    /// The most rows drawn while the reader follows the newest.
    static let followingCount = 3 * initialCount
    /// The computer is asked for older messages once fewer held rows than this
    /// remain above the drawn ones: two more blocks for the reader to scroll
    /// through while the page travels.
    static let computerLeadCount = 2 * growthCount

    init() {}

    /// A window that draws every row, including older ones the computer
    /// sends later.
    static let everything = Self(floorMs: nil, floorRow: nil, drawsEverything: true)

    private init(floorMs: Int64?, floorRow: FloorRow?, drawsEverything: Bool) {
        self.floorMs = floorMs
        self.floorRow = floorRow
        self.drawsEverything = drawsEverything
    }

    /// A row the window starts at, found again by its id. Rows are compared
    /// by time first, so an id is built only for a row of the same time.
    private struct FloorRow: Equatable, Sendable {
        let id: String
        let stampMs: Int64?

        init(_ entry: AlfonChatEntry) {
            id = entry.id
            stampMs = AlfonChatViewController.entryStampMs(entry)
        }

        func matches(_ entry: AlfonChatEntry) -> Bool {
            AlfonChatViewController.entryStampMs(entry) == stampMs && entry.id == id
        }
    }

    /// The window for this conversation: pinned at the first draw, and topped up
    /// to `initialCount` rows whenever fewer than that are drawn, as when older
    /// turns arrive above a short first draw.
    func resolved(for folded: [AlfonChatEntry]) -> Self {
        guard !drawsEverything, !folded.isEmpty else { return self }
        let start = min(startIndex(in: folded), max(0, folded.count - Self.initialCount))
        return Self.pinned(at: start, in: folded)
    }

    /// `resolved(for:)`, started again from the newest `initialCount` rows when
    /// the reader follows the newest and the window would draw more than
    /// `followingCount`.
    func resolved(for folded: [AlfonChatEntry], followingNewest: Bool) -> Self {
        let window = resolved(for: folded)
        let start = window.startIndex(in: folded)
        guard followingNewest, folded.count - start > Self.followingCount else { return window }
        // Pinned at the nearest message at or above the newest
        // `initialCount` rows. A level's call and stretch lines can carry no
        // time, or the time of a call, which needn't follow the messages'
        // order; pinned to one of those, the window could start higher than it
        // does now. It only ever starts lower.
        guard let floor = folded[start...(folded.count - Self.initialCount)].lastIndex(where: {
            if case .fold = $0 { return false }
            return AlfonChatViewController.entryStampMs($0) != nil
        }) else { return window }
        let pinned = Self.pinned(at: floor, in: folded)
        return pinned.startIndex(in: folded) > start ? pinned : window
    }

    /// The rows drawn.
    func drawn(from folded: [AlfonChatEntry]) -> [AlfonChatEntry] {
        guard !drawsEverything else { return folded }
        return Array(folded[startIndex(in: folded)...])
    }

    /// A quote can point to a held row above the drawn window.
    func including(_ index: Int, in folded: [AlfonChatEntry]) -> Self {
        guard !drawsEverything, index < startIndex(in: folded) else { return self }
        return Self.pinned(at: index, in: folded)
    }

    /// The window once the reader comes near the top of what it draws, and
    /// whether the computer should now be asked for older messages: once fewer
    /// than `computerLeadCount` held rows remain above the window.
    ///
    /// `olderMayArrive` says the computer may still hold older messages. While
    /// it may, the window never switches to drawing everything: it stays pinned
    /// at the first held row, so a page that arrives waits above the drawn rows
    /// until the reader scrolls up to it, instead of being drawn at once while
    /// they scroll.
    func grown(in folded: [AlfonChatEntry], olderMayArrive: Bool) -> (window: Self, asksComputer: Bool) {
        let everything = Self.everything
        guard !drawsEverything else { return (self, olderMayArrive) }
        let start = startIndex(in: folded)
        guard start > 0 else { return (olderMayArrive ? self : everything, olderMayArrive) }
        let target = max(0, start - Self.growthCount)
        let asksComputer = olderMayArrive && target < Self.computerLeadCount
        if target == 0, !olderMayArrive { return (everything, false) }
        let grown = Self.pinned(at: target, in: folded)
        // No row from the new start down has a time to keep the window's
        // place by, should its row go: draw every row, as when the window
        // reaches the first row.
        guard grown.startIndex(in: folded) < start else { return (everything, olderMayArrive) }
        return (grown, asksComputer)
    }

    /// Where the drawn rows begin: the window's own row while the rows hold
    /// it, else the first row written at or after the floor. Rows without a
    /// time above that point stay hidden with the older rows. This device's
    /// own messages are never hidden: a message the phone is still sending
    /// sits where it was written, possibly far above the newest rows, and the
    /// reader has to see it.
    func startIndex(in folded: [AlfonChatEntry]) -> Int {
        if drawsEverything { return 0 }
        let start: Int
        // Searched from the newest: the window's row is usually a few blocks
        // above it.
        if let floorRow, let index = folded.lastIndex(where: floorRow.matches) {
            start = index
        } else if let floorMs {
            start = folded.firstIndex { entry in
                AlfonChatViewController.entryStampMs(entry).map { $0 >= floorMs } ?? false
            } ?? folded.count
        } else {
            start = max(0, folded.count - Self.initialCount)
        }
        let firstOwnMessage = folded.firstIndex { entry in
            if case .sent = entry { return true }
            return false
        } ?? folded.count
        return min(start, firstOwnMessage)
    }

    /// Whether the window starts at the row at `index`, so a start found
    /// earlier for the same rows still holds.
    func startsAt(_ index: Int, in folded: [AlfonChatEntry]) -> Bool {
        if drawsEverything { return index == 0 }
        guard folded.indices.contains(index) else { return false }
        if let floorRow { return floorRow.matches(folded[index]) }
        // A backdated window can start on a row newer than its saved floor.
        // Resolving it again pins to that row even if its index is unchanged.
        return floorMs.map { AlfonChatViewController.entryStampMs(folded[index]) == $0 } ?? false
    }

    /// A window that starts at the row at index `start`, and keeps its place
    /// by the first time at or after it should that row go. If no row from
    /// there down has a time, the window has nothing to keep its place by and
    /// draws the whole conversation.
    private static func pinned(at start: Int, in folded: [AlfonChatEntry]) -> Self {
        guard let floorMs = folded[start...].lazy
            .compactMap(AlfonChatViewController.entryStampMs).first
        else { return .everything }
        return Self(floorMs: floorMs, floorRow: FloorRow(folded[start]), drawsEverything: false)
    }
}
