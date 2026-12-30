import Foundation
import UIKit

/// The models stay on the main actor. Only the content used to draw this tab
/// crosses to the preparer; a change to a different list does not rebuild it.
struct AgentDetailsInput: Equatable, @unchecked Sendable {
    struct Work: Equatable {
        let entries: [AgentWorkEntry]
        let running: [AgentWorkEntry]?
        let paused: [AgentWorkEntry]?
        var waiting: [AgentWorkEntry] = []
        let parents: [AgentWorkEntry]
        let kinds: [String]
        let filter: String
        let counts: [String: Int]?
        let pausedCounts: [String: Int]?
        let switching: Bool
        let more: Bool
        let loading: Bool
        let transcripts: Set<AgentWorkKey>
    }

    struct Asks: Equatable {
        let open: [AgentPagePresentation.NeedsYouItem]
        let closed: [AgentClosedAsk]
        let more: Bool
        let loading: Bool
    }

    struct Timeline: Equatable {
        let entries: [AgentTimelineEntry]
        let more: Bool
        let loading: Bool
    }

    struct Shells: Equatable {
        let filter: ShellsFilter
        let entries: [ShellRow]
        let hasList: Bool
        let failed: Bool
        let work: [AgentWorkEntry]
        let transcripts: Set<AgentWorkKey>
    }

    enum Content: Equatable {
        case unavailable, unread, work(Work), asks(Asks), timeline(Timeline), shells(Shells)
    }

    let agent: AgentFleetRow
    let tint: CreatureTint
    let reach: AgentPagePresentation.ComputerReach
    let holder: String?
    let computer: String?
    let scopeComputer: String?
    let linkScopeID: ObjectIdentifier
    let mentions: MentionDisplaySnapshot
    let tabs: [AgentHistoryTab]
    let selected: AgentHistoryTab
    let counts: [AgentHistoryTab: String]
    let failed: Bool
    let content: Content
    let width: CGFloat
    let textSize: String
    let displayScale: CGFloat
}

struct AgentDetailsRow: Equatable, @unchecked Sendable {
    enum ID: Hashable, Sendable {
        case header, tabs, workFilters, shellFilters, harnessMove
        case heading(String), workDay(AgentWorkKey), timelineDay(String)
        case work(AgentWorkKey, WorkSection), note(String), ask(String), timeline(String), shell(String)
        case older(AgentHistoryTab)
    }

    enum WorkSection: Hashable, Sendable { case running, waiting, paused, finished }

    enum Action: Equatable {
        case tab(AgentHistoryTab), workFilter(String), shellFilter(ShellsFilter), older(AgentHistoryTab)
        case detailsTab(DetailsTab), configurationTab(ConfigurationTab)
        case work(AgentWorkEntry), transcript(AgentWorkEntry), ask(String), shell(ShellRow, String)
        case openHarnessMove, stopHarnessMove, retryHarnessMove
    }

    enum Clock: Equatable {
        case state(AgentFleetRow, AgentPagePresentation.ComputerReach, String?)
        case live(AgentWorkEntry, String?)
        case duration(AgentWorkEntry)
        case closed(AgentClosedAsk)
        case day(Int64)
        case shell(ShellRow)

        func text(at now: Date) -> String {
            switch self {
            case let .state(agent, reach, holder):
                AgentPagePresentation.stateLine(for: agent, now: now, reach: reach, holderName: holder).text
            case let .live(entry, owner): AgentHistoryPresentation.liveLine(entry, ownerName: owner, now: now)
            case let .duration(entry): AgentHistoryPresentation.duration(of: entry, now: now) ?? ""
            case let .closed(ask): "\(AgentHistoryPresentation.outcome(ask.outcome)) · \(BoardTime.relative(ask.closedAtMs, now: now))"
            case let .day(ms): AgentHistoryPresentation.dayHeading(ms, now: now).inCapitals
            case let .shell(row): ShellsWording.mark(row, now: now).text
            }
        }
    }

    typealias Piece = AgentPagePiece<Action>
    let id: ID
    let width: CGFloat
    let bodyHeight: CGFloat
    var before: CGFloat = 0
    var after: CGFloat = 0
    var pieces: [Piece] = []
    var clock: [Int: Clock] = [:]
    var card: AgentBoardRow.Position? = nil
    var radius: CGFloat = 20
    var note: AgentBoardRow.Note? = nil
    var action: Action? = nil
    var accessibilityHint: String? = nil
    var opacity: CGFloat = 1
    var stripWidth: CGFloat? = nil

    static func height(for row: Self, width: CGFloat) -> CGFloat {
        precondition(width == row.width, "A details row must be prepared at its drawing width")
        return row.before + row.bodyHeight + row.after
    }
}

