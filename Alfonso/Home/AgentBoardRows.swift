import SubcChatAskSupport
import UIKit

/// Only immutable values cross to the board's preparation actor. UIKit views,
/// the observable models and the link scope stay with the page controller.
struct AgentBoardInput: Equatable, @unchecked Sendable {
    let agent: AgentFleetRow
    let board: BoardStatePresentation?
    let hasBoard: Bool
    let boardFailed: Bool
    let needsYou: [AgentPagePresentation.NeedsYouItem]?
    let tint: CreatureTint
    let holder: String?
    let computer: String?
    let linkScopeID: ObjectIdentifier
    let reach: AgentPagePresentation.ComputerReach
    let lanes: [String: Bool]
    let later: Bool
    let finished: Set<String>
    /// The items whose note shows.
    let openItems: Set<AgentBoardRow.ID>
    let allNotes: Bool
    let chosenTab: AgentPageTab
    let artifactPhase: AgentArtifactsModel.Phase
    let newReplies: [AgentArtifact]
    let recent: [AgentArtifact]
    let artifactCount: String
    let moreArtifacts: Bool
    let loadingArtifacts: Bool
    let artifactFailed: Bool
    let artifactProblem: String?
    let names: [String: String]
    let mentions: MentionDisplaySnapshot
    let width: CGFloat
    let textSize: String
    var waitRoots: [String: BoardWaitChainRoot] = [:]
    /// The asks parked for later that an item waits on, directly or at the far
    /// end of its chain.
    var parkedWaitAsks: [String: AskParkMark] = [:]
    var parkedAskIDs: Set<String> { Set(parkedWaitAsks.keys) }
}

struct AgentBoardRow: Equatable, @unchecked Sendable {
    enum ID: Hashable, Sendable {
        case heading(String), note(String), lane(String), item(lane: String, item: String)
        case finished(String), workers(String), later, laterPreview(String), artifact(String), tabs, header, work
    }

    enum Action: Equatable {
        case ask(String), consent(String), lane(String, Bool), item(ID, Bool), finished(String), later, notes
        case tab(AgentPageTab), artifact(AgentArtifact), olderArtifacts
        case endQuiet(AgentQuiet.Kind)
    }

    enum Position: Equatable {
        case whole, first, middle, last
    }

    enum Ink: Hashable {
        case normal, soft, faint, amber, brick, accent, card, paper, hairline, wash, moss, reply, onAmber, link
        case warning

        func color(_ tint: CreatureTint) -> UIColor {
            typealias Palette = AgentPagePalette.UIColors
            return switch self {
            case .normal: Palette.ink
            case .soft: Palette.inkSoft
            case .faint: Palette.inkFaint
            case .amber: Palette.amber
            case .brick: Palette.brick
            case .accent: tint.accentColor
            case .card: Palette.card
            case .paper: Palette.paper
            case .hairline: Palette.hairline
            case .wash: Palette.amberWash
            case .moss: Palette.moss
            case .reply: Palette.bubble
            case .onAmber: Palette.onAmber
            case .link: PaperPalette.info
            case .warning: PaperPalette.warning
            }
        }
    }

    enum Font: Hashable {
        case voice, section, title, item, artifact, meta, status, note, question, medium, tab, selectedTab, tabCount
        case historySerif, historyStrong, chip, command, workModel
        case harnessMove(size: CGFloat, strong: Bool, category: String)

        var ui: UIFont {
            switch self {
            case .voice: return Self.designed(19, .regular, .serif)
            case .question: return Self.designed(17, .medium, .serif)
            case .section: return Self.designed(12, .bold, .rounded)
            case .title: return Self.designed(16, .semibold, .rounded)
            case .meta:
                let fixed = UIFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
                return UIFont(descriptor: fixed.fontDescriptor.withDesign(.rounded) ?? fixed.fontDescriptor, size: 12)
            case .tab: return Self.designed(14, .medium, .rounded)
            case .selectedTab: return Self.designed(14, .semibold, .rounded)
            case .tabCount:
                let fixed = UIFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
                return UIFont(descriptor: fixed.fontDescriptor.withDesign(.rounded) ?? fixed.fontDescriptor, size: 12)
            case .status: return .systemFont(ofSize: 14)
            case .item: return .systemFont(ofSize: 15)
            case .artifact: return .systemFont(ofSize: 16, weight: .semibold)
            case .note: return .italicSystemFont(ofSize: 13)
            case .medium: return .systemFont(ofSize: 15, weight: .medium)
            case .historySerif: return Self.designed(16, .regular, .serif)
            case .historyStrong: return .systemFont(ofSize: 15, weight: .semibold)
            case .chip: return Self.designed(13, .semibold, .rounded)
            case .workModel: return Self.designed(11, .semibold, .rounded)
            case .command: return .monospacedSystemFont(ofSize: 13, weight: .regular)
            case let .harnessMove(size, strong, category):
                let font = Self.designed(size, strong ? .semibold : .regular, .rounded)
                let traits = UITraitCollection(preferredContentSizeCategory: .init(rawValue: category))
                return UIFontMetrics(forTextStyle: .body).scaledFont(for: font, compatibleWith: traits)
            }
        }

        private static func designed(_ size: CGFloat, _ weight: UIFont.Weight, _ design: UIFontDescriptor.SystemDesign) -> UIFont {
            let font = UIFont.systemFont(ofSize: size, weight: weight)
            return UIFont(descriptor: font.fontDescriptor.withDesign(design) ?? font.fontDescriptor, size: size)
        }
    }

    typealias Piece = AgentPagePiece<Action>

