import Foundation
import Testing
@testable import Alfonso

/// The device token has to leave the phone for a notification to be addressed to
/// it, and nothing else on the device can supply it.
struct DeviceTokenReadbackTests {

    /// The summary keeps reporting a prefix, not the whole token.
    ///
    /// Making the token obtainable elsewhere must not turn the at-a-glance line
    /// into a place a routing address appears by default.
    @Test func theSummaryStillReportsOnlyAPrefix() {
        let token = Data((0..<32).map { UInt8($0) })
        let outcome = PushRegistrationProbe.describe(token: token)
        let summary = outcome.summary

        #expect(summary.contains("32 bytes"))
        #expect(summary.contains("00010203"))
        // The tail must not appear: its presence would mean the whole token is
        // rendered wherever this line is.
        #expect(!summary.contains("1e1f"), "the summary rendered the whole token")
    }

    /// The callback still retains the complete token, but the tester gets a typed status.
    @Test func theTokenIsRetainedButNotDisplayed() throws {
        let delegate = try source("Alfonso/Push/PushAppDelegate.swift")
        #expect(delegate.contains("PushRegistrationReport.shared.deviceTokenHex = hex"), """
            the delegate does not retain the full token, so the only copy is the \
            prefix in the summary and the first push cannot be addressed
            """)

        let facts = try source("Alfonso/Diagnostics/DiagnosticsLocalFacts.swift")
        let notifications = try source("Alfonso/Diagnostics/DiagnosticsNotificationsPage.swift")
        #expect(facts.contains("registration: PushRegistrationReport.shared.outcome"))
        #expect(notifications.contains("switch snapshot.registration"))
        #expect(!facts.contains("deviceTokenHex"))
        #expect(!notifications.contains("deviceTokenHex"))
        #expect(!notifications.contains("tokenPrefix"))
    }

    private func source(_ path: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let contents = try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
        // Guards against the scan passing over a file that moved: an empty read
        // satisfies every `contains` check below by vacuity.
        #expect(!contents.isEmpty, "\(path) is empty or missing")
        return contents
    }
}
