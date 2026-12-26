import UIKit

/// A line view a transcript row can hand back for another row to show.
@MainActor
protocol ChatPooledLine: UIView {
    /// Stops following the row it showed (its facts, its press), so a view
    /// waiting in the pool does no work for a row that left.
    func park()
}

/// Spare call and fold line views, shared by every transcript row.
///
/// A level change turns most rows into another kind of line at once, and a
/// row keeps its line only while it stays the same kind. Making a line view
/// is the costly part of drawing such a row, since each holds a dozen
/// subviews, so a row that drops its line hands it here and the next row that
/// needs that kind takes it back and shows its own row in it.
@MainActor
enum ChatLineViewPool {
    /// Enough for a screen of rows at the smallest text size, twice over.
    static let limit = 32
    private static var spares: [ObjectIdentifier: [any ChatPooledLine]] = [:]

    /// Keeps a line view a row no longer shows. Views of other kinds, and
    /// views beyond the limit, are left to be freed.
    static func recycle(_ view: UIView) {
        guard let line = view as? any ChatPooledLine, line.superview == nil else { return }
        let kind = ObjectIdentifier(type(of: line))
        guard spares[kind, default: []].count < limit else { return }
        line.park()
        spares[kind, default: []].append(line)
    }

    /// A spare view of this kind, if one waits.
    static func take<Line: ChatPooledLine>(_ kind: Line.Type) -> Line? {
        spares[ObjectIdentifier(kind)]?.popLast() as? Line
    }

    /// How many views of this kind wait, for tests.
    static func count<Line: ChatPooledLine>(of kind: Line.Type) -> Int {
        spares[ObjectIdentifier(kind)]?.count ?? 0
    }

    /// Drops every spare view, for tests.
    static func removeAll() { spares = [:] }

    // MARK: Making lines ahead

    /// How many call and fold lines `warmAhead` makes ready: about a screen
    /// of rows at a level that draws every call.
    static let warmCalls = 16
    static let warmFolds = 4
    private static var warmTask: Task<Void, Never>?
    /// Whether `warmAhead` has finished, so the speed trial can change level
    /// after it, as a person's first change comes.
    private(set) static var isWarm = false

    /// Makes call and fold lines ready in the pool, once per process, a
    /// second after the first chat appears, a couple at a time.
    ///
    /// A chat that opens at a level without calls has made no call lines, so
    /// its first change to a level that draws them made a screen of them at
    /// once. It also paid for the process's first look-ups with them: the
    /// symbols, the fonts and their caches, and the Swift runtime's first
    /// checks of the types they use. Together that was two thirds of the
    /// 33 ms the first change from Conversation to Everything took.
    static func warmAhead(textSize: UIContentSizeCategory, width: CGFloat) {
        guard warmTask == nil, width > 0 else { return }
        warmTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(1))
            // Measuring fills the caches the first drawn lines use.
            _ = ChatCallLineView.height(for: warmCall, width: width, size: textSize)
            await Task.yield()
            _ = ChatFoldLineView.height(for: warmFold, width: width, size: textSize)
            while makeLineAhead() {
                try? await Task.sleep(for: .milliseconds(10))
            }
            isWarm = true
        }
    }

    /// Makes one call line and, while fewer wait, one fold line for the
    /// pool. False once enough of both wait.
    static func makeLineAhead() -> Bool {
        let calls = count(of: ChatCallLineView.self) < warmCalls
        let folds = count(of: ChatFoldLineView.self) < warmFolds
        if calls { recycle(ChatCallLineView(warmCall, toolDetails: nil) {}) }
        if folds { recycle(ChatFoldLineView(warmFold) {}) }
        return calls || folds
    }

    /// A call with every part a call line can show, so making and measuring
    /// it reaches every font, symbol and cache a real call uses.
    private static let warmCall = ChatFoldLine(id: "", style: .call, title: "Read", subtitle: "Sources",
        trailing: .note("3 lines", failed: false), symbol: "doc.text",
        facts: .init(messageID: nil, showsTime: true, duration: "2 s", showsTokens: true, showsSeal: true))
    private static let warmFold = ChatFoldLine(id: "", style: .reasoning, title: "Thinking")
}

