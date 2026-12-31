import Foundation

/// Up to where the screen shows a chat list while somebody watches it grow.
///
/// One entry is the front. Everything before it is shown whole, nothing
/// behind it is shown yet, and its own words come at a reading pace, whole
/// words at a time. So a call never stands above words that haven't come.
///
/// Only what comes while somebody watches is paced. `showAll` is for the
/// rest: a chat that opens, one that isn't on the screen, reduced motion.
struct ChatListPace {
    enum Step: Int, Comparable {
        /// There is nothing new to draw.
        case nothing
        /// The front shows more words. Only its row changes.
        case words
        /// The front shows its first word, or is another entry now.
        case entries

        static func < (left: Self, right: Self) -> Bool { left.rawValue < right.rawValue }
    }

    /// Whether an entry's words are drawn whole in a row of their own at the
    /// chat's level. The front passes any other entry at once.
    private var grows: @Sendable (ChatListEntry) -> Bool

    private let now: () -> TimeInterval
    private var entries: [ChatListEntry] = []
    private var isWatched = false
    /// The front's index, or -1 while nothing is shown.
    private var front = -1
    private var frontID: String?
    private var frontPlace = ""
    /// How many characters of the front's words are shown, and where they may
    /// be cut. An entry that doesn't grow has no words here.
    private var shown = 0
    private var index = LiveRevealIndex()
    private var cursor = 0
    /// The words of the entries behind the front, which wait as well.
    private var behind = 0

    /// Characters earned by time and not shown yet.
    private var credit = 0.0
    private var lastTick: TimeInterval
    private var lastArrival: TimeInterval?
    /// The usual time between two arrivals of words.
    private var gap = 0.3
    /// Once nothing is being written any more: when the last word shows.
    private var ending: (at: TimeInterval, rate: Double)?

    init(now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
         grows: @escaping @Sendable (ChatListEntry) -> Bool) {
        self.now = now
        self.grows = grows
        lastTick = now()
    }

    /// Whether words or entries still wait to be shown.
    var isWaiting: Bool { waiting > 0 }

    /// The front with the words it shows.
    var frontEntry: ChatListEntry? {
        guard entries.indices.contains(front) else { return nil }
        var entry = entries[front]
        if grows(entry), shown < index.found.characters {
            entry.words = String(entry.words.prefix(shown))
            entry.state = .writing
        }
        return entry
    }

    /// What the screen shows. The person's own messages never wait: one that
    /// belongs behind the front stands at the end until the front is there.
    var visible: ChatListShown {
        ChatListShown(entries: entries, whole: max(front, 0),
                      rest: (frontEntry.map { [$0] } ?? []) + entries.dropFirst(front + 1).filter { $0.kind == .person })
    }

    /// Another level draws the words of other entries. What the front held
    /// already stood there in some form, so it doesn't come word by word.
    mutating func setGrows(_ new: @escaping @Sendable (ChatListEntry) -> Bool) {
        let old = grows
        grows = new
        guard entries.indices.contains(front), old(entries[front]) != new(entries[front]) else { return }
        readFront()
        shown = limit
        moveCursor()
    }

    /// Takes what the list holds now.
    mutating func receive(_ new: [ChatListEntry]) {
        let waited = isWaiting
        let before = waiting
        let words = entries.indices.contains(front) ? entries[front].words : ""
        entries = new
        guard isWatched else { return catchUp() }
        if let same = new.lastIndex(where: { $0.id == frontID && !$0.waits }) {
            front = same
            readFront()
            // A new attempt, or the stored text, can be shorter, and other
            // words end elsewhere.
            shown = min(shown, limit)
            if shown < limit, !new[same].words.hasPrefix(words) {
                shown = index.found.boundaries.last { $0.count <= shown }?.count ?? 0
            }
        } else {
            // It was withdrawn. All that stood before it was shown whole.
            front = new.lastIndex { !$0.waits && $0.place <= frontPlace } ?? -1
            readFront()
            shown = limit
        }
        moveCursor()
        passOn()
        noteFront()
        let time = now()
        // Time in which nothing waited earns nothing.
        if !waited { hold() }
        if waiting > before {
            if let lastArrival { gap = 0.7 * gap + 0.3 * min(1, max(0.08, time - lastArrival)) }
            lastArrival = time
        }
        if entries.last(where: { !$0.waits })?.state == .writing {
            ending = nil
        } else if ending == nil, isWaiting {
            ending = (time + 0.15, Double(waiting) / 0.15)
        }
    }

    /// Shows everything the list holds but the word, the link or the
    /// component it ends in, and paces what comes from now on.
    mutating func showAll() {
        isWatched = true
        catchUp()
    }

    /// Nothing is paced until `showAll`: nobody watches.
    mutating func stopWatching() {
        isWatched = false
        catchUp()
    }

    private mutating func catchUp() {
        front = entries.lastIndex { !$0.waits } ?? -1
        readFront()
        // Half a component would show its source, so what isn't whole waits
        // here as well.
        shown = limit
        moveCursor()
        noteFront()
        credit = 0
        ending = nil
        lastArrival = nil
        gap = 0.3
        hold()
    }

    /// Lets the time since the last step pass without a word.
    mutating func hold() {
        let time = now()
        ending?.at += time - lastTick
        lastTick = time
    }

