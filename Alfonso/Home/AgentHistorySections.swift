import Foundation
import Observation
import SignedKit

/// The views of an agent's history on its details page. The flows that reach an agent are on the Flows tab
/// of the page that shows what it is made of.
enum AgentHistoryTab: String, CaseIterable, Identifiable {
    case work
    case asks
    case timeline
    /// Shell commands, shown only where the computer offers their list.
    case shells

    var id: String { rawValue }

    /// The tabs an agent's details page shows.
    static func shown(shellsOffered: Bool = false) -> [AgentHistoryTab] {
        allCases.filter { tab in
            switch tab {
            case .shells: shellsOffered
            default: true
            }
        }
    }

    /// The tab drawn: the reader's choice, or Work while that choice isn't
    /// shown. The choice itself is kept for the agents that have it.
    static func drawn(chosen: AgentHistoryTab, shown: [AgentHistoryTab]) -> AgentHistoryTab {
        shown.contains(chosen) ? chosen : .work
    }

    var title: String {
        switch self {
        case .work: String(localized: .Home.detailsWork)
        case .asks: String(localized: .Home.detailsAsks)
        case .timeline: String(localized: .Home.detailsTimeline)
        case .shells: String(localized: .Home.detailsShells)
        }
    }
}

/// The reader's choice of tab and of work filter on the details pages. One
/// choice holds for every agent, so moving the dock while a details page shows
/// keeps the same view of the next agent, and it survives a relaunch.
@MainActor
@Observable
final class AgentHistoryPreferences {
    static var shared: AgentHistoryPreferences { AppStores.current.agentHistory }
    nonisolated static let allKinds = "all"

    private static let tabKey = "agentDetails.tab"
    private static let filterKey = "agentDetails.workFilter"

    @ObservationIgnored private let defaults: UserDefaults

    var tab: AgentHistoryTab {
        didSet { defaults.set(tab.rawValue, forKey: Self.tabKey) }
    }

    /// A work kind to show alone, or `allKinds`.
    var workFilter: String {
        didSet { defaults.set(workFilter, forKey: Self.filterKey) }
    }

    init(defaults: UserDefaults) {
        self.defaults = defaults
        // A saved tab this build no longer has, such as the retired Flows tab, opens Work.
        tab = defaults.string(forKey: Self.tabKey).flatMap(AgentHistoryTab.init(rawValue:)) ?? .work
        workFilter = defaults.string(forKey: Self.filterKey) ?? Self.allKinds
    }
}

/// The wording and grouping of an agent's history, kept apart from the views
/// so it can be checked without drawing them.
enum AgentHistoryPresentation {
    /// The product name of a kind of delegated work. A kind prefrontal adds later
    /// shows its own name, with spaces for underscores.
    static func kindName(_ kind: String) -> String {
        switch kind {
        case "mason": String(localized: .Home.workMason)
        case "sidekick": String(localized: .Home.workSidekick)
        case "consult": String(localized: .Home.workConsult)
        case "spec_campaign": String(localized: .Home.workCampaign)
        default: sentenceCase(kind)
        }
    }

    /// The label of a work filter chip: "All", or the plural of the one kind
    /// the chip shows.
    static func filterName(_ kind: String) -> String {
        switch kind {
        case AgentHistoryPreferences.allKinds: String(localized: .Home.workAll)
        case "mason": String(localized: .Home.workMasons)
        case "sidekick": String(localized: .Home.workSidekicks)
        case "consult": String(localized: .Home.workConsult)
        case "spec_campaign": String(localized: .Home.workCampaigns)
        default: sentenceCase(kind)
        }
    }

    /// What the list says while the work of one filter chip is read.
    static func readingLine(_ kind: String) -> String {
        switch kind {
        case AgentHistoryPreferences.allKinds: String(localized: .Home.detailsReadingAll)
        case "mason": String(localized: .Home.detailsReadingMasons)
        case "sidekick": String(localized: .Home.detailsReadingSidekicks)
        case "consult": String(localized: .Home.detailsReadingAthena)
        case "spec_campaign": String(localized: .Home.detailsReadingCampaigns)
        default: String(localized: .Home.detailsReadingKind(kind: filterName(kind).lowercased()))
        }
    }

