import SignedKit
import UIKit

final class ComputerVersionPartsPage: ComputerVersionPage {
    private let computerKey: String

    init(computerKey: String, versions: ComputerVersions, close: @escaping () -> Void, clock: MenuPageClock = .init()) {
        self.computerKey = computerKey
        super.init(versions: versions, clock: clock)
        self.close = close
    }

    required init?(coder: NSCoder) { nil }
    override var sides: CGFloat { 16 }
    override var topPadding: CGFloat { 16 }
    override var bottomPadding: CGFloat { 16 }

    override func viewDidLoad() {
        super.viewDidLoad()
        scroll.rowGap = 9
    }

    override func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        guard let versions, let one = versions.pages?.computers[computerKey] else { return [] }
        let parts = one.parts
        setBar(parts.title)
        let layout = ComputerVersionLayout(width: width, category: category, words: .init(now: now))
        let context = versions.reach(for: computerKey) == .connected ? parts.on : parts.line ?? parts.on
        var boxes = [layout.disclosure(parts.title, below: context, version: one.cortexkit?.version)]
        for group in parts.groups {
            if let heading = group.heading { boxes.append(layout.section(heading).inset(top: 5)) }
            let rows = group.rows.map { row in
                let below = row.lines.map { layout.detail($0, width: layout.inner) }
                // A computer also has a sentence for a part that runs well, in English. Under every row it would only hide the few that matter.
                let quotes = row.needsAttention ? row.quotes.map { layout.quote($0, width: layout.inner) } : []
                let first = layout.pair(name: layout.title(row.name, width: layout.inner),
                    value: layout.detail(row.version, width: layout.inner, color: row.isStrong ? PaperPalette.ink : PaperPalette.inkSoft,
                                         weight: row.isStrong ? .semibold : .regular), width: layout.inner)
                return layout.row([first] + below + quotes)
            }
            boxes.append(layout.group(rows))
        }
        return boxes
    }
}

final class ComputerUpdatesPage: ComputerVersionPage {
    private weak var sheet: ComputerUpdateSheet?

    init(versions: ComputerVersions, close: @escaping () -> Void, clock: MenuPageClock = .init()) {
        super.init(versions: versions, showsUpdates: true, clock: clock)
        self.close = close
    }

    required init?(coder: NSCoder) { nil }
    override var sides: CGFloat { 16 }
    override var topPadding: CGFloat { 16 }
    override var bottomPadding: CGFloat { 16 }

    override func viewDidLoad() {
        super.viewDidLoad()
        scroll.rowGap = 9
    }

    override func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        guard let versions, let page = versions.pages?.updates else { return [] }
        let layout = ComputerVersionLayout(width: width, category: category, words: .init(now: now))
        setBar(layout.words.string(page.title))
        let computers = page.computers.map { row in
            layout.computer(row, connected: versions.reach(for: row.id) == .connected)
        }
        let updates = page.parts.flatMap { row -> [MenuBox] in
            let open = versions.openNotes.contains(row.id), loading = versions.loadingNotes.contains(row.id)
            let heading = layout.update(row, open: open, loading: loading) { [weak versions] in versions?.toggleNotes(row.id) }
            guard open, let notes = row.notes else { return [heading] }
            return [heading, layout.releaseNotes(notes, row: row)]
        }
        return round(layout) + [layout.section(page.computersHeading), layout.group(computers)] + button(page, layout)
            + [layout.section(page.newsHeading).inset(top: 5), layout.group(updates)]
    }

    /// A round stands above everything else, so that it's found again after its sheet was closed.
    private func round(_ layout: ComputerVersionLayout) -> [MenuBox] {
        guard let stand = versions?.round?.stand else { return [] }
        let rows = stand.lines.map { layout.roundLine($0) }
        let card = layout.group(rows).action(layout.words.string(stand.title)) { [weak self] in self?.openSheet() }
        return [layout.section(stand.title), card.speaking(stand.title.language)]
    }

    private func button(_ page: AllComputers.Updates, _ layout: ComputerVersionLayout) -> [MenuBox] {
        guard let button = page.updateButton else { return [] }
        let sheet = HiringLayout(width: layout.width, category: layout.category, scale: max(1, traitCollection.displayScale))
        return [sheet.button(layout.words.string(button.says)) { [weak self] in
            self?.versions?.round?.open()
            self?.openSheet()
        }.speaking(button.says.language)]
    }

    private func openSheet() {
        guard let round = versions?.round, round.window != nil || round.stand != nil, sheet == nil, presentedViewController == nil else { return }
        let sheet = ComputerUpdateSheet(round: round)
        self.sheet = sheet
        present(sheet, animated: true)
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if presentedViewController == nil { versions?.round?.pageClosed() }
    }
}

extension ComputerVersionLayout {
    var inner: CGFloat { max(1, width - 32) }

    func section(_ text: SharedSentence) -> MenuBox {
        .section(words.string(text), width: width, category: category, scales: true, header: true).speaking(text.language)
    }

    func pair(name: MenuBox, value: MenuBox, width: CGFloat) -> MenuBox {
        if name.size.width + value.size.width + 10 <= width {
            let height = max(name.size.height, value.size.height)
            return .positioned([(name, CGPoint(x: 0, y: (height - name.size.height) / 2)),
                                (value, CGPoint(x: width - value.size.width, y: (height - value.size.height) / 2))],
                               width: width, height: height)
        }
        return .column([name, value], gap: 3, width: width)
    }

    func row(_ parts: [MenuBox]) -> MenuBox {
        MenuBox.column(parts, gap: 4, width: inner).inset(x: 16, top: 10, bottom: 10, width: width)
    }

