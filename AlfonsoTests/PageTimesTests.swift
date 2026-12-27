import Foundation
import Testing
@testable import Alfonso

/// Every time in the app reads like the clock at the top of the person's iPhone, and every day is in the app's language.
@MainActor
struct PageTimesTests {
    private static let american = Locale(identifier: "en_US")
    private static let german = Locale(identifier: "de_DE")
    /// 27 December 2026 in the zone of the iPhone that runs the tests. Many pages take no other zone.
    private static func moment(_ hour: Int, _ minute: Int, day: Int = 27) throws -> Date {
        try #require(Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute, second: 9)))
    }
    private static func milliseconds(_ date: Date) -> Int64 { Int64(date.timeIntervalSince1970 * 1_000) }
    /// iOS puts a narrow no-break space before AM and PM.
    private static func plain(_ text: String?) -> String? { text?.replacingOccurrences(of: "\u{202F}", with: " ") }

    // MARK: The helper

    /// A half goes up, as the spoken number beside it does, and the sign stands where the language has it.
    @Test func aPercentageIsWrittenAsTheLanguageDoes() {
        func written(_ value: Double, _ locale: String, _ decimals: ClosedRange<Int> = 0...0) -> String {
            SentenceValues(locale: Locale(identifier: locale)).percent(value, decimals: decimals)
        }
        #expect(written(62.5, "en_US") == "63%" && written(63.5, "en_US") == "64%" && written(37.5, "en_DE", 0...1) == "37.5%" && written(10, "en_US", 0...1) == "10%")
        #expect(written(62.5, "tr_TR") == "%63" && written(37.5, "de_DE", 0...1) == "37,5\u{A0}%")
    }

    @Test(arguments: [
        ("en_US", "1:05 AM", "1:33 PM", "1:33:09 PM", "8:00 AM", "Dec 27"),
        ("en_GB", "01:05", "13:33", "13:33:09", "08:00", "27 Dec"),
        ("en_ES", "01:05", "13:33", "13:33:09", "08:00", "27 Dec"),
        ("tr_TR", "01:05", "13:33", "13:33:09", "08:00", "27 Ara"),
        ("de_DE", "01:05", "13:33", "13:33:09", "08:00", "27. Dez."),
        ("es_ES", "1:05", "13:33", "13:33:09", "8:00", "27 dic"),
        ("fr_FR", "01:05", "13:33", "13:33:09", "08:00", "27 déc."),
        ("zh_Hans_CN", "01:05", "13:33", "13:33:09", "08:00", "12月27日"),
    ])
    func timesAndDaysFollowTheRegionAndTheLanguage(_ region: String, night: String, noon: String, seconds: String,
                                                   morning: String, day: String) throws {
        let zone = try #require(TimeZone(identifier: "Asia/Tokyo"))
        let values = SentenceValues(locale: Locale(identifier: region), timeZone: zone)
        let early = try #require(ISO8601DateFormatter().date(from: "2026-12-26T16:05:09Z"))
        let late = try #require(ISO8601DateFormatter().date(from: "2026-12-27T04:33:09Z"))
        #expect(Self.plain(values.time(early)) == night)
        #expect(Self.plain(values.time(late)) == noon)
        #expect(values.time(early) != values.time(late))
        #expect(Self.plain(values.timeWithSeconds(late)) == seconds)
        // The zone plays no part in a time without a date.
        #expect(Self.plain(values.time(hour: 8, minute: 0)) == morning)
        #expect(values.day(late, month: .abbreviated, year: .never) == day)
        let both = values.dayAndTime(late, year: .never)
        #expect(both.contains(day) && both.contains(values.time(late)))
    }

    @Test func aDayHasItsYearWhereItIsAnotherOneOrThePageAsksForIt() throws {
        let date = try Self.moment(13, 33)
        let later = try #require(Calendar.current.date(byAdding: .year, value: 1, to: date))
        let same = SentenceValues(now: date, locale: Self.american), other = SentenceValues(now: later, locale: Self.american)
        #expect(same.day(date) == "December 27")
        #expect(other.day(date) == "December 27, 2026")
        #expect(same.day(date, month: .abbreviated, year: .always) == "Dec 27, 2026")
        #expect(other.day(date, month: .abbreviated, year: .never) == "Dec 27")
        #expect(Self.plain(same.moment(date)) == "1:33 PM")
        #expect(other.moment(date).contains("December 27, 2026"))
    }

