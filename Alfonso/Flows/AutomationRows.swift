import SignedKit
import UIKit

/// One row on the pages of Automations, as values. Two equal rows look the same, so a page draws only when one of its rows changed.
struct AutomationRow: Equatable {
    enum Target: Hashable {
        case automation(LocatedFlow.ID), kind(String, title: String), paused, removed, templates, template(String)
    }

    enum Picture: Equatable {
        /// The Fonso that it works for. Without a picture of one, that of its kind stands in.
        case fonso(String?, name: String?, icon: String?)
        case icon(String?)
    }

    enum Tone { case quiet, waits, failed }

    /// Nil for one that has no page yet, such as an install that waits for its approval.
    var target: Target?
    var picture: Picture?
    /// A red dot at the picture: it needs the person.
    var isMarked = false
    let title: String
    /// The title is a sentence to somebody, as a reminder's is, and not a name.
    var isSentence = false
    var small: String?
    var tone = Tone.quiet
    /// The part of ``small`` that can be in another language than the app.
    var shared: SharedSentence?
    var trailing: String?
}

struct AutomationCard: Equatable {
    var heading: String?
    var rows: [AutomationRow]
}

/// The shared rules say which automation stands where, by its key. This makes the rows to draw from that.
@MainActor
struct AutomationRowMaker {
    private typealias Rules = AutomationsPageRules

    let words: AutomationWords
    let showsComputer: Bool
    private let rules: Rules?
    private let located: [LocatedFlow.ID: LocatedFlow]
    private let facts: [String: AutomationFacts]
    /// The picture of each kind.
    private let icons: [String: String]

    init(_ rows: [LocatedFlow], lookup: FlowLookup, now: Date, zoneID: String?, showsComputer: Bool, places: AutomationPlaces? = nil) {
        words = AutomationWords(now: now, zoneID: zoneID)
        self.showsComputer = showsComputer
        located = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        // A removed one has a page of its own and isn't among them.
        let all = rows.filter { $0.flow.state != FlowState.removed }.map { AutomationFacts($0, lookup: lookup) }
        facts = Dictionary(all.map { ($0.told.key, $0) }, uniquingKeysWith: { first, _ in first })
        icons = Dictionary(all.compactMap { facts in
            facts.told.kind.flatMap { kind in facts.icon.map { (kind.id, $0) } }
        }, uniquingKeysWith: min)
        rules = (places ?? AutomationPlaces()).arrange(all.map(\.told))
    }

    private func says(_ sentence: SharedSentence) -> String { words.causes.string(sentence) }

    // MARK: The pages

    struct Main: Equatable {
        var cards: [AutomationCard] = []
        /// Nothing is on, waits or is paused.
        var isEmpty = true
    }

    func main(removed: Bool, links: Bool) -> Main {
        guard let rules, case let .page(page)? = rules.main(.init(), now: words.now, zone: words.zone) else { return Main() }
        var cards = [
            AutomationCard(heading: says(rules.words.needsYou), rows: page.needs.compactMap(row)),
            AutomationCard(heading: says(rules.words.running), rows: page.running.compactMap(row)),
        ]
        var last: [AutomationRow] = []
        if page.paused > 0 {
            last.append(AutomationRow(target: .paused, title: String(localized: .Flows.flowsPausedTitle), trailing: SentenceValues().count(page.paused)))
        }
        if removed { last.append(AutomationRow(target: .removed, title: String(localized: .Flows.flowsRemovedTitle))) }
        if links { last.append(AutomationRow(target: .templates, title: String(localized: .Flows.flowsCanSetUp))) }
        cards.append(AutomationCard(rows: last))
        return Main(cards: cards.filter { !$0.rows.isEmpty }, isEmpty: page.needs.isEmpty && page.running.isEmpty && page.paused == 0)
    }

    private func row(_ need: Rules.Page.NeedRow) -> AutomationRow? {
        switch need {
        case let .one(key, need): return needing(key, need)
        case let .several(kind, title, need, line):
            return AutomationRow(target: .kind(kind, title: title), picture: .icon(icons[kind]), isMarked: true, title: title, small: says(line),
                                 tone: need.onlyWaits ? .waits : .failed, shared: line)
        }
    }

    private func row(_ run: Rules.Page.RunRow) -> AutomationRow? {
        switch run {
        case let .kind(kind, title, count, line, next):
            return AutomationRow(target: .kind(kind, title: title), picture: .icon(icons[kind]), title: title, small: next.map(says) ?? line,
                                 shared: next, trailing: SentenceValues().count(count))
        case let .one(key):
            guard let facts = facts[key] else { return nil }
            return row(key, small: facts.told.stands == .unknown ? located[facts.id].map { FlowPresentation.stateLabel($0.flow) } : facts.told.line)
        }
    }

    struct Kind: Equatable {
        let title: String
        /// Its purpose, or its short line when there's no more to say.
        let about: String?
        let cards: [AutomationCard]
        /// Some of them, those that need the person first.
        let first: [AutomationRow]
    }