actor AgentDetailsRowPreparer {
    typealias Row = AgentDetailsRow
    typealias Piece = Row.Piece
    typealias Ink = AgentBoardRow.Ink
    typealias Font = AgentBoardRow.Font
    typealias History = AgentHistoryPresentation

    private struct Key: Hashable {
        let text: String
        let font: Font
        let width: CGFloat
        let lines: Int
    }

    private var heights: [Key: CGFloat] = [:]
    private struct Question: Hashable {
        let text: String
        let project: ProjectInformation?
        let mentions: MentionDisplaySnapshot
        let width: CGFloat
        let tint: CreatureTint
    }
    private var closedQuestions: [Question: (NSAttributedString, CGFloat)] = [:]
    private var openQuestions: [Question: (text: NSAttributedString, height: CGFloat)] = [:]
    private var lastCategory: String?
    private var displayScale: CGFloat = 1
    private var measurements = 0
    private var byTab: [AgentHistoryTab: (AgentDetailsInput, [Row])] = [:]

    struct Result: Sendable {
        let rows: [Row]
        let measurements: Int
    }

    func prepare(_ input: AgentDetailsInput, now: Date) -> Result {
        guard !Task.isCancelled else { return Result(rows: [], measurements: 0) }
        if let cached = byTab[input.selected], cached.0 == input { return Result(rows: cached.1, measurements: 0) }
        if input.textSize != lastCategory || input.displayScale != displayScale
            || heights.count > 4_096 || closedQuestions.count > 512 || openQuestions.count > 128 {
            heights.removeAll(keepingCapacity: true)
            closedQuestions.removeAll(keepingCapacity: true)
            openQuestions.removeAll(keepingCapacity: true)
            byTab.removeAll(keepingCapacity: true)
            lastCategory = input.textSize
            displayScale = input.displayScale
        }
        measurements = 0
        let rows = assemble(input, now: now)
        if !Task.isCancelled { byTab[input.selected] = (input, rows) }
        return Result(rows: rows, measurements: measurements)
    }

    func prepareHarnessMove(_ content: HarnessMoveDetailsContent, name: String, width: CGFloat,
                            textSize: String, scale: CGFloat, now: Date) -> [Row] {
        displayScale = max(1, scale)
        return harnessRows(content, name: name, width: width, textSize: textSize, now: now)
    }

    func box(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) -> CGRect {
        CGRect(x: x, y: y, width: max(0, width), height: max(0, height))
    }

    // Rounding each line to a whole point adds several points to a stack of
    // short rows. Use the same device-pixel grid as the rest of the page.
    private func ceiling(_ points: CGFloat) -> CGFloat { ceil(points * displayScale) / displayScale }
    private var hairline: CGFloat { 1 / displayScale }

    func lineHeight(_ font: Font) -> CGFloat { ceiling(font.ui.lineHeight) }

    func natural(_ text: String, _ font: Font) -> CGFloat {
        ceiling((text as NSString).size(withAttributes: [.font: font.ui]).width)
    }

    func textHeight(_ text: String, _ font: Font, _ width: CGFloat, lines: Int) -> CGFloat {
        if lines == 1 { return lineHeight(font) }
        let key = Key(text: text, font: font, width: width, lines: lines)
        if let height = heights[key] { return height }
        let value = NSAttributedString(string: text, attributes: [.font: font.ui])
        let height = measure(value, width: width, lines: lines)
        heights[key] = height
        return height
    }

    func measure(_ text: NSAttributedString, width: CGFloat, lines: Int) -> CGFloat {
        measurements += 1
        return AgentPageTextMetrics.height(text, width: width, lines: lines, scale: displayScale)
    }

    func label(_ text: String, _ font: Font, _ ink: Ink, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat,
               lines: Int = 1, middle: Bool = false, struck: Bool = false) -> Piece {
        let frame = box(x, y, width, textHeight(text, font, width, lines: lines))
        return Piece(frame: frame, content: .label(text, font, ink, lines: lines,
                     mode: middle ? .byTruncatingMiddle : lines == 0 ? .byWordWrapping : .byTruncatingTail, struck: struck))
    }

    /// Like the original stack, the gap belongs to the separator, not to
    /// extra padding inside either label or spaces added to the dot string.
    func metaPair(_ first: String, ink: Ink, _ second: String, x: CGFloat, y: CGFloat,
                  width: CGFloat, firstLimit: CGFloat, middle: Bool = false) -> [Piece] {
        let gap: CGFloat = 5
        let firstWidth = min(natural(first, .meta), firstLimit)
        let dotWidth = natural("·", .meta)
        let dotX = x + firstWidth + gap
        let secondX = dotX + dotWidth + gap
        return [label(first, .meta, ink, x, y, firstWidth),
                label("·", .meta, .faint, dotX, y, dotWidth),
                label(second, .meta, .faint, secondX, y, x + width - secondX, middle: middle)]
    }

    func symbol(_ name: String, _ size: CGFloat, _ ink: Ink, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat,
                _ height: CGFloat, bold: Bool = false, weight: UIImage.SymbolWeight? = nil) -> Piece {
        Piece(frame: box(x, y, width, height), content: .symbol(name, size, ink, bold: bold, weight: weight))
    }

    func shape(_ ink: Ink, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, radius: CGFloat,
               alpha: CGFloat = 1, stroke: Ink? = nil, strokeAlpha: CGFloat = 1, shadow: Bool = false,
               strokeWidth: CGFloat = 0.75) -> Piece {
        Piece(frame: box(x, y, width, height), content: .shape(ink, alpha: alpha, radius: radius, stroke: stroke,
                                                            strokeAlpha: strokeAlpha, shadow: shadow, strokeWidth: strokeWidth))
    }

    func control(_ frame: CGRect, _ text: String, _ action: Row.Action,
                 selected: Bool = false, hint: String? = nil) -> Piece {
        Piece(frame: frame, content: .line(.paper, 0), action: action, accessibilityLabel: text,
              buttonStyle: .init(selected: selected, hint: hint))
    }

    func position(_ index: Int, _ count: Int) -> AgentBoardRow.Position {
        count == 1 ? .whole : index == 0 ? .first : index == count - 1 ? .last : .middle
    }
}

// MARK: - Page chrome and history notes

