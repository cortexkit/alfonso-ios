import UIKit

/// The page of a call that its tool's module sent no page for.
///
/// `occipital-call-view` describes it, as for the other two apps, as a list of
/// parts such as a caption, a table of facts or a file's lines. This file only
/// draws them, with the same blocks that a module's page is drawn from.
struct CallView: Equatable, Sendable {
    let json: RichJSON

    /// Answers nil for a call that the library has nothing to show of.
    init?(shown: RichJSON) {
        guard shown["show"]?.string == "view", let view = shown["view"], view["parts"]?.array?.isEmpty == false else { return nil }
        json = view
    }

    var title: String? { json["head"]?["title"]?.string }

    /// What the page keeps to measure itself again, for a new width or when
    /// somebody opens a folded part.
    var tree: RichJSON { .object([(Self.key, json)]) }
    private static let key = "callView"

    init?(tree: RichJSON) {
        guard let view = tree[Self.key] else { return nil }
        json = view
    }

    /// The work, asks and links that the page has a button for.
    var opens: Set<String> { Self.target(json["action"]).map { [$0] } ?? [] }

    static func target(_ action: RichJSON?) -> String? {
        action?["opens"]?["id"]?.string.flatMap { $0.isEmpty ? nil : $0 }
    }

    func blocks(width: CGFloat, page: ToolPageLayout, open: Set<String>) -> [(part: RichJSON, block: ToolPageBlock)] {
        var blocks: [(RichJSON, ToolPageBlock)] = []
        func add(_ part: RichJSON, _ draw: (inout ToolPageBlock.Plan) -> Void) {
            var plan = ToolPageBlock.Plan(width: width)
            draw(&plan)
            if plan.y > 0 { blocks.append((part, ToolPageBlock(elements: plan.parts, height: plan.y))) }
        }
        if let head = json["head"] { add(head) { $0.head(head) } }
        for (index, part) in (json["parts"]?.array ?? []).enumerated() {
            add(part) { $0.part(part, path: "/parts/\(index)", page: page) }
        }
        if let action = json["action"], let label = action["label"]?.string, let id = Self.target(action), open.contains(id) {
            add(action) { $0.place(.open(id: id, label: label), top: 0, width: width, height: 44) }
        }
        return blocks
    }

    /// Between two parts. A caption stands closer to what it names, and the
    /// room that its button takes above and below its words counts as gap.
    static func gap(after part: RichJSON, before next: RichJSON) -> CGFloat {
        let gap: CGFloat = part["kind"]?.string == "caption" ? RichLayout.gapS : 14
        return max(0, gap - buttonRoom(part) - buttonRoom(next))
    }

    /// How far the copy button of a caption reaches above and below its words.
    fileprivate static let copyReach: CGFloat = 6
    private static func buttonRoom(_ part: RichJSON) -> CGFloat {
        part["kind"]?.string == "caption" && part["copies"]?.string != nil ? copyReach : 0
    }
}

extension ToolPageBlock.Plan {
    fileprivate mutating func head(_ head: RichJSON) {
        let outcome = head["outcome"]
        let beside = head["beside"]?.string
        guard outcome != nil || beside?.isEmpty == false else { return }
        let words = outcome?["label"]?.string ?? ""
        let end = words.isEmpty ? 0 : ceil(metrics.tw(words, style: .subheadline)) + 23
        let inline = end == 0 || beside == nil || end + RichLayout.gapM + metrics.tw(beside ?? "", style: .subheadline) <= width
        line(beside, top: 0, space: inline ? width - end - (end > 0 ? RichLayout.gapM : 0) : width, style: .subheadline,
             color: RichPalette.inkSoft)
        if let outcome { self.outcome(outcome, x: beside == nil || !inline ? 0 : width - end, top: inline ? 0 : next) }
    }

