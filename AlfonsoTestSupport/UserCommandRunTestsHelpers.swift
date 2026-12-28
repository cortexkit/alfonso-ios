import Foundation
import SubcFed
import Testing
@testable import Alfonso

@MainActor
enum UserCommandRunTestsHelpers {
    static let flushAvailable = #"{"version":"flush-v1","available":true,"effect":"Lands queued drops","facts":[{"label":"Queued drops","value":3.0,"noun":"parts"}]}"#

    static let flushAvailableAgain = #"{"version":"flush-v2","available":true,"effect":"Lands queued drops","facts":[{"label":"Queued drops","value":4.0,"noun":"parts"}]}"#
}