    /// An iPhone's own switch for the 24-hour clock counts more than its region.
    @Test func thePersonsChoiceOfTheClockCounts() throws {
        let date = try Self.moment(13, 33)
        #expect(SentenceValues(locale: Locale(identifier: "en_US@hours=h23")).time(date) == "13:33")
        #expect(Self.plain(SentenceValues(locale: Locale(identifier: "de_DE@hours=h12")).time(date)) == "1:33 PM")
    }

    @Test func englishNumbersStayAndOtherLanguagesHaveTheirOwn() throws {
        let amount = try #require(Decimal(string: "1234.5"))
        for region in ["en_US", "en_GB", "en_ES"] {
            #expect(SentenceValues(locale: Locale(identifier: region)).dollars(amount) == "$1,234.50")
        }
        #expect(SentenceValues(locale: Self.german).dollars(amount) == "1.234,50\u{00A0}$")
        for region in ["tr_TR", "es_ES", "fr_FR", "zh_Hans_CN"] {
            let values = SentenceValues(locale: Locale(identifier: region))
            #expect(values.dollars(amount).contains("$") && !values.dollars(amount).contains("US"), "\(region)")
            #expect(!values.money(nanos: 1_500_000_000, currency: "USD").contains("US"), "\(region)")
        }
        #expect(QuotasPresentation.amount(QuotaAmount(minor: 19219, exponent: 2, unit: "USD"), locale: Locale(identifier: "en_GB")) == "$192.19")
    }

    // MARK: The pages, on an iPhone with a 12-hour clock

