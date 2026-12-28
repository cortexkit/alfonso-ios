import Foundation

struct SummarizerProgress: Equatable {
    /// `needsPerson` is held up until the person changes something; nothing is broken.
    enum Tone: Equatable { case running, waiting, needsPerson, paused, finished, stopped }
    let tone: Tone
    let title: String
    var count: String? = nil
    var detail: String? = nil
    var fraction: Double? = nil

    var isActive: Bool { tone == .running || tone == .waiting || tone == .needsPerson || tone == .paused }
    static let closingLine = String(localized: .SessionDiagnostics.commandClosing)
}

struct SummarizerPresentation {
    enum Place { case card, details }
    let value: SummarizerState
    private let formatTime: (Int64) -> String

    init(value: SummarizerState, now: Date = Date(), calendar: Calendar = .current) {
        self.init(value: value) {
            SessionDiagnosticsPresentation.time(ms: $0, now: now, calendar: calendar, withSeconds: false)
        }
    }

    init(value: SummarizerState, formatTime: @escaping (Int64) -> String) {
        self.value = value
        self.formatTime = formatTime
    }

    var joinNotice: SummarizerProgress? {
        // An ended wrapup doesn't prevent the summarizer from working on its own again.
        guard value.wrapup == nil || value.wrapup?.ended != nil else { return nil }
        // A run started now would find no model either.
        if value.hasNoModel { return noModel(in: .card, count: nil, fraction: nil) }
        switch value.state {
        case "running", "waiting", "paused":
            return .init(tone: .running, title: String(localized: .SessionDiagnostics.commandJoins),
                         detail: String(localized: .SessionDiagnostics.commandJoinsText))
        default:
            return nil
        }
    }

    func progress(in place: Place) -> SummarizerProgress? {
        let run = value.wrapup
        let activeRun = run?.ended == nil ? run : nil
        let count = Count(activeRun)
        let detailsCount = activeRun == nil ? value.unsummarizedMessages.map { String(localized: .SessionDiagnostics.contextSummaryWaiting(count: $0)) } : count.text
        if value.hasNoModel {
            return noModel(in: place, count: place == .card ? count.text : detailsCount, fraction: count.fraction)
        }
        switch value.state {
        case "running":
            let runNumber: String? = activeRun?.runsDone.flatMap { $0 < Int.max ? SentenceValues().count($0 + 1) : nil }
            let title: String
            var detail: String?
            switch place {
            case .card:
                let guidance = String(localized: .SessionDiagnostics.commandSummaryGuidance)
                if let total = activeRun?.totalMessages {
                    title = String(localized: .SessionDiagnostics.commandSummarizing(count: total))
                    detail = runNumber.map { String(localized: .SessionDiagnostics.commandSummaryRun(number: $0, guidance: guidance)) } ?? guidance
                } else {
                    title = String(localized: .SessionDiagnostics.contextSummarizing)
                    detail = guidance
                }
            case .details:
                title = String(localized: .SessionDiagnostics.contextSummarizing)
                detail = [activeRun?.startedMS.map { String(localized: .SessionDiagnostics.contextSummaryBegan(time: formatTime($0))) },
                          runNumber.map { String(localized: .SessionDiagnostics.contextSummaryRun(number: $0)) }].compactMap { $0 }.joined(separator: " · ")
                if detail == "" { detail = nil }
            }
            let shownCount = place == .card ? count.text : detailsCount
            return .init(tone: .running, title: title, count: shownCount,
                         detail: detail, fraction: count.fraction)
        case "waiting":
            return waiting(in: place, count: count, detailsCount: detailsCount)
        case "paused":
            return paused(in: place, count: count, detailsCount: detailsCount)
        case "idle":
            guard let run, let ended = run.ended else { return nil }
            if ended == "finished" { return finished(run, in: place) }
            return stopped(run, in: place, knownEnd: ended == "stopped")
        default:
            return nil
        }
    }

    /// A pause that doesn't pass by itself, so its reason stands below the title.
    private func noModel(in place: Place, count: String?, fraction: Double?) -> SummarizerProgress {
        let reason = value.cause?.said ?? value.cause?.message ?? String(localized: .SessionDiagnostics.contextSummaryNoModel)
        let next = value.untilMS.map { String(localized: .SessionDiagnostics.contextSummaryAgain(time: formatTime($0))) }
        return .init(tone: .needsPerson, title: place == .card ? String(localized: .SessionDiagnostics.commandPaused) : String(localized: .SessionDiagnostics.contextSummaryPaused),
                     count: count,
                     detail: [reason, next].compactMap { $0 }.joined(separator: "\n"), fraction: fraction)
    }

    /// Only a pause with a retry time follows a failed run. Without one,
    /// Magic Context holds the summarizer for another reason, such as having
    /// restarted, and goes on with the chat's next message: nothing failed,
    /// so that pause has the quiet waiting look and no failure words.
    private func paused(in place: Place, count: Count, detailsCount: String?) -> SummarizerProgress {
        if let reason = value.pauseReason {
            let next = value.untilMS.map { String(localized: .SessionDiagnostics.contextSummaryGoesOn(time: formatTime($0))) }
            return .init(tone: .waiting, title: place == .card ? String(localized: .SessionDiagnostics.commandPaused) : String(localized: .SessionDiagnostics.contextSummaryPaused),
                         count: place == .card ? count.text : detailsCount,
                         detail: [reason, next].compactMap { $0 }.joined(separator: "\n"), fraction: count.fraction)
        }
        guard let until = value.untilMS.map(formatTime) else {
            let next = String(localized: .SessionDiagnostics.contextSummaryNext)
            switch place {
            case .card:
                return .init(tone: .waiting, title: String(localized: .SessionDiagnostics.commandPaused), count: count.text,
                             detail: next, fraction: count.fraction)
            case .details:
                return .init(tone: .waiting, title: String(localized: .SessionDiagnostics.contextSummaryPaused), count: detailsCount,
                             detail: next, fraction: count.fraction)
            }
        }
        switch place {
        case .card:
            return .init(tone: .paused, title: String(localized: .SessionDiagnostics.commandRunFailed), count: count.text,
                         detail: String(localized: .SessionDiagnostics.commandRunAgain(time: until)), fraction: count.fraction)
        case .details:
            return .init(tone: .paused, title: String(localized: .SessionDiagnostics.contextSummaryFailed), count: detailsCount,
                         detail: String(localized: .SessionDiagnostics.contextSummaryAgain(time: until)), fraction: count.fraction)
        }
    }

