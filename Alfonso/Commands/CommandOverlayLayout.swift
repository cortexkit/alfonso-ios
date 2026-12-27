import UIKit

/// The fixed measures the command overlay draws with. Every line has one
/// height and one line, so the overlay's height for a state is known before
/// it's drawn (`CommandOverlayLayout.height`) and the card never jumps while
/// a preview reloads.
enum CommandOverlayMetrics {
    static let sideMargin: CGFloat = ComposerMetrics.editingSideMargin
    static let padding: CGFloat = 14
    static let spacing: CGFloat = 10
    static let cornerRadius: CGFloat = ComposerMetrics.floatingCardCornerRadius
    static let suggestionRow: CGFloat = 58
    static let headerLine: CGFloat = 22
    static let line: CGFloat = 20
    static let factLabel: CGFloat = 28
    static var factRow: CGFloat { factLabel + 2 + line }
    static let toggleRow: CGFloat = 28
    static let tableHeader: CGFloat = 20
    static let tableRow: CGFloat = 24
    /// Rows shown before the table scrolls.
    static let tableVisibleRows = 6
    static let openButton: CGFloat = 34
    static let factsShown = 4
    /// The size of an expanded status card with two fact rows and six table
    /// rows. Longer previews scroll inside this limit above the message bar.
    static let maximumCardHeight: CGFloat = 406

    /// An effect can describe several steps; keep its whole sentence visible.
    static func effectHeight(_ text: String, cardWidth: CGFloat) -> CGFloat {
        let measured = (text as NSString).boundingRect(
            with: CGSize(width: max(1, cardWidth - padding * 2), height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: sentenceFont], context: nil).height
        return max(line, ceil(measured))
    }
    /// The pause mark before an unavailable preview's sentence, and its gap.
    static let unavailableIconWidth: CGFloat = 24
    /// The font of a card's sentences: a result's outcome and a notice.
    static var sentenceFont: UIFont { .systemFont(ofSize: 14) }
    static var noticeFont: UIFont { .systemFont(ofSize: 13) }

    /// The height of `text` in `font` across a card `cardWidth` wide: one
    /// line, or two for a sentence that needs them (it's cut after two).
    static func sentenceHeight(_ text: String, font: UIFont, cardWidth: CGFloat) -> CGFloat {
        let inner = max(1, cardWidth - padding * 2)
        let measured = (text as NSString).boundingRect(
            with: CGSize(width: inner, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font], context: nil).height
        return measured > ceil(font.lineHeight) + 1 ? line * 2 : line
    }
    static let factSpacing: CGFloat = 10
    /// Between two rows of facts; a fact's label already stands above it.
    static let factRowSpacing: CGFloat = 4
    /// The font a fact's value is drawn in, which its fit is measured in.
    static var factValueFont: UIFont {
        let base = UIFont.systemFont(ofSize: 15, weight: .semibold)
        return base.fontDescriptor.withDesign(.rounded).map { UIFont(descriptor: $0, size: 15) } ?? base
    }
}

/// How a card lays out its facts: four in a row when every value fits a
/// quarter of the card, otherwise two to a row, so a value such as "about
/// 240,000 tokens" is never cut short. Decided by measuring the values in
/// their font, so the card's height is known before it draws.
enum CommandFactGrid {
    static func columns(_ facts: [CommandFactLine], cardWidth: CGFloat) -> Int {
        let m = CommandOverlayMetrics.self
        let inner = cardWidth - m.padding * 2
        let quarter = (inner - m.factSpacing * 3) / 4
        let font = m.factValueFont
        let widest = facts.map { ceil(($0.text as NSString).size(withAttributes: [.font: font]).width) }.max() ?? 0
        return widest <= quarter ? 4 : 2
    }

    static func height(_ facts: [CommandFactLine], cardWidth: CGFloat) -> CGFloat {
        guard !facts.isEmpty else { return 0 }
        let columns = columns(facts, cardWidth: cardWidth)
        let rows = (facts.count + columns - 1) / columns
        return CGFloat(rows) * CommandOverlayMetrics.factRow + CGFloat(rows - 1) * CommandOverlayMetrics.factRowSpacing
    }
}