    /// The mark drawn for a kind of work.
    static func kindSymbol(_ kind: String) -> String {
        switch kind {
        case "mason": "hammer.fill"
        case "sidekick": "magnifyingglass"
        case "consult": "building.columns.fill"
        case "spec_campaign": "map.fill"
        default: "square.stack.3d.up.fill"
        }
    }

    /// The kinds present in `entries`: the known ones in a fixed order, then
    /// any others alphabetically. A kind an older page adds takes its place in
    /// that order, so chips already shown keep their order among themselves.
    static func kinds(in entries: [AgentWorkEntry]) -> [String] {
        let known = ["mason", "sidekick", "consult", "spec_campaign"]
        let present = Set(entries.map(\.kind))
        return known.filter(present.contains) + present.subtracting(known).sorted()
    }

    /// The entry's title, as the agent gave it when it handed the work out.
    /// A blank title shows the kind instead, so the row is never empty.
    static func title(of entry: AgentWorkEntry) -> String {
        let title = entry.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return title.isEmpty ? kindName(entry.kind) : title
    }

    /// The work's full brief for its card, or nil when prefrontal sent none, it's
    /// blank, or after trimming it is exactly the title shown.
    static func prompt(of entry: AgentWorkEntry) -> String? {
        guard let prompt = entry.prompt?.trimmingCharacters(in: .whitespacesAndNewlines), !prompt.isEmpty,
              prompt != title(of: entry)
        else { return nil }
        return prompt
    }

    /// How a work's card offers a way in: a consult or campaign opens the
    /// chart of how it ran, since no one transcript holds it; other work
    /// opens its transcript.
    struct Opening: Equatable {
        let title: String
        let symbol: String
    }

    static func opening(of entry: AgentWorkEntry, running: Bool) -> Opening {
        if WorkGraphRoute.opens(entry) {
            return Opening(title: running && entry.status != "paused" ? String(localized: .Home.workShowRunning) : String(localized: .Home.workShowRan),
                           symbol: "point.3.connected.trianglepath.dotted")
        }
        return Opening(title: running ? String(localized: .Home.workOpenLiveTranscript) : String(localized: .Home.workOpenTranscript), symbol: "text.bubble.fill")
    }

    /// Whether the execution is open, keeping its row in the Running section
    /// even while no model run is live.
    static func isRunning(_ entry: AgentWorkEntry) -> Bool {
        entry.status == "running" && entry.endedAtMs == nil
    }

    /// How a piece of work stands, for the colour and mark of its result.
    enum Tone: Equatable {
        case running
        case paused
        case succeeded
        case failed
        case stopped
        /// A status the phone doesn't group, shown in its own words.
        case other
    }

    static func tone(of entry: AgentWorkEntry) -> Tone {
        if isRunning(entry) { return activity(of: entry) == .paused ? .paused : .running }
        switch entry.status {
        case "paused": return .paused
        case "done", "completed", "settled", "answered", "delivered", "accepted", "merged", "finished": return .succeeded
        case "failed", "error", "errored", "rejected": return .failed
        case "cancelled", "canceled", "discarded", "stopped", "expired", "abandoned": return .stopped
        default: return .other
        }
    }

    /// The mark beside a result. Running work shows a live dot instead.
    static func toneSymbol(_ tone: Tone) -> String {
        switch tone {
        case .running: "circle.fill"
        case .paused: "pause.fill"
        case .succeeded: "checkmark"
        case .failed: "exclamationmark.triangle.fill"
        case .stopped: "xmark"
        case .other: "circle.dotted"
        }
    }

    /// Active time, excluding every pause prefrontal reports. Paused rows use their
    /// receipt clock; older replies keep their previous untimed display.
    static func duration(of entry: AgentWorkEntry, now: Date, receivedAt: Date? = nil) -> String? {
        guard let start = entry.startedAtMs else { return nil }
        let paused = max(0, entry.pausedTotalMs ?? 0)
        if let end = entry.endedAtMs { return duration(milliseconds: end - start - paused) }
        guard isRunning(entry) || (entry.status == "paused" && entry.pausedTotalMs != nil) else { return nil }
        let clock = WorkerRunState.activeClock(paused: activity(of: entry) == .paused, now: now, receivedAt: receivedAt)
        return duration(milliseconds: Int64(clock.timeIntervalSince1970 * 1_000) - start - paused)
    }