extension AgentDetailsRowPreparer {
    func assemble(_ input: AgentDetailsInput, now: Date) -> [Row] {
        let w = input.width
        var rows = [header(input, now: now)]
        if let unavailable = AgentPagePresentation.unavailableNote(
            for: input.agent, computerName: input.scopeComputer ?? input.computer, groups: ["asks", "work"]) {
            rows.append(message("unavailable", unavailable, width: w, x: 0, after: 18))
        }
        switch input.content {
        case .unavailable: return rows
        case .unread:
            rows.append(message("details-status", input.failed ? AgentDetailsPage.readFailureMessage : String(localized: .Home.detailsReading),
                                width: w, x: 2, loading: !input.failed))
            return rows
        default: break
        }
        rows.append(tabs(input))
        var body: [Row]
        switch input.content {
        case .work(let content): body = work(content, input: input, now: now)
        case .asks(let content): body = asks(content, input: input, now: now)
        case .timeline(let content): body = timeline(content, width: w, now: now)
        case .shells(let content): body = shells(content, input: input, now: now)
        default: body = []
        }
        if !body.isEmpty { body[0].before += 14 }
        rows += body
        if input.failed {
            rows.append(message("stale-details", String(localized: .Home.detailsOld), width: w, before: 18))
        }
        return rows
    }

    private func header(_ input: AgentDetailsInput, now: Date) -> Row {
        let w = input.width
        let state = AgentPagePresentation.stateLine(for: input.agent, now: now, reach: input.reach, holderName: input.holder)
        let places = AgentPagePresentation.placeItems(project: AgentPagePresentation.projectName(for: input.agent), computer: input.computer)
        let line = lineHeight(.meta)
        let face: CGFloat = 72
        let y = (face - (places.isEmpty ? line : 2 * line + 6)) / 2
        let dotY = y + (line - 8) / 2
        let dot: Piece = if state.tone == .fault {
            shape(.brick, 86, dotY, 8, 8, radius: 4)
        } else if state.tone == .quiet, input.agent.isMoving {
            symbol("circle", 8, .faint, 86, dotY, 8, 8)
        } else if state.tone == .quiet {
            shape(.faint, 86, dotY, 8, 8, radius: 4)
        } else {
            Piece(frame: box(86, dotY, 8, 8), content: .dot(state.tone))
        }
        var pieces: [Piece] = [
            Piece(frame: box(0, 0, face, face), content: .creature(breathes: state.tone == .working, quiet: QuietMark(input.agent.quiet))),
            dot,
            label(state.text, .meta, state.tone == .fault ? .brick : .soft, 101, y, w - 101),
        ]
        var x: CGFloat = 86
        for (index, place) in places.enumerated() {
            let following = places.count - index - 1
            let space = max(0, (w - x - CGFloat(following) * 14) / CGFloat(following + 1) - 17)
            let width = min(natural(place.value, .meta) + 2, space)
            pieces.append(symbol(place.symbol, 11, .faint, x, y + line + 6, 12, line))
            var piece = label(place.value, .meta, .faint, x + 17, y + line + 6, width, middle: true)
            piece.accessibilityLabel = "\(place.label): \(place.value)"
            pieces.append(piece)
            x += 17 + width + 14
        }
        return Row(id: .header, width: w, bodyHeight: face, after: 18, pieces: pieces,
                   clock: [2: .state(input.agent, input.reach, input.holder)])
    }

    private func tabs(_ input: AgentDetailsInput) -> Row {
        Self.tabRow(input.tabs.map { ($0.title, input.counts[$0], $0 == input.selected, .tab($0)) },
                    width: input.width, scale: input.displayScale)
    }

    static func tabRow(_ tabs: [(title: String, count: String?, selected: Bool, action: Row.Action)],
                       width w: CGFloat, scale: CGFloat) -> Row {
        func box(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) -> CGRect {
            CGRect(x: x, y: y, width: max(0, width), height: max(0, height))
        }
        let scale = max(1, scale)
        func pixels(_ size: CGFloat) -> CGFloat { ceil(size * scale) / scale }
        func natural(_ text: String, _ font: Font) -> CGFloat {
            pixels((text as NSString).size(withAttributes: [.font: font.ui]).width)
        }
        func label(_ text: String, _ font: Font, _ ink: Ink, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat) -> Piece {
            Piece(frame: box(x, y, width, pixels(font.ui.lineHeight)),
                  content: .label(text, font, ink, lines: 1, mode: .byTruncatingTail, struck: false))
        }
        let count = CGFloat(tabs.count)
        let segment = max(1, (w - 8 - (count - 1) * 2) / count)
        var pieces = [Piece(frame: box(0, 0, w, 43), content: .capsule(.card))]
        for (index, tab) in tabs.enumerated() {
            let x = 4 + CGFloat(index) * (segment + 2)
            let selected = tab.selected
            let frame = box(x, 4, segment, 35)
            if selected { pieces.insert(Piece(frame: frame, content: .tabSelection), at: 1) }
            let value = tab.count
            let countWidth = value.map { min(natural($0, .tabCount) + 2, segment / 3) } ?? 0
            let font: Font = selected ? .selectedTab : .tab
            let textWidth = min(natural(tab.title, font) + 2, segment - countWidth - (value == nil ? 0 : 5))
            let start = x + (segment - textWidth - countWidth - (value == nil ? 0 : 5)) / 2
            pieces.append(label(tab.title, font, selected ? .normal : .soft, start, 13, textWidth))
            if let value { pieces.append(label(value, .tabCount, selected ? .accent : .faint, start + textWidth + 5, 14, countWidth)) }
            pieces.append(Piece(frame: frame, content: .line(.paper, 0), action: tab.action,
                                accessibilityLabel: AgentPageButtonStyle.label(tab.title, count: value),
                                buttonStyle: .init(selected: selected)))
        }
        return Row(id: .tabs, width: w, bodyHeight: 43, before: 8, after: 8, pieces: pieces)
    }