    /// Nil when there are none of this kind any more.
    func kind(_ id: String) -> Kind? {
        guard let rules, let page = rules.kind(id, .init(), now: words.now, zone: words.zone) else { return nil }
        let needs = page.needs.compactMap { key in facts[key]?.need.flatMap { needing(key, $0) } }
        func due(_ heading: SharedSentence, _ rows: [Rules.KindPage.Due]) -> AutomationCard {
            AutomationCard(heading: says(heading), rows: rows.compactMap { row($0.key, small: nil, trailing: says($0.moment), isSentence: true) })
        }
        let paused = page.paused.compactMap { row($0, small: nil) }
        var cards: [AutomationCard], others: [AutomationRow]
        switch page.others {
        case let .byName(keys):
            others = keys.compactMap { row($0, small: nil, trailing: lastRun($0)) }
            cards = [AutomationCard(rows: needs + others)]
        case let .byDay(today, tomorrow, later):
            cards = [AutomationCard(heading: says(rules.words.needsYou), rows: needs), due(rules.words.today, today),
                     due(rules.words.tomorrow, tomorrow), due(rules.words.later, later)]
            others = cards.dropFirst().flatMap(\.rows)
        }
        cards.append(AutomationCard(heading: says(rules.words.pausedHeading), rows: paused))
        let asleep = paused.map { row in
            var row = row
            row.trailing = String(localized: .Flows.flowPaused)
            return row
        }
        let about: String? = switch page.about {
        case let .purpose(text)?: text
        case let .line(text)?: text
        case nil: nil
        }
        return Kind(title: page.title, about: about, cards: cards.filter { !$0.rows.isEmpty }, first: Array((needs + others + asleep).prefix(3)))
    }

    var pausedCards: [AutomationCard] {
        let rows = (rules?.paused(.init(), now: words.now) ?? []).compactMap { key in
            row(key, small: facts[key].flatMap { $0.told.kind?.title == $0.told.name ? nil : $0.told.kind?.title } ?? facts[key]?.told.line)
        }
        return rows.isEmpty ? [] : [AutomationCard(rows: rows)]
    }

    /// Exactly these, by name. The lists leave out what waits for the choice after a restore, and a page about those shows nothing else.
    func cards(of rows: [LocatedFlow]) -> [AutomationCard] {
        let keys = rows.map { AutomationFacts.key($0.id) }.sorted { facts[$0]?.told.name.localizedStandardCompare(facts[$1]?.told.name ?? "") == .orderedAscending }
        let rows = keys.compactMap { row($0, small: facts[$0]?.told.line) }
        return rows.isEmpty ? [] : [AutomationCard(rows: rows)]
    }

    func foundCards(_ typed: String) -> [AutomationCard] {
        guard case let .found(found)? = rules?.main(.init(typed: typed), now: words.now, zone: words.zone) else { return [] }
        let rows = found.rows.compactMap { row($0.key, small: $0.says, trailing: $0.isPaused ? String(localized: .Flows.flowPaused) : nil) }
        return rows.isEmpty ? [] : [AutomationCard(rows: rows)]
    }

    /// Removed ones have ended, so the rules of the list don't apply to them: they keep the order of their computer.
    func removed(_ row: LocatedFlow, lookup: FlowLookup) -> AutomationRow {
        let facts = AutomationFacts(row, lookup: lookup), title = facts.told.kind?.title
        return AutomationRow(target: row.flow.opensDetails ? .automation(row.id) : nil, picture: picture(facts), title: facts.told.name,
                             small: row.flow.endedBecause(on: row.computerName) ?? (title == facts.told.name ? nil : title) ?? facts.told.line,
                             trailing: row.flow.lastRun.map { FlowPresentation.ago($0.atMs, now: words.now) })
    }

    // MARK: One row

    private func needing(_ key: String, _ need: AutomationFacts.Need) -> AutomationRow? {
        guard let flow = facts[key].flatMap({ located[$0.id] }) else { return nil }
        let reason = words.reason(flow, need)
        var result = row(key, small: reason.text)
        result?.isMarked = true
        result?.tone = need.onlyWaits ? .waits : .failed
        result?.shared = reason.shared
        return result
    }

    private func lastRun(_ key: String) -> String? {
        facts[key]?.told.lastRun.map { FlowPresentation.ago($0.at, now: words.now) }
    }

    private func row(_ key: String, small: String?, trailing: String? = nil, isSentence: Bool = false) -> AutomationRow? {
        guard let facts = facts[key], let flow = located[facts.id] else { return nil }
        let line = [showsComputer ? flow.computerName : nil, small].compactMap(\.self).joined(separator: " · ")
        return AutomationRow(target: flow.flow.opensDetails ? .automation(facts.id) : nil, picture: picture(facts), title: facts.told.name,
                             isSentence: isSentence, small: line.isEmpty ? nil : line, trailing: trailing)
    }