    static func activity(of entry: AgentWorkEntry) -> WorkerActivity {
        entry.status == "paused" ? .paused : entry.runState?.activity ?? .running
    }

    static func liveLine(_ entry: AgentWorkEntry, ownerName: String?, now: Date) -> String {
        let activity = activity(of: entry)
        if activity == .paused { return pausedLine(entry, now: now) }
        let time = activity.isWaiting ? entry.runState?.waitingDuration(now: now) : duration(of: entry, now: now)
        let word = activity.word(ownerName: ownerName)
        return time.map { "\(word) · \($0)" } ?? word
    }

    /// "<1m", "43m", "2h 5m", "3d 4h".
    static func duration(milliseconds: Int64) -> String {
        let minutes = Int(max(0, milliseconds) / 60_000)
        if minutes < 1 { return String(localized: .Home.tookNone) }
        if minutes < 60 { return String(localized: .Home.ageMinutes(count: minutes)) }
        let hours = minutes / 60
        if hours < 24 { return minutes % 60 == 0 ? String(localized: .Home.ageHours(count: hours)) : String(localized: .Home.tookHoursMinutes(hours: hours, minutes: minutes % 60)) }
        return hours % 24 == 0 ? String(localized: .Home.ageDays(count: String(hours / 24)))
            : String(localized: .Home.tookDaysHours(days: String(hours / 24), hours: hours % 24))
    }

    /// A whole score without decimals, any other with one.
    static func score(_ value: Double) -> String {
        value.rounded() == value ? String(Int(value)) : String(format: "%.1f", value)
    }

    /// "running" reads "Running"; a status prefrontal adds later reads the same way.
    static func status(_ status: String) -> String {
        switch status {
        case "running": String(localized: .Home.detailsRunning)
        case "paused": String(localized: .Home.detailsPaused)
        case "error", "errored": String(localized: .Home.workIsError)
        case "cancelled", "canceled": String(localized: .Home.workIsCancelled)
        case "interrupt", "interrupted": String(localized: .Home.workIsInterrupted)
        case "done": String(localized: .Home.workIsDone)
        case "completed": String(localized: .Home.workIsCompleted)
        case "finished": String(localized: .Home.workIsFinished)
        case "settled": String(localized: .Home.workIsSettled)
        case "answered": String(localized: .Home.workIsAnswered)
        case "delivered": String(localized: .Home.workIsDelivered)
        case "accepted": String(localized: .Home.workIsAccepted)
        case "merged": String(localized: .Home.workIsMerged)
        case "failed": String(localized: .Home.workIsFailed)
        case "rejected": String(localized: .Home.workIsRejected)
        case "discarded": String(localized: .Home.workIsDiscarded)
        case "stopped": String(localized: .Home.workIsStopped)
        case "expired": String(localized: .Home.workIsExpired)
        case "abandoned": String(localized: .Home.workIsAbandoned)
        case "superseded": String(localized: .Home.workIsSuperseded)
        case "pending": String(localized: .Home.workIsPending)
        case "queued": String(localized: .Home.workIsQueued)
        case "starting": String(localized: .Home.workIsStarting)
        case "open": String(localized: .Home.workIsOpen)
        default: sentenceCase(status)
        }
    }

    static func pausedLine(_ entry: AgentWorkEntry, now: Date) -> String {
        entry.pausedAtMs.map { String(localized: .Home.detailsPausedSince(age: BoardTime.relative($0, now: now))) } ?? String(localized: .Home.detailsPaused)
    }

    /// Why the work is paused. A pause at a spending limit gets the same words
    /// as the chat's line; prefrontal's own reason text is for other readers.
    static func pausedReason(_ entry: AgentWorkEntry, locale: Locale = .current) -> String? {
        if entry.runState?.state == "paused", entry.runState?.waitingOn == "spend_limit" {
            return (entry.spendLimit?.words ?? SpendLimitWords()).sentence(locale: locale, saysPaused: false)
        }
        guard entry.status == "paused", let reason = entry.pausedReason, !reason.isEmpty else { return nil }
        return reason
    }

