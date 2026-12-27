import Foundation
import SignedKit

/// Writes the shared sentences of an approval page for this phone: a countdown by the clock that never stands still, a time of day in the
/// person's own way, and everything else as it comes.
struct ApprovalText {
    typealias Sentence = ApprovalWords.Sentence

    let now: ApprovalMachine.Now
    var locale = Locale.current
    var calendar = Calendar.current

    func plain(_ sentence: Sentence) -> String { sentence.parts.map(piece).joined() }

    private func piece(_ part: ApprovalWords.Part) -> String {
        switch part {
        case let .words(text), let .name(text, _), let .quoted(text), let .plain(text), let .money(text): text
        case let .number(number): values.count(number)
        case let .moment(.left(until)): SentenceValues.left(until - now.steady)
        case let .moment(.at(at)): values.moment(Date(timeIntervalSince1970: Double(at) / 1_000))
        }
    }

    private var values: SentenceValues {
        SentenceValues(now: Date(timeIntervalSince1970: Double(now.real) / 1_000), locale: locale, calendar: calendar)
    }

    /// What the system's prompt says. It has one text, so the title and the line stand in it one after the other.
    static func prompt(_ words: ApprovalWords.Prompt, now: ApprovalMachine.Now) -> String {
        let text = ApprovalText(now: now)
        let title = switch words.title {
        case let .card(own): own
        case let .app(sentence): text.plain(sentence)
        }
        return [title, text.plain(words.line)].filter { !$0.isEmpty }.joined(separator: "\n")
    }

    /// Whether the sentence changes by itself, because a countdown is in it.
    static func counts(_ sentence: Sentence) -> Bool { countsTo(sentence) != nil }

    /// The end of the countdown in the sentence, on the steady clock.
    static func countsTo(_ sentence: Sentence) -> Int64? {
        sentence.parts.lazy.compactMap { if case let .moment(.left(until)) = $0 { until } else { nil } }.first
    }
}