    private func picture(_ facts: AutomationFacts) -> AutomationRow.Picture {
        .fonso(facts.told.fonso?.id, name: facts.told.fonso?.name, icon: facts.icon)
    }
}

/// Draws the rows. Each is a view of its own in its card, so that only those near the screen are made.
@MainActor
struct AutomationRowLayout {
    let layout: FlowBrowserLayout
    var search = PermissionSearch("")
    /// Wrote the shared sentences in the rows.
    var causes = CauseText()
    let avatar: (String?) -> UIImage?
    let open: (AutomationRow.Target) -> Void

    private static let side: CGFloat = 14, picture: CGFloat = 30, textStart: CGFloat = 55
    private var isLarge: Bool { layout.category.isAccessibilityCategory }

    func boxes(_ cards: [AutomationCard]) -> [MenuBox] {
        cards.flatMap { card -> [MenuBox] in
            let rows = card.rows.enumerated().map { row($1, isFirst: $0 == 0) }
            let group = MenuBox.scrollGroup(rows, width: layout.width, top: 0, style: FlowBrowserLayout.panel)
            return (card.heading.map { [layout.section($0)] } ?? []) + [group, .empty(20)]
        }
    }

    private func row(_ row: AutomationRow, isFirst: Bool) -> MenuBox {
        let width = layout.width, start = row.picture == nil ? Self.side : Self.textStart
        let arrow = row.target.map { _ in MenuBox.icon("chevron.right", size: 13, weight: .semibold, color: PaperPalette.inkFaint) }
        var end = width - Self.side - (arrow.map { $0.size.width + 8 } ?? 0)
        let number = row.trailing.map { MenuBox.text($0, layout.trailingFont, PaperPalette.inkSoft, width: end - start) }
        // Beside the text there's no room for it where the letters are large.
        if !isLarge, let number { end -= number.size.width + 10 }
        let inner = max(1, end - start)
        let tint = switch row.tone {
        case .quiet: PaperPalette.inkSoft
        case .waits: PaperPalette.warning
        case .failed: PaperPalette.brick
        }
        var lines = [layout.text(row.title, row.isSentence ? layout.sentenceFont : row.picture == nil ? layout.linkFont : layout.rowFont,
                                 PaperPalette.ink, width: inner, lines: isLarge ? 0 : 2, search: search)]
        if let small = row.small {
            lines.append(layout.text(small, layout.smallFont, tint, width: inner, lines: isLarge ? 0 : 1, search: search))
        }
        if isLarge, let number { lines.append(number) }
        let text = MenuBox.column(lines, gap: 1)
        let height = max(row.picture == nil ? 50 : 58, ceil(text.size.height) + 18)
        func middle(_ box: MenuBox) -> CGFloat { (height - box.size.height) / 2 }
        var pieces: [(MenuBox, CGPoint)] = [(text, CGPoint(x: start, y: middle(text)))]
        if let picture = row.picture {
            let y = isLarge ? 9 + max(0, (layout.rowFont.lineHeight - Self.picture) / 2) : (height - Self.picture) / 2
            pieces.append((box(picture), CGPoint(x: Self.side, y: y)))
            if row.isMarked { pieces.append((mark, CGPoint(x: Self.side + 20, y: y + 20))) }
        }
        if !isLarge, let number { pieces.append((number, CGPoint(x: end + 10, y: middle(number)))) }
        if let arrow { pieces.append((arrow, CGPoint(x: width - Self.side - arrow.size.width, y: middle(arrow)))) }
        if !isFirst { pieces.append((layout.hairline(width: width - start), CGPoint(x: start, y: 0))) }
        let content = MenuBox.positioned(pieces, width: width, height: height), label = spoken(row)
        let box = row.target.map { target in content.action(label) { open(target) } } ?? content.combined(label)
        return box.speaking(label, reason: row.shared, text: causes)
    }

    /// The picture says whose automation it is, so VoiceOver says it, too.
    private func spoken(_ row: AutomationRow) -> String {
        var parts = [row.title, row.small, row.trailing].compactMap(\.self)
        if case let .fonso(_, name?, _) = row.picture, !parts.contains(where: { $0.contains(name) }) { parts.append(name) }
        return parts.joined(separator: ", ")
    }

    private func box(_ picture: AutomationRow.Picture) -> MenuBox {
        switch picture {
        case let .icon(name): FlowIcons.box(name).inset(x: 4, top: 4, bottom: 4)
        case let .fonso(id, _, icon):
            MenuBox(size: CGSize(width: Self.picture, height: Self.picture)) {
                guard let image = avatar(id) else { return FlowIcons.box(icon).inset(x: 4, top: 4, bottom: 4).make() }
                let view = UIImageView(image: image)
                view.contentMode = .scaleAspectFit
                view.isAccessibilityElement = false
                return view
            }
        }
    }

    private var mark: MenuBox {
        .positioned([(.dot(13, color: PaperPalette.card), .zero), (.dot(9, color: PaperPalette.brick), CGPoint(x: 2, y: 2))], width: 13, height: 13)
    }
}
