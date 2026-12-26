import Foundation

/// Who wrote a beat, as the transcript compares authors: the harness and
/// session of a member, or nil parts for system beats.
struct RoomAuthorKey: Hashable, Sendable {
    let harness: String?
    let sessionId: String?

    init(_ author: EventAuthor?) {
        harness = author?.harness
        sessionId = author?.sessionId
    }

    init(harness: String?, sessionId: String?) {
        self.harness = harness
        self.sessionId = sessionId
    }
}

/// One line of a room's transcript, in the order the screen draws them.
enum RoomTranscriptItem: Equatable, Identifiable {
    /// The start of a calendar day, drawn as a small date between posts.
    case day(Date)
    /// Posts by one author close together in time, drawn under one header.
    case posts(RoomPostGroup)
    /// A reaction whose post isn't in the window the screen holds, drawn as
    /// a quiet line of its own.
    case signal(UInt64)
    /// Room events, such as members joining or the room adjourning. Several
    /// in a row of the same kind share one line, as do joins and entries.
    case system(RoomSystemLine)

    var id: String {
        switch self {
        case .day(let date): "day-\(Int(date.timeIntervalSince1970))"
        case .posts(let group): "posts-\(group.seqs[0])"
        case .signal(let seq): "signal-\(seq)"
        case .system(let line): "system-\(line.seqs[0])"
        }
    }
}

struct RoomPostGroup: Equatable {
    let author: RoomAuthorKey
    /// Whether the reader wrote these posts.
    let mine: Bool
    var seqs: [UInt64]
}

struct RoomSystemLine: Equatable {
    /// The first event's kind, such as "enter".
    let kind: String
    var seqs: [UInt64]
}

/// How a room's transcript is laid out: day dates between posts, posts by one
/// author grouped under one header, reactions attached to the post they
/// react to, and room events merged into quiet lines.
///
/// Kept apart from the views so the rules can be tested without drawing.
enum RoomTranscriptLayout {
    /// Posts by one author no further apart than this share a header.
    static let groupGap: TimeInterval = 10 * 60
    /// Room events of these kinds merge into one line when they follow each
    /// other, so a room's first minute, when every member joins, is one line
    /// rather than thirty.
    static let mergeableKinds: Set<String> = ["enter", "joined", "invite", "rsvp", "leave"]
    private static let joinKinds: Set<String> = ["enter", "joined"]

    /// `heldPosts` is every post the screen holds, when it draws only some of
    /// them: a reaction to a held post that isn't drawn is drawn on that post
    /// once it is, not as a line of its own. Nil means the posts in `events`.
    static func items(
        _ events: [RoomEvent],
        isSelf: (EventAuthor?) -> Bool,
        heldPosts: Set<UInt64>? = nil,
        calendar: Calendar = .current
    ) -> [RoomTranscriptItem] {
        let posts = heldPosts ?? Set(events.filter { $0.beat == .post }.map(\.seq))
        var items: [RoomTranscriptItem] = []
        var lastDay: Date?
        var lastPostTime: Date?
        for event in events {
            // A reaction drawn on a post must not leave a day header of its own.
            if event.beat == .signal, let target = event.targetSeq, posts.contains(target) { continue }
            if let time = event.createdAtDate {
                let day = calendar.startOfDay(for: time)
                if day != lastDay {
                    items.append(.day(day))
                    lastDay = day
                }
            }
            switch event.beat {
            case .post:
                let author = RoomAuthorKey(event.author)
                if case .posts(var group) = items.last, group.author == author,
                   let previous = lastPostTime, let time = event.createdAtDate,
                   time.timeIntervalSince(previous) <= groupGap {
                    group.seqs.append(event.seq)
                    items[items.count - 1] = .posts(group)
                } else {
                    items.append(.posts(RoomPostGroup(
                        author: author, mine: isSelf(event.author), seqs: [event.seq])))
                }
                lastPostTime = event.createdAtDate
            case .signal:
                items.append(.signal(event.seq))
            case .generic:
                if mergeableKinds.contains(event.kind), case .system(var line) = items.last,
                   (line.kind == event.kind ||
                    (joinKinds.contains(line.kind) && joinKinds.contains(event.kind))) {
                    line.seqs.append(event.seq)
                    items[items.count - 1] = .system(line)
                } else {
                    items.append(.system(RoomSystemLine(kind: event.kind, seqs: [event.seq])))
                }
            }
        }
        return items
    }