    private func waiting(in place: Place, count: Count, detailsCount: String?) -> SummarizerProgress {
        let title: String
        var detail: String?
        let until = value.untilMS.map(formatTime)
        switch (place, value.on) {
        case (.card, "account"):
            title = until.map { String(localized: .SessionDiagnostics.commandAccountUntil(time: $0)) } ?? String(localized: .SessionDiagnostics.commandAccount)
            if until != nil { detail = String(localized: .SessionDiagnostics.commandAccountUntilText) }
        case (.details, "account"):
            title = until.map { String(localized: .SessionDiagnostics.contextSummaryUntil(time: $0)) }
                ?? String(localized: .SessionDiagnostics.contextSummaryAccount)
        case (.card, "person"): title = String(localized: .SessionDiagnostics.commandSignIn)
        case (.details, "person"): title = String(localized: .SessionDiagnostics.contextSummarySignIn)
        case (.card, "capacity"): title = String(localized: .SessionDiagnostics.commandModel)
        case (.details, "capacity"): title = String(localized: .SessionDiagnostics.contextSummaryModel)
        case (_, "spend_limit"):
            // Without the other computers' spending nobody knows whether the limit is reached.
            let isUnchecked = value.cause?.code == "totals_unsynced"
            title = switch place {
            case .card: String(localized: isUnchecked ? .SessionDiagnostics.commandSpendCheck : .SessionDiagnostics.commandSpendLimit)
            case .details: String(localized: isUnchecked ? .SessionDiagnostics.contextSummarySpendCheck : .SessionDiagnostics.contextSummarySpendLimit)
            }
            detail = until.map { String(localized: .SessionDiagnostics.contextSummaryAgain(time: $0)) }
        default: title = String(localized: .SessionDiagnostics.contextSummaryWaits)
        }
        let shownCount = place == .card ? count.text : detailsCount
        return .init(tone: .waiting, title: title, count: shownCount,
                     detail: detail, fraction: count.fraction)
    }

    private func finished(_ run: SummarizerState.Wrapup, in place: Place) -> SummarizerProgress {
        let messages = run.doneMessages.map { String(localized: .SessionDiagnostics.commandSummaryMessages(count: $0)) }
        if place == .card {
            let span = run.startedMS.flatMap { start in run.endedMS.map { (start: formatTime(start), end: formatTime($0)) } }
            let replaces = String(localized: .SessionDiagnostics.commandSummaryReplaces)
            return .init(tone: .finished,
                         title: messages.map { String(localized: .SessionDiagnostics.commandSummarized(messages: $0)) }
                            ?? String(localized: .SessionDiagnostics.contextSummarized),
                         count: run.runsDone.map { String(localized: .SessionDiagnostics.commandRuns(count: $0)) },
                         detail: span.map {
                             String(localized: .SessionDiagnostics.commandSummaryFromTo(start: $0.start, end: $0.end, text: replaces))
                         } ?? replaces)
        }
        return .init(tone: .finished,
                     title: run.endedMS.map { String(localized: .SessionDiagnostics.contextSummarizedAt(time: formatTime($0))) }
                        ?? String(localized: .SessionDiagnostics.contextSummarized),
                     count: messages,
                     detail: String(localized: .SessionDiagnostics.contextSummarizedMeans))
    }

    private func stopped(_ run: SummarizerState.Wrapup, in place: Place, knownEnd: Bool) -> SummarizerProgress {
        let title: LocalizedStringResource = switch (place, run.endedMS.map(formatTime)) {
        case let (.card, time?): .SessionDiagnostics.commandStoppedAt(time: time)
        case (.card, nil): .SessionDiagnostics.commandStopped
        case let (.details, time?): .SessionDiagnostics.contextSummaryStoppedAt(time: time)
        case (.details, nil): .SessionDiagnostics.contextSummaryStopped
        }
        let count = Count(run)
        return .init(tone: .stopped, title: String(localized: title),
                     count: count.text, detail: knownEnd && run.reason == "history_changed"
                        ? String(localized: .SessionDiagnostics.contextSummaryChanged) : nil, fraction: count.fraction)
    }

    private struct Count {
        let text: String?
        let fraction: Double?

        init(_ run: SummarizerState.Wrapup?) {
            if let total = run?.totalMessages, let done = run?.doneMessages, total >= 0, done >= 0 {
                text = String(localized: .SessionDiagnostics.contextSummaryProgress(done: done, total: total))
                fraction = total == 0 ? nil : min(1, Double(done) / Double(total))
            } else {
                text = nil
                fraction = nil
            }
        }
    }
}

extension SummarizerState {
    /// Why a pause came that passes by itself. Nothing failed then, although the pause has an end as after a failed run.
    var pauseReason: String? {
        guard state == "paused", let cause else { return nil }
        if let said = cause.said { return said }
        return cause.code == "spending_placement_changed"
            ? String(localized: .SessionDiagnostics.contextSummarySpending) : cause.message
    }
}