    fileprivate mutating func outcome(_ outcome: RichJSON, x: CGFloat = 0, top: CGFloat? = nil) {
        let tone: RichTone
        let symbol: String
        switch (outcome["running"], outcome["tone"]?.string) {
        case (.bool(true)?, _): (tone, symbol) = (.info, "clock")
        case (_, "danger"): (tone, symbol) = (.danger, "xmark.circle")
        case (_, "warning"): (tone, symbol) = (.warning, "exclamationmark.circle")
        case (_, "success"): (tone, symbol) = (.success, "checkmark.circle")
        default: (tone, symbol) = (.neutral, "checkmark.circle")
        }
        marked(outcome["label"]?.string, symbol: symbol, tone: tone, x: x, top: top)
    }

    private mutating func marked(_ words: String?, symbol: String, tone: RichTone, x: CGFloat = 0, top: CGFloat? = nil) {
        guard let words, !words.isEmpty else { return }
        let top = top ?? next
        place(.mark(symbol: symbol, tone: tone), x: x, top: top, width: 17, height: metrics.l(.subheadline))
        line(words, x: x + 22, top: top, style: .subheadline, color: tone.ink)
    }

    fileprivate mutating func part(_ part: RichJSON, path: String, page: ToolPageLayout) {
        switch part["kind"]?.string {
        case "caption": caption(part)
        case "output": output(part, path: path, page: page)
        case "facts": facts(part["facts"]?.array ?? [])
        case "outcome": outcome(part)
        case "table": table(part, stacked: page.category.isAccessibilityCategory)
        case "state": state(part)
        case "hint":
            if part["style"]?.string == "info" {
                marked(part["text"]?.string, symbol: "info.circle", tone: .neutral)
            } else {
                line(part["text"]?.string, style: .subheadline, color: RichPalette.inkSoft)
            }
        case "lines":
            let lines = part["lines"]?.array ?? []
            let first = part.count("first")
            file(part, lines.enumerated().map { index, text in
                .init(text: text.string ?? "", number: first.flatMap { $0 <= Int.max - index ? $0 + index : nil })
            })
        case "linesAt":
            file(part, (part["rows"]?.array ?? []).map { .init(text: $0["text"]?.string ?? "", number: $0.count("number")) })
        case "matches":
            for file in part["files"]?.array ?? [] {
                if let path = file["path"]?.string, let scope = page.fileScope, scope.root != nil, let target = scope.file(path: path) {
                    foundFile(path, subtitle: nil, lines: (file["lines"]?.array ?? []).map(\.foundLine),
                              file: target, comparesHits: scope.comparesHits)
                    continue
                }
                line(file["path"]?.string, style: .monoFootnote, color: RichPalette.inkSoft)
                source((file["lines"]?.array ?? []).map(\.foundLine), top: y + RichLayout.gapS)
            }
        case "sourceMatches":
            for source in part["sources"]?.array ?? [] { found(source) }
        case "changes":
            let changes = part["changes"]?.array ?? []
            changed(changes)
        case "picture": picture(part, page: page)
        case "words":
            if let words = part["text"]?.string {
                card { $0.fold(words, markdown: true, path: path, page: page) }
            }
        case "parties":
            if let from = part["from"] { party(from) }
            for to in part["to"]?.array ?? [] { party(to, incoming: true) }
            line(part["note"]?.string, style: .subheadline, color: RichPalette.inkSoft)
        case "rows":
            for row in part["rows"]?.array ?? [] { entry(row) }
        default:
            // A kind of a later library: its words, so that nothing goes missing silently.
            line(part["plain"]?.string)
        }
    }

    // MARK: Words