    /// Why it hasn't started yet, and when a start is tried again.
    static func waitReason(_ entry: AgentWorkEntry, on computer: String?, now: Date, languages: [String] = Bundle.main.preferredLocalizations) -> String? {
        guard let wait = entry.wait else { return nil }
        let text = CauseText(now: now)
        let reason = Trouble(wait.causes, module: "prefrontal", on: computer, languages: languages)?.first.says
        let next = wait.nextTryAtMs.flatMap { at in
            WorkerRunState.milliseconds(sinceEpoch: now).flatMap { CauseWords.nextTry(at: at, now: $0, languages: languages) }
        }
        let said = [reason, next].compactMap { $0.map(text.string) }
        return said.isEmpty ? nil : said.joined(separator: " ")
    }

    /// Why it failed, for its card. Words that the app doesn't know leave the computer's own sentence.
    static func failure(of entry: AgentWorkEntry, on computer: String?) -> TroubleNote? {
        guard tone(of: entry) == .failed || entry.status.hasPrefix("interrupt"), entry.failure != nil || entry.causes != nil else { return nil }
        let note = TroubleNote(entry.failure ?? "", entry.causes.map { .init(causes: $0, module: "prefrontal", computer: computer) })
        guard let said = entry.failure, !said.isEmpty else { return note.trouble() == nil ? nil : note }
        return note.trouble()?.first.isKnown == true ? note : TroubleNote(said)
    }

    /// The state a work card names: open work whose run is paused reads
    /// Paused, not Running.
    static func status(of entry: AgentWorkEntry) -> String {
        isRunning(entry) && activity(of: entry) == .paused ? String(localized: .Home.detailsPaused) : status(entry.status)
    }

    /// How many pieces of each kind run or wait to start. Nil when the computer sends no running counts.
    static func current(_ running: [String: Int]?, waiting: [AgentWorkEntry]) -> [String: Int]? {
        running?.merging(waiting.map { ($0.kind, 1) }, uniquingKeysWith: +)
    }

    static func pausedCount(counts: [String: Int]?, loaded: [AgentWorkEntry], kind: String) -> Int {
        guard let counts else {
            return loaded.filter { $0.status == "paused" && (kind == AgentHistoryPreferences.allKinds || $0.kind == kind) }.count
        }
        return kind == AgentHistoryPreferences.allKinds ? counts.values.reduce(0, +) : counts[kind, default: 0]
    }

    /// "answered" reads "Answered", and so on.
    static func outcome(_ outcome: String) -> String {
        switch outcome {
        case "answered": String(localized: .Home.askWasAnswered)
        case "dismissed": String(localized: .Home.askWasDismissed)
        case "expired": String(localized: .Home.askWasExpired)
        default: sentenceCase(outcome)
        }
    }

    static func outcomeSymbol(_ outcome: String) -> String {
        switch outcome {
        case "answered": "checkmark.circle.fill"
        case "dismissed": "xmark.circle"
        case "expired": "clock"
        default: "circle.dotted"
        }
    }

    /// Status text only describes status entries; board changes have different fields.
    static func text(of post: AgentTimelineEntry) -> String? {
        guard case let .status(status) = post.content else { return nil }
        let text = status.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty {
            return text
        }
        guard let state = status.state, !state.isEmpty else { return nil }
        return sentenceCase(state)
    }

    /// One row of the Timeline tab: a status post, a change to a board item,
    /// or a lane put on or taken off the board. Entries this build can't name
    /// are left out, never drawn as something they aren't.
    enum TimelineRow: Equatable {
        case status(text: String)
        /// `text` is the item's words; `change` the line under them.
        case item(text: String, change: String, bead: AgentPagePresentation.Bead, removed: Bool)
        case lane(title: String, change: String)
    }

    static func row(for entry: AgentTimelineEntry) -> TimelineRow? {
        switch entry.content {
        case .status:
            return text(of: entry).map { .status(text: $0) }
        case let .item(item):
            let text = item.itemText.trimmingCharacters(in: .whitespacesAndNewlines)
            return .item(text: text.isEmpty ? String(localized: .Home.eventItem) : text,
                         change: "\(itemChange(item)) · \(item.laneTitle)",
                         bead: itemBead(item), removed: item.change == "removed")
        case let .lane(lane):
            return .lane(title: lane.laneTitle, change: lane.change == "added" ? String(localized: .Home.eventLanePutOn)
                : lane.itemCount.map { String(localized: .Home.eventLaneRetiredItems(count: $0)) } ?? String(localized: .Home.eventLaneRetired))
        case .unknown:
            return nil
        }
    }