/// What the overlay above the bar shows.
enum CommandOverlayContent: Equatable {
    case none
    case suggestions([UserCommand])
    case preview(CommandPreviewCard)
    case result(CommandPalette.Result)
}

/// The picked command's card, as the overlay draws it.
struct CommandPreviewCard: Equatable {
    indirect enum Body: Equatable {
        case waitingForArguments
        case loading(reserving: Body?)
        case failed
        case unavailable(String)
        case available(effect: String?, facts: [CommandFactLine], figure: CommandFactLine?,
                       table: UserCommandPreview.Table?)
        case summarizing([CommandFactLine], SummarizerProgress?)
    }

    let command: UserCommand
    let body: Body
    let waitingForApproval: Bool
    let notice: String?
    let tableExpanded: Bool
    var arguments: [CommandArgumentSettings] = []
    var editingArguments = true
    var summarizerJoinNotice: SummarizerProgress? = nil

    static func body(for preview: UserCommandPreview, module: String) -> Body {
        guard preview.available else { return .unavailable(CommandWording.unavailable(preview.reason, module: module)) }
        return .available(effect: preview.effect, facts: preview.facts.map(CommandFactLine.init),
                          figure: preview.figure.map(CommandFactLine.figure), table: preview.table)
    }

    @MainActor func previewHeight(cardWidth: CGFloat) -> CGFloat {
        let m = CommandOverlayMetrics.self
        var lines = bodyLines(body, cardWidth: cardWidth)
        if let summarizerJoinNotice { lines.insert(progressLayout(summarizerJoinNotice, cardWidth: cardWidth).height, at: 0) }
        if waitingForApproval { lines.append(m.line) }
        if let notice { lines.append(m.sentenceHeight(notice, font: m.noticeFont, cardWidth: cardWidth)) }
        return lines.reduce(0, +) + CGFloat(max(0, lines.count - 1)) * m.spacing
    }

    @MainActor func loadingHeight(reserving previous: Body?, cardWidth: CGFloat) -> CGFloat {
        let m = CommandOverlayMetrics.self
        // The first request has no preview yet. On reload, replace only the space the last reply used.
        guard let previous else { return m.line }
        let reserved = bodyLines(previous, cardWidth: cardWidth)
        return reserved.reduce(0, +) + CGFloat(max(0, reserved.count - 1)) * m.spacing
    }

    @MainActor private func bodyLines(_ body: Body, cardWidth: CGFloat) -> [CGFloat] {
        let m = CommandOverlayMetrics.self
        switch body {
        case .waitingForArguments: return []
        case .loading(let previous):
            let height = loadingHeight(reserving: previous, cardWidth: cardWidth)
            return height > 0 ? [height] : []
        case .failed: return [m.line]
        case .unavailable(let sentence):
            return [m.sentenceHeight(sentence, font: m.sentenceFont, cardWidth: cardWidth - m.unavailableIconWidth)]
        case let .available(effect, facts, figure, table):
            var lines: [CGFloat] = []
            if let effect { lines.append(m.effectHeight(effect, cardWidth: cardWidth)) }
            if !facts.isEmpty { lines.append(CommandFactGrid.height(facts, cardWidth: cardWidth)) }
            if figure != nil { lines.append(m.line) }
            if let table {
                lines.append(m.toggleRow)
                if tableExpanded {
                    lines.append(m.tableHeader + CGFloat(min(table.rows.count, m.tableVisibleRows)) * m.tableRow)
                }
            }
            return lines
        case let .summarizing(facts, progress):
            var lines: [CGFloat] = []
            if let progress { lines.append(progressLayout(progress, cardWidth: cardWidth).height) }
            if !facts.isEmpty { lines.append(CommandFactGrid.height(facts, cardWidth: cardWidth)) }
            if progress?.isActive == true { lines.append(m.line) }
            return lines
        }
    }