    func heading(_ id: Row.ID, _ title: String, width: CGFloat, before: CGFloat = 0, count: Int? = nil,
                 x: CGFloat = 2, day: Int64? = nil) -> Row {
        let text = title.inCapitals
        let height = lineHeight(.section)
        let titleWidth = count == nil ? width - x : natural(text, .section) + CGFloat(text.count) * 1.1 + 1
        var pieces = [Piece(frame: box(x, 0, titleWidth, height), content: .text(text, .section, .soft, lines: 1, spacing: 0))]
        if let count {
            pieces.append(Piece(frame: box(x + titleWidth + 6, 0, width - x - titleWidth - 6, height),
                                content: .text("\(count)", .section, .faint, lines: 1, spacing: 0)))
        }
        return Row(id: id, width: width, bodyHeight: height, before: before, pieces: pieces,
                   clock: day.map { [0: .day($0)] } ?? [:])
    }

    func message(_ id: String, _ text: String, width: CGFloat, x: CGFloat = 2, before: CGFloat = 0,
                 after: CGFloat = 0, loading: Bool = false) -> Row {
        let start = loading ? x + 28 : x
        let line = label(text, .meta, loading ? .soft : .faint, start, loading ? 2 : 0, width - start - x,
                         lines: loading ? 1 : 0)
        let pieces = loading ? [Piece(frame: box(x, 0, 20, 20), content: .spinner), line] : [line]
        return Row(id: .heading(id), width: width, bodyHeight: max(loading ? 20 : 0, line.frame.maxY),
                   before: before, after: after, pieces: pieces)
    }

    func older(_ tab: AgentHistoryTab, _ title: String, width: CGFloat, loading: Bool, before: CGFloat) -> Row {
        let textWidth = natural(title, .selectedTab) + 2
        let w = textWidth + 36 + (loading ? 22 : 0)
        let x = (width - w) / 2
        let h = lineHeight(.selectedTab) + 20
        let frame = box(x, 0, w, h)
        var pieces = [shape(.card, x, 0, w, h, radius: h / 2, stroke: .hairline)]
        if loading { pieces.append(Piece(frame: box(x + 16, 10, 16, 16), content: .spinner)) }
        pieces.append(label(title, .selectedTab, .accent, x + (loading ? 40 : 18), 10, textWidth))
        if !loading { pieces.append(control(frame, title, .older(tab))) }
        return Row(id: .older(tab), width: width, bodyHeight: h, before: before, pieces: pieces)
    }

    struct Chip {
        let text: String
        let icon: String?
        let count: String?
        let selected: Bool
        let action: Row.Action
    }

    func chips(_ id: Row.ID, _ chips: [Chip], width: CGFloat) -> Row {
        let height = lineHeight(.chip) + 14
        var x: CGFloat = 2
        var pieces: [Piece] = []
        for chip in chips {
            let textWidth = natural(chip.text, .chip) + 1
            let countWidth = chip.count.map { natural($0, .tabCount) + 1 } ?? 0
            let w = 24 + textWidth + (chip.icon == nil ? 0 : 15) + (chip.count == nil ? 0 : countWidth + 5)
            let ink: Ink = chip.selected ? .accent : .soft
            let frame = box(x, 0, w, height)
            pieces.append(shape(chip.selected ? .accent : .card, x, 0, w, height, radius: height / 2,
                                alpha: chip.selected ? 0.14 : 1, stroke: chip.selected ? .accent : .hairline,
                                strokeAlpha: chip.selected ? 0.35 : 1))
            var textX = x + 12
            if let icon = chip.icon {
                pieces.append(symbol(icon, 10, ink, textX, 0, 10, height))
                textX += 15
            }
            pieces.append(label(chip.text, .chip, ink, textX, 7, textWidth))
            if let count = chip.count { pieces.append(label(count, .tabCount, ink, textX + textWidth + 5, 8, countWidth)) }
            let access = chip.count.map { String(localized: .Home.detailsChipRunning(kind: chip.text, count: $0)) } ?? chip.text
            pieces.append(control(frame, access, chip.action, selected: chip.selected))
            x += w + 8
        }
        return Row(id: id, width: width, bodyHeight: height, pieces: pieces, stripWidth: x - 6)
    }

    private func asks(_ asks: AgentDetailsInput.Asks, input: AgentDetailsInput, now: Date) -> [Row] {
        let w = input.width
        var result: [Row] = []
        if !asks.open.isEmpty {
            result.append(heading(.heading("open"), String(localized: .Home.detailsOpenAsks), width: w, count: asks.open.count))
            for item in asks.open { result.append(openNote(item, input: input, now: now)) }
        }
        if !asks.open.isEmpty || !asks.closed.isEmpty {
            result.append(heading(.heading("closed"), String(localized: .Home.detailsClosed), width: w, before: asks.open.isEmpty ? 0 : 22))
        }
        if asks.closed.isEmpty {
            result.append(message("no-asks", String(localized: .Home.detailsNoAsks), width: w, before: result.isEmpty ? 0 : 10))
        } else {
            result += asks.closed.map { closedAsk($0, input: input, now: now) }
            if asks.more { result.append(older(.asks, String(localized: .Home.detailsOlderAsks), width: w, loading: asks.loading, before: 18)) }
        }
        return result
    }

