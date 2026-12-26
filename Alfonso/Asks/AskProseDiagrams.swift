import MermaidKit
import UIKit

/// Mermaid diagrams for one ask passage, drawn the way chat draws them. Only a
/// closed fence tagged `mermaid` whose layout succeeded becomes a diagram; any
/// other fence stays a code block. They are laid out off the main thread before
/// the passage is measured, so the passage's first height already includes
/// them and never changes when they finish.
struct AskProseDiagrams: Sendable {
    /// The width the diagrams were laid out for. A narrower passage scales
    /// them down to fit; a wider one leaves them at this size.
    let width: CGFloat
    /// One slot per fenced code block of the source text, in order.
    let fences: [ChatDiagram?]

    /// Nil when the text has no diagram that can be drawn at this width, so
    /// the passage draws exactly as it would without diagrams.
    static func prepare(_ text: String, width: CGFloat, blocks: [MarkdownBlock]? = nil) async -> AskProseDiagrams? {
        guard width > 0, ChatDiagrams.mayContainDiagram(text),
              let diagrams = await ChatDiagrams.Layout.shared.prepare(text, width: width) else { return nil }
        let fences = diagrams.drawings(forFencesIn: text, blocks: blocks ?? MarkdownBlock.parse(text))
        return fences.contains { $0 != nil } ? AskProseDiagrams(width: width, fences: fences) : nil
    }
}

/// One measured piece of an ask passage: a block drawn by the shared room and
/// page prose drawing, or a diagram at the size it is shown.
enum AskProsePiece {
    case drawn(RoomRowDrawing)
    case diagram(ChatDiagram, CGSize)

    var height: CGFloat {
        switch self {
        case .drawn(let drawing): drawing.height
        case .diagram(_, let size): size.height
        }
    }
}

/// Measurement and drawing share these pieces, so a passage's measured height
/// is the height it draws at.
enum AskProseLayout {
    /// The gap `MarkdownProseView` leaves between blocks.
    static let blockSpacing: CGFloat = 6

    /// Without diagrams these are exactly the blocks `MarkdownProseView` draws.
    static func pieces(_ blocks: [MarkdownBlock], measuring originals: [MarkdownBlock], mentions: MentionDisplaySnapshot,
                       width: CGFloat, category: UIContentSizeCategory, style: MarkdownProseStyle,
                       diagrams: AskProseDiagrams?) -> [AskProsePiece] {
        func drawn(_ range: Range<Int>) -> [AskProsePiece] {
            guard !range.isEmpty else { return [] }
            let measuring = originals[min(range.lowerBound, originals.count)..<min(range.upperBound, originals.count)]
            return RoomMarkdownDrawing.blocks(Array(blocks[range]), measuring: Array(measuring), mentions: mentions,
                width: width, category: category, style: style).map(AskProsePiece.drawn)
        }
        // Room prose joins neighbouring paragraphs into one passage, which
        // can't be cut around a diagram. Page prose draws one piece per block.
        guard let diagrams, !style.isRoom else { return drawn(blocks.indices) }
        var pieces: [AskProsePiece] = []
        var start = 0
        var fence = 0
        for (index, block) in blocks.enumerated() {
            guard case .code = block else { continue }
            defer { fence += 1 }
            // The diagram's source is the agent's text, before reference links
            // are added, so copying it returns exactly what the agent wrote.
            let original = originals.indices.contains(index) ? originals[index] : block
            guard diagrams.fences.indices.contains(fence), let diagram = diagrams.fences[fence],
                  case .code(let source, _) = original, source == diagram.source else { continue }
            pieces += drawn(start..<index)
            pieces.append(.diagram(diagram, size(of: diagram, width: width)))
            start = index + 1
        }
        return pieces + drawn(start..<blocks.count)
    }

    static func height(_ pieces: [AskProsePiece]) -> CGFloat {
        pieces.reduce(0) { $0 + $1.height } + CGFloat(max(0, pieces.count - 1)) * blockSpacing
    }

    static func size(of diagram: ChatDiagram, width: CGFloat) -> CGSize {
        diagram.size(fitting: width)
    }
}

/// An ask passage with at least one diagram. A passage without one stays a
/// `MarkdownProseView`, so it draws exactly as before.
final class AskDiagramProseView: UIView {
    private let blocks: [MarkdownBlock]
    private let originals: [MarkdownBlock]
    private let mentions: MentionDisplaySnapshot
    private let style: MarkdownProseStyle
    private let linkScope: ChatLinkScope?
    let diagrams: AskProseDiagrams
    private var lastWidth: CGFloat?

    init(markdown: String, measurementMarkdown: String, diagrams: AskProseDiagrams,
         mentions: MentionDisplaySnapshot, style: MarkdownProseStyle, linkScope: ChatLinkScope?) {
        blocks = MarkdownBlock.parse(markdown)
        originals = MarkdownBlock.parse(measurementMarkdown)
        self.diagrams = diagrams
        self.mentions = mentions
        self.style = style
        self.linkScope = linkScope
        super.init(frame: .zero)
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: Self, _) in view.invalidateDrawing() }
        registerForTraitChanges(UITraitCollection.systemTraitsAffectingColorAppearance) { (view: Self, _) in view.invalidateDrawing() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    private func pieces(width: CGFloat) -> [AskProsePiece] {
        AskProseLayout.pieces(blocks, measuring: originals, mentions: mentions, width: width,
            category: traitCollection.preferredContentSizeCategory, style: style, diagrams: diagrams)
    }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        CGSize(width: size.width, height: AskProseLayout.height(pieces(width: size.width)))
    }

    private func invalidateDrawing() {
        lastWidth = nil
        invalidateIntrinsicContentSize()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0, lastWidth != bounds.width else { return }
        lastWidth = bounds.width
        subviews.forEach { $0.removeFromSuperview() }
        var y: CGFloat = 0
        for piece in pieces(width: bounds.width) {
            switch piece {
            case .drawn(let drawing):
                addSubview(RoomRowView.make(drawing.at(0, y), traits: traitCollection, makeProse: {
                    let prose = SelectableMarkdownTextView()
                    prose.linkScope = self.linkScope
                    return prose
                }, perform: { _ in }))
            case let .diagram(diagram, size):
                let view = ChatDiagramView(diagram)
                view.frame = CGRect(origin: CGPoint(x: (bounds.width - size.width) / 2, y: y), size: size)
                addSubview(view)
            }
            y += piece.height + AskProseLayout.blockSpacing
        }
    }
}