    private mutating func caption(_ part: RichJSON) {
        guard var label = part["label"]?.string else { return }
        // The desktop sets some captions in capitals. Here all look alike.
        if label.count > 1, label == label.uppercased() { label = label.prefix(1) + label.dropFirst().lowercased() }
        let copies = part["copies"]?.string
        let facts = (part["facts"]?.array ?? []).compactMap(\.string).filter { !$0.isEmpty }.joined(separator: " · ")
        let room = width - (copies == nil ? 0 : 48)
        let height = metrics.t(label, style: .headline, width: room, maxLines: nil)
        let top = copies == nil ? 0 : CallView.copyReach
        line(label, top: top, space: room, style: .headline)
        let x = ceil(metrics.tw(label, style: .headline)) + RichLayout.gapM
        if x + metrics.tw(facts, style: .subheadline) <= room {
            line(facts, x: x, top: top + metrics.baseline(.headline) - metrics.baseline(.subheadline), space: room - x,
                 style: .subheadline, color: RichPalette.inkSoft)
        } else {
            line(facts, top: y, space: room, style: .subheadline, color: RichPalette.inkSoft)
        }
        if let copies {
            place(.copy(copies, label: String(localized: .RichUI.copyPart(part: label.lowercased()))), x: width - 44, top: 0, width: 44, height: height + 2 * CallView.copyReach)
            y = max(y, height + 2 * CallView.copyReach)
        }
    }

    private mutating func facts(_ facts: [RichJSON]) {
        let words = facts.compactMap { fact -> String? in
            guard let text = fact["text"]?.string, !text.isEmpty else { return nil }
            return fact["label"]?.string.map { "\($0) \(text)" } ?? text
        }
        line(words.joined(separator: " · "), style: .subheadline, color: RichPalette.inkSoft)
    }

    private mutating func table(_ part: RichJSON, stacked: Bool) {
        if let refusal = part["refusal"] {
            marked(refusal["title"]?.string, symbol: "xmark.circle", tone: .danger)
            line(refusal["detail"]?.string, x: 22, top: y + RichLayout.gapXS, style: .subheadline)
        }
        for row in part["rows"]?.array ?? [] {
            guard let name = row["name"]?.string, let text = row["text"]?.string else { continue }
            fact(.init(label: name, text: text, detail: row["code"]?.string ?? ""), stacked: stacked)
        }
    }

    private mutating func state(_ part: RichJSON) {
        let ended = part["mark"]?.string == "package" ? "shippingbox" : "checkmark.circle"
        let look: (String, RichTone) = switch part["state"]?.string {
        case "running": ("clock", .info)
        case "ended": (ended, .neutral)
        case "accepted": (ended, .success)
        case "failed": ("xmark.circle", .danger)
        default: ("info.circle", .neutral)
        }
        marked(part["words"]?.string, symbol: look.0, tone: look.1)
        line(part["beside"]?.string, x: 22, top: y + RichLayout.gapXS, style: .monoFootnote, color: RichPalette.inkSoft)
    }

    private mutating func party(_ party: RichJSON, incoming: Bool = false) {
        guard let name = party["name"]?.string else { return }
        let top = next
        if incoming { place(.mark(symbol: "arrow.right", tone: .muted), top: top, width: 20, height: 24) }
        if let id = party["agent"]?.string {
            place(.agent(id, name: name), x: 28, top: top, width: width - 28, height: 24)
        } else {
            line(name, x: 28, top: top + max(0, (24 - metrics.l(.headline)) / 2), style: .headline)
        }
    }

    private mutating func entry(_ row: RichJSON) {
        guard let label = row["label"]?.string else { return }
        let top = next
        let state = row["state"]
        let words = state?["text"]?.string ?? ""
        let end = words.isEmpty ? 0 : ceil(metrics.tw(words, style: .subheadline))
        let id = row["agent"]?.string
        let inline = end == 0 || end + RichLayout.gapM + metrics.tw(label, style: .body) + (id == nil ? 0 : 28) <= width
        let space = inline && end > 0 ? width - end - RichLayout.gapM : width
        if let id { place(.agent(id, name: label), top: top, width: space, height: 24) }
        else { line(label, top: top, space: space) }
        let tone = state?["tone"]?.string.flatMap(RichTone.init(rawValue:)) ?? .neutral
        if inline, end > 0 {
            line(words, x: width - end, top: top + metrics.baseline(.body) - metrics.baseline(.subheadline), space: end + 1, style: .subheadline, color: tone.ink, alignment: .right)
        }
        line(row["detail"]?.string, top: y + RichLayout.gapXS, style: .subheadline, color: RichPalette.inkSoft)
        if !inline { line(words, top: y + RichLayout.gapXS, style: .subheadline, color: tone.ink) }
    }

