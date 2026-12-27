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
    static let closingLine = "Closing this doesn't stop it."
}

struct SummarizerPresentation {
    enum Place { case card, details }
    let value: SummarizerState
    private let formatTime: (Int64) -> String

    init(value: SummarizerState, now: Date = Date(), calendar: Calendar = .current) {
        self.init(value: value) {
            SessionDiagnosticsPresentation.time(ms: $0, now: now, calendar: calendar, precision: .shortened)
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
            return .init(tone: .running, title: "Magic Context is already summarizing this chat",
                         detail: "A run you start now joins the one in progress.")
        default:
            return nil
        }
    }

    func progress(in place: Place) -> SummarizerProgress? {
        let run = value.wrapup
        let activeRun = run?.ended == nil ? run : nil
        let count = Count(activeRun)
        let detailsCount = activeRun == nil ? value.unsummarizedMessages.map { "\($0.formatted()) waiting" } : count.text
        if value.hasNoModel {
            return noModel(in: place, count: place == .card ? count.text : detailsCount, fraction: count.fraction)
        }
        switch value.state {
        case "running":
            let runNumber: String? = activeRun?.runsDone.flatMap { $0 < Int.max ? ($0 + 1).formatted() : nil }
            let title: String
            var detail: String?
            switch place {
            case .card:
                let guidance = "Magic Context writes the summaries over several model runs, a few minutes in all."
                if let total = activeRun?.totalMessages {
                    title = "Summarizing \(total.formatted()) messages"
                    detail = (runNumber.map { "Run \($0). " } ?? "") + guidance
                } else {
                    title = "Summarizing history"
                    detail = guidance
                }
            case .details:
                title = "Summarizing history"
                detail = [activeRun?.startedMS.map { "Started \(formatTime($0))" },
                          runNumber.map { "run \($0)" }].compactMap { $0 }.joined(separator: " · ")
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
        let reason = value.cause?.message ?? "Choose a model for summaries in the settings of AI Model Routing."
        let next = value.untilMS.map { "Tries again at \(formatTime($0))" }
        return .init(tone: .needsPerson, title: place == .card ? "Summarizing is paused." : "Summarizing history is paused.",
                     count: count,
                     detail: [reason, next].compactMap { $0 }.joined(separator: "\n"), fraction: fraction)
    }

    /// Only a pause with a retry time follows a failed run. Without one,
    /// Magic Context holds the summarizer for another reason, such as having
    /// restarted, and goes on with the chat's next message: nothing failed,
    /// so that pause has the quiet waiting look and no failure words.
    private func paused(in place: Place, count: Count, detailsCount: String?) -> SummarizerProgress {
        if let reason = value.pauseReason {
            let next = value.untilMS.map { "It goes on after \(formatTime($0))." }
            return .init(tone: .waiting, title: place == .card ? "Summarizing is paused." : "Summarizing history is paused.",
                         count: place == .card ? count.text : detailsCount,
                         detail: [reason, next].compactMap { $0 }.joined(separator: "\n"), fraction: count.fraction)
        }
        guard let until = value.untilMS.map(formatTime) else {
            let next = "It carries on with the next message."
            switch place {
            case .card:
                return .init(tone: .waiting, title: "Summarizing is paused.", count: count.text,
                             detail: next, fraction: count.fraction)
            case .details:
                return .init(tone: .waiting, title: "Summarizing history is paused.", count: detailsCount,
                             detail: next, fraction: count.fraction)
            }
        }
        switch place {
        case .card:
            return .init(tone: .paused, title: "A summary run failed", count: count.text,
                         detail: "Magic Context tries again at \(until).", fraction: count.fraction)
        case .details:
            return .init(tone: .paused, title: "Summarizing history paused after a failed run", count: detailsCount,
                         detail: "Tries again at \(until)", fraction: count.fraction)
        }
    }

    private func waiting(in place: Place, count: Count, detailsCount: String?) -> SummarizerProgress {
        let title: String
        var detail: String?
        let until = value.untilMS.map(formatTime)
        switch (place, value.on) {
        case (.card, "account"):
            title = until.map { "Waiting for the account until \($0)" } ?? "Waiting for an account's limit to reset."
            if until != nil { detail = "Summarizing goes on then by itself." }
        case (.details, "account"):
            title = until.map { "Summarizing history waits until \($0)" }
                ?? "Summarizing history · waits for an account's limit"
        case (.card, "person"): title = "Waiting for an account to be signed in again."
        case (.details, "person"): title = "Summarizing history · waits for an account sign-in"
        case (.card, "capacity"): title = "Waiting for a model to be free."
        case (.details, "capacity"): title = "Summarizing history · waits for a model to be free"
        default: title = "Summarizing history · waiting"
        }
        let shownCount = place == .card ? count.text : detailsCount
        return .init(tone: .waiting, title: title, count: shownCount,
                     detail: detail, fraction: count.fraction)
    }

    private func finished(_ run: SummarizerState.Wrapup, in place: Place) -> SummarizerProgress {
        let messages = run.doneMessages.map { $0 == 1 ? "1 message" : "\($0.formatted()) messages" }
        if place == .card {
            let span = run.startedMS.flatMap { start in run.endedMS.map { "\(formatTime(start)) to \(formatTime($0)). " } }
            return .init(tone: .finished, title: "History summarized" + (messages.map { ": " + $0 } ?? ""),
                         count: run.runsDone.map { $0 == 1 ? "1 run" : "\($0.formatted()) runs" },
                         detail: (span ?? "") + "The summaries replace those messages at the Fonso's next request.")
        }
        return .init(tone: .finished,
                     title: "History summarized" + (run.endedMS.map { " at \(formatTime($0))" } ?? ""),
                     count: messages,
                     detail: "The summaries replace them at the next request.")
    }

    private func stopped(_ run: SummarizerState.Wrapup, in place: Place, knownEnd: Bool) -> SummarizerProgress {
        let title = place == .card ? "Summarizing stopped" : "Summarizing history stopped"
        let count = Count(run)
        return .init(tone: .stopped, title: title + (run.endedMS.map { " at \(formatTime($0))" } ?? ""),
                     count: count.text, detail: knownEnd && run.reason == "history_changed"
                        ? "The chat's history changed while it ran." : nil, fraction: count.fraction)
    }

    private struct Count {
        let text: String?
        let fraction: Double?

        init(_ run: SummarizerState.Wrapup?) {
            if let total = run?.totalMessages, let done = run?.doneMessages, total >= 0, done >= 0 {
                text = "\(done.formatted()) of \(total.formatted())"
                fraction = total == 0 ? nil : min(1, Double(done) / Double(total))
            } else {
                text = nil
                fraction = nil
            }
        }
    }
}