    private func openNote(_ item: AgentPagePresentation.NeedsYouItem, input: AgentDetailsInput, now: Date) -> Row {
        let w = input.width - 32
        let key = Question(text: item.question, project: input.agent.projectInformation, mentions: input.mentions,
                           width: w, tint: input.tint)
        let prepared: (text: NSAttributedString, height: CGFloat)
        if let held = openQuestions[key] {
            prepared = held
        } else {
            let question = BellDrawing.standardLineBreaks(MarkdownAttributedText.inline(TextReferenceLinks.markdown(item.question, project: key.project),
                font: Font.question.ui, lineSpacing: 0, keepingLinks: true, mentions: input.mentions,
                color: AgentPagePalette.UIColors.ink, underlineLinks: true, preservingBaseFont: true))
            prepared = (question, measure(question, width: w, lines: 3))
            openQuestions[key] = prepared
        }
        let byline = item.byline.map { textHeight($0, .meta, w, lines: 0) + 10 } ?? 0
        let foot = item.opens
            ? lineHeight(.meta) + (item.isBlocking || item.isHardToUndo ? 6 : 0)
            : textHeight(AgentPagePresentation.unreadableAdvice, .meta, w - 18, lines: 0)
        let height = 42 + byline + foot + prepared.height
        let age = item.raisedAtMs.map { AgentPagePresentation.compactAge($0, now: now) }
        return Row(id: .note(item.id), width: input.width, bodyHeight: height, before: 10,
                   note: .init(item: item, question: prepared.text, age: age))
    }

    private func closedAsk(_ ask: AgentClosedAsk, input: AgentDetailsInput, now: Date) -> Row {
        let w = input.width
        let key = Question(text: ask.question, project: input.agent.projectInformation, mentions: input.mentions,
                           width: w - 32, tint: input.tint)
        let (text, questionHeight): (NSAttributedString, CGFloat)
        if let held = closedQuestions[key] {
            (text, questionHeight) = held
        } else {
            text = AgentBoardRowPreparer.inlineProse(ask.question, font: .historySerif, ink: .normal, tint: input.tint,
                                                     project: key.project, mentions: key.mentions, lineSpacing: 0)
            questionHeight = measure(text, width: key.width, lines: 4)
            closedQuestions[key] = (text, questionHeight)
        }
        let question: Piece.Content = AgentBoardRowPreparer.hasRichRuns(text) ? .limitedProse(text, 4) : .richLabel(text, 4)
        var pieces = [Piece(frame: box(16, 16, w - 32, questionHeight), content: question)]
        var y = 16 + questionHeight + 12
        if let answer = ask.answer?.trimmingCharacters(in: .whitespacesAndNewlines), !answer.isEmpty {
            let width = min(w - 76, natural(answer, .item) + 26)
            let x = w - 16 - width
            let words = label(answer, .item, .normal, x + 13, y + 9, width - 26, lines: 3)
            let h = words.frame.height + 18
            pieces += [shape(.reply, x, y, width, h, radius: 17), words]
            y += h + 12
        }
        let h = lineHeight(.meta)
        pieces.append(symbol(History.outcomeSymbol(ask.outcome), 11, ask.outcome == "answered" ? .accent : .faint, 16, y, 13, h))
        let clock = Row.Clock.closed(ask)
        let index = pieces.count
        pieces.append(label(clock.text(at: now), .meta, .faint, 35, y, w - 70))
        pieces.append(symbol("chevron.right", 11, .faint, w - 25, y, 9, h))
        return Row(id: .ask(ask.askId), width: w, bodyHeight: y + h + 16, before: 10, pieces: pieces,
                   clock: [index: clock], card: .whole, action: .ask(ask.askId), accessibilityHint: String(localized: .Home.detailsAskHint))
    }
}

// MARK: - Delegated work