    /// Draws into a card of its own, as a message or a note stands in the chat.
    private mutating func card(_ draw: (inout Self) -> Void) {
        let pad: CGFloat = 12
        var inner = Self(width: width - 2 * pad)
        draw(&inner)
        guard inner.y > 0 else { return }
        let top = next
        place(.card, top: top, width: width, height: inner.y + 2 * pad)
        for part in inner.parts {
            place(part.element, x: part.frame.minX + pad, top: top + pad + part.frame.minY,
                  width: part.frame.width, height: part.frame.height)
        }
    }

    // MARK: Code

    /// A command's output scrolls sideways, as in a terminal. Prose that some
    /// tools answer in one long line has to wrap to be read.
    private mutating func output(_ part: RichJSON, path: String, page: ToolPageLayout) {
        guard let text = part["text"]?.string, !text.isEmpty else { return }
        let lines = ToolPageSource.lines(text)
        let expanded = page.expanded.contains(path)
        if lines.contains(where: { $0.text.utf16.count > 160 }) {
            card { plan in
                let spec = { (limit: Int?) in RichTextSpec(text: text, style: .monoFootnote, maxLines: limit, tone: RichPalette.ink, typography: .tool) }
                let short = plan.metrics.measure(spec(12), width: plan.width)
                plan.line(text, style: .monoFootnote, limit: expanded ? nil : 12)
                if short.isTruncated || short.laidOutGlyphCount < short.totalGlyphCount { plan.showAll(path, expanded: expanded) }
            }
            return
        }
        let head = part["fold"]?.count("head") ?? lines.count
        let tail = part["fold"]?.count("tail") ?? 0
        // Two more lines aren't worth a button.
        guard lines.count > head + tail + 2 else { source(lines); return }
        if expanded {
            source(lines)
        } else {
            source(Array(lines.prefix(head)))
            line(String(localized: .RichUI.moreLines(
                number: String(lines.count - head - tail), count: lines.count - head - tail)), top: y + RichLayout.gapS, style: .footnote, color: RichPalette.inkSoft,
                 alignment: .center)
            source(Array(lines.suffix(tail)), top: y + RichLayout.gapS)
        }
        showAll(path, expanded: expanded)
    }

    private mutating func showAll(_ path: String, expanded: Bool) {
        place(.showAll(path: path, expanded: expanded), top: y, width: width, height: 44)
    }

    private mutating func source(_ lines: [ToolPageSource.Line], gaps: Bool = false, top: CGFloat? = nil) {
        guard !lines.isEmpty else { return }
        let body = ToolPageSource(lines, gaps: gaps)
        place(.source(body), top: top ?? next, width: width, height: body.height)
    }

    private mutating func file(_ part: RichJSON, _ lines: [ToolPageSource.Line]) {
        line(part["path"]?.string, style: .monoFootnote, color: RichPalette.inkSoft)
        line(part["label"]?.string, top: y + RichLayout.gapXS, style: .subheadline, color: RichPalette.inkSoft)
        source(lines, gaps: true)
        line(part["more"]?.string, top: y + RichLayout.gapS, style: .footnote, color: RichPalette.inkSoft)
    }

