import Foundation
import SignedKit

/// Writes the sentences of an approval page by its two clocks: a countdown by the one that never stands still, and a time of day by the
/// phone's own.
struct ApprovalText {
    let now: ApprovalMachine.Now
    var locale = Locale.current
    var calendar = Calendar.current

    func plain(_ sentence: SharedSentence) -> String {
        CauseText(now: Date(timeIntervalSince1970: Double(now.real) / 1_000), steady: now.steady, region: locale, calendar: calendar).string(sentence)
    }

    /// What the system's prompt says. It has one text, so the title and the line stand in it one after the other.
    static func prompt(_ words: ApprovalWords.Prompt, now: ApprovalMachine.Now) -> String {
        let text = ApprovalText(now: now)
        let title = switch words.title {
        case let .card(own): own.text
        case let .app(sentence): text.plain(sentence)
        }
        return [title, text.plain(words.line)].filter { !$0.isEmpty }.joined(separator: "\n")
    }

    /// Whether the sentence changes by itself, because a countdown is in it.
    static func counts(_ sentence: SharedSentence) -> Bool { countsTo(sentence) != nil }

    /// The end of the countdown in the sentence, on the steady clock.
    static func countsTo(_ sentence: SharedSentence) -> Int64? {
        sentence.pieces.lazy.compactMap { if case let .countdown(until) = $0 { until } else { nil } }.first
    }
}