extension AgentDetailsRowPreparer {
    func work(_ work: AgentDetailsInput.Work, input: AgentDetailsInput, now: Date) -> [Row] {
        let w = input.width
        let sections = History.workSections(loaded: work.entries, running: work.running, paused: work.paused, waiting: work.waiting, kind: work.filter)
        var result: [Row] = []
        if work.kinds.count > 1 {
            result.append(chips(.workFilters, ([AgentHistoryPreferences.allKinds] + work.kinds).map { kind in
                Chip(text: History.filterName(kind), icon: kind == AgentHistoryPreferences.allKinds ? nil : History.kindSymbol(kind),
                     count: History.chipCount(kind: kind, counts: work.counts), selected: work.filter == kind, action: .workFilter(kind))
            }, width: w))
        }
        if sections.running.isEmpty && sections.waiting.isEmpty && sections.paused.isEmpty && sections.finished.isEmpty {
            result.append(message("no-work", work.switching ? History.readingLine(work.filter) : String(localized: .Home.detailsNoWork),
                                  width: w, before: result.isEmpty ? 0 : 18, loading: work.switching))
            return result
        }
        let parents = AgentWorkTree.merging(work.entries + (work.running ?? []) + (work.paused ?? []) + work.waiting, into: work.parents)
        if !sections.running.isEmpty {
            let tree = AgentWorkTree(sections.running, parents: parents, running: true)
            result.append(heading(.heading("running"), String(localized: .Home.detailsRunning), width: w, before: result.isEmpty ? 0 : 18, count: sections.running.count))
            result += tree.rows.map { liveWork($0, section: .running, width: w, owner: input.agent.displayName, now: now,
                                             canOpen: work.transcripts.contains($0.id)) }
        }
        if !sections.waiting.isEmpty {
            let tree = AgentWorkTree(sections.waiting, parents: parents, running: true)
            result.append(heading(.heading("waiting"), String(localized: .Home.workWaits), width: w, before: result.isEmpty ? 0 : 18, count: sections.waiting.count))
            result += tree.rows.map { liveWork($0, section: .waiting, width: w, owner: input.agent.displayName, now: now, canOpen: false,
                                             on: input.scopeComputer ?? input.computer) }
        }
        if !sections.paused.isEmpty {
            let tree = AgentWorkTree(sections.paused, parents: parents, paused: true)
            let count = History.pausedCount(counts: work.pausedCounts, loaded: sections.paused, kind: work.filter)
            result.append(heading(.heading("paused"), String(localized: .Home.detailsPaused), width: w, before: result.isEmpty ? 0 : 18, count: count))
            result += tree.rows.map { liveWork($0, section: .paused, width: w, owner: input.agent.displayName, now: now,
                                             canOpen: work.transcripts.contains($0.id)) }
        }
        let tree = AgentWorkTree(sections.finished, parents: parents)
        let branches = Dictionary(uniqueKeysWithValues: tree.branches.map { ($0.id, $0.rows) })
        for day in History.days(tree.branches.map(\.entry), now: now) {
            guard let first = day.entries.first else { continue }
            result.append(heading(.workDay(first.key), day.heading, width: w, before: result.isEmpty ? 0 : 18,
                                  day: first.endedAtMs ?? first.startedAtMs))
            let rows = day.entries.flatMap { entry in (branches[entry.key] ?? []).enumerated().map { ($0.element, $0.offset == 0) } }
            for (index, entry) in rows.enumerated() {
                let dividesNextBranch = index + 1 < rows.count && rows[index + 1].1
                result.append(finishedWork(entry.0, on: input.scopeComputer ?? input.computer, width: w, now: now, position: position(index, rows.count),
                                            divider: dividesNextBranch, before: index == 0 ? 10 : 0))
            }
        }
        if work.more { result.append(older(.work, String(localized: .Home.detailsOlderWork), width: w, loading: work.loading, before: 18)) }
        return result
    }

    private func badge(_ kind: String, size: CGFloat, active: Bool, x: CGFloat, y: CGFloat) -> [Piece] {
        [shape(active ? .accent : .normal, x, y, size, size, radius: size / 2, alpha: active ? 0.15 : 0.06),
         symbol(History.kindSymbol(kind), size * 0.4, active ? .accent : .soft, x, y, size, size, weight: .semibold)]
    }

    private func workRail(_ depth: Int, height: CGFloat) -> Piece? {
        guard depth > 0 else { return nil }
        return Piece(frame: box(CGFloat(depth - 1) * 16 + 3, 2, 1, height - 4), content: .line(.hairline, 1))
    }

    private func liveWork(_ work: AgentWorkTree.Row, section: Row.WorkSection, width w: CGFloat, owner: String?,
                          now: Date, canOpen: Bool, on computer: String? = nil) -> Row {
        let depth = CGFloat(work.indent) * 16
        let entry = work.entry
        let activity = History.activity(of: entry)
        let active = activity == .running
        let ink: Ink = active ? .accent : activity == .answer ? .amber : .soft
        let textX = depth + 66
        let textWidth = w - textX - 16
        var y: CGFloat = 0
        var pieces: [Piece] = []
        if let parent = work.parentCaption {
            let caption = label(String(localized: .Home.workPartOf(parent: parent)), .meta, .soft, depth, 0, w - depth, lines: 0)
            pieces.append(caption)
            y = caption.frame.maxY + 4
        }
        let top = y
        y += 16
        pieces += badge(entry.kind, size: 38, active: active, x: depth + 16, y: y)
        let title = label(History.title(of: entry), .artifact, .normal, textX, y, textWidth, lines: 3)
        pieces.append(title)
        y = title.frame.maxY + 7
        let metaHeight = max(lineHeight(.meta), entry.model == nil ? 0 : lineHeight(.workModel) + 6)
        if activity == .paused {
            pieces.append(symbol("pause.fill", 9, .soft, textX, y, 9, metaHeight, bold: true))
        } else if active {
            pieces.append(Piece(frame: box(textX, y + (metaHeight - 7) / 2, 7, 7), content: .liveDot))
        } else {
            pieces.append(shape(ink, textX, y + (metaHeight - 7) / 2, 7, 7, radius: 3.5))
        }
        let clock = Row.Clock.live(entry, owner)
        let time = clock.text(at: now)
        let model = History.modelName(entry)?.chip
        let modelWidth = model.map { min(natural($0, .workModel) + 14, textWidth / 3) } ?? 0
        let timeWidth = max(0, textWidth - 16 - (model == nil ? 0 : (modelWidth + 8)))
        let clockIndex = pieces.count
        pieces.append(label(time, .meta, ink, textX + 16, y + (metaHeight - lineHeight(.meta)) / 2, timeWidth))
        if let model {
            let x = textX + 24 + min(natural(time, .meta) + 2, timeWidth)
            pieces.append(shape(.normal, x, y, modelWidth, metaHeight, radius: metaHeight / 2, alpha: 0.06))
            pieces.append(label(model, .workModel, .soft, x + 7, y + 3, modelWidth - 14))
        }
        y += metaHeight
        if let reason = History.pausedReason(entry) ?? History.waitReason(entry, on: computer, now: now) {
            let line = label(reason, .meta, .soft, textX, y + 7, textWidth, lines: entry.wait == nil ? 2 : 0)
            pieces.append(line)
            y = line.frame.maxY
        }
        y = max(y, top + 54)
        if canOpen {
            let opening = History.opening(of: entry, running: true)
            let text = WorkGraphRoute.opens(entry) ? opening.title : String(localized: .Home.workLiveTranscript)
            let h = lineHeight(.selectedTab) + 20
            let x = depth + 16
            let buttonWidth = w - x - 16
            let frame = box(x, y + 14, buttonWidth, h)
            let textW = min(natural(text, .selectedTab) + 2, buttonWidth - 22)
            let start = frame.midX - (textW + 20) / 2
            pieces += [shape(.accent, x, frame.minY, buttonWidth, h, radius: h / 2),
                       symbol(opening.symbol, 14, .onAmber, start, frame.minY, 14, h),
                       label(text, .selectedTab, .onAmber, start + 20, frame.minY + 10, textW),
                       control(frame, text, .transcript(entry))]
            y = frame.maxY
        }
        y += 16
        let card = shape(.card, depth, top, w - depth, y - top, radius: 20, stroke: .hairline, shadow: true)
        // The active outline overlays the card's normal hairline, rather
        // than replacing it, so the translucent accent picks up that edge.
        pieces.insert(card, at: 0)
        pieces.append(shape(.card, depth, top, w - depth, y - top, radius: 20, alpha: 0,
                            stroke: active ? .accent : .hairline, strokeAlpha: active ? 0.35 : 1, strokeWidth: 1))
        if let rail = workRail(work.indent, height: y) { pieces.append(rail) }
        return Row(id: .work(work.id, section), width: w, bodyHeight: y, before: 10, pieces: pieces,
                   clock: [clockIndex + 1: clock], action: .work(entry), accessibilityHint: String(localized: .Home.workShowDetails))
    }

