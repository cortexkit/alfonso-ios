import Foundation

/// How the session details page words what the computer serves about one
/// session: its model steps' cache figures and verdicts, and what fills its
/// context. Pure, so the wording is tested without drawing.
enum SessionDiagnosticsPresentation {
    /// How strongly a figure is coloured: the page colours only what needs a
    /// look, so a healthy session reads mostly in ink.
    enum Tone: Equatable {
        case good, caution, bad, neutral, faint
    }

    /// A step's cache verdict as the page names it. The computer computes it
    /// over the whole session with the Magic Context dashboard's rules; a
    /// verdict this build doesn't know is shown as served.
    enum Verdict: Equatable {
        case coldStart, stable, warning, bust, fullBust, unknown
        case other(String)

        init(_ raw: String) {
            switch raw {
            case "cold_start": self = .coldStart
            case "stable": self = .stable
            case "warning": self = .warning
            case "bust": self = .bust
            case "full_bust": self = .fullBust
            case "unknown": self = .unknown
            default: self = .other(raw)
            }
        }

        var label: String {
            switch self {
            case .coldStart: "Cold start"
            case .stable: "Stable"
            case .warning: "Warning"
            case .bust: "Bust"
            case .fullBust: "Full bust"
            case .unknown: "Unknown"
            case let .other(raw): raw
            }
        }

        var tone: Tone {
            switch self {
            case .stable: .good
            case .warning: .caution
            case .bust, .fullBust: .bad
            case .coldStart: .neutral
            case .unknown, .other: .faint
            }
        }

        /// Whether the step lost cache it should have kept.
        var isBust: Bool { self == .bust || self == .fullBust }
        var isRewritten: Bool { self == .warning || isBust }
    }

    /// A token count in a narrow column: "594", "18.2k", "644.9k", "1.24M".
    static func tokens(_ value: Int64) -> String {
        let magnitude = abs(Double(value))
        if magnitude < 1_000 { return value.formatted() }
        if magnitude < 1_000_000 {
            return (Double(value) / 1_000).formatted(.number.precision(.fractionLength(0...1))) + "k"
        }
        return (Double(value) / 1_000_000).formatted(.number.precision(.fractionLength(0...2))) + "M"
    }

    /// A share as a percentage with at most one decimal: "99.9%", "74%".
    static func percent(_ fraction: Double) -> String {
        (fraction * 100).formatted(.number.precision(.fractionLength(0...1))) + "%"
    }

    /// The share of prompt tokens read from the cache, over the steps that
    /// report a cache read; nil when none does.
    static func hitRate(_ steps: [CacheStepRow]) -> Double? {
        let reporting = steps.filter { $0.cacheRead != nil }
        let prompt = reporting.reduce(Int64(0)) { $0 + $1.prompt }
        guard prompt > 0 else { return nil }
        let read = reporting.reduce(Int64(0)) { $0 + ($1.cacheRead ?? 0) }
        return Double(read) / Double(prompt)
    }

    /// How many steps lost cache they should have kept.
    static func busts(_ steps: [CacheStepRow]) -> Int {
        steps.filter { Verdict($0.verdict).isBust }.count
    }

    /// The step that happened last. The cache-steps store keeps steps in the
    /// order they arrived, which a late history step can leave out of time
    /// order.
    static func newest(_ steps: [CacheStepRow]) -> CacheStepRow? {
        steps.max { $0.occurredAtMs < $1.occurredAtMs }
    }

    struct ContextSize: Equatable {
        let tokens: Int64
        let estimated: Bool
    }

    /// The size of the last request that reported one. A failed request can
    /// report none, which says nothing about how full the context is.
    static func contextSize(_ steps: [CacheStepRow], fallback: UsageStepsContextReply.LatestPrompt? = nil) -> ContextSize? {
        let held = newest(steps.filter { $0.prompt > 0 })
        if let fallback, fallback.prompt > 0,
           held.map({ fallback.occurredAtMs > $0.occurredAtMs }) ?? true {
            let estimated = fallback.estimated?.contains(where: CacheStepRow.requestEstimateCounters.contains) ?? false
            return ContextSize(tokens: fallback.prompt, estimated: estimated)
        }
        return held.map { ContextSize(tokens: $0.prompt, estimated: false) }
    }

