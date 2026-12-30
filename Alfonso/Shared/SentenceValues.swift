import Foundation

/// Writes the times, days and numbers that the app shows, alone or inside a sentence: a time as the clock at the top of the iPhone, a day
/// in the app's language, both as is usual in the person's region. No page writes a pattern such as "HH:mm" of its own.
struct SentenceValues {
    var now = Date()
    var locale = Locale.current
    /// Its time zone is the one that the times are written in.
    var calendar = Calendar.current

    /// Whether a day is followed by its year.
    enum Year { case unlessThisYear, always, never }

    /// The locale for a number that stands in a sentence. English writes it as in the United States in every region, as the app always has,
    /// because "1.234,5 MB" in an English sentence would be misread. Every other language follows the region, as iOS itself does.
    var numbers: Locale { locale.language.languageCode == .english ? Locale(identifier: "en_US") : locale }

    func count(_ number: some BinaryInteger) -> String { number.formatted(IntegerFormatStyle(locale: numbers)) }

    /// "1.8": with at most so many decimals, or with exactly so many.
    func number(_ value: Double, decimals: ClosedRange<Int>) -> String {
        value.formatted(.number.precision(.fractionLength(decimals)).locale(numbers))
    }

    /// "41.5%" from 41.5, with the sign where the language has it.
    func percent(_ value: Double, decimals: ClosedRange<Int> = 0...0) -> String {
        // The system rounds a half to the even number, and beside a spoken 63 the page would say 62.
        let steps = pow(10, Double(decimals.upperBound))
        return ((value * steps).rounded() / steps / 100).formatted(.percent.precision(.fractionLength(decimals)).locale(numbers))
    }

    /// Rounded up, so that the time never seems shorter than it is.
    static func left(_ milliseconds: Int64) -> String {
        let seconds = Int(max(1, (milliseconds + 999) / 1_000))
        if seconds < 60 { return String(localized: .Shared.spanSeconds(count: seconds)) }
        let minutes = (seconds + 59) / 60
        if minutes < 60 { return String(localized: .Shared.spanMinutes(count: minutes)) }
        let hours = String(minutes / 60)
        return String(localized: minutes % 60 == 0 ? .Shared.spanHours(hours: hours) : .Shared.spanHoursMinutes(hours: hours, minutes: minutes % 60))
    }

    /// ``left(_:)`` with the units of the sentence's language. In English both are the same.
    func span(_ milliseconds: Int64) -> String {
        if locale.language.languageCode == .english { return Self.left(milliseconds) }
        let seconds = max(1, (milliseconds + 999) / 1_000)
        let rounded = seconds < 60 ? seconds : (seconds + 59) / 60 * 60
        return Duration.seconds(rounded)
            .formatted(.units(allowed: [.hours, .minutes, .seconds], width: .abbreviated).locale(locale))
    }

    /// The time of day: "13:33", or "1:33 PM" on an iPhone with a 12-hour clock.
    /// The system's `.shortened` differs from the iPhone's clock before ten: it writes "1:05" where the clock says "01:05".
    func time(_ date: Date) -> String { date.formatted(style.hour().minute()) }

    func timeWithSeconds(_ date: Date) -> String { date.formatted(style.hour().minute().second()) }

    /// A time of day that belongs to no date, such as eight in the morning. It's written in UTC, where no hour is skipped or comes twice.
    func time(hour: Int, minute: Int) -> String {
        Date(timeIntervalSince1970: Double(hour * 3_600 + minute * 60))
            .formatted(Date.FormatStyle(locale: locale, calendar: calendar, timeZone: .gmt).hour().minute())
    }

    /// "27 December" or "December 27", and "27 Dec" with an abbreviated month.
    func day(_ date: Date, month: Date.FormatStyle.Symbol.Month = .wide, year: Year = .unlessThisYear) -> String {
        date.formatted(adding(month, year, of: date, to: style.day()))
    }

    /// "Sun"
    func weekday(_ date: Date) -> String { date.formatted(style.weekday(.abbreviated)) }

    /// Both, joined as the language does it: "27 Dec at 13:33", "27. Dez., 13:33".
    func dayAndTime(_ date: Date, weekday: Bool = false, month: Date.FormatStyle.Symbol.Month = .abbreviated,
                    year: Year = .unlessThisYear) -> String {
        let both = style.day().hour().minute()
        return date.formatted(adding(month, year, of: date, to: weekday ? both.weekday(.abbreviated) : both))
    }

    /// The time of day, with the day if it isn't today.
    func moment(_ date: Date) -> String {
        calendar.isDate(date, inSameDayAs: now) ? time(date) : dayAndTime(date, month: .wide)
    }

    func size(_ bytes: UInt64) -> String {
        Int64(clamping: bytes).formatted(.byteCount(style: .file).locale(numbers))
    }

    /// `nanos` are billionths of the currency's unit.
    func money(nanos: UInt64, currency: String) -> String {
        let amount = Decimal(nanos) / 1_000_000_000
        let plain = Decimal.FormatStyle.Currency(code: currency, locale: numbers)
        let style = currency == "USD" ? plain.presentation(.narrow) : plain
        // To the last digit that isn't zero: something can cost less than a cent, and "$0.00" would say that it costs nothing.
        return amount.formatted(style.precision(.fractionLength(2...9)))
    }

    /// "$5.00". Many regions would write "US$" for it, but the app says "$" in every language.
    func dollars(_ amount: Decimal) -> String { dollars(amount, digits: 2) }

    /// "$1,000" for a whole amount, as limits mostly are, and "$2.50" otherwise.
    func shortDollars(_ amount: Decimal) -> String {
        var amount = amount, whole = Decimal()
        NSDecimalRound(&whole, &amount, 0, .plain)
        return dollars(amount, digits: whole == amount ? 0 : 2)
    }

    private func dollars(_ amount: Decimal, digits: Int) -> String {
        amount.formatted(.currency(code: "USD").presentation(.narrow).precision(.fractionLength(digits)).locale(numbers))
    }

    private func adding(_ month: Date.FormatStyle.Symbol.Month, _ year: Year, of date: Date, to style: Date.FormatStyle) -> Date.FormatStyle {
        let showsYear = switch year {
        case .unlessThisYear: !isThisYear(date)
        case .always: true
        case .never: false
        }
        return showsYear ? style.month(month).year() : style.month(month)
    }

    private var style: Date.FormatStyle { Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone) }

    private func isThisYear(_ date: Date) -> Bool {
        calendar.component(.year, from: date) == calendar.component(.year, from: now)
    }
}

extension SentenceValues {
    /// For a caller that knows only the time zone.
    init(now: Date = Date(), locale: Locale = .current, timeZone: TimeZone) {
        var calendar = Calendar.current
        calendar.timeZone = timeZone
        self.init(now: now, locale: locale, calendar: calendar)
    }
}