    private func finishedWork(_ work: AgentWorkTree.Row, on computer: String?, width w: CGFloat, now: Date, position: AgentBoardRow.Position,
                              divider: Bool, before: CGFloat) -> Row {
        let entry = work.entry
        let x = CGFloat(work.indent) * 16
        let textX = x + 58
        let score = entry.score.map(History.score)
        let scoreWidth = score.map { natural($0, .tabCount) + 16 } ?? 0
        let textWidth = w - textX - 38 - (score == nil ? 0 : scoreWidth + 12)
        let title = label(History.title(of: entry), .medium, .normal, textX, 12, textWidth, lines: 2)
        let meta = lineHeight(.meta)
        let statusY = title.frame.maxY + 5
        // Only what happened. The work's card has the reason behind it as well.
        let failure = History.failure(of: entry, on: computer).map {
            label($0.short, .meta, .soft, textX, statusY + meta + 4, textWidth, lines: 2)
        }
        let height = (failure?.frame.maxY ?? statusY + meta) + 12
        let tone = History.tone(of: entry)
        let color: Ink = switch tone {
        case .running: .accent
        case .failed: .brick
        case .stopped: .faint
        default: .soft
        }
        var pieces = badge(entry.kind, size: 32, active: false, x: x + 14, y: (height - 32) / 2)
        pieces += [title, symbol(History.toneSymbol(tone), 9, color, textX, statusY, 10, meta, bold: true)]
        let status = History.status(entry.status)
        let statusWidth = min(natural(status, .meta) + 2, textWidth)
        pieces.append(label(status, .meta, color, textX + 14, statusY, statusWidth))
        var clocks: [Int: Row.Clock] = [:]
        if let time = History.duration(of: entry, now: now) {
            let start = textX + 22 + statusWidth
            if entry.endedAtMs == nil { clocks[pieces.count] = .duration(entry) }
            pieces.append(label(time, .meta, .faint, start, statusY, w - start - 26))
        }
        if let failure { pieces.append(failure) }
        if let score {
            let h = lineHeight(.tabCount) + 6
            let x = w - 35 - scoreWidth
            let y = (height - h) / 2
            pieces.append(shape(.accent, x, y, scoreWidth, h, radius: h / 2, alpha: 0.13))
            var label = label(score, .tabCount, .accent, x + 8, y + 3, scoreWidth - 16)
            label.accessibilityLabel = String(localized: .Home.workScore(score: score))
            pieces.append(label)
        }
        pieces.append(symbol("chevron.right", 11, .faint, w - 24, 0, 10, height))
        if divider { pieces.append(Piece(frame: box(58, height, w - 58, hairline), content: .line(.hairline, 1))) }
        if let rail = workRail(work.indent, height: height) { pieces.append(rail) }
        return Row(id: .work(work.id, .finished), width: w, bodyHeight: height, before: before, after: divider ? hairline : 0, pieces: pieces,
                   clock: clocks, card: position, radius: 18, action: .work(entry))
    }
}

// MARK: - Timeline and Shells

