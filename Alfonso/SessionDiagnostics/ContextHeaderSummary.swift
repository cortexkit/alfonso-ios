import UIKit

/// The head of the context card in words and proportions: the total against
/// the usable window, the percentage, the line of notes under it and the
/// coloured bar's segments.
///
/// One source for both places that draw it: the Details page's card
/// (`SessionDiagnosticsRows`) and the compact header in the creature
/// panel (`CompactContextHeaderView`). Each only lays out and draws
/// what this summary says, so the two can never word or split the same
/// breakdown differently.
struct ContextHeaderSummary: Equatable {
    /// The total in context, "≈" first when it is Magic Context's estimate,
    /// or "–" when no total is known.
    let total: String
    /// What the total is measured against: "of 872k usable tokens", or
    /// "tokens in context" when no window is reported.
    let trailing: String
    /// The total as a share of the usable window, when both are known.
    let percent: String?
    /// Whether the total is past the usable window.
    let pastWindow: Bool
    /// Where the window comes from, whether counts are estimates, and when
    /// the breakdown was measured, joined with " · ". Empty when there is
    /// nothing to say.
    let notes: String
    /// The bar from its leading edge: each counted part, then the share no
    /// part accounts for. The rest of the bar is the room left in the window.
    let segments: [Segment]

    /// One stretch of the bar.
    struct Segment: Equatable {
        /// The part's wire name, or nil for the unattributed share.
        let part: String?
        let tokens: Int64
        /// The segment's share of the whole bar, from 0 to 1.
        let fraction: Double
        let tone: ContextTone
    }

    /// Shown when the total is past the usable window.
    static let pastWindowWarning = String(localized: .SessionDiagnostics.contextPast)

    /// What the context card and the compact header say when there is no
    /// breakdown to draw.
    static let loadingLine = String(localized: .SessionDiagnostics.contextReading)
    static let unmanagedLine = String(localized: .SessionDiagnostics.contextNotManaged)
    static let unavailableLine = String(localized: .SessionDiagnostics.contextCannot)
    static let waitsForNextMessageLine = String(localized: .SessionDiagnostics.contextWithNextMessage)
    static let failedLine = String(localized: .SessionDiagnostics.contextNotReadYet)

    /// The one quiet line for a breakdown that has no summary, or nil for a
    /// measured one.
    static func quietLine(_ breakdown: SessionContextReads.Breakdown) -> String? {
        switch breakdown {
        case .loading: loadingLine
        case .managed: nil
        case .unmanaged: unmanagedLine
        case .unavailable: unavailableLine
        case .waitsForNextMessage: waitsForNextMessageLine
        case .failed: failedLine
        }
    }

    init(_ row: TokenBreakdown) {
        let window = SessionDiagnosticsPresentation.window(row)
        let estimate = SessionDiagnosticsPresentation.totalIsEstimate(row)
        let total = row.total?.tokens
        self.total = total.map { SessionDiagnosticsPresentation.tokens($0, estimate: estimate) } ?? "–"
        if let window {
            trailing = String(localized: .SessionDiagnostics.contextOfUsable(window: SessionDiagnosticsPresentation.tokens(window)))
            percent = total.map { SessionDiagnosticsPresentation.percent(Double($0) / Double(window)) }
        } else {
            trailing = String(localized: .SessionDiagnostics.contextInContext)
            percent = nil
        }
        if let window, let total { pastWindow = total > window } else { pastWindow = false }
        notes = Self.notes(row, window: window, estimate: estimate)
        segments = Self.segments(row, window: window)
    }

    /// The line under the total: where the window comes from, whether the
    /// total is an estimate, and when it was measured.
    static func notes(_ row: TokenBreakdown, window: Int64?, estimate: Bool) -> String {
        var notes: [String] = []
        if window != nil, let source = SessionDiagnosticsPresentation.windowSource(row.contextWindow?.source) {
            notes.append(String(localized: .SessionDiagnostics.contextWindow(source: source)))
        }
        let estimated = (estimate && row.total?.tokens != nil)
            || row.parts.contains { $0.estimate && $0.tokens != nil }
        if estimated { notes.append(String(localized: .SessionDiagnostics.contextEstimates)) }
        if let at = row.asOf?.atMs { notes.append(String(localized: .SessionDiagnostics.contextAsOf(time: SessionDiagnosticsPresentation.time(ms: at)))) }
        return notes.joined(separator: " · ")
    }

    /// Each counted part, then the unattributed share, scaled to the window
    /// when one is reported. Parts with no count take no room, so the bar
    /// never claims a split it doesn't have. The unattributed share is always
    /// last, even when it is empty, so the bar keeps the same stretches as
    /// the breakdown changes.
    static func segments(_ row: TokenBreakdown, window: Int64?) -> [Segment] {
        let counted = row.parts.filter { ($0.tokens ?? 0) > 0 }
        let unattributed = max(0, row.unattributed ?? 0)
        let filled = counted.reduce(Int64(0)) { $0 + ($1.tokens ?? 0) } + unattributed
        let full = Double(max(window ?? 0, row.total?.tokens ?? 0, filled, 1))
        return counted.map { part in
            let tokens = part.tokens ?? 0
            return Segment(part: part.part, tokens: tokens, fraction: Double(tokens) / full, tone: .of(part.part))
        } + [Segment(part: nil, tokens: unattributed, fraction: Double(unattributed) / full, tone: .unattributed)]
    }
}

/// A context part's colour, as a palette colour and an opacity, so the
/// SwiftUI card and the UIKit header draw it from the same values.
///
/// The fixed instructions (including the runner's notes) are in ink, what
/// the agent was given to remember in amber, the conversation (including
/// reasoning and relayed notices) in green, and tool work in red, each family
/// lighter for its smaller parts. A part this build doesn't know is drawn in
/// a neutral grey.
struct ContextTone: Equatable {
    enum Base: Equatable { case ink, amber, moss, brick }

    let base: Base
    let opacity: Double

    static func of(_ part: String) -> ContextTone {
        switch part {
        case "system_prompt": .init(base: .ink, opacity: 0.78)
        case "tool_definitions": .init(base: .ink, opacity: 0.45)
        case "notes": .init(base: .ink, opacity: 0.62)
        case "memory": .init(base: .amber, opacity: 1)
        case "project_docs": .init(base: .amber, opacity: 0.62)
        case "user_profile": .init(base: .amber, opacity: 0.36)
        case "history_summaries": .init(base: .moss, opacity: 0.55)
        case "reasoning": .init(base: .moss, opacity: 0.78)
        case "history_raw": .init(base: .moss, opacity: 1)
        case "user_messages": .init(base: .moss, opacity: 0.9)
        case "notices": .init(base: .moss, opacity: 0.4)
        case "tool_calls_results": .init(base: .brick, opacity: 0.8)
        case "last_user_message": .init(base: .brick, opacity: 0.42)
        default: .init(base: .ink, opacity: 0.28)
        }
    }

    /// The share of the total no part accounts for.
    static let unattributed = ContextTone(base: .ink, opacity: 0.16)

    /// The empty track behind the segments.
    static let track = ContextTone(base: .ink, opacity: 0.06)

    var uiColor: UIColor {
        let color: UIColor = switch base {
        case .ink: AgentPagePalette.UIColors.ink
        case .amber: AgentPagePalette.UIColors.amber
        case .moss: AgentPagePalette.UIColors.moss
        case .brick: AgentPagePalette.UIColors.brick
        }
        return opacity == 1 ? color : color.withAlphaComponent(opacity)
    }
}