    struct Note: Equatable {
        let item: AgentPagePresentation.NeedsYouItem
        let question: NSAttributedString
        let age: String?
    }

    let id: ID
    let width: CGFloat
    let bodyHeight: CGFloat
    var before: CGFloat = 0
    var pieces: [Piece] = []
    var card: Position? = nil
    var radius: CGFloat = 20
    var note: Note? = nil
    var action: Action? = nil
    var accessibility: String? = nil

    static func height(for row: Self, width: CGFloat) -> CGFloat {
        precondition(width == row.width, "A board row must be prepared for the current width before insertion")
        return row.before + row.bodyHeight
    }
}

/// The canvas for each agent page uses the same drawing instructions; only
/// the row identities and the actions behind its controls differ.
struct AgentPagePiece<Action: Equatable>: Equatable {
    typealias Font = AgentBoardRow.Font
    typealias Ink = AgentBoardRow.Ink

    enum Content: Equatable {
        case text(String, Font, Ink, lines: Int, spacing: CGFloat, alignment: NSTextAlignment = .left)
        case label(String, Font, Ink, lines: Int, mode: NSLineBreakMode, struck: Bool = false)
        case prose(NSAttributedString)
        case limitedProse(NSAttributedString, Int)
        case richLabel(NSAttributedString, Int)
        case shellMark(ShellsWording.Mark)
        case symbol(String, CGFloat, Ink, bold: Bool = false, weight: UIImage.SymbolWeight? = nil)
        case bead(AgentPagePresentation.Bead)
        case dot(AgentPagePresentation.StateLine.Tone)
        case liveDot
        case line(Ink, CGFloat)
        case capsule(Ink)
        case tabSelection
        case shape(Ink, alpha: CGFloat, radius: CGFloat, stroke: Ink? = nil, strokeAlpha: CGFloat = 1,
                   shadow: Bool = false, strokeWidth: CGFloat = 0.75)
        case bubble
        case iconBack
        case spinner
        case creature(breathes: Bool, quiet: QuietMark? = nil)
        case quietGlyph(QuietMark)
        case face(String)
    }

    let frame: CGRect
    var content: Content
    var action: Action? = nil
    var accessibilityLabel: String? = nil
    var buttonStyle: AgentPageButtonStyle? = nil
    var isDecorative = false
}

struct AgentPageButtonStyle: Equatable {
    var selected = false
    var hint: String? = nil

    static func label(_ title: String, count: String?, mark: String? = nil) -> String {
        [title, count, mark].compactMap { $0 }.joined(separator: ", ")
    }
}

/// TextKit layout objects are local to this actor, never shared with a cell.
/// Only the frozen attributed text and its measured geometry leave the actor.
actor AgentBoardRowPreparer {
    typealias Row = AgentBoardRow
    typealias Ink = Row.Ink
    typealias Font = Row.Font
    typealias Piece = Row.Piece

    private struct MeasureKey: Hashable {
        let text: String
        let font: Font
        let width: CGFloat
        let lines: Int
        let spacing: CGFloat
    }
    private struct ProseKey: Hashable {
        let text: String
        let font: Font
        let ink: Ink
        let project: ProjectInformation?
        let mentions: MentionDisplaySnapshot
        var isLiteral = false
    }
    private struct ProseSizeKey: Hashable {
        let prose: ProseKey
        let width: CGFloat
    }
    private var heights: [MeasureKey: CGFloat] = [:]
    private struct RichText {
        let text: NSAttributedString
        let drawsLinks: Bool
    }
    private var prose: [ProseKey: RichText] = [:]
    private var proseHeights: [ProseSizeKey: CGFloat] = [:]
    private var questions: [ProseKey: NSAttributedString] = [:]
    private var textSize: String?
    private var measurements = 0
    private var lastInput: AgentBoardInput?

    struct Result: Sendable {
        let rows: [Row]
        let measurements: Int
    }

    func prepare(_ input: AgentBoardInput, now: Date) -> Result {
        guard !Task.isCancelled else { return Result(rows: [], measurements: 0) }
        let sourceChanged = lastInput != input
        if textSize != input.textSize || (sourceChanged && (heights.count > 2_048 || prose.count > 512)) {
            heights.removeAll(keepingCapacity: true)
            prose.removeAll(keepingCapacity: true)
            proseHeights.removeAll(keepingCapacity: true)
            questions.removeAll(keepingCapacity: true)
            textSize = input.textSize
        }
        measurements = 0
        if sourceChanged {
            warmDatedLanes(input, now: now)
            lastInput = input
        }
        let rows = assemble(input, now: now)
        return Result(rows: rows, measurements: measurements)
    }

    private func textHeight(_ text: String, _ font: Font, _ width: CGFloat, _ lines: Int = 0,
                            spacing: CGFloat = 0) -> CGFloat {
        // All clock text has a one-line box, independent of the current wording.
        if lines == 1 { return ceil(font.ui.lineHeight) }
        let key = MeasureKey(text: text, font: font, width: width, lines: lines, spacing: spacing)
        if let held = heights[key] { return held }
        let attributes = attributed(text, font, spacing: spacing)
        let height = measure(attributes, width: width, lines: lines)
        heights[key] = height
        return height
    }

    private func attributed(_ text: String, _ font: Font, spacing: CGFloat) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = spacing
        return NSAttributedString(string: text, attributes: [.font: font.ui, .paragraphStyle: paragraph])
    }

    private func measure(_ text: NSAttributedString, width: CGFloat, lines: Int = 0) -> CGFloat {
        measurements += 1
        return AgentPageTextMetrics.height(text, width: width, lines: lines)
    }

    private func prosePiece(_ text: String, font: Font, ink: Ink, in input: AgentBoardInput,
                            x: CGFloat, y: CGFloat, width: CGFloat) -> Piece {
        let key = ProseKey(text: text, font: font, ink: ink, project: input.agent.projectInformation, mentions: input.mentions)
        let built: RichText
        if let held = prose[key] {
            built = held
        } else {
            let attributed = Self.inlineProse(text, font: font, ink: ink, tint: input.tint,
                                              project: key.project, mentions: key.mentions)
            built = RichText(text: attributed, drawsLinks: Self.hasRichRuns(attributed))
            prose[key] = built
        }
        guard built.drawsLinks else { return plain(text, font, ink, x, y, width, lines: 0) }
        let sizeKey = ProseSizeKey(prose: key, width: width)
        let height = proseHeights[sizeKey] ?? measure(built.text, width: width)
        proseHeights[sizeKey] = height
        return Piece(frame: box(x, y, width, height), content: .prose(built.text))
    }

    static func inlineProse(_ text: String, font: Font, ink: Ink, tint: CreatureTint = .neutral,
                            project: ProjectInformation? = nil, mentions: MentionDisplaySnapshot = .init(),
                            lineSpacing: CGFloat = 2) -> NSAttributedString {
        let markdown = TextReferenceLinks.markdown(text, project: project)
        return MentionDisplay.$snapshot.withValue(mentions) {
            NSAttributedString(attributedString: MarkdownAttributedText.inline(
                markdown, font: font.ui, lineSpacing: lineSpacing, keepingLinks: true,
                color: ink.color(tint), preservingBaseFont: true))
        }
    }

    static func hasRichRuns(_ text: NSAttributedString) -> Bool {
        var found = false
        text.enumerateAttributes(in: NSRange(location: 0, length: text.length)) { attributes, _, stop in
            if attributes[.link] != nil || attributes[.attachment] != nil {
                found = true
                stop.pointee = true
            }
        }
        return found
    }

    private func plain(_ text: String, _ font: Font, _ ink: Ink, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat,
                       lines: Int = 1, spacing: CGFloat = 0, alignment: NSTextAlignment = .left) -> Piece {
        Piece(frame: box(x, y, w, textHeight(text, font, w, lines, spacing: spacing)),
              content: .text(text, font, ink, lines: lines, spacing: spacing, alignment: alignment))
    }

    private func natural(_ text: String, _ font: Font) -> CGFloat {
        ceil((text as NSString).size(withAttributes: [.font: font.ui]).width)
    }

    private func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect {
        CGRect(x: x, y: y, width: max(w, 0), height: max(h, 0))
    }
}

