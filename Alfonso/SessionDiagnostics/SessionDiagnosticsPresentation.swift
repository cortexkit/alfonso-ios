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
            case .coldStart: String(localized: .SessionDiagnostics.contextColdStart)
            case .stable: String(localized: .SessionDiagnostics.contextStable)
            case .warning: String(localized: .SessionDiagnostics.contextWarning)
            case .bust: String(localized: .SessionDiagnostics.contextBust)
            case .fullBust: String(localized: .SessionDiagnostics.contextFullBust)
            case .unknown: String(localized: .SessionDiagnostics.contextUnknown)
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
        if magnitude < 1_000 { return SentenceValues().count(value) }
        if magnitude < 1_000_000 {
            return String(localized: .SessionDiagnostics.tokensThousands(
                count: SentenceValues().number(Double(value) / 1_000, decimals: 0...1)))
        }
        return String(localized: .SessionDiagnostics.tokensMillions(
            count: SentenceValues().number(Double(value) / 1_000_000, decimals: 0...2)))
    }

    /// A share as a percentage with at most one decimal: "99.9%", "74%".
    static func percent(_ fraction: Double) -> String {
        String(localized: .SessionDiagnostics.percent(percent: SentenceValues().number(fraction * 100, decimals: 0...1)))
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
        return String(localized: .SessionDiagnostics.contextCacheWindow(count: count))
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
    /// VoiceOver reads "about" where the page shows the sign "≈".
    static func figures(_ step: CacheStepRow, spoken: Bool = false) -> String {
        typealias Words = (String) -> LocalizedStringResource
        var parts: [String] = []
        func append(_ words: Words, about: Words, _ count: Int64?, counter: String) {
            guard let count else { return }
            let estimate = step.estimated.contains(counter)
            parts.append(String(localized: estimate && spoken ? about(tokens(count)) : words(tokens(count, estimate: estimate))))
        }
        append({ .SessionDiagnostics.contextRead(count: $0) }, about: { .SessionDiagnostics.contextReadAbout(count: $0) },
               step.cacheRead, counter: "cache_read")
        append({ .SessionDiagnostics.contextWrote(count: $0) }, about: { .SessionDiagnostics.contextWroteAbout(count: $0) },
               step.cacheWrite, counter: "cache_write")
        append({ .SessionDiagnostics.contextNew(count: $0) }, about: { .SessionDiagnostics.contextNewAbout(count: $0) },
               step.input, counter: "input")
        append({ .SessionDiagnostics.contextOut(count: $0) }, about: { .SessionDiagnostics.contextOutAbout(count: $0) },
               step.output, counter: "output")
        return parts.joined(separator: " · ")
    }

    static func estimateNotes(_ step: CacheStepRow) -> [String] {
        var lines: [String] = []
        if step.estimated.contains(where: CacheStepRow.streamedEstimateCounters.contains) {
            lines.append(String(localized: .SessionDiagnostics.contextFromAnswer))
        }
        if step.estimated.contains(where: CacheStepRow.requestEstimateCounters.contains) {
            lines.append(String(localized: .SessionDiagnostics.contextFromRequest))
        }
        return lines
    }

    /// A time on its own today, with the day and month before it otherwise.
    static func time(
        ms: Int64, now: Date = Date(), calendar: Calendar = .current, withSeconds: Bool = true
    ) -> String {
        let date = Date(timeIntervalSince1970: Double(ms) / 1_000)
        let values = SentenceValues(now: now, locale: calendar.locale ?? .current, calendar: calendar)
        let clock = withSeconds ? values.timeWithSeconds(date) : values.time(date)
        if calendar.isDate(date, inSameDayAs: now) { return clock }
        return values.day(date, month: .abbreviated, year: .never) + " " + clock
    }

    /// What one part of the context is called on the page. A part this build
    /// doesn't know is shown by its own name, made readable.
    static func partName(_ part: String) -> String {
        switch part {
        case "system_prompt": String(localized: .SessionDiagnostics.contextSystemPrompt)
        case "tool_definitions": String(localized: .SessionDiagnostics.contextToolDefinitions)
        case "memory": String(localized: .SessionDiagnostics.contextMemory)
        case "project_docs": String(localized: .SessionDiagnostics.contextProjectDocs)
        case "user_profile": String(localized: .SessionDiagnostics.contextUserProfile)
        case "history_summaries": String(localized: .SessionDiagnostics.contextSummaries)
        case "reasoning": String(localized: .SessionDiagnostics.contextReasoning)
        case "history_raw": String(localized: .SessionDiagnostics.contextRecent)
        case "tool_calls_results": String(localized: .SessionDiagnostics.contextToolCalls)
        case "last_user_message": String(localized: .SessionDiagnostics.contextLastMessage)
        case "notes": String(localized: .SessionDiagnostics.contextRunnerNotes)
        case "user_messages": String(localized: .SessionDiagnostics.contextYourMessages)
        case "notices": String(localized: .SessionDiagnostics.contextNotices)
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
        case "overflow": String(localized: .SessionDiagnostics.contextWindowLowerLimit)
        case let other?: String(localized: .SessionDiagnostics.contextWindowReported(source: readable(other).lowercased()))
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
        case "account_or_model_changed": return String(localized: .SessionDiagnostics.contextWhyModel)
        case "cache_expired": return String(localized: .SessionDiagnostics.contextWhyExpired)
        case "tools_or_system_changed": return String(localized: .SessionDiagnostics.contextWhyTools)
        case "view_changed": return String(localized: .SessionDiagnostics.contextWhyRebuilt)
        case "signed_floor_moved": return String(localized: .SessionDiagnostics.contextWhyReasoning)
        case "unexplained": return String(localized: .SessionDiagnostics.contextWhyUnknown)
        default: return String(localized: .SessionDiagnostics.contextWhyOther)
        }
    }

    /// Why Magic Context built a history view. Unknown codes are never shown.
    static func viewReason(_ cause: String) -> String {
        switch cause {
        case "over_limit": String(localized: .SessionDiagnostics.contextBuiltFull)
        case "cache_lost": String(localized: .SessionDiagnostics.contextBuiltCache)
        case "history_changed": String(localized: .SessionDiagnostics.contextBuiltChanged)
        case "history_refresh": String(localized: .SessionDiagnostics.contextBuiltRefresh)
        case "execute": String(localized: .SessionDiagnostics.contextBuiltOwn)
        case "explicit_flush": String(localized: .SessionDiagnostics.contextBuiltFlush)
        default: String(localized: .SessionDiagnostics.contextBuiltOther)
        }
    }

    /// Why the history view was built, its delivery status, then what changed.
    static func reason(_ decision: CacheWhyDecision) -> String {
        let sentence = viewReason(decision.cause)
        var lines = [decision.emergency == true
            ? String(localized: .SessionDiagnostics.contextBuiltEmergency(sentence: sentence))
            : String(localized: .SessionDiagnostics.contextBuilt(sentence: sentence))]
        switch decision.status {
        case "refused": lines.append(String(localized: .SessionDiagnostics.contextRebuiltRefused))
        case "undelivered": lines.append(String(localized: .SessionDiagnostics.contextRebuiltUndelivered))
        default: break
        }
        var changed: [String] = []
        if let model = decision.changes?.model {
            switch (model.prev, model.new) {
            case let (prev?, new?): changed.append(String(localized: .SessionDiagnostics.contextChangedModelBetween(before: prev, after: new)))
            case let (nil, new?): changed.append(String(localized: .SessionDiagnostics.contextChangedModelNew(after: new)))
            default: changed.append(String(localized: .SessionDiagnostics.contextChangedModel))
            }
        }
        if decision.changes?.systemPrompt == true { changed.append(String(localized: .SessionDiagnostics.contextChangedPrompt)) }
        if decision.changes?.toolSet == true { changed.append(String(localized: .SessionDiagnostics.contextChangedTools)) }
        if !changed.isEmpty { lines.append(String(localized: .SessionDiagnostics.contextChanged(list: changed.joined(separator: ", ")))) }
        if let count = decision.droppedCount, count > 0 {
            let shown = String(count), messages = Int(count)
            if let tokens = decision.droppedTokens, tokens > 0 {
                lines.append(String(localized: .SessionDiagnostics.contextDroppedTokens(
                    count: shown, tokens: Self.tokens(tokens), messages: messages)))
            } else {
                lines.append(String(localized: .SessionDiagnostics.contextDropped(count: shown, messages: messages)))
            }
        }
        return lines.joined(separator: " ")
    }
}