    /// What happened to an item, as the first part of its line: "Done",
    /// "Started", "Waiting on ALE", "Reopened", "Added" or "Removed". A done
    /// item that moves to any other state reads "Reopened", whatever it moved
    /// to; a blocked item whose wait changed reads as its new wait.
    static func itemChange(_ item: AgentTimelineEntry.Item) -> String {
        switch item.change {
        case "added": return String(localized: .Home.eventAdded)
        case "removed": return String(localized: .Home.eventRemoved)
        default:
            if item.from == "done", let to = item.to, to != "done" { return String(localized: .Home.eventReopened) }
            switch item.to {
            case "done": return String(localized: .Home.eventDone)
            case "active": return String(localized: .Home.eventStarted)
            case "blocked": return item.wait.map { AgentPagePresentation.waitingLine(waitLabel($0)) } ?? String(localized: .Home.eventWaiting)
            case "pending": return String(localized: .Home.eventPutBack)
            case let other?: return sentenceCase(other)
            case nil: return String(localized: .Home.eventChanged)
            }
        }
    }

    /// Who or what a blocked item waits on, in the board's own words: "you"
    /// for the person reading, "CI", the outside thing an `external:` reference
    /// names, or the waited agent's name. An agent id with no name reads
    /// "another Fonso", never the raw id.
    static func waitLabel(_ wait: AgentTimelineEntry.Wait) -> String {
        if wait.ref.hasPrefix("external:") {
            let named = wait.ref.dropFirst("external:".count).trimmingCharacters(in: .whitespacesAndNewlines)
            if !named.isEmpty { return named }
        }
        switch wait.on {
        case BoardLanePresentation.waitOnUser: return AgentPagePresentation.waitingOnReader
        case "ci": return "CI"
        case "external": return AgentPagePresentation.waitingOutside
        default: return BoardLanePresentation.isAgentID(wait.on) ? AgentPagePresentation.waitingOnNameless : wait.on
        }
    }

    /// The bead an item change draws: the state it moved to, as the board
    /// draws that state. A wait on the reader is amber, as on the board.
    static func itemBead(_ item: AgentTimelineEntry.Item) -> AgentPagePresentation.Bead {
        if item.change == "removed" { return .unknown }
        switch item.to {
        case "done": return .done
        case "active": return .active
        case "blocked":
            return item.wait?.on == BoardLanePresentation.waitOnUser ? .waitingOnYou : .waitingElsewhere
        case "pending", nil where item.change == "added": return .pending
        default: return .unknown
        }
    }

    /// The work chips: every kind the agent has ever had, from prefrontal's
    /// all-time counts, the known ones in a fixed order and any others
    /// alphabetically after them. Counts of zero never arrive.
    static func chipKinds(counts: [String: Int]) -> [String] {
        let known = ["mason", "sidekick", "consult", "spec_campaign"]
        let present = Set(counts.keys)
        return known.filter(present.contains) + present.subtracting(known).sorted()
    }

    /// A model and its provider in words, with any variant kept separate.
    struct ModelName: Equatable {
        let provider: String?
        let model: String
        let variant: String?

        /// The short form for a chip: the family name dropped where every
        /// model of the provider carries it, and the variant after a dot.
        var chip: String {
            let short = model.hasPrefix("Claude ") ? String(model.dropFirst("Claude ".count)) : model
            return variant.map { "\(short) · \($0)" } ?? short
        }
    }

    /// The model a session's details name, with any variant kept separate.
    static func modelName(_ model: WorkSessionDetails.Model) -> ModelName {
        modelName(id: ModelNames.id(model: model.model, provider: model.provider), variant: model.variant)
    }

    /// The heading over a work card's token counts. The runner adds up every
    /// model step the session has taken, for every message it was given, so
    /// the counts cover the whole session, not its latest turn.
    static let tokensHeading = String(localized: .Home.tokensHeading)

