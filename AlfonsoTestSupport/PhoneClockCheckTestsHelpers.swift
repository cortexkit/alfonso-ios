import Foundation
import Testing
@testable import Alfonso

enum PhoneClockCheckTestsHelpers {
    static func reply(at time: Date) -> URLResponse {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = TimeZone(identifier: "UTC")
        format.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return reply(["Date": format.string(from: time).replacingOccurrences(of: "UTC", with: "GMT")])
    }

    static func reply(_ headers: [String: String]) -> URLResponse {
        HTTPURLResponse(url: URL(string: "https://example.org")!, statusCode: 200, httpVersion: nil, headerFields: headers)!
    }
}