    @MainActor func progressLayout(_ progress: SummarizerProgress, cardWidth: CGFloat) -> SummarizerProgressView.Layout {
        .init(progress, style: .card, width: cardWidth - 2 * CommandOverlayMetrics.padding)
    }
}

struct CommandArgumentSettings: Equatable {
    let arg: UserCommand.Arg
    let input: CommandArgumentInput?
    let refused: Bool

    var label: String { arg.isEditable ? arg.label : String(localized: .Commands.commandSettingUnsupported(label: arg.label)) }

    @MainActor
    func layout(innerWidth: CGFloat) -> CommandArgumentLayout {
        CommandArgumentLayout(settings: self, width: innerWidth)
    }
}

@MainActor
enum CommandOverlayLayout {
    static func content(of palette: CommandPalette) -> CommandOverlayContent {
        if let picked = palette.picked {
            let body: CommandPreviewCard.Body
            if palette.showsSummarizer {
                body = .summarizing(palette.previewReserve?.facts.map(CommandFactLine.init) ?? [], palette.summarizerProgress)
            } else {
                switch palette.preview {
                case .loaded(let preview)?:
                    body = CommandPreviewCard.body(for: preview, module: picked.module)
                case .waitingForArguments?: body = .waitingForArguments
                case .failed?: body = .failed
                case .loading?, nil:
                    body = .loading(reserving: palette.previewReserve.map { CommandPreviewCard.body(for: $0, module: picked.module) })
                }
            }
            return .preview(CommandPreviewCard(
                command: picked, body: body,
                waitingForApproval: palette.phase == .running(waitingForApproval: true),
                notice: palette.notice, tableExpanded: palette.tableExpanded,
                arguments: picked.args.map {
                    CommandArgumentSettings(arg: $0, input: palette.argumentInput(for: $0),
                                            refused: palette.argumentIsRefused($0))
                 }, editingArguments: palette.phase == .idle && !palette.showsSummarizer,
                 summarizerJoinNotice: palette.summarizerJoinNotice))
        }
        if let result = palette.result { return .result(result) }
        if !palette.suggestions.isEmpty { return .suggestions(palette.suggestions) }
        return .none
    }

    /// The overlay's height for `content` in an overlay `width` wide,
    /// padding included.
    static func height(of content: CommandOverlayContent, width: CGFloat) -> CGFloat {
        min(contentHeight(of: content, width: width), CommandOverlayMetrics.maximumCardHeight)
    }

    /// The full content height before the card's scrolling limit is applied.
    static func contentHeight(of content: CommandOverlayContent, width: CGFloat) -> CGFloat {
        let m = CommandOverlayMetrics.self
        let cardWidth = width - m.sideMargin * 2
        switch content {
        case .none:
            return 0
        case .suggestions(let commands):
            return CGFloat(commands.count) * m.suggestionRow + 8
        case .preview(let card):
            var lines: [CGFloat] = [m.headerLine]
            lines += card.arguments.map { $0.layout(innerWidth: cardWidth - 2 * m.padding).height }
            let preview = card.previewHeight(cardWidth: cardWidth)
            if preview > 0 { lines.append(preview) }
            return block(lines)
        case .result(let result):
            var lines: [CGFloat] = [
                m.headerLine, m.sentenceHeight(result.sentence, font: m.sentenceFont, cardWidth: cardWidth),
            ]
            let facts = Array(result.facts.prefix(m.factsShown))
            if !facts.isEmpty { lines.append(CommandFactGrid.height(facts, cardWidth: cardWidth)) }
            if result.open.flatMap({ CommandWording.openTitle($0.kind) }) != nil { lines.append(m.openButton) }
            return block(lines)
        }
    }

    private static func block(_ lines: [CGFloat]) -> CGFloat {
        let m = CommandOverlayMetrics.self
        return lines.reduce(0, +) + CGFloat(max(0, lines.count - 1)) * m.spacing + m.padding * 2
    }
}