    static func contextTokens(_ steps: [CacheStepRow]) -> Int64? {
        contextSize(steps)?.tokens
    }

    static func cacheWindow(count: Int, hasEarlierSteps: Bool) -> String? {
        guard hasEarlierSteps else { return nil }
        return "in the last \(count.formatted()) \(count == 1 ? "step" : "steps")"
    }

    /// The steps as the page lists them: newest first, steps of the same
    /// moment in the order they arrived, latest first.
    static func newestFirst(_ steps: [CacheStepRow]) -> [CacheStepRow] {
        steps.enumerated()
            .sorted { ($0.element.occurredAtMs, $0.offset) > ($1.element.occurredAtMs, $1.offset) }
            .map(\.element)
    }

    /// The figures line under a step: what it read from the cache, wrote to
    /// it, sent new and got back. A figure the computer didn't report is
    /// left out, never shown as zero.
    static func figures(_ step: CacheStepRow) -> String {
        var parts: [String] = []
        func append(_ label: String, _ count: Int64?, counter: String) {
            guard let count else { return }
            let prefix = step.estimated.contains(counter) ? "≈" : ""
            parts.append("\(label) \(prefix)\(tokens(count))")
        }
        append("Read", step.cacheRead, counter: "cache_read")
        append("Wrote", step.cacheWrite, counter: "cache_write")
        append("New", step.input, counter: "input")
        append("Out", step.output, counter: "output")
        return parts.joined(separator: " · ")
    }

    static func estimateNotes(_ step: CacheStepRow) -> [String] {
        var lines: [String] = []
        if step.estimated.contains(where: CacheStepRow.streamedEstimateCounters.contains) {
            lines.append("Estimated from what streamed before the reply stopped.")
        }
        if step.estimated.contains(where: CacheStepRow.requestEstimateCounters.contains) {
            lines.append("Estimated from the request that was sent.")
        }
        return lines
    }

    /// A time on its own today, with the day and month before it otherwise.
    static func time(
        ms: Int64, now: Date = Date(), calendar: Calendar = .current, precision: Date.FormatStyle.TimeStyle = .standard
    ) -> String {
        let date = Date(timeIntervalSince1970: Double(ms) / 1_000)
        let locale = calendar.locale ?? .autoupdatingCurrent
        let clock = date.formatted(Date.FormatStyle(date: .omitted, time: precision, locale: locale,
                                                    calendar: calendar, timeZone: calendar.timeZone))
        if calendar.isDate(date, inSameDayAs: now) { return clock }
        let day = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
            .day().month(.abbreviated)
        return date.formatted(day) + " " + clock
    }

    /// What one part of the context is called on the page. A part this build
    /// doesn't know is shown by its own name, made readable.
    static func partName(_ part: String) -> String {
        switch part {
        case "system_prompt": "System prompt"
        case "tool_definitions": "Tool definitions"
        case "memory": "Memory"
        case "project_docs": "Project docs"
        case "user_profile": "User profile"
        case "history_summaries": "History summaries"
        case "reasoning": "Reasoning"
        case "history_raw": "Recent messages"
        case "tool_calls_results": "Tool calls and results"
        case "last_user_message": "Your last message"
        case "notes": "Runner notes"
        case "user_messages": "Your messages"
        default: readable(part)
        }
    }