extension AgentDetailsRowPreparer {
    func timeline(_ timeline: AgentDetailsInput.Timeline, width w: CGFloat, now: Date) -> [Row] {
        let shown = timeline.entries.compactMap { entry in History.row(for: entry).map { (entry, $0) } }
        guard !shown.isEmpty else {
            return [message("no-timeline", String(localized: .Home.detailsNoEvents), width: w)]
        }
        let newest = shown.first { if case .status = $0.1 { true } else { false } }?.0.id
        var previous: String?
        var rows: [Row] = []
        for (index, pair) in shown.enumerated() {
            let (entry, content) = pair
            let day = History.dayHeading(entry.atMs, now: now)
            if day != previous {
                var heading = heading(.timelineDay(entry.id), day, width: w, before: index == 0 ? 0 : 10,
                                      x: 6, day: entry.atMs)
                heading.after = 10
                rows.append(heading)
                previous = day
            }
            let time = SentenceValues().time(Date(timeIntervalSince1970: Double(entry.atMs) / 1_000))
            let text: Piece
            let detail: String
            let mark: Piece
            switch content {
            case let .status(words):
                text = label(words, .historySerif, entry.id == newest ? .normal : .soft, 28, 0, w - 32, lines: 0)
                detail = time
                mark = shape(entry.id == newest ? .accent : .faint, 4, 5, 10, 10, radius: 5, alpha: entry.id == newest ? 1 : 0.45)
            case let .item(words, change, bead, removed):
                text = label(words, .item, removed ? .faint : .soft, 28, 0, w - 32, lines: 3, struck: removed)
                detail = "\(change) · \(time)"
                mark = Piece(frame: box(4, 5, 10, 10), content: .bead(bead))
            case let .lane(title, change):
                text = label(title, .historyStrong, .soft, 28, 0, w - 32, lines: 2)
                detail = "\(change) · \(time)"
                mark = shape(.card, 4, 5, 10, 10, radius: 2.5, alpha: 0, stroke: .faint)
            }
            let caption = label(detail, .meta, .faint, 28, text.frame.maxY + 4, w - 32, middle: true)
            let height = caption.frame.maxY + 18
            var parts = [mark, text, caption]
            if index < shown.count - 1 { parts.append(Piece(frame: box(8, 15, 2, height - 15), content: .line(.hairline, 1))) }
            rows.append(Row(id: .timeline(entry.id), width: w, bodyHeight: height, pieces: parts))
        }
        if timeline.more { rows.append(older(.timeline, String(localized: .Home.detailsOlderEvents), width: w, loading: timeline.loading, before: 4)) }
        return rows
    }

    func shells(_ shells: AgentDetailsInput.Shells, input: AgentDetailsInput, now: Date) -> [Row] {
        let w = input.width
        var rows = [chips(.shellFilters, ShellsFilter.allCases.map { filter in
            Chip(text: filter.title, icon: nil, count: nil, selected: shells.filter == filter, action: .shellFilter(filter))
        }, width: w)]
        if shells.entries.isEmpty {
            if shells.hasList { rows.append(message("no-shells", String(localized: .Home.shellsEmpty), width: w, before: 14)) }
            else if shells.failed { rows.append(message("shells-status", String(localized: .Home.shellsUnread), width: w, before: 14)) }
            else { rows.append(message("shells-status", String(localized: .Home.shellsBeingRead), width: w, x: 0, before: 14, loading: true)) }
            return rows
        }
        for (index, shell) in shells.entries.enumerated() {
            let mark = ShellsWording.mark(shell, now: now)
            // Leave room for a running shell to become quiet without measuring again.
            let markWidth = min(max(natural(mark.text, .meta) + 16, shell.state == "running" ? 125 : 12), w * 0.45)
            let markX = w - 16 - markWidth
            let title = label(ShellsWording.title(shell), .artifact, .normal, 16, 12, markX - 36)
            let markY = title.frame.maxY - lineHeight(.meta) - 1
            let command = label(ShellsWording.commandLine(shell), .command, .soft, 16, title.frame.maxY + 5, w - 32)
            let who: String
            let entry: AgentWorkEntry?
            switch shell.holder.kind {
            case "agent": (who, entry) = (input.agent.displayName ?? String(localized: .Home.shellByThisFonso), nil)
            case "worker":
                entry = ShellsWording.work(for: shell, in: shells.work)
                who = entry.map { "\(History.kindName($0.kind)) · \(History.title(of: $0))" } ?? String(localized: .Home.shellByWorker)
            default: (who, entry) = (String(localized: .Home.chatSomeoneElse), nil)
            }
            let link = entry.flatMap { shells.transcripts.contains($0.key) ? $0 : nil }
            let place = ShellsWording.place(shell, computerName: input.scopeComputer ?? input.computer)
            let y = command.frame.maxY + 5
            let meta = metaPair(who, ink: link == nil ? .faint : .accent, place, x: 16, y: y, width: w - 32, firstLimit: w * 0.65)
            var pieces = [title, Piece(frame: box(markX, markY, markWidth, lineHeight(.meta)), content: .shellMark(mark)), command] + meta
            if let link { pieces.append(control(meta[0].frame, who, .transcript(link), hint: String(localized: .Home.shellWorkerHint))) }
            let height = y + lineHeight(.meta) + 12
            let divided = index + 1 < shells.entries.count
            if divided { pieces.append(Piece(frame: box(16, height, w - 16, hairline), content: .line(.hairline, 1))) }
            rows.append(Row(id: .shell(shell.taskId), width: w, bodyHeight: height,
                            before: index == 0 ? 14 : 0, after: divided ? hairline : 0, pieces: pieces,
                            clock: shell.state == "running" ? [1: .shell(shell)] : [:],
                            card: position(index, shells.entries.count), radius: 22, action: .shell(shell, who),
                            opacity: shell.hasEnded ? 0.55 : 1))
        }
        if shells.failed { rows.append(message("shells-failed", String(localized: .Home.shellsStale), width: w, before: 14)) }
        return rows
    }
}
