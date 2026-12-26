import UIKit

/// The built text of prose that is still being written.
struct LiveProseText {
    let text: NSAttributedString
    /// How much of `text`, in UTF-16 units from its start, is settled: every
    /// later text of the same `passage` starts with it.
    let settledLength: Int
    let passage: LiveProsePassage

    /// Whether the text has no words in its last line. That line is then as
    /// tall as what a text view would type there, which only assigning the
    /// view's whole text sets.
    var endsInBlankLine: Bool {
        let last = text.string.last { $0 != " " && $0 != "\t" }
        return last == nil || last == "\n"
    }

    /// How much of this text a view that shows an earlier one can keep.
    func kept(since earlier: (passage: LiveProsePassage, settledLength: Int)?) -> Int {
        guard let earlier else { return 0 }
        var kept = min(earlier.settledLength, settledLength)
        var passage = passage
        while passage !== earlier.passage {
            guard let origin = passage.origin else { return 0 }
            kept = min(kept, origin.shared)
            passage = origin.passage
        }
        return kept
    }
}

/// Names one unbroken run of growing prose. Prose read again from its start
/// is a new passage. Prose that took back its last settled block goes on as
/// another one, which shares the text before that block.
final class LiveProsePassage {
    fileprivate let origin: (passage: LiveProsePassage, shared: Int)?
    fileprivate init(origin: (passage: LiveProsePassage, shared: Int)? = nil) { self.origin = origin }
}

/// Builds growing prose block by block: `MarkdownAttributedText.make` for a
/// text that `GrowingText` cuts, giving the same text.
struct LiveProse: GrowingReader {
    struct Style {
        let pointSize: CGFloat
        let lineSpacing: CGFloat
        let blockSpacing: CGFloat
        let listItemSpacing: CGFloat?
        let mentions: MentionDisplaySnapshot

        init(_ key: AgentProseCache.StringKey) {
            pointSize = key.pointSize
            lineSpacing = key.lineSpacing
            blockSpacing = key.blockSpacing
            listItemSpacing = key.listItemSpacing
            mentions = key.mentions
        }

        /// Mentions are compared with their pictures, which the built text
        /// holds and a snapshot's own `==` leaves out.
        func matches(_ other: Style) -> Bool {
            pointSize == other.pointSize && lineSpacing == other.lineSpacing
                && blockSpacing == other.blockSpacing && listItemSpacing == other.listItemSpacing
                && mentions == other.mentions
                && zip(mentions.items, other.mentions.items).allSatisfy { $0.target.creature === $1.target.creature }
        }
    }

    private struct Settled {
        var passage = LiveProsePassage()
        /// The blocks that have a settled block after them, joined. Copies of
        /// this value share the text, and each knows how much of it is its own.
        let joined = NSMutableAttributedString()
        var length = 0
        /// The last settled block with any text. The gap under it depends on
        /// the block after it, which may still change.
        var last: NSAttributedString?

        /// Drops the text that a later copy of this value added.
        mutating func dropLaterText() {
            guard joined.length > length else { return }
            joined.deleteCharacters(in: NSRange(location: length, length: joined.length - length))
            passage = LiveProsePassage(origin: (passage, length))
        }

        mutating func append(_ piece: NSAttributedString, _ style: Style) {
            dropLaterText()
            if let last { joined.append(LiveProse.joined(last, before: piece, style)) }
            length = joined.length
            last = piece
        }
    }

    let style: Style
    private var growing = GrowingText { Settled() }

    init(style: Style) { self.style = style }

    func settledBytes(of text: String) -> Int? { growing.settledBytes(of: text) }

    mutating func read(_ markdown: String) -> LiveProseText {
        let style = style
        let rest = growing.rest(of: markdown) { part, settled in
            MarkdownReadMeter.note(.blocks, part)
            let end = MarkdownBlock.openEnd(of: part)
            guard !end.list, !end.fence else { return false }
            for piece in Self.pieces(end.blocks, style) { settled.append(piece, style) }
            return true
        }
        growing.state.dropLaterText()
        MarkdownReadMeter.note(.blocks, rest)
        let settled = growing.state
        let pieces = (settled.last.map { [$0] } ?? []) + Self.pieces(MarkdownBlock.parse(rest), style)
        let text = NSMutableAttributedString(attributedString: settled.joined)
        for (index, piece) in pieces.enumerated() {
            text.append(Self.joined(piece, before: index + 1 < pieces.count ? pieces[index + 1] : nil, style))
        }
        return LiveProseText(text: text, settledLength: settled.length, passage: settled.passage)
    }

    private static func pieces(_ blocks: [MarkdownBlock], _ style: Style) -> [NSAttributedString] {
        MarkdownAttributedText.pieces(blocks, pointSize: style.pointSize, lineSpacing: style.lineSpacing,
            blockSpacing: style.blockSpacing, listItemSpacing: style.listItemSpacing).filter { $0.length > 0 }
    }

    fileprivate static func joined(_ piece: NSAttributedString, before next: NSAttributedString?, _ style: Style) -> NSAttributedString {
        MarkdownAttributedText.joined(piece, before: next, pointSize: style.pointSize, blockSpacing: style.blockSpacing,
                                      normalizeFontMetrics: style.listItemSpacing != nil)
    }
}