    func group(_ rows: [MenuBox]) -> MenuBox {
        guard !rows.isEmpty else { return .empty(0) }
        let separated = rows.enumerated().map { index, row in
            guard index > 0 else { return row }
            let line = MenuBox(size: CGSize(width: width, height: 1 / max(1, UITraitCollection.current.displayScale))) {
                let view = UIView()
                view.backgroundColor = PaperPalette.hairline
                view.accessibilityElementsHidden = true
                return view
            }
            return .column([line, row], gap: 0, width: width)
        }
        return .scrollGroup(separated, width: width, top: 0, style: style)
    }

    func computer(_ row: AllComputers.ComputerUpdate, connected: Bool) -> MenuBox {
        let dot = MenuBox.dot(8, color: connected ? PaperPalette.moss : PaperPalette.inkFaint)
        let measure = max(1, inner - dot.size.width - 9)
        let name = title(words.string(row.name), width: measure).speaking(row.name.language)
        let line = pair(name: name, value: detail(row.says, width: measure), width: measure)
        let quote = row.quote.map { [self.quote($0, width: measure)] } ?? []
        let copy = MenuBox.column([line] + quote, gap: 3, width: measure)
        let block = MenuBox.positioned([(dot, CGPoint(x: 0, y: (name.size.height - 8) / 2)),
                                        (copy, CGPoint(x: dot.size.width + 9, y: 0))], width: inner, height: copy.size.height)
        return block.inset(x: 16, top: 10, bottom: 10, width: width)
    }

    func roundLine(_ line: AllComputers.RunLine) -> MenuBox {
        let measure = max(1, inner - 24 - 9)
        let sign = ComputerUpdateSheet.sign(line.state)
        let refusal = line.refusal.map { [detail($0, width: measure, color: PaperPalette.amber)] } ?? []
        let copy = MenuBox.column([title(words.string(line.name), width: measure).speaking(line.name.language), detail(line.says, width: measure)]
                                  + refusal, gap: 2, width: measure)
        return MenuBox.positioned([(sign, CGPoint(x: (24 - sign.size.width) / 2, y: (copy.size.height - sign.size.height) / 2)),
                                   (copy, CGPoint(x: 33, y: 0))], width: inner, height: copy.size.height)
            .inset(x: 16, top: 10, bottom: 10, width: width)
    }

    func update(_ row: AllComputers.PartUpdate, open: Bool, loading: Bool, toggle: @escaping () -> Void) -> MenuBox {
        let available = row.askNotes != nil || row.notes != nil
        // The spinner and both chevrons occupy the same space, including when a catalog stops offering notes.
        let slot: CGFloat = 24
        let measure = max(1, inner - slot - 6)
        let first = pair(name: title(row.name, width: measure), value: detail(row.versions, width: measure), width: measure)
        let labelBelow = row.comesWith?.says
        let copy = MenuBox.column([first] + (labelBelow.map { [detail($0, width: measure)] } ?? []), gap: 3)
        let mark = loading ? MenuBox.spinner() : MenuBox.icon(open ? "chevron.down" : "chevron.forward", size: 12, weight: .semibold)
        let height = max(slot, copy.size.height)
        var pieces = [(copy, CGPoint(x: 16, y: 10))]
        if available {
            pieces.append((mark, CGPoint(x: width - 16 - (slot + mark.size.width) / 2, y: 10 + (height - mark.size.height) / 2)))
        }
        let box = MenuBox.positioned(pieces, width: width, height: height + 20)
        guard available else { return box }
        let hint: String = if loading { String(localized: .Computers.readingReleaseNotes) }
            else if open { String(localized: .Computers.closeReleaseNotes) }
            else { String(localized: .Computers.openReleaseNotes) }
        let label = [row.name, words.string(row.versions)].joined(separator: ", ")
        let button = box.action(label, perform: toggle).speaking(row.versions.language)
        return .init(size: button.size) {
            let view = button.make()
            view.accessibilityHint = hint
            return view
        }
    }

    func releaseNotes(_ notes: AllComputers.ReleaseNotes, row: AllComputers.PartUpdate) -> MenuBox {
        let measure = max(1, inner - 20)
        let language = row.versions.language
        var boxes: [MenuBox] = []
        for note in notes.versions {
            let version = title(note.version, width: measure)
            if let at = note.publishedAtMs {
                let date = SharedSentence(language: language, pieces: [.time(at: at, form: .day)])
                boxes.append(pair(name: version, value: detail(date, width: measure), width: measure))
            } else {
                boxes.append(version)
            }
            let typography = ProseStyle(font: PaperText.font(.footnote, category: category), color: PaperPalette.ink, lineSpacing: 2)
            let reader = MarkdownProseStyle.releaseNotes(typography)
            let height = MarkdownProseView.height(markdown: note.text, width: measure, category: category, style: reader)
            if height > 0 {
                boxes.append(.init(size: CGSize(width: measure, height: height)) {
                    MarkdownProseView(markdown: note.text, style: reader)
                })
            }
            if note.isCut, !note.text.hasSuffix("…") { boxes.append(detail("…", width: measure)) }
        }
        if let older = notes.older { boxes.append(detail(older, width: measure)) }
        if let others = row.others { boxes.append(detail(others, width: measure)) }
        let inset = MenuBox.column(boxes, gap: 6, width: measure).inset(x: 10, top: 10, bottom: 10, width: inner)
            .card(.init(radius: 12, fill: PaperPalette.paper, border: .hairline))
        return inset.inset(x: 16, bottom: 10, width: width)
    }
}