    @Test func permissions() throws {
        let read = try Self.moment(13, 33), tomorrow = try Self.moment(9, 0, day: 28)
        #expect(Self.plain(PermissionsPresentation.notChecked(read, now: read, locale: Self.american)) == "Not checked since 1:33 PM")
        #expect(Self.plain(PermissionsPresentation.notChecked(read, now: tomorrow, locale: Self.american))
                == "Not checked since Dec 27, 1:33 PM")
        #expect(PermissionsPresentation.notChecked(read, now: read, locale: Self.german) == "Not checked since 13:33")
        #expect(Self.plain(AnswerHistoryWords.time(read, locale: Self.american)) == "1:33 PM")
        #expect(Self.plain(AnswerHistoryWords.fullTime(read, locale: Self.american)) == "December 27, 2026, 1:33:09 PM")
    }

    @Test func sleepAndDoNotDisturb() throws {
        let morning = AgentQuietWords.Choice.morning
        #expect(Self.plain(morning.title(for: .sleep, name: "Ada", locale: Self.american)) == "Until 8:00 AM")
        #expect(morning.title(for: .sleep, name: "Ada", locale: Self.german) == "Until 08:00")
        let end = Self.milliseconds(try Self.moment(13, 33))
        #expect(Self.plain(AgentQuietWords.detail(.sleep, state: .person(end), name: "Ada", locale: Self.american)) == "Asleep until 1:33 PM")
        #expect(AgentQuietWords.detail(.sleep, state: .person(end), name: "Ada", locale: Self.german) == "Asleep until 13:33")
    }

    @Test func signIns() throws {
        let saved = try Self.moment(13, 33)
        #expect(Self.plain(SignInsDates.moment(saved, locale: Self.american)) == "Dec 27, 2026 at 1:33 PM")
        #expect(SignInsDates.day(saved, locale: Self.american) == "Dec\u{00A0}27")
        #expect(SignInsDates.day(saved, locale: Self.german) == "27.\u{00A0}Dez.")
        let german = SignInsDates.moment(saved, locale: Self.german)
        #expect(german.hasPrefix("27. Dez. 2026") && german.hasSuffix("13:33"))
    }

    @Test func flows() throws {
        let utc = TimeZone.gmt
        func dates(_ locale: Locale) -> FlowDateText { FlowDateText(now: FlowBrowserFixture.now, zoneID: nil, locale: locale, phoneZone: utc) }
        #expect(Self.plain(dates(Self.american).recurringTime("30 9 * * *", zone: "UTC")) == "Daily at 9:30 AM")
        #expect(Self.plain(dates(Self.american).recurringTime("5 13 * * 1", zone: "UTC")) == "Every Monday at 1:05 PM")
        // A schedule keeps the hour of its own zone.
        #expect(Self.plain(dates(Self.american).recurringTime("30 9 * * *", zone: "Asia/Tokyo")) == "Daily at 9:30 AM (Asia/Tokyo)")
        #expect(dates(Self.german).recurringTime("30 9 * * *", zone: "UTC") == "Daily at 09:30")
    }

    @Test func chat() throws {
        let start = try Self.moment(13, 33), afterTwoDays = try Self.moment(14, 0, day: 29)
        var call = AgentToolCall(name: "read", argumentsJSON: "{}", argumentsTruncated: false, outputBytes: nil, index: 0)
        call.startedAtMs = Self.milliseconds(start)
        func clock(_ locale: Locale) -> String? {
            ToolCallPageHeader(call: call, title: "", subtitle: nil, author: nil, now: Self.milliseconds(start), locale: locale).clock
        }
        #expect(Self.plain(clock(Self.american)) == "1:33:09 PM")
        #expect(clock(Self.german) == "13:33:09")
        let voice = VoiceCallRecord(startedAtMs: Self.milliseconds(start), duration: 2_880, camera: nil, lines: [], omittedLines: 0)
        #expect(Self.plain(VoiceCallPage.facts(of: voice, now: start, locale: Self.american))?.hasPrefix("Today, 1:33 PM · ") == true)
        #expect(Self.plain(TranscriptRowView.sentLabel(for: start, now: start, locale: Self.american)) == "Sent 1:33 PM")
        #expect(Self.plain(TranscriptRowView.sentLabel(for: start, now: afterTwoDays, locale: Self.american)) == "Sent Sun 1:33 PM")
        #expect(Self.plain(TranscriptRowView.menuStamp(for: Self.milliseconds(start), now: start, locale: Self.american)) == "Dec 27 at 1:33 PM")
        #expect(Self.plain(ChatArrival.clock(Self.milliseconds(start), now: start, locale: Self.american)) == "1:33 PM")
        #expect(ChatArrival.clock(Self.milliseconds(start), now: start, locale: Self.german) == "13:33")
    }

    @Test func boards() throws {
        let date = try Self.moment(13, 33)
        #expect(BoardLanePresentation.laterDateLabel(date, now: date, locale: Self.american) == "Dec 27")
        #expect(BoardLanePresentation.laterDateLabel(date, now: date, locale: Self.german) == "27. Dez.")
    }

    @Test func detailsOfASession() throws {
        let date = try Self.moment(13, 33)
        var calendar = Calendar.current
        calendar.locale = Self.american
        #expect(Self.plain(SessionDiagnosticsPresentation.time(ms: Self.milliseconds(date), now: date, calendar: calendar)) == "1:33:09 PM")
        #expect(Self.plain(SessionDiagnosticsPresentation.time(ms: Self.milliseconds(date), now: date, calendar: calendar, withSeconds: false))
                == "1:33 PM")
        #expect(Self.plain(AgentHistoryPresentation.moment(Self.milliseconds(date), now: date, calendar: calendar)) == "Today 1:33 PM")
    }

    @Test func connections() throws {
        let date = try Self.moment(13, 33)
        let entry = try JSONDecoder().decode(ConnectionsWire.AuditEntry.self, from: Data(#"""
            {"journal_id": 1, "ts": \#(Self.milliseconds(date)), "title": "Sent a mail", "holder": {}, "targets": [], "verdict_code": "allowed"}
            """#.utf8))
        #expect(Self.plain(entry.time(relativeTo: date, locale: Self.american)) == "1:33 PM")
        #expect(entry.time(relativeTo: date, locale: Self.german) == "13:33")
    }
}

/// `SentenceValues` writes every time and day that a page shows, and iOS knows how a region writes them. A pattern of the app's own is
/// right in one region and wrong in the others, so a new one fails here.
struct FixedTimePatternScanTests {
    private static let patterns = [
        #"dateFormat\s*="#,
        "%02d:%02d",
        // Whether AM and PM stand there is for the iPhone's clock to say.
        #"amPM|\.hour\(\."#,
        #"Locale\(identifier:\s*"en"#,
        // Before ten these write "1:05" where the iPhone's clock says "01:05".
        #"time:\s*\.(shortened|standard)"#,
        // "HH:mm", "d MMM" or "MMM d". A template such as "dMMM" has nothing between its parts, and iOS puts them in order.
        #""[^"]*(\bd{1,2}[^"MjE]+M{3}|M{3,4}[^"dj]+d|[Hh]{1,2}:mm)[^"]*""#,
        // "j" in a template takes the iPhone's clock, "H" and "h" force one.
        #"FromTemplate\("[^"]*[Hh]"#,
    ]
    private static let pattern = try! NSRegularExpression(pattern: patterns.map { "(?:\($0))" }.joined(separator: "|"))

    /// How many lines of a file may match, and why.
    private static let allowed: [String: (lines: Int, reason: String)] = [
        "Alfonso/Shared/SentenceValues.swift": (1, "Numbers in English sentences."),
        "Alfonso/Shared/PhoneClockCheck.swift": (2, "Reads the date in the answer of a web server."),
        "Alfonso/Fed/SlowCall.swift": (1, "A log for developers."),
        "Alfonso/Fed/DialTrace.swift": (1, "A report that is copied for developers."),
        "Alfonso/Push/PushWakeLog.swift": (1, "A log for developers."),
        "Alfonso/Calls/CallScreen.swift": (1, "How long a call has run."),
        "Alfonso/RichUI/Components/ToolNativeComponentViews.swift": (1, "How long a recording is."),
        "Alfonso/Catalog/CatalogPublicReader.swift": (1, "Compares words in a search."),
        "Alfonso/Pairing/QRPairingModel.swift": (1, "Compares names."),
        "Alfonso/SignIns/PlanPrices.swift": (1, "An amount, not a date."),
        "Alfonso/SignIns/SignInsWords.swift": (2, "Reads and writes amounts, not dates."),
        "Alfonso/Elicitations/RecoveryPasskeyPhoneCard.swift": (2, "Another page replaces the pages of this folder."),
        "Alfonso/Elicitations/SpendingMediaCard.swift": (1, "Another page replaces the pages of this folder."),
        "Alfonso/Elicitations/Grant/ChoicePermissionViews.swift": (1, "Another page replaces the pages of this folder."),
        "Alfonso/Elicitations/Grant/GrantReviewBody.swift": (1, "Another page replaces the pages of this folder."),
        "Alfonso/Elicitations/Grant/GrantReviewView.swift": (1, "Another page replaces the pages of this folder."),
    ]

    @Test func noPageWritesATimeOrADayInAPatternOfItsOwn() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        var seen = 0
        for folder in ["Alfonso", "AlfonsoShare", "AlfonsoNotificationService"] {
            let files = try #require(FileManager.default.enumerator(at: root.appendingPathComponent(folder), includingPropertiesForKeys: nil))
            // Sample data for renders isn't shown to anybody.
            for case let file as URL in files where file.pathExtension == "swift" && !file.lastPathComponent.hasSuffix("LaunchFixture.swift") {
                seen += 1
                let path = String(file.path.dropFirst(root.path.count + 1))
                let lines = Self.matches(in: try String(contentsOf: file, encoding: .utf8))
                #expect(lines.count <= Self.allowed[path]?.lines ?? 0, "Let SentenceValues write the time or the day: \(path), lines \(lines)")
            }
        }
        #expect(seen > 500, "The scan read only \(seen) files.")
    }

    @Test(arguments: [
        #"formatter.dateFormat = pattern"#, #"String(format: "%02d:%02d", hour, minute)"#, #"date.formatted(.dateTime.hour(.defaultDigits(amPM: .omitted)))"#,
        #"formatter.locale = Locale(identifier: "en_GB")"#, #"date.formatted(date: .omitted, time: .shortened)"#, #"text(date, format: "HH:mm")"#,
        #"text(date, format: "d MMM")"#, #"text(date, format: "MMM d")"#, #"format.setLocalizedDateFormatFromTemplate("Hmm")"#,
    ])
    func theScanFindsAFixedPattern(_ line: String) {
        #expect(Self.matches(in: line) == [1])
        #expect(Self.matches(in: "    // " + line).isEmpty)
    }

    @Test(arguments: [
        #"let template = days == 0 ? "jmm" : (abs(days) < 7 ? "EEEjmm" : "MMMdjmm")"#, #"text(date, template: sameYear ? "dMMM" : "dMMMyyyy")"#,
        #"date.formatted(.dateTime.hour().minute())"#, #"formatter.timeStyle = .short"#, #"String(format: "%d:%02d", minutes, seconds)"#,
    ])
    func theScanLeavesTheIPhonesOwnFormats(_ line: String) {
        #expect(Self.matches(in: line).isEmpty)
    }

    private static func matches(in source: String) -> [Int] {
        source.components(separatedBy: "\n").enumerated().compactMap { index, line in
            guard !line.trimmingCharacters(in: .whitespaces).hasPrefix("//"),
                  pattern.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) != nil else { return nil }
            return index + 1
        }
    }
}