    /// Shows what the time since the last step has earned.
    mutating func step() -> Step {
        let time = now()
        let elapsed = max(0, time - lastTick)
        lastTick = time
        guard isWaiting else { return .nothing }
        credit += rate * elapsed
        if let ending, time >= ending.at { credit = Double(waiting) }
        var step = Step.nothing
        while true {
            let before = shown
            spend()
            if shown > before { step = max(step, before == 0 ? .entries : .words) }
            guard passOn() else { break }
            step = .entries
        }
        noteFront()
        if !isWaiting {
            credit = 0
            ending = nil
        }
        return step
    }

    private var waiting: Int { max(0, limit - shown) + (frontIsOpen ? 0 : behind) }

    /// Whether the front is still being written and nothing of the reply
    /// follows it yet. What stands behind it waits for its end.
    private var frontIsOpen: Bool {
        entries.indices.contains(front) && entries[front].state == .writing && grows(entries[front]) && !hasReplyBehind
    }

    /// The goal is to have shown all of it when the next words arrive.
    private var rate: Double {
        let backlog = Double(waiting)
        var rate = max(30, backlog / max(0.12, gap))
        if backlog > 400 { rate = max(rate, backlog / 0.5) }
        return max(rate, ending?.rate ?? 0)
    }

    /// How many of the front's characters may be shown.
    private var limit: Int {
        guard entries.indices.contains(front), entries[front].state == .writing, !hasReplyBehind
        else { return index.found.characters }
        return finished
    }

    /// How many characters of words that are still being written won't change
    /// any more: without the link and the word they end in. A long text
    /// without a space isn't one word.
    private var finished: Int {
        let found = index.found
        let link = found.links.lazy.filter { !$0.complete }.map(\.range.lowerBound).min() ?? found.characters
        let word = found.endsInWord ? found.boundaries.last { $0.count < found.characters }?.count ?? 0 : found.characters
        return min(link, found.characters - word < Self.longestWord ? word : found.characters)
    }

    /// Text without a space comes in pieces of so many characters.
    private static let longestWord = 24

    /// Whether the reply goes on behind the front, so the front is over.
    private var hasReplyBehind: Bool {
        entries.dropFirst(front + 1).contains { !$0.waits && $0.kind.isOfAReply }
    }

    private mutating func spend() {
        guard entries.indices.contains(front) else { return }
        let target = min(limit, shown + Int(credit))
        let boundaries = index.found.boundaries
        var count = shown
        // The parts of a rich reply are prepared one at a time.
        let oneByOne = entries[front].message.richUi != nil && ending == nil
        while cursor < boundaries.count, boundaries[cursor].count <= target {
            count = boundaries[cursor].count
            cursor += 1
            if oneByOne { break }
        }
        if target == limit, !oneByOne || boundaries.dropFirst(cursor).first.map({ $0.count > limit }) ?? true {
            count = target
        } else if count == shown, target - shown >= Self.longestWord {
            // But never half a link.
            count = index.found.links.first { $0.range.contains(target) && target > $0.range.lowerBound }?
                .range.lowerBound ?? target
        }
        guard count > shown else { return }
        credit = max(0, credit - Double(count - shown))
        shown = count
        while cursor < boundaries.count, boundaries[cursor].count <= shown { cursor += 1 }
    }

    /// Moves the front on when all of it is shown, up to the next entry that
    /// has words to show. Answers whether it moved.
    @discardableResult
    private mutating func passOn() -> Bool {
        var moved = false
        while front < 0 || shown >= limit {
            if frontIsOpen { break }
            // An answer can stand below a message that goes on waiting.
            guard let next = entries.indices.dropFirst(front + 1).first(where: { !entries[$0].waits }) else { break }
            front = next
            shown = 0
            cursor = 0
            readFront()
            moved = true
        }
        return moved
    }

    private mutating func readFront() {
        guard entries.indices.contains(front), grows(entries[front]) else {
            index = LiveRevealIndex()
            behind = countBehind()
            return
        }
        index.read(entries[front].words, components: entries[front].message.richUi != nil && entries[front].kind != .thinking)
        behind = countBehind()
    }

    private func countBehind() -> Int {
        entries.dropFirst(front + 1).reduce(0) { sum, entry in
            // An entry without words of its own waits as well.
            entry.waits || entry.kind == .person ? sum : sum + max(1, grows(entry) ? entry.words.utf8.count : 0)
        }
    }

    private mutating func moveCursor() {
        cursor = index.found.boundaries.firstIndex { $0.count > shown } ?? index.found.boundaries.count
    }

    private mutating func noteFront() {
        guard entries.indices.contains(front) else {
            frontID = nil
            frontPlace = ""
            return
        }
        frontID = entries[front].id
        frontPlace = entries[front].place
    }
}

/// The part of a chat list that the screen shows: its first entries whole,
/// and behind them `rest`, where a chat grows.
struct ChatListShown: Sendable {
    let entries: [ChatListEntry]
    let whole: Int
    let rest: [ChatListEntry]

    init(entries: [ChatListEntry], whole: Int, rest: [ChatListEntry]) {
        self.entries = entries
        self.whole = whole
        self.rest = rest
    }

    /// All of `entries`.
    init(_ entries: [ChatListEntry]) {
        self.init(entries: entries, whole: entries.count, rest: [])
    }

    func from(_ index: Int) -> [ChatListEntry] { Array(entries[index..<whole]) + rest }

    func last(where fits: (ChatListEntry) -> Bool) -> ChatListEntry? {
        rest.last(where: fits) ?? entries[..<whole].last(where: fits)
    }
}
