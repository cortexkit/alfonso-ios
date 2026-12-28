import Testing
import UIKit
@testable import Alfonso

@MainActor
enum ReplySpacingTestLayout {
    static let introduction = "A reply can contain a longer opening paragraph that wraps naturally across the column while keeping its lines comfortably spaced."
    static let wrappingItem = "A longer middle item wraps naturally onto several lines at this width, keeping its continuation aligned under the words rather than under the bullet."
    static let markdown = """
        \(introduction)

        From the screenshot:

        - First item
        - \(wrappingItem)
        - Last item

        ## Next steps

        The closing paragraph gives the reader a place to continue.
        """

    static func baselines(in view: SelectableMarkdownTextView, width: CGFloat) -> [[CGFloat]] {
        view.frame = CGRect(x: 0, y: 0, width: width, height: 2_000)
        view.layoutIfNeeded()
        let layout = view.layoutManager
        layout.ensureLayout(for: view.textContainer)
        let string = view.attributedText.string as NSString
        var paragraphs = [[CGFloat]](repeating: [], count: string.components(separatedBy: "\n").count)
        layout.enumerateLineFragments(forGlyphRange: NSRange(location: 0, length: layout.numberOfGlyphs)) {
            rect, _, _, range, _ in
            let character = layout.characterIndexForGlyph(at: range.location)
            let paragraph = string.substring(to: character).filter { $0 == "\n" }.count
            paragraphs[paragraph].append(rect.minY + layout.location(forGlyphAt: range.location).y)
        }
        return paragraphs
    }

    static func assertPitches(in view: SelectableMarkdownTextView, width: CGFloat) throws {
        let paragraphs = baselines(in: view, width: width)
        #expect(paragraphs.count == 7)
        guard paragraphs.count == 7 else { return }
        try #require(paragraphs.allSatisfy { !$0.isEmpty }, "every paragraph must have a laid-out baseline")
        #expect(paragraphs[0].count >= 2, "the opening paragraph must wrap")
        #expect(paragraphs[3].count >= 2, "the middle list item must wrap")
        let lines = paragraphs.flatMap { zip($0, $0.dropFirst()).map { $1 - $0 } }
        let items = [2, 3].map { paragraphs[$0 + 1][0] - paragraphs[$0].last! }
        let blocks = [0, 1, 4, 5].map { paragraphs[$0 + 1][0] - paragraphs[$0].last! }
        for pitch in lines { #expect(abs(pitch - 24.5) <= 0.3) }
        for pitch in items { #expect(abs(pitch - 28.7) <= 0.3) }
        for pitch in blocks { #expect(abs(pitch - 36.0) <= 0.3) }
        print("REPLY PITCHES line=\(lines) list=\(items) block=\(blocks)")
    }
}
