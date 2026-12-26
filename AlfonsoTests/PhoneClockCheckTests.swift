import Foundation
import Testing
@testable import Alfonso

struct PhoneClockCheckTests {
    static func reply(at time: Date) -> URLResponse {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = TimeZone(identifier: "UTC")
        format.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return reply(["Date": format.string(from: time).replacingOccurrences(of: "UTC", with: "GMT")])
    }

    private static func reply(_ headers: [String: String]) -> URLResponse {
        HTTPURLResponse(url: URL(string: "https://example.org")!, statusCode: 200, httpVersion: nil, headerFields: headers)!
    }

    @Test func onlyAPhoneThatIsAheadCounts() {
        let clock = PhoneClockCheck(), at = ContinuousClock.now
        let time = Date(timeIntervalSince1970: 1_798_125_006)
        #expect(!clock.runsAhead(phoneTime: time.addingTimeInterval(9_000), at: at), "no service has answered")
        clock.note(Self.reply(["Date": "Thu, 24 Dec 2026 15:10:06 GMT"]), at: at)
        #expect(!clock.runsAhead(phoneTime: time.addingTimeInterval(119), at: at))
        #expect(clock.runsAhead(phoneTime: time.addingTimeInterval(121), at: at))
        #expect(!clock.runsAhead(phoneTime: time.addingTimeInterval(-9_000), at: at), "codes don't look expired then")
    }

    /// Hours later the reading still holds, and it notices when the time was
    /// set right in between.
    @Test func theReadingAges() {
        let clock = PhoneClockCheck(), at = ContinuousClock.now, time = Date(timeIntervalSince1970: 1_798_125_006)
        clock.note(Self.reply(at: time), at: at)
        let later = at.advanced(by: .seconds(7_200))
        #expect(!clock.runsAhead(phoneTime: time.addingTimeInterval(7_200), at: later))
        #expect(clock.runsAhead(phoneTime: time.addingTimeInterval(7_200 + 600), at: later))
    }

    @Test func aReplyWithoutATimeChangesNothing() {
        let clock = PhoneClockCheck(), at = ContinuousClock.now, time = Date(timeIntervalSince1970: 1_798_125_006)
        clock.note(Self.reply(at: time), at: at)
        clock.note(Self.reply([:]), at: at)
        clock.note(Self.reply(["Date": "yesterday"]), at: at)
        #expect(clock.runsAhead(phoneTime: time.addingTimeInterval(600), at: at))
    }
}