    /// A work card's token counts, one row each. A count no step reported
    /// reads "Not reported", never zero.
    ///
    /// The runners count new input apart from what was read from or written
    /// to the cache, so the three don't overlap. Reasoning is part of output,
    /// not added to it, so it reads as a share of output.
    static func tokenRows(_ usage: WorkSessionDetails.Usage) -> [(String, String)] {
        func amount(_ value: Int?) -> String { value.map { SentenceValues().count($0) } ?? String(localized: .Home.tokensNotReported) }
        var rows: [(String, String)] = [
            (String(localized: .Home.tokensNewInput), amount(usage.inputTokens)),
            (String(localized: .Home.contextReadFromCache), amount(usage.cachedInputTokens)),
            (String(localized: .Home.tokensWrittenToCache), amount(usage.cacheWriteTokens)),
            (String(localized: .Home.stepOutput), amount(usage.outputTokens)),
            (String(localized: .Home.tokensReasoning), amount(usage.reasoningTokens)),
            (String(localized: .Home.contextSteps), amount(usage.steps)),
        ]
        if let unreported = usage.unreportedSteps, unreported > 0 {
            rows.append((String(localized: .Home.tokensUncountedSteps), SentenceValues().count(unreported)))
        }
        return rows
    }

    /// A model id may have a namespace between its provider and its model name.
    static func modelName(id: String, variant: String? = nil) -> ModelName {
        let parts = id.split(separator: "/", omittingEmptySubsequences: false)
        let provider = parts.count > 1 ? providerName(String(parts[0])) : nil
        let model = parts.last.map(String.init) ?? id
        return ModelName(provider: provider, model: modelWords(model), variant: variant)
    }

    static func modelName(_ entry: AgentWorkEntry) -> ModelName? {
        entry.model.map { modelName(id: $0, variant: entry.variant) }
    }

    private static func providerName(_ id: String) -> String {
        let known = ["anthropic": "Anthropic", "openai": "OpenAI", "google": "Google", "meta": "Meta",
                     "xai": "xAI", "deepseek": "DeepSeek", "mistral": "Mistral", "moonshot": "Moonshot"]
        return known[id.lowercased()] ?? sentenceCase(id)
    }

    /// "claude-opus-5-5" reads "Claude Opus 5.5", "gpt-6.1-sol" reads
    /// "GPT-6.1 Sol": runs of numbers join with dots, GPT keeps its hyphen.
    private static func modelWords(_ id: String) -> String {
        var words: [String] = []
        var lastWasNumber = false
        for token in id.split(separator: "-").map(String.init) {
            let isNumber = !token.isEmpty && token.allSatisfy { $0.isNumber || $0 == "." }
            if isNumber, lastWasNumber, let last = words.popLast() {
                words.append("\(last).\(token)")
            } else if isNumber, words.last == "GPT" {
                words[words.count - 1] = "GPT-\(token)"
            } else if token.lowercased() == "gpt" {
                words.append("GPT")
            } else {
                words.append(token.prefix(1).uppercased() + token.dropFirst())
            }
            lastWasNumber = isNumber
        }
        return words.joined(separator: " ")
    }

    /// The counts the tabs show: running work on Work, and on Asks the asks
    /// and approval cards waiting on the reader, each only when there is at
    /// least one.
    /// How much work is running now: prefrontal's own count when it sends one,
    /// which covers work beyond the loaded page and outside the chosen
    /// chip, else the running rows the phone holds.
    static func runningTotal(counts: [String: Int]?, loaded: [AgentWorkEntry]) -> Int {
        counts.map { $0.values.reduce(0, +) } ?? loaded.filter(isRunning).count
    }

