import UIKit

extension ToolPageBlock.Plan {
    /// A changed file's name with its counts, and its folder below.
    mutating func changedFile(_ path: String, beside paths: [String], added: Int, removed: Int) {
        let computerPath = ComputerPath(path, beside: paths)
        let counts = "+\(added)  −\(removed)"
        let x = width - ceil(metrics.tw(counts, style: .monoFootnote))
        let top = next
        let inline = x >= width / 2
        line(computerPath.name, top: top, space: inline ? x - RichLayout.gapM : width, style: .headline)
        line(counts, x: inline ? x : 0, top: inline ? top : y, style: .monoFootnote, alignment: .right)
        line(computerPath.folder, top: y + RichLayout.gapXS, style: .monoFootnote, color: RichPalette.inkSoft)
    }

    mutating func files(_ files: [RichJSON]) {
        // All files share one line budget. The last visible hunk accounts for
        // everything past it, even when the budget ends at a file boundary.
        let changes = files.compactMap { file -> (path: String, fields: RichJSON, count: Int, added: Int, removed: Int)? in
            guard let fields = file["record"], let path = fields["path"]?.string else { return nil }
            var added = 0, removed = 0, count = 0
            for hunk in fields["hunks"]?.array ?? [] {
                for line in hunk["record"]?["lines"]?.array ?? [] {
                    guard let entry = line["record"], entry.members != nil else { continue }
                    count += 1
                    if entry["kind"]?.string == "add" { added += 1 }
                    if entry["kind"]?.string == "delete" { removed += 1 }
                }
            }
            return (path, fields, count, added, removed)
        }
        let omitted = max(0, changes.reduce(0) { $0 + $1.count } - ToolDiff.lineCap)
        var remaining = ToolDiff.lineCap
        let paths = changes.map(\.path)
        for (path, fields, count, added, removed) in changes {
            let hunks = fields["hunks"]?.array ?? []
            let change = fields["change"]?.string
            changedFile(path, beside: paths, added: added, removed: removed)
            if change == "move", let old = fields["from"]?.string {
                line(String(localized: .RichUI.cardMoved(old: old)), top: y + RichLayout.gapXS, style: .footnote, color: RichPalette.inkSoft)
            }
            guard remaining > 0 else { continue }
            var diff = ToolDiff(hunks: hunks, lineLimit: remaining, singleSided: change == "new" || change == "delete")
            remaining -= min(remaining, count)
            if remaining == 0, omitted > 0, let last = diff.hunks.lastIndex(where: { !$0.lines.isEmpty }) {
                var shown = Array(diff.hunks[...last])
                shown[last].omitted = omitted
                diff = ToolDiff(parsedHunks: shown)
            }
            if change == "new" {
                let lines = diff.hunks.flatMap(\.lines).map { ToolPageSource.Line(text: $0.text, number: $0.new, marks: $0.marks) }
                if !lines.isEmpty {
                    let body = ToolPageSource(lines)
                    place(.source(body), top: next, width: width, height: body.height)
                }
                if remaining == 0, omitted > 0 { line(String(localized: .RichUI.cardMoreLines(omitted: String(omitted), count: omitted)), style: .footnote, color: RichPalette.inkSoft) }
            } else if change != "delete", width >= 2 * 320 + RichLayout.gapM, !diff.hunks.isEmpty {
                let (before, after) = diff.columns()
                let column = (width - RichLayout.gapM) / 2
                let right = column + RichLayout.gapM
                let titles = next
                line(String(localized: .RichUI.diffBefore), top: titles, space: column, style: .footnote, color: RichPalette.inkSoft)
                line(String(localized: .RichUI.diffAfter), x: right, top: titles, space: column, style: .footnote, color: RichPalette.inkSoft)
                let start = y + RichLayout.gapS
                place(.diff(before), top: start, width: column, height: ToolDiffView.height(for: before))
                place(.diff(after), x: right, top: start, width: column, height: ToolDiffView.height(for: after))
            } else {
                place(.diff(diff), top: next, width: width, height: ToolDiffView.height(for: diff))
            }
        }
    }
}

extension ToolDiff {
    /// Pair each run of deletions with the additions replacing it. Padding
    /// belongs to the shorter side, never to the source line numbering.
    func columns() -> (Self, Self) {
        var left: [Hunk] = [], right: [Hunk] = []
        let blank = Line(kind: .plain, text: "", old: nil, new: nil, marks: [])
        for hunk in hunks {
            var old: [Line] = [], new: [Line] = []
            func align() {
                while old.count < new.count { old.append(blank) }
                while new.count < old.count { new.append(blank) }
            }
            for line in hunk.lines {
                switch line.kind {
                case .add: new.append(line)
                case .delete: old.append(line)
                case .context, .plain:
                    align()
                    var a = line, b = line
                    a.new = nil; b.old = nil
                    old.append(a); new.append(b)
                }
            }
            align()
            var before = hunk, after = hunk
            before.lines = old; after.lines = new
            after.omitted = 0
            left.append(before); right.append(after)
        }
        return (Self(parsedHunks: left), Self(parsedHunks: right))
    }
}