    /// The reactions on each post the screen holds, by the post's sequence
    /// number, oldest first.
    static func reactions(_ events: [RoomEvent]) -> [UInt64: [RoomEvent]] {
        var reactions: [UInt64: [RoomEvent]] = [:]
        for event in events where event.beat == .signal {
            if let target = event.targetSeq {
                reactions[target, default: []].append(event)
            }
        }
        return reactions
    }

    // MARK: Post text

    /// A post's text without the author's own name in front of it. Agents
    /// start their posts with "NAME → ", which the screen already shows
    /// above the post. Only an exact match of one of the author's names is
    /// removed: the fleet's name for them, or the room's.
    static func bodyText(_ text: String, authorNames: [String]) -> String {
        for name in authorNames where !name.isEmpty {
            for arrow in [" → ", " -> "] {
                let prefix = name + arrow
                if text.hasPrefix(prefix) {
                    return String(text.dropFirst(prefix.count))
                }
            }
        }
        return text
    }

    /// The first line of a post, plain, for the quote above a reply.
    static func excerpt(_ text: String, authorNames: [String], limit: Int = 90) -> String {
        let body = bodyText(text, authorNames: authorNames)
        let line = body.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty && !$0.hasPrefix("```") } ?? ""
        var plain = line
        for mark in ["**", "__", "`"] {
            plain = plain.replacingOccurrences(of: mark, with: "")
        }
        while let first = plain.first, "#>-*".contains(first) {
            plain = String(plain.dropFirst()).trimmingCharacters(in: .whitespaces)
        }
        guard plain.count > limit else { return plain }
        return String(plain.prefix(limit - 1)).trimmingCharacters(in: .whitespaces) + "…"
    }

    // MARK: Folding long posts

    /// How much of a long post shows before "Show more": about four short
    /// paragraphs. Half of all room posts are longer than a thousand
    /// characters, and a post drawn whole would push every other post off
    /// the screen.
    static let foldedBudget = 520
    /// A post is folded only when the rest is worth a tap: folding a post
    /// that is barely over the budget hides a line or two behind a button.
    static let foldSlack = 160

    /// The blocks a folded post shows, and whether any were left out. The
    /// first block always shows, even if it alone is longer than the budget.
    static func folded(_ blocks: [MarkdownBlock]) -> (shown: [MarkdownBlock], foldedAway: Bool) {
        let total = blocks.reduce(0) { $0 + size(of: $1) }
        guard total > foldedBudget + foldSlack else { return (blocks, false) }
        var shown: [MarkdownBlock] = []
        var used = 0
        for block in blocks {
            if let list = block.list, !list.breaks.isEmpty {
                // Blank lines are still safe places to fold a preview, even
                // though the runs on either side now count as one list.
                for run in list.tightRuns {
                    let next = listSize(list.items[run])
                    if (!shown.isEmpty || run.lowerBound > 0) && used + next > foldedBudget {
                        if run.lowerBound > 0 {
                            let prefix = MarkdownList(Array(list.items.prefix(run.lowerBound)), start: list.start,
                                                      breaks: Array(list.breaks.prefix { $0 < run.lowerBound }))
                            shown.append(list.start == nil ? .bullet(prefix) : .numbered(prefix))
                        }
                        return (shown, true)
                    }
                    used += next
                }
                shown.append(block)
                continue
            }
            let next = size(of: block)
            if !shown.isEmpty && used + next > foldedBudget { break }
            shown.append(block)
            used += next
        }
        return (shown, shown.count < blocks.count)
    }

    /// Roughly how much space a block takes, in characters of text. A list
    /// item, a heading and a table row cost a little extra for the line they
    /// start.
    static func size(of block: MarkdownBlock) -> Int {
        switch block {
        case .paragraph(let text): text.count
        case .heading(_, let text): text.count + 20
        case .bullet(let list), .numbered(let list): listSize(list.items[...])
        case .code(let text, _): text.count
        case .quote(let text): text.count
        case .table(let header, let rows, _):
            (rows.count + 1) * 40 + header.joined().count + rows.flatMap { $0 }.joined().count
        case .rule: 20
        }
    }

    private static func listSize(_ items: ArraySlice<String>) -> Int {
        items.reduce(0) { $0 + $1.count + 20 }
    }
}