enum AgentPageTextMetrics {
    static func height(_ text: NSAttributedString, width: CGFloat, lines: Int, scale: CGFloat = 1) -> CGFloat {
        let storage = NSTextStorage(attributedString: text)
        let layout = NSLayoutManager()
        let container = NSTextContainer(size: CGSize(width: max(1, width), height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        container.maximumNumberOfLines = lines
        container.lineBreakMode = lines > 0 ? .byTruncatingTail : .byWordWrapping
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        layout.ensureLayout(for: container)
        return ceil(layout.usedRect(for: container).height * scale) / scale
    }
}

private extension AgentBoardRowPreparer {
    func assemble(_ input: AgentBoardInput, now: Date) -> [Row] {
        let w = input.width
        let tabs = AgentPageTab.shown(artifactsPhase: input.artifactPhase)
        let selected = AgentPageTab.drawn(chosen: input.chosenTab, shown: tabs)
        let parked = input.parkedAskIDs
        let lanes = AgentPagePresentation.orderedLanes(input.board?.laneBlocks ?? [], now: now, parked: parked)
        var rows = [header(input, now: now)]
        if let notes = input.needsYou, !notes.isEmpty || !input.agent.unavailableGroups.contains("asks") {
            let count = notes.count(where: \.countsAsWaiting)
            rows.append(heading("needs-you", String(localized: .Home.boardHeadingNeedsYou), count: "\(count)", ink: .amber, width: w, before: 26))
            for item in notes.prefix(input.allNotes ? notes.count : 3) { rows.append(note(item, input, now: now)) }
            if notes.count > 3 {
                rows.append(message("notes-more", input.allNotes ? String(localized: .Home.boardShowFewer) : String(localized: .Home.boardShowMore(count: notes.count - 3)),
                                    width: w, before: 10, ink: .amber, action: .notes))
            }
        }
        if tabs.count > 1 { rows.append(tabBar(input, lanes: lanes.count, selected: selected)) }
        if selected == .artifacts {
            rows += artifacts(input, now: now)
            return rows
        }
        if let board = input.board {
            if tabs.count == 1 {
                rows.append(heading("board", String(localized: .Home.boardHeading), count: lanes.isEmpty ? nil : "\(lanes.count)", width: w, before: 26))
            }
            if lanes.isEmpty {
                // The desktop's words for an empty board.
                rows.append(message("no-lanes", String(localized: .Home.boardEmpty(name: input.agent.displayName)),
                                    width: w, before: tabs.count > 1 ? 26 : 12))
            } else {
                let current = lanes.filter { BoardLanePresentation.laterDate($0, now: now, parked: parked) == nil }
                let later = lanes.compactMap { lane in
                    BoardLanePresentation.laterDate(lane, now: now, parked: parked).map { (lane, $0) }
                }
                var gap: CGFloat = tabs.count > 1 ? 26 : 12
                for lane in current {
                    rows += laneRows(lane, input, now: now, later: false, before: gap)
                    gap = 10
                }
                if !later.isEmpty {
                    let title = plain(String(localized: .Home.boardLater), .title, .normal, 16, 16, 39)
                    let count = plain("\(later.count)", .meta, .faint, 63, 19, 80)
                    let arrow = Piece(frame: box(w - 28, 19, 12, 12), content: .symbol(
                        input.later ? "chevron.up" : "chevron.down", 11, .faint, bold: true))
                    rows.append(Row(id: .later, width: w, bodyHeight: title.frame.maxY + (input.later ? 16 : 0),
                                    before: gap, pieces: [title, count, arrow], card: input.later ? .whole : .first,
                                    action: .later, accessibility: input.later ? String(localized: .Home.boardLaterOpen(count: later.count)) : String(localized: .Home.boardLaterFolded(count: later.count))))
                    for (index, entry) in later.enumerated() {
                        if input.later {
                            rows += laneRows(entry.0, input, now: now, later: true, before: 10)
                        } else {
                            let text = String(localized: .Home.boardLaneNext(title: entry.0.title, day: BoardLanePresentation.laterDateLabel(entry.1, now: now)))
                            let preview = plain(text, .meta, .soft, 16, 10, w - 32)
                            let last = index == later.count - 1
                            rows.append(Row(id: .laterPreview(entry.0.id), width: w,
                                            bodyHeight: preview.frame.maxY + (last ? 16 : 0), pieces: [preview],
                                            card: last ? .last : .middle, action: .later))
                        }
                    }
                }
                if current.contains(where: { ($0.attached ?? []).contains { $0.terminal != true } }) {
                    // Append after the read notices, as it is a separate page section.
                    let line = iconLine(.work, AgentPagePresentation.workSummary(current), icon: "person.2", width: w, before: 26)
                    return rows + boardNotices(board, input) + [line]
                }
            }
            rows += boardNotices(board, input)
        } else if input.hasBoard {
            rows.append(input.boardFailed
                ? message("failed-board", String(localized: .Home.boardUnreadable), width: w, before: 26)
                : progress("reading-board", String(localized: .Home.boardReading), width: w, before: 26))
        } else {
            rows.append(message("missing-board", String(localized: .Home.boardNone), width: w, before: 26))
        }
        return rows
    }

    func boardNotices(_ board: BoardStatePresentation, _ input: AgentBoardInput) -> [Row] {
        var rows: [Row] = []
        if let line = BoardLanePresentation.unreadableLine(board.laneBlocks) {
            rows.append(message("degraded-board", line, width: input.width, before: 12))
        }
        if input.boardFailed {
            rows.append(message("stale-board", String(localized: .Home.boardOld), width: input.width, before: 12))
        }
        return rows
    }

    func header(_ input: AgentBoardInput, now: Date) -> Row {
        let w = input.width
        let state = AgentPagePresentation.stateLine(for: input.agent, now: now, reach: input.reach, holderName: input.holder)
        let status = AgentPagePresentation.statusText(row: input.agent, board: input.board)
        let waits = AgentPagePresentation.statusWaits(board: input.board)
        let voice = plain(status ?? AgentPagePresentation.emptyBoardText(for: input.agent, holderName: input.holder),
                          .voice, status == nil ? .faint : .normal, 114, 13, w - 130, lines: 5, spacing: 2)
        var body = [voice]
        var y = voice.frame.maxY
        if !waits.isEmpty {
            y += 8
            for wait in waits.prefix(2) {
                let meta = plain("\(wait.label) · \(wait.on)", .meta, .soft, 129, y, w - 145)
                body.append(Piece(frame: box(114, y + 2, 10, 11), content: .symbol("hourglass", 10, .soft)))
                body.append(meta)
                y = meta.frame.maxY + 3
            }
            if waits.count > 2 {
                let more = plain(String(localized: .Home.boardMoreWaits(count: waits.count - 2)), .meta, .soft, 114, y, w - 130)
                body.append(more)
                y = more.frame.maxY
            } else { y -= 3 }
        }
        y += 13
        let quiet = input.agent.quiet
        let mark = QuietMark(quiet)
        var pieces = [Piece(frame: box(-8, 0, 96, 96), content: .creature(breathes: state.tone == .working, quiet: mark)),
                      Piece(frame: box(88, 0, w - 88, y), content: .bubble)] + body
        y += 10
        if let unavailable = AgentPagePresentation.unavailableNote(for: input.agent, computerName: input.computer) {
            let line = plain(unavailable, .meta, .faint, 104, y, w - 104, lines: 0)
            pieces.append(line)
            y = line.frame.maxY + 10
        }
        let line = plain(state.text, .meta, state.tone == .fault ? .brick : .soft, 119, y, w - 119)
        let stateMark: Piece.Content = if state.tone == .fault {
            .shape(.brick, alpha: 1, radius: 4)
        } else if input.agent.isMoving && state.tone == .quiet {
            .symbol("circle", 8, .faint)
        } else {
            .dot(state.tone)
        }
        pieces.append(Piece(frame: box(104, y + (line.frame.height - 8) / 2, 8, 8), content: stateMark))
        pieces.append(line)
        y = line.frame.maxY
        if let mark {
            let kind: AgentQuiet.Kind = quiet.sleep != nil ? .sleep : .doNotDisturb
            if let text = AgentQuietWords.detail(kind, state: quiet[kind], name: input.agent.displayName, onPage: true) {
                y += 5
                let font: Font = .harnessMove(size: 12, strong: false, category: input.textSize)
                let action = quiet[kind]?.canEnd == true ? (kind == .sleep ? String(localized: .Home.quietWake) : String(localized: .Home.quietTurnOff)) : nil
                let buttonWidth = action.map { max(44, ceil(natural($0, font)) + 8) } ?? 0
                let labelWidth = max(1, w - 119 - buttonWidth)
                let label = plain(text, font, .soft, 119, y, min(labelWidth, ceil(natural(text, font)) + 1), lines: 0)
                pieces.append(Piece(frame: box(103, y + max(0, (font.ui.lineHeight - 13) / 2), 13, 13),
                                    content: .quietGlyph(mark), isDecorative: true))
                pieces.append(label)
                y = label.frame.maxY
                if let action {
                    let x = label.frame.maxX + 5
                    var words = plain(action, font, .link, x, label.frame.minY, buttonWidth - 5, lines: 0)
                    words.isDecorative = true
                    pieces.append(words)
                    let frame = box(x - 2, label.frame.minY - 5, buttonWidth - 3, max(28, words.frame.height + 10))
                    pieces.append(Piece(frame: frame, content: .shape(.paper, alpha: 0, radius: 0),
                                        action: .endQuiet(kind), accessibilityLabel: action))
                    y = max(y, words.frame.maxY)
                }
            }
        }
        return Row(id: .header, width: w, bodyHeight: max(96, y), pieces: pieces)
    }

    func heading(_ id: String, _ title: String, count: String? = nil, ink: Ink = .soft,
                 width: CGFloat, before: CGFloat) -> Row {
        let titleWidth = natural(title, .section) + CGFloat(title.count) * 1.1
        let label = plain(title, .section, ink, 2, 0, count == nil ? width - 4 : titleWidth + 2)
        let pieces = [label] + (count.map { [plain($0, .section, ink == .amber ? .amber : .faint,
                                                8 + titleWidth, 0, width - 10 - titleWidth)] } ?? [])
        return Row(id: .heading(id), width: width, bodyHeight: label.frame.height, before: before, pieces: pieces)
    }

    func message(_ id: String, _ text: String, width: CGFloat, before: CGFloat, ink: Ink = .faint,
                 action: Row.Action? = nil) -> Row {
        let label = plain(text, .meta, ink, 2, 0, width - 4, lines: 0)
        return Row(id: .heading(id), width: width, bodyHeight: label.frame.height, before: before,
                   pieces: [label], action: action, accessibility: text)
    }

    func progress(_ id: String, _ text: String, width: CGFloat, before: CGFloat) -> Row {
        let label = plain(text, .meta, .soft, 28, 2, width - 28)
        return Row(id: .heading(id), width: width, bodyHeight: 20, before: before,
                   pieces: [Piece(frame: box(0, 0, 20, 20), content: .spinner), label])
    }

    func note(_ item: AgentPagePresentation.NeedsYouItem, _ input: AgentBoardInput, now: Date) -> Row {
        let w = input.width - 32
        let key = ProseKey(text: item.question, font: .question, ink: .normal, project: input.agent.projectInformation, mentions: input.mentions,
                           isLiteral: item.isApproval)
        let question: NSAttributedString
        if let held = questions[key] {
            question = held
        } else {
            question = BellDrawing.standardLineBreaks(item.isApproval
                ? NSAttributedString(string: item.question, attributes: [.font: Font.question.ui, .foregroundColor: AgentPagePalette.UIColors.ink])
                : MarkdownAttributedText.inline(TextReferenceLinks.markdown(item.question, project: key.project),
                    font: Font.question.ui, lineSpacing: 0, keepingLinks: true, mentions: input.mentions,
                    color: AgentPagePalette.UIColors.ink, underlineLinks: true, preservingBaseFont: true))
            questions[key] = question
        }
        let sizeKey = ProseSizeKey(prose: key, width: w)
        let questionHeight = proseHeights[sizeKey] ?? measure(question, width: w, lines: 3)
        proseHeights[sizeKey] = questionHeight
        let byline = item.byline.map { textHeight($0, .meta, w, 0) + 10 } ?? 0
        let foot = item.opens
            ? textHeight("", .meta, w, 1) + (item.showsTag ? 6 : 0)
            : textHeight(AgentPagePresentation.unreadableAdvice, .meta, w - 18, 0)
        let noteHeight = item.parkMark?.listNote.map { textHeight($0, .note, w) + 4 } ?? 0
        let newsHeight = item.news.map { textHeight($0.text, .note, w - NeedsYouNoteView.newsInset) + 4 } ?? 0
        let h = 42 + byline + foot + questionHeight + newsHeight + noteHeight
        let age = item.raisedAtMs.map { AgentPagePresentation.compactAge($0, now: now) }
        return Row(id: .note(item.id), width: input.width, bodyHeight: h, before: 10,
                   note: Row.Note(item: item, question: question, age: age))
    }

    func tabBar(_ input: AgentBoardInput, lanes: Int, selected: AgentPageTab) -> Row {
        let w = input.width
        let half = (w - 10) / 2
        var pieces = [Piece(frame: box(0, 0, w, 43), content: .capsule(.card))]
        for (i, tab) in AgentPageTab.allCases.enumerated() {
            let x = 4 + CGFloat(i) * (half + 2)
            let chosen = tab == selected
            var pill = Piece(frame: box(x, 4, half, 35), content: .capsule(chosen ? .accent : .card))
            let count = tab == .board ? (lanes == 0 ? "" : "\(lanes)") : input.artifactCount
            let marked = tab == .artifacts && !input.newReplies.isEmpty
            let titleFont: Font = chosen ? .selectedTab : .tab
            let nameWidth = natural(tab.title, titleFont) + 2
            let countWidth = count.isEmpty ? 0 : natural(count, .tabCount) + 5
            let start = x + (half - nameWidth - countWidth - (marked ? 11 : 0)) / 2
            if chosen { pieces.insert(Piece(frame: pill.frame, content: .tabSelection), at: 1) }
            pieces.append(plain(tab.title, titleFont, chosen ? .normal : .soft, start, 13, nameWidth))
            if countWidth > 0 { pieces.append(plain(count, .tabCount, chosen ? .accent : .faint, start + nameWidth + 5, 14, countWidth)) }
            if marked { pieces.append(Piece(frame: box(start + nameWidth + countWidth + 5, 18, 6, 6), content: .capsule(.amber))) }
            pill.action = .tab(tab)
            pill.accessibilityLabel = AgentPageButtonStyle.label(tab.title, count: count.isEmpty ? nil : count,
                                                               mark: marked ? String(localized: .Home.artifactsTabNew) : nil)
            pieces.append(pill)
        }
        return Row(id: .tabs, width: w, bodyHeight: 43, before: 26, pieces: pieces)
    }

    func iconLine(_ id: Row.ID, _ text: String, icon: String, width: CGFloat, before: CGFloat,
                  ink: Ink = .soft) -> Row {
        let line = plain(text, .meta, ink, 27, 0, width - 27)
        return Row(id: id, width: width, bodyHeight: line.frame.height, before: before,
                   pieces: [Piece(frame: box(2, 0, 18, line.frame.height), content: .symbol(icon, 12, ink)), line])
    }
}

private extension AgentBoardRowPreparer {
    /// A deadline can expose extra rows when the clock changes. Measure those
    /// rows on the source update, not when the deadline crosses its boundary.
    func warmDatedLanes(_ input: AgentBoardInput, now: Date) {
        guard let board = input.board else { return }
        for lane in BoardLanePresentation.ordered(board.laneBlocks) where lane.items.contains(where: { $0.etaMs != nil }) {
            let w = input.width
            _ = textHeight(lane.title, .title, w - 91, 2)
            if !lane.status.isEmpty {
                _ = textHeight(lane.status, .status, w - 32, 0)
                _ = textHeight(lane.status, .status, w - 32, 2)
            }
            for item in lane.items where BoardLanePresentation.state(of: item) != .done {
                _ = itemRow(item, lane: lane.id, input, now: now, finished: false, last: false)
            }
        }
    }

    func laneRows(_ lane: BoardLaneBlock, _ input: AgentBoardInput, now: Date, later: Bool, before: CGFloat) -> [Row] {
        let w = input.width
        let parked = input.parkedAskIDs
        let open = input.lanes[lane.id] ?? (later || AgentPagePresentation.opensByDefault(lane, now: now, parked: parked))
        let title = plain(lane.title, .title, .normal, 16, 16, w - 16 - 75, lines: 2)
        let age = plain(AgentPagePresentation.laneAge(lane, now: now), .meta, .faint, w - 75, 19, 42, alignment: .right)
        var pieces = [title, age, Piece(frame: box(w - 27, 19, 11, 12), content: .symbol(
            open ? "chevron.up" : "chevron.down", 11, .faint, bold: true))]
        var y = title.frame.maxY
        if !open {
            y += 8
            let beads = AgentPagePresentation.beadRow(for: lane, now: now, maximum: 12, parked: parked)
            let waits = BoardLanePresentation.waitsOnReader(lane, parked: parked)
            let overdue = AgentPagePresentation.overdueCount(lane, now: now)
            var x: CGFloat = 16
            if beads.hiddenBefore > 0 {
                let label = "+\(beads.hiddenBefore)"
                let width = natural(label, .meta) + 1
                pieces.append(plain(label, .meta, .faint, x, y, width))
                x += width + 4
            }
            for bead in beads.beads {
                pieces.append(Piece(frame: box(x, y + 3, 9, 9), content: .bead(bead)))
                x += 13
            }
            if beads.hiddenAfter > 0 {
                let label = "+\(beads.hiddenAfter)"
                let width = natural(label, .meta) + 1
                pieces.append(plain(label, .meta, .faint, x, y, width))
                x += width + 4
            }
            x += 6
            if waits {
                let width = natural(String(localized: .Home.itemYourAnswer), .meta) + 1
                pieces.append(plain(String(localized: .Home.itemYourAnswer), .meta, .amber, x, y, width))
                x += width + 10
            }
            if overdue > 0 { pieces.append(plain(String(localized: .Home.laneOverdue(count: overdue)), .meta, .brick, x, y, w - x - 16)) }
            // Reserve the metadata line even at the instant a deadline elapses.
            y += max(9, textHeight("", .meta, w, 1))
        }
        if !lane.status.isEmpty {
            let status = plain(lane.status, .status, .soft, 16, y + 8, w - 32, lines: open ? 0 : 2)
            y = status.frame.maxY
            pieces.append(status)
        }
        var items: [Row] = []
        if open {
            let active = lane.items.filter { BoardLanePresentation.state(of: $0) != .done }
            let finished = lane.items.filter { BoardLanePresentation.state(of: $0) == .done }
            let showFinished = input.finished.contains(lane.id)
            if !finished.isEmpty {
                let label = plain(showFinished ? String(localized: .Home.boardHideFinished) : String(localized: .Home.boardFinished(count: String(finished.count))), .meta, .soft, 42, 0, w - 58)
                let height = label.frame.height + 10
                items.append(Row(id: .finished(lane.id), width: w, bodyHeight: height,
                                 pieces: threadBead(.done, last: active.isEmpty && !showFinished, height: height) + [label],
                                 card: .middle, action: .finished(lane.id)))
                if showFinished {
                    for (i, item) in finished.enumerated() {
                        items.append(itemRow(item, lane: lane.id, input, now: now, finished: true,
                                             last: active.isEmpty && i == finished.count - 1))
                    }
                }
            }
            for (i, item) in active.enumerated() {
                items.append(itemRow(item, lane: lane.id, input, now: now, finished: false, last: i == active.count - 1))
            }
            let workers = lane.attached?.filter { $0.terminal != true }.count ?? 0
            if workers > 0 {
                let text = String(localized: .Home.boardWorkersOnLane(count: workers))
                let label = plain(text, .meta, .faint, 41, 12, w - 57)
                items.append(Row(id: .workers(lane.id), width: w, bodyHeight: label.frame.maxY,
                                 pieces: [Piece(frame: box(16, 12, 19, label.frame.height), content: .symbol("person.2", 12, .faint)), label], card: .middle))
            }
        }
        let label = "\(lane.title), \(AgentPagePresentation.foldedSummary(lane, now: now))"
        let header = Row(id: .lane(lane.id), width: w, bodyHeight: y + (items.isEmpty ? 16 : 12), before: before,
                         pieces: pieces, card: items.isEmpty ? .whole : .first,
                         action: .lane(lane.id, !open), accessibility: label)
        if let last = items.popLast() {
            var tail = Row(id: last.id, width: w, bodyHeight: last.bodyHeight + 16, pieces: last.pieces, card: .last)
            tail.action = last.action
            tail.accessibility = last.accessibility
            items.append(tail)
        }
        return [header] + items
    }

    func itemRow(_ item: BoardLaneItem, lane: String, _ input: AgentBoardInput, now: Date, finished: Bool, last: Bool) -> Row {
        let w = input.width
        let text = prosePiece(item.text, font: .item, ink: finished ? .faint : .normal,
                              in: input, x: 42, y: 0, width: w - 58)
        var pieces = [text]
        var y = text.frame.maxY
        let id = Row.ID.item(lane: lane, item: item.id)
        var action: Row.Action?
        if !finished {
            let meta = AgentPagePresentation.meta(for: item, now: now, parked: input.parkedWaitAsks,
                                                  agentName: { input.names[$0] })
            if meta != .none {
                y += 4
                let line = itemMeta(meta, y: y, width: w)
                pieces += line
                y = line.map(\.frame.maxY).max() ?? y
            }
            if let root = input.waitRoots[item.id] {
                let line = waitRootLine(root, in: input, y: y + 3, now: now)
                pieces += line
                y = line.map(\.frame.maxY).max() ?? y
            }
            // The note is the Fonso's own reminder, so it shows only once someone asks for it.
            if let followUp = item.followUp, !followUp.isEmpty {
                let isOpen = input.openItems.contains(id)
                action = .item(id, !isOpen)
                if isOpen {
                    let note = prosePiece(followUp, font: .note, ink: .soft, in: input, x: 42, y: y + 4, width: w - 58)
                    pieces.append(note)
                    y = note.frame.maxY
                }
            }
        }
        y = max(y, 16) + (finished ? 10 : last ? 0 : 12)
        let bead = finished ? .done : AgentPagePresentation.bead(for: item, now: now, parked: input.parkedAskIDs)
        return Row(id: id, width: w, bodyHeight: y, pieces: threadBead(bead, last: last, height: y) + pieces, card: .middle, action: action)
    }

    func threadBead(_ bead: AgentPagePresentation.Bead, last: Bool, height: CGFloat) -> [Piece] {
        var pieces = [Piece(frame: box(17, 4, 12, 12), content: .bead(bead))]
        if !last {
            pieces += [Piece(frame: box(22.25, 19, 1.5, height - 19 + 4), content: .line(.accent, 0.22))]
        }
        return pieces
    }

    func itemMeta(_ meta: AgentPagePresentation.ItemMeta, y: CGFloat, width: CGFloat) -> [Piece] {
        switch meta {
        case let .yourAnswer(askID, waited):
            let text = String(localized: .Home.itemYourAnswer) + (waited.map { " · \($0)" } ?? "")
            let w = min(width - 58, natural(text, .meta) + (askID == nil ? 20 : 33))
            let label = plain(text, .meta, .amber, 51, y + 4, w - (askID == nil ? 18 : 31))
            var pill = Piece(frame: box(42, y, w, label.frame.height + 8), content: .capsule(.wash))
            pill.action = askID.map(Row.Action.ask)
            let arrow = Piece(frame: box(42 + w - 17, y + 7, 9, 9), content: .symbol("chevron.right", 9, .amber, bold: true))
            return [pill, label] + (askID == nil ? [] : [arrow])
        case let .parked(askID, text):
            return answerPill(askID, text, isParked: true, x: 42, y: y, width: width)
        case let .waitingOn(label, id, waited):
            let icon = Piece(frame: box(42, y, 18, 18), content: id.map(Piece.Content.face)
                             ?? .symbol(label == "CI" ? "gearshape" : "hourglass", 10, .soft))
            let text = AgentPagePresentation.waitingLine(label) + (waited.map { " · \($0)" } ?? "")
            return [icon, plain(text, .meta, .soft, 65, y + 1, width - 81)]
        case let .waitEnded(label, ago):
            return [Piece(frame: box(42, y + 2, 10, 10), content: .symbol("checkmark", 9, .faint, bold: true)),
                    plain(label + (ago.map { " · \($0)" } ?? ""), .meta, .faint, 57, y, width - 73)]
        case let .eta(text, overdue): return [plain(text, .meta, overdue ? .brick : .faint, 42, y, width - 58)]
        case let .updated(text): return [plain(text, .meta, .faint, 42, y, width - 58)]
        case .none: return []
        }
    }

    /// The pill that opens an ask this item waits on: amber while it needs an
    /// answer, grey once it's parked for later.
    func answerPill(_ askID: String, _ text: String, isParked: Bool, x: CGFloat, y: CGFloat, width: CGFloat) -> [Piece] {
        let ink: Ink = isParked ? .soft : .amber
        let w = min(width - x - 16, natural(text, .meta) + 35)
        var label = plain(text, .meta, ink, x + 9, y + 4, w - 33)
        label.isDecorative = true
        let frame = box(x, y, w, label.frame.height + 8)
        let fill: Piece.Content = isParked ? .shape(.soft, alpha: 0.13, radius: 11) : .capsule(.wash)
        let button = Piece(frame: frame, content: fill, action: .ask(askID), accessibilityLabel: text)
        let chevron = Piece(frame: box(x + w - 17, y + 7, 9, 9), content: .symbol("chevron.right", 9, ink, bold: true))
        return (isParked ? [Piece(frame: frame, content: fill)] : []) + [button, label, chevron]
    }

    func waitRootLine(_ root: BoardWaitChainRoot, in input: AgentBoardInput, y: CGFloat, now: Date) -> [Piece] {
        let x: CGFloat = 83
        let age = AgentPagePresentation.compactAge(root.sinceMs, now: now)
        switch root.target {
        case let .ask(id):
            let mark = input.parkedWaitAsks[id]
            var arrow = plain("↳", .meta, .soft, 65, y + 4, 17)
            arrow.isDecorative = true
            return [arrow] + answerPill(id, mark?.title(now: now) ?? String(localized: .Home.itemYourAnswerSince(age: age)), isParked: mark != nil,
                                        x: x, y: y, width: input.width)
        case let .peer(id):
            let name = input.names[id] ?? String(localized: .Home.anotherFonso)
            var arrow = plain("↳", .meta, .soft, 65, y + 1, 17)
            arrow.isDecorative = true
            return [arrow,
                    Piece(frame: box(x, y, 18, 18), content: .face(id)),
                    plain("\(name) · \(age)", .meta, .soft, x + 23, y + 1, input.width - x - 39)]
        }
    }

    func artifacts(_ input: AgentBoardInput, now: Date) -> [Row] {
        let w = input.width
        var rows: [Row] = []
        if input.newReplies.isEmpty && input.recent.isEmpty {
            rows.append(input.artifactPhase == .read
                ? message("no-artifacts", String(localized: .Home.artifactsNone), width: w, before: 26)
                : progress("reading-artifacts", String(localized: .Home.artifactsReading), width: w, before: 26))
        } else {
            for (id, title, entries) in [("new-replies", String(localized: .Home.artifactsHeadingNew), input.newReplies), ("recent", String(localized: .Home.artifactsHeadingRecent), input.recent)] where !entries.isEmpty {
                if !input.newReplies.isEmpty {
                    rows.append(heading(id, title, width: w, before: rows.isEmpty ? 26 : 18))
                }
                for (i, artifact) in entries.enumerated() {
                    let position: Row.Position = entries.count == 1 ? .whole : i == 0 ? .first : i == entries.count - 1 ? .last : .middle
                    let before: CGFloat = i == 0 ? (input.newReplies.isEmpty ? 26 : 10) : 0
                    let age = BoardTime.relative(Int64(artifact.activity.timeIntervalSince1970 * 1_000), now: now)
                    let detailInset: CGFloat = artifact.hasNewReply ? 12 : 0
                    var pieces = [Piece(frame: box(16, 12, 34, 34), content: .iconBack),
                                  Piece(frame: box(16, 12, 34, 34), content: .symbol(AgentPageTab.symbol(artifact.kind), 17, .soft)),
                                  plain(artifact.title, .artifact, .normal, 62, 10, w - 134),
                                  plain(artifact.detail, .meta, artifact.hasNewReply ? .normal : .soft, 62 + detailInset, 32, w - 134 - detailInset),
                                  plain(age, .meta, .faint, w - 72, 22, 56, alignment: .right)]
                    if artifact.hasNewReply { pieces.append(Piece(frame: box(62, 36, 7, 7), content: .capsule(.amber))) }
                    if i > 0 { pieces.append(Piece(frame: box(62, 0, w - 63, 0.75), content: .line(.hairline, 1))) }
                    rows.append(Row(id: .artifact(artifact.id), width: w, bodyHeight: 58, before: before, pieces: pieces,
                                    card: position, radius: 22, action: AgentPageTab.opens(artifact) ? .artifact(artifact) : nil,
                                    accessibility: "\(artifact.title), \(artifact.detail), \(age)"))
                }
            }
        }
        if let problem = input.artifactProblem {
            rows.append(message("artifact-problem", problem, width: w, before: 18))
        }
        if input.moreArtifacts {
            let label = plain(String(localized: .Home.artifactsOlder), .medium, .soft, 0, 10, w, alignment: .center)
            var pieces = [label]
            if input.loadingArtifacts {
                pieces.append(Piece(frame: box(w / 2 - 91, 9, 20, 20), content: .spinner))
            }
            rows.append(Row(id: .heading("older-artifacts"), width: w, bodyHeight: label.frame.maxY + 10,
                            before: 18, pieces: pieces, action: input.loadingArtifacts ? nil : .olderArtifacts))
        }
        if input.artifactFailed && (!input.newReplies.isEmpty || !input.recent.isEmpty) {
            rows.append(message("stale-artifacts", String(localized: .Home.artifactsOld), width: w, before: 18))
        }
        return rows
    }
}
