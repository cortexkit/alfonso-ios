import Foundation
import SignedKit
import UIKit

/// Writes a sentence of `CauseWords`. Numbers, sizes, amounts and times are written in the sentence's language, which isn't always the
/// phone's, and otherwise as is usual in the phone's region.
struct CauseText {
    var now = Date()
    var region = Locale.current
    var calendar = Calendar.current

    func string(_ sentence: CauseWords.Sentence) -> String {
        let values = SentenceValues(now: now, locale: locale(for: sentence.language), calendar: calendar)
        return sentence.pieces.map { piece in
            switch piece {
            case let .words(text), let .name(text, _, _), let .quote(text, _): text
            case let .count(count): values.count(count)
            case let .size(bytes): values.size(bytes)
            case let .money(nanos, currency): values.money(nanos: nanos, currency: currency)
            case let .time(at, .moment): values.moment(Self.date(at))
            case let .time(at, .day): values.day(Self.date(at))
            case let .time(at, .left): values.span(at - Int64(now.timeIntervalSince1970 * 1_000))
            case let .duration(milliseconds): values.span(milliseconds)
            }
        }.joined()
    }

    /// With the sentence's language, so that VoiceOver reads it with the right voice.
    func attributed(_ sentence: CauseWords.Sentence, _ attributes: [NSAttributedString.Key: Any] = [:]) -> NSAttributedString {
        NSAttributedString(string: string(sentence),
                           attributes: attributes.merging([.accessibilitySpeechLanguage: sentence.language]) { _, language in language })
    }

    /// The phone's locale with the sentence's language in the place of its own.
    func locale(for language: String) -> Locale {
        let wanted = Locale.Language(identifier: language), own = region.language
        if wanted.languageCode == own.languageCode, wanted.script == own.script { return region }
        var components = Locale.Components(locale: region)
        components.languageComponents = Locale.Language.Components(identifier: language)
        components.languageComponents.region = region.region
        return Locale(components: components)
    }

    private static func date(_ milliseconds: Int64) -> Date { Date(timeIntervalSince1970: Double(milliseconds) / 1_000) }
}

/// The one sentence about a trouble in a row of a list. What the person can do stands on the page behind the row.
struct TroubleLine {
    let text: String
    /// The same for VoiceOver.
    let spoken: NSAttributedString

    /// `lead` is what the row says before the sentence, such as "Last reading 3 h ago".
    init(_ trouble: Trouble, after lead: String? = nil, text: CauseText = CauseText()) {
        let line = NSMutableAttributedString(string: lead.map { "\($0) · " } ?? "")
        line.append(text.attributed(trouble.short))
        spoken = line
        self.text = line.string
    }
}