    /// Hits in messages, notes and memories are prose, so they wrap.
    private mutating func found(_ source: RichJSON) {
        if let id = source["agent"]?.string {
            place(.agent(id, name: source["name"]?.string), top: next, width: width, height: 24)
        } else {
            line(source["name"]?.string, style: .headline)
        }
        line(source["detail"]?.string, top: y + RichLayout.gapXS, style: .footnote, color: RichPalette.inkSoft)
        for entry in source["lines"]?.array ?? [] {
            line(entry["text"]?.string, top: y + RichLayout.gapS, style: .subheadline)
        }
    }

    private mutating func changed(_ changes: [RichJSON]) {
        let paths = changes.compactMap { $0["path"]?.string }
        var room = ToolDiff.lineCap
        for change in changes {
            guard let path = change["path"]?.string else { continue }
            var hunks: [ToolDiff.Hunk] = [], added = 0, removed = 0, left = 0
            for hunk in change["hunks"]?.array ?? [] {
                var lines = (hunk["lines"]?.array ?? []).map(\.changedLine)
                for plain in (hunk["plain"]?.array ?? []).reversed() {
                    let at = min(plain.count("before") ?? lines.count, lines.count)
                    lines.insert(.init(kind: .plain, text: plain["text"]?.string ?? "", old: nil, new: nil, marks: plain.marks("marks")), at: at)
                }
                added += lines.count { $0.kind == .add }
                removed += lines.count { $0.kind == .delete }
                left += max(0, lines.count - room)
                let shown = Array(lines.prefix(room))
                room -= shown.count
                guard !shown.isEmpty else { continue }
                hunks.append(.init(title: hunk["title"]?.string.flatMap { $0.isEmpty ? nil : $0 },
                                   hasGutter: hunk["numbered"] == .bool(true), lines: shown))
            }
            changedFile(path, beside: paths, added: added, removed: removed)
            if let last = hunks.indices.last { hunks[last].omitted = left }
            else if left > 0 { line(String(localized: .RichUI.cardMoreLines(omitted: String(left), count: left)), style: .footnote, color: RichPalette.inkSoft) }
            let diff = ToolDiff(parsedHunks: hunks)
            if !hunks.isEmpty { place(.diff(diff), top: next, width: width, height: ToolDiffView.height(for: diff)) }
        }
    }

    private mutating func picture(_ part: RichJSON, page: ToolPageLayout) {
        if let id = part["sha256"]?.string, let file = page.resultFiles.first(where: { $0.id == id }) {
            let ratio = file.width.flatMap { w in file.height.map { CGFloat($0) / CGFloat(w) } }
            place(.picture(file), top: 0, width: width, height: ratio.map { min(320, max(80, ceil(width * $0))) } ?? 180)
        }
        line([part["name"]?.string, part["detail"]?.string].compactMap { $0 }.joined(separator: " · "),
             style: .subheadline, color: RichPalette.inkSoft)
    }
}

private extension RichJSON {
    func count(_ key: String) -> Int? {
        guard case .number(let text)? = self[key], let value = Int(text), value >= 0 else { return nil }
        return value
    }

    /// Ranges in bytes of this entry's text.
    func marks(_ key: String) -> [NSRange] {
        guard let text = self["text"]?.string else { return [] }
        return (self[key]?.array ?? []).compactMap { range in
            guard let ends = range.array, ends.count == 2, case .number(let a) = ends[0], case .number(let b) = ends[1],
                  let start = Int(a), let end = Int(b), start >= 0, start < end else { return nil }
            return ReviewableSourceView.textRange(bytes: start..<end, file: text)
        }
    }

    var foundLine: ToolPageSource.Line {
        let text = self["text"]?.string
        return .init(text: text ?? "", number: count("number"), marks: marks("spans"), comparable: text != nil && self["cut"] != .bool(true))
    }

    var changedLine: ToolDiff.Line {
        let kind: ToolDiff.Kind = switch self["change"]?.string {
        case "added": .add
        case "removed": .delete
        case "same": .context
        default: .plain
        }
        return .init(kind: kind, text: self["text"]?.string ?? "", old: count("old"), new: count("new"), marks: marks("marks"))
    }
}
