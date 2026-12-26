import Foundation

/// Reads the reply being written: its reference links, its segments and its
/// open Markdown marks. Each answer is exactly what reading the whole text
/// gives, but only the end that can still change is read again
/// (`GrowingText`). Every step feeds one reader's answer to the next, and each
/// decides on its own what is finished in the text it is given.
@MainActor
enum LiveReplyReading {
    private static var links = GrowingReaders<LiveReferenceLinks>()
    private static var segments = GrowingReaders<LiveReplySegments>()
    private static var closedMarks = GrowingReaders<LiveClosedMarks>()

    /// `text` with its reference links, as a chat draws them.
    static func linked(_ text: String, project: ProjectInformation?) -> String {
        guard !text.isEmpty else { return text }
        return links.read(text, where: { $0.project?.repository == project?.repository }) {
            LiveReferenceLinks(project: project)
        }
    }

    static func segments(of text: String) -> LiveReplySegments {
        segments.read(text) { LiveReplySegments() }
    }

    /// `prose` with the marks closed that its last shown word leaves open.
    static func closingOpenMarks(in prose: String) -> String {
        guard !prose.isEmpty else { return prose }
        return closedMarks.read(prose) { LiveClosedMarks() }
    }

    /// Reads the next text from its start.
    static func forget() {
        links = .init()
        segments = .init()
        closedMarks = .init()
    }
}

/// Adds reference links to a growing text.
struct LiveReferenceLinks: GrowingReader {
    let project: ProjectInformation?
    private var growing = GrowingText { "" }
    private var last: (text: String, linked: String)?

    init(project: ProjectInformation?) { self.project = project }

    func settledBytes(of text: String) -> Int? { growing.settledBytes(of: text) }

    mutating func read(_ text: String) -> String {
        if let last, last.text == text { return last.linked }
        let project = project
        // The library reads each paragraph on its own, except for code fences
        // and for link definitions, which count for the whole text.
        let rest = growing.rest(of: text) { part, linked in
            let lines = LibraryLines(part)
            guard !lines.endInFence, !lines.defineLink, !MarkdownBlock.openEnd(of: part).fence else { return false }
            linked += Self.link(part, project: project)
            return true
        }
        let linked = LibraryLines(rest).defineLink
            ? Self.link(text, project: project) : growing.state + Self.link(rest, project: project)
        last = (text, linked)
        return linked
    }

    private static func link(_ text: String, project: ProjectInformation?) -> String {
        guard !text.isEmpty else { return text }
        return TextReferenceLinks.markdown(text, project: project, transient: true, tableLinks: false)
    }

    /// The reference library's own view of a text's lines. Its fence rule is
    /// not the app's (`MarkdownBlock.isFenceLine`): a fence can be tildes, and
    /// only a line of at least as many of the same mark closes it.
    private struct LibraryLines {
        /// Whether the text ends inside a code fence.
        private(set) var endInFence = false
        /// Whether a line outside code may define a link, as in
        /// `[label]: https://example.com`. That changes how `[label]` reads
        /// everywhere, also above it.
        private(set) var defineLink = false

        init(_ text: String) {
            var open: (mark: UInt8, count: Int)?
            for line in text.utf8.split(separator: 10) {
                let trimmed = line.drop { $0 == 32 || $0 == 9 }
                guard let mark = trimmed.first else { continue }
                if let fence = open {
                    let run = trimmed.prefix { $0 == fence.mark }.count
                    if run >= fence.count, trimmed.dropFirst(run).allSatisfy({ $0 == 32 || $0 == 9 || $0 == 13 }) { open = nil }
                } else if mark == UInt8(ascii: "`") || mark == UInt8(ascii: "~") {
                    let run = trimmed.prefix { $0 == mark }.count
                    if run >= 3, mark == UInt8(ascii: "~") || !trimmed.dropFirst(run).contains(mark) { open = (mark, run) }
                } else if mark == UInt8(ascii: "["), !defineLink {
                    defineLink = zip(trimmed, trimmed.dropFirst()).contains { $0 == UInt8(ascii: "]") && $1 == UInt8(ascii: ":") }
                }
            }
            endInFence = open != nil
        }
    }
}

/// The segments of a growing reply. The settled ones, and their measured
/// heights, stay as they are from one reveal step to the next.
struct LiveReplySegments: GrowingReader {
    private struct Settled {
        var segments: [AgentTurnSegment] = []
        /// The prose that later paragraphs join, from its first line with
        /// words through the last empty line.
        var prose = ""
        let heights = Heights()
    }