    /// A wire name as words: "thinking_hold" reads "Thinking hold".
    static func readable(_ name: String) -> String {
        let words = name.replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "-", with: " ")
        return words.prefix(1).uppercased() + words.dropFirst()
    }

    /// A token count that may be an estimate: "≈18.2k" when it is.
    static func tokens(_ value: Int64, estimate: Bool) -> String {
        (estimate ? "≈" : "") + tokens(value)
    }

    /// Where a reported context window comes from, in plain words, when that
    /// is worth a note. The ordinary source, the provider's reported usage,
    /// needs nothing beyond the "of 872k usable tokens" line itself, so it gets
    /// no note.
    /// A source this build doesn't recognise is shown by its own name, made
    /// readable.
    static func windowSource(_ source: String?) -> String? {
        switch source {
        case nil, "usage": nil
        case "overflow": "a lower limit learned from a refused request"
        case let other?: "reported as \(readable(other).lowercased())"
        }
    }

    /// The model as one line for the page's header: "claude-opus-5-5" from
    /// "anthropic" reads "Claude Opus 5.5 · Anthropic", in the same words as
    /// the details page's work cards.
    static func modelLine(model: String, provider: String?) -> String {
        let name = AgentHistoryPresentation.modelName(id: ModelNames.id(model: model, provider: provider))
        return [name.model, name.provider].compactMap(\.self).joined(separator: " · ")
    }

    /// The usable context window, as Magic Context reports it: the model's full
    /// window less the tokens the program running the agent keeps free for the
    /// next reply. Show only a reported count, never a guess.
    static func window(_ breakdown: TokenBreakdown) -> Int64? {
        guard let tokens = breakdown.contextWindow?.tokens, tokens > 0 else { return nil }
        return tokens
    }

    /// Whether the breakdown's total is Magic Context's estimate rather than
    /// the provider's count.
    static func totalIsEstimate(_ breakdown: TokenBreakdown) -> Bool {
        breakdown.total?.source != "provider"
    }

    /// The usage producer's rewrite cause, only on steps that lost cache.
    /// Unknown values stay on the row but never appear as raw codes in the UI.
    static func cacheCause(_ step: CacheStepRow) -> String? {
        let verdict = Verdict(step.verdict)
        guard verdict.isRewritten, let cause = step.cause else { return nil }
        switch cause {
        case "account_or_model_changed": return "The account or model changed."
        case "cache_expired": return "The cache expired after a pause."
        case "tools_or_system_changed": return "The tools or system prompt changed."
        case "view_changed": return "Magic Context rebuilt the history."
        case "signed_floor_moved": return "The model’s saved reasoning from earlier turns had to be rebuilt."
        case "unexplained": return "The reason isn’t known."
        default: return "Other reason."
        }
    }

    /// Why Magic Context built a history view. Unknown codes are never shown.
    static func viewReason(_ cause: String) -> String {
        switch cause {
        case "over_limit": "Magic Context built the history because the context was full"
        case "cache_lost": "Magic Context built the history because the prompt cache was lost"
        case "history_changed": "Magic Context built the history because the conversation history changed"
        case "history_refresh": "Magic Context built the history to refresh it"
        case "execute": "Magic Context built the history to apply its changes"
        case "explicit_flush": "Magic Context built the history because a flush was requested"
        default: "Magic Context built the history for another reason"
        }
    }

    /// Why the history view was built, its delivery status, then what changed.
    static func reason(_ decision: CacheWhyDecision) -> String {
        var sentence = viewReason(decision.cause)
        if decision.emergency == true { sentence += ", in an emergency pass" }
        var lines = [sentence + "."]
        switch decision.status {
        case "refused": lines.append("The rebuilt history was refused.")
        case "undelivered": lines.append("The rebuilt history wasn’t delivered.")
        default: break
        }
        var changed: [String] = []
        if let model = decision.changes?.model {
            switch (model.prev, model.new) {
            case let (prev?, new?): changed.append("model \(prev) → \(new)")
            case let (nil, new?): changed.append("model → \(new)")
            default: changed.append("model")
            }
        }
        if decision.changes?.systemPrompt == true { changed.append("system prompt") }
        if decision.changes?.toolSet == true { changed.append("tools") }
        if !changed.isEmpty { lines.append("Changed: " + changed.joined(separator: ", ") + ".") }
        if let count = decision.droppedCount, count > 0 {
            var dropped = "Dropped \(count) \(count == 1 ? "message" : "messages")"
            if let tokens = decision.droppedTokens, tokens > 0 { dropped += " (\(Self.tokens(tokens)) tokens)" }
            lines.append(dropped + ".")
        }
        return lines.joined(separator: " ")
    }
}
