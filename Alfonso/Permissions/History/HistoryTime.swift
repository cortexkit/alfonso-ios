import Foundation

/// A row already has a day heading; the answer's own page needs its full date, including the year and seconds.
enum HistoryTime {
    static func row(_ at: Int64, language: String, region: Locale = .current) -> PermissionText {
        let values = SentenceValues(locale: CauseText(region: region).locale(for: language))
        return .init(values.time(date(at)), language: language)
    }

    static func answer(_ at: Int64, language: String, region: Locale = .current) -> PermissionText {
        let values = SentenceValues(locale: CauseText(region: region).locale(for: language))
        let date = date(at)
        return .init("\(values.day(date, year: .always)), \(values.timeWithSeconds(date))", language: language)
    }

    private static func date(_ at: Int64) -> Date { Date(timeIntervalSince1970: Double(at) / 1_000) }
}