    /// Shared by all copies, so a height is measured once.
    final class Heights {
        fileprivate var style: AnyHashable?
        fileprivate var heights: [(segment: AgentTurnSegment, height: CGFloat)] = []
    }

    private var growing = GrowingText { Settled() }
    private var text: String?
    /// What `AgentTurnSegment.split` answers for the whole text.
    private(set) var segments: [AgentTurnSegment] = []

    /// How many of `segments`, from the first, no later text can change.
    var settledCount: Int { growing.state.segments.count }

    func settledBytes(of text: String) -> Int? { growing.settledBytes(of: text) }

    mutating func read(_ text: String) -> Self {
        if self.text == text { return self }
        self.text = text
        let rest = growing.rest(of: text) { part, settled in
            let split = AgentTurnSegment.scan(part)
            guard !split.endsInFence else { return false }
            var segments = split.segments
            guard let last = segments.last else {
                // Only empty lines.
                if !settled.prose.isEmpty { settled.prose += part }
                return true
            }
            guard case let .prose(words) = last else {
                settled.segments += Self.join(settled.prose, segments, startOf: part)
                settled.prose = ""
                return true
            }
            let end = Self.emptyEnd(of: part)
            if segments.count == 1 {
                settled.prose += (settled.prose.isEmpty ? "" : Self.emptyStart(of: part)) + words + end
            } else {
                segments.removeLast()
                settled.segments += Self.join(settled.prose, segments, startOf: part)
                settled.prose = words + end
            }
            return true
        }
        segments = growing.state.segments
            + Self.join(growing.state.prose, AgentTurnSegment.scan(rest).segments, startOf: rest)
        return self
    }

    /// The height of a settled segment, measured once for a `style`.
    func settledHeight(at index: Int, style: AnyHashable, measure: () -> CGFloat) -> CGFloat {
        let kept = growing.state.heights
        if kept.style != style {
            kept.style = style
            kept.heights = []
        }
        let segment = growing.state.segments[index]
        if index < kept.heights.count {
            if kept.heights[index].segment == segment { return kept.heights[index].height }
            kept.heights.removeSubrange(index...)
        }
        let height = measure()
        if index == kept.heights.count { kept.heights.append((segment, height)) }
        return height
    }

    /// The segments of a text that starts with `prose` and goes on with a text
    /// whose own segments are `segments`: prose on both sides of the join is
    /// one segment, with the empty lines between.
    private static func join(_ prose: String, _ segments: [AgentTurnSegment], startOf text: String) -> [AgentTurnSegment] {
        guard !prose.isEmpty else { return segments }
        if case let .prose(words) = segments.first {
            return [.prose(prose + emptyStart(of: text) + words)] + segments.dropFirst()
        }
        return [.prose(String(prose.dropLast(emptyEnd(of: prose).count)))] + segments
    }

    /// The empty lines a text starts with, with their line breaks.
    private static func emptyStart(of text: String) -> String {
        text.components(separatedBy: .newlines).prefix(while: isEmpty).map { $0 + "\n" }.joined()
    }

    /// What follows the last line with words of a text that ends with an empty
    /// line: that line's break, and the empty lines.
    private static func emptyEnd(of text: String) -> String {
        text.components(separatedBy: "\n").reversed().prefix(while: isEmpty).reversed().map { "\n" + $0 }.joined()
    }

    private static func isEmpty(_ line: String) -> Bool { line.trimmingCharacters(in: .whitespaces).isEmpty }
}

/// Closes the marks that a growing prose segment leaves open.
struct LiveClosedMarks: GrowingReader {
    private struct Settled {
        var closed = ""
        /// The backticks of a code span still open, which keep a bracket after
        /// them from starting a link.
        var codeSpan = 0
    }

    private var growing = GrowingText { Settled() }
    private var last: (prose: String, closed: String)?

    func settledBytes(of text: String) -> Int? { growing.settledBytes(of: text) }

    mutating func read(_ prose: String) -> String {
        if let last, last.prose == prose { return last.closed }
        let rest = growing.rest(of: prose) { part, settled in
            let read = LiveRevealMarkdown.closing(part, codeSpan: settled.codeSpan)
            guard !read.isOpen else { return false }
            settled.closed += read.closed
            settled.codeSpan = read.codeSpan
            return true
        }
        let closed = growing.state.closed + LiveRevealMarkdown.closing(rest, codeSpan: growing.state.codeSpan).closed
        last = (prose, closed)
        return closed
    }
}