    /// The Work tab's two parts: the work running now, for the top, and the
    /// rest of the loaded work, for the day-grouped list below. `loaded` is
    /// already narrowed to the chosen chip; `kind` is that chip, and narrows
    /// prefrontal's list the same way while a new chip's first page is on its way.
    /// With prefrontal's `running` list, every item in it goes on top even when no
    /// loaded page holds it, and leaves the list below so nothing shows
    /// twice. Without it (a prefrontal older than the list), the loaded rows that
    /// are running go on top, as they always did.
    static func workSections(loaded: [AgentWorkEntry], running: [AgentWorkEntry]?,
                             paused: [AgentWorkEntry]? = nil, waiting: [AgentWorkEntry] = [],
                             kind: String) -> (running: [AgentWorkEntry], waiting: [AgentWorkEntry], paused: [AgentWorkEntry], finished: [AgentWorkEntry]) {
        let held = loaded.filter { kind == AgentHistoryPreferences.allKinds || $0.kind == kind }
        let stopped = (paused ?? held.filter { $0.status == "paused" })
            .filter { kind == AgentHistoryPreferences.allKinds || $0.kind == kind }
        let pausedKeys = Set(stopped.map(\.key))
        let top = (running ?? held.filter(isRunning)).filter {
            (kind == AgentHistoryPreferences.allKinds || $0.kind == kind)
                && $0.status != "paused" && !pausedKeys.contains($0.key)
        }
        let taken = Set((top + stopped).map(\.key))
        let notStarted = waiting.filter { (kind == AgentHistoryPreferences.allKinds || $0.kind == kind) && !taken.contains($0.key) }
        let onTop = taken.union(notStarted.map(\.key))
        return (top, notStarted, stopped, held.filter { !onTop.contains($0.key) })
    }

    /// The number on a work chip: how much of its kind is running now, from
    /// prefrontal's count, or nil for the All chip, for a kind with nothing
    /// running, or when prefrontal sends no count.
    static func chipCount(kind: String, counts: [String: Int]?) -> String? {
        guard kind != AgentHistoryPreferences.allKinds, let running = counts?[kind], running > 0 else { return nil }
        return "\(running)"
    }

    static func counts(current: Int, open: Int) -> [AgentHistoryTab: String] {
        var counts: [AgentHistoryTab: String] = [:]
        if current > 0 { counts[.work] = "\(current)" }
        if open > 0 { counts[.asks] = "\(open)" }
        return counts
    }

    /// The heading of a day: "Today", "Yesterday", else the date, "21 Oct".
    static func dayHeading(_ epochMs: Int64, now: Date, calendar: Calendar = .current) -> String {
        let date = Date(timeIntervalSince1970: Double(epochMs) / 1_000)
        if calendar.isDate(date, inSameDayAs: now) { return String(localized: .Home.dayToday) }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(date, inSameDayAs: yesterday) { return String(localized: .Home.dayYesterday) }
        var style = Date.FormatStyle(date: .omitted, time: .omitted, locale: calendar.locale ?? .current,
                                     calendar: calendar, timeZone: calendar.timeZone)
        style = style.day().month(.abbreviated)
        return date.formatted(style)
    }

    /// A moment as the work card shows it: the day's heading and the time.
    static func moment(_ epochMs: Int64, now: Date, calendar: Calendar = .current) -> String {
        let date = Date(timeIntervalSince1970: Double(epochMs) / 1_000)
        let time = SentenceValues(locale: calendar.locale ?? .current, calendar: calendar).time(date)
        return "\(dayHeading(epochMs, now: now, calendar: calendar)) \(time)"
    }

    /// Finished work under day headings, newest day first, each day's items in
    /// the order prefrontal served them. An item with no time at all goes under
    /// "Earlier", last.
    static func days(_ entries: [AgentWorkEntry], now: Date,
                     calendar: Calendar = .current) -> [(heading: String, entries: [AgentWorkEntry])] {
        var order: [String] = []
        var groups: [String: [AgentWorkEntry]] = [:]
        var undated: [AgentWorkEntry] = []
        for entry in entries {
            guard let moment = entry.endedAtMs ?? entry.startedAtMs else {
                undated.append(entry)
                continue
            }
            let heading = dayHeading(moment, now: now, calendar: calendar)
            if groups[heading] == nil { order.append(heading) }
            groups[heading, default: []].append(entry)
        }
        var result = order.map { (heading: $0, entries: groups[$0] ?? []) }
        if !undated.isEmpty { result.append((heading: String(localized: .Home.dayUnknown), entries: undated)) }
        return result
    }

    private static func sentenceCase(_ word: String) -> String {
        let spaced = word.replacingOccurrences(of: "_", with: " ")
        return spaced.prefix(1).uppercased() + spaced.dropFirst()
    }
}
