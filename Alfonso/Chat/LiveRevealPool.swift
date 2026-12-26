import Foundation
import QuartzCore

/// Where a received passage may be cut for a reveal step.
///
/// Each batch of words makes the passage longer. What its settled part holds
/// (`GrowingText`) is kept, so a batch reads only the text after that.
struct LiveRevealIndex {
    struct Boundary: Equatable {
        /// Characters before the boundary.
        let count: Int
        /// UTF-8 bytes before it.
        let offset: Int
    }

    struct Found: Equatable {
        var boundaries: [Boundary] = []
        /// Links, then components.
        var links: [LiveRevealMarkdown.LinkSpan] = []
        var componentEnds: [Int] = []
        var characters = 0
        var bytes = 0
        /// The text ends in the middle of a word, or right after one.
        var endsInWord = false
        fileprivate var codeSpan = 0
    }

    private(set) var found = Found()
    private var growing = GrowingText { Found() }

    mutating func read(_ text: String, components: Bool) {
        // Only a whole read knows where a component ends.
        guard !components else {
            growing = GrowingText { Found() }
            found = Found()
            Self.add(text, components: true, to: &found)
            return
        }
        let rest = growing.rest(of: text) { part, found in
            var next = found
            guard Self.add(part, components: false, to: &next) else { return false }
            found = next
            return true
        }
        found = growing.state
        Self.add(rest, components: false, to: &found)
    }

    /// Adds the text after `found`. False when a link or a fenced block runs
    /// past its end.
    @discardableResult
    private static func add(_ text: String, components: Bool, to found: inout Found) -> Bool {
        let start = found.characters
        let read = LiveRevealMarkdown.scanLinks(in: text, codeSpan: found.codeSpan)
        found.codeSpan = read.codeSpan
        var links = read.spans
        if components {
            let components = LiveRevealMarkdown.componentSpans(in: text)
            links += components
            found.componentEnds += components.filter(\.complete).map { start + $0.range.upperBound }
        }
        links = links.map {
            LiveRevealMarkdown.LinkSpan(range: start + $0.range.lowerBound..<start + $0.range.upperBound, complete: $0.complete)
        }
        let linkBoundaries = Set(links.flatMap { $0.complete ? [$0.range.lowerBound, $0.range.upperBound] : [$0.range.lowerBound] })
        let ordered = links.sorted { $0.range.lowerBound < $1.range.lowerBound }
        var next = 0
        var linkedUntil = 0
        var index = text.startIndex
        while index < text.endIndex {
            let character = text[index]
            let from = index
            text.formIndex(after: &index)
            found.characters += 1
            found.endsInWord = !character.isWhitespace
            found.bytes += text.utf8.distance(from: from, to: index)
            let total = found.characters
            while next < ordered.count, ordered[next].range.lowerBound < total {
                linkedUntil = max(linkedUntil, ordered[next].range.upperBound)
                next += 1
            }
            if total >= linkedUntil, character.isWhitespace || index == text.endIndex || linkBoundaries.contains(total) {
                found.boundaries.append(Boundary(count: total, offset: found.bytes))
            }
        }
        found.links += links
        return !read.isOpen
    }
}

/// The display link owns only a weak target, and exists only with pending words.
@MainActor
final class LiveRevealClock: NSObject {
    var onTick: (() -> Void)?
    private var link: CADisplayLink?
    var isRunning: Bool { link != nil }

    func start() {
        guard link == nil else { return }
        let link = CADisplayLink(target: Target(self), selector: #selector(Target.tick))
        link.preferredFrameRateRange = AppFrameRate.standard
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func stop() {
        link?.invalidate()
        link = nil
    }

    isolated deinit { link?.invalidate() }

    @MainActor private final class Target: NSObject {
        weak var clock: LiveRevealClock?
        init(_ clock: LiveRevealClock) { self.clock = clock }
        @objc func tick() { clock?.onTick?() }
    }
}