/// Message bubbles and reply text views made ahead, while the screen is idle.
///
/// Each holds a UITextView, and making one is most of what drawing a
/// message row costs: a chat opening makes a screen of them at once, and a
/// new message makes one more. Views here are made fresh and never come back
/// from a row, so none carries a row's state: a bubble the send effect is
/// still moving can't turn up in another row.
@MainActor
enum ChatRowViewPool {
    /// About a screen of each at the smallest text size.
    static let bubbleTarget = 12
    static let proseTarget = 12
    private static var bubbles: [UserMessageBubbleView] = []
    private static var proses: [SelectableMarkdownTextView] = []
    private static var fillTask: Task<Void, Never>?
    /// When a chat last drew or a row last took a view. Making more waits
    /// until neither has happened for `quiet`, the reader's pause between
    /// opening a chat and the next: making views while a chat is drawing, as
    /// a level change, a scroll or a reply arriving draws, added its cost to
    /// those frames.
    private static var lastDrawn = ContinuousClock.now
    static let quiet = Duration.seconds(3)
    /// Between two views made ahead, so each costs one frame a fraction of
    /// a millisecond rather than a burst costing one frame several.
    static let step = Duration.milliseconds(30)

    /// A bubble made ahead, or a new one when none waits.
    static func bubble() -> UserMessageBubbleView {
        defer { tookOne() }
        return bubbles.popLast() ?? UserMessageBubbleView()
    }

    /// A reply text view made ahead, or a new one when none waits.
    static func prose() -> SelectableMarkdownTextView {
        defer { tookOne() }
        return proses.popLast() ?? SelectableMarkdownTextView()
    }

    /// How many of each wait, for tests.
    static var counts: (bubbles: Int, proses: Int) { (bubbles.count, proses.count) }

    /// Whether both targets are met, so the speed trial can open its next
    /// chat after them, as a reader opens one after reading another.
    static var isFull: Bool { !needsMore }

    /// Drops every waiting view and stops making more, for tests.
    static func removeAll() {
        fillTask?.cancel()
        fillTask = nil
        bubbles = []
        proses = []
    }

    /// Starts making views until both targets are met, once the screen is
    /// quiet. Called when a chat appears and after each take.
    static func fill() {
        guard fillTask == nil, needsMore else { return }
        fillTask = Task { @MainActor in
            // A cancelled task leaves the slot to whoever cancelled it.
            defer { if !Task.isCancelled { fillTask = nil } }
            while needsMore, !Task.isCancelled {
                let still = ContinuousClock.now - lastDrawn
                if still < quiet {
                    try? await Task.sleep(for: quiet - still)
                    continue
                }
                makeAhead()
                try? await Task.sleep(for: step)
            }
        }
    }

    /// Makes one view: a bubble while fewer bubbles than text views wait
    /// (counted against their targets), otherwise a text view.
    static func makeAhead() {
        let bubbleShort = bubbleTarget - bubbles.count, proseShort = proseTarget - proses.count
        if bubbleShort > 0, bubbleShort >= proseShort {
            bubbles.append(UserMessageBubbleView())
        } else if proseShort > 0 {
            proses.append(SelectableMarkdownTextView())
        }
    }

    private static var needsMore: Bool { bubbles.count < bubbleTarget || proses.count < proseTarget }

    /// Holds making views back for another `quiet`: a chat is drawing.
    static func noteDrawing() { lastDrawn = .now }

    private static func tookOne() {
        lastDrawn = .now
        fill()
    }
}

/// SF Symbol images for line views, made once per name, size and weight.
///
/// Looking a symbol up by name costs more than drawing the rest of a line,
/// and a screen of rows asks for the same few symbols again and again.
@MainActor
enum ChatLineSymbols {
    private struct Key: Hashable {
        let name: String
        let pointSize: CGFloat
        let weight: UIImage.SymbolWeight
    }

    private static var images: [Key: UIImage] = [:]

    static func image(_ name: String, pointSize: CGFloat, weight: UIImage.SymbolWeight = .regular) -> UIImage? {
        let key = Key(name: name, pointSize: pointSize, weight: weight)
        if let image = images[key] { return image }
        let image = UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(
            pointSize: pointSize, weight: weight))
        if let image { images[key] = image }
        return image
    }
}
