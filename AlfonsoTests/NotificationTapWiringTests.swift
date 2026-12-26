import Foundation
import Testing
import UIKit
import UserNotifications
@testable import Alfonso

/// Guards the notification delegate's launch and publication wiring.
struct NotificationTapWiringTests {
    static func source(_ relativePath: String) throws -> String {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent(relativePath)
        return try String(contentsOf: url, encoding: .utf8)
    }

    /// Something is listening when iOS delivers a tap.
    ///
    /// iOS sends the tap to the notification centre's delegate, and an unset
    /// delegate is not an error — the tap is simply delivered nowhere.
    @Test func theAppListensForNotificationTaps() throws {
        let delegate = try Self.source("Alfonso/Push/PushAppDelegate.swift")
        #expect(delegate.contains("UNUserNotificationCenterDelegate"),
                "nothing conforms to the notification delegate, so taps reach no code")
        #expect(delegate.contains("UNUserNotificationCenter.current().delegate = self"),
                "the delegate is never assigned, so iOS has nobody to deliver a tap to")
        #expect(delegate.contains("didReceive response"),
                "the tap callback is not implemented")
    }

    /// The tap publishes the ask id the extension decrypted.
    @Test func theTapPublishesTheAskID() throws {
        let delegate = try Self.source("Alfonso/Push/PushAppDelegate.swift")
        #expect(delegate.contains("PushPayloadKeys.askID"),
                "the tap handler never reads the ask id the extension wrote")
        #expect(delegate.contains("PushRegistrationReport.shared.enqueueTap(routing)"),
                "the tap is read and then dropped, so nothing can route it")
    }

    /// The delegate is installed at launch.
    ///
    /// A tap can start the app cold, so the delegate must be attached before any
    /// tap can be delivered rather than when some screen happens to appear.
    @MainActor @Test func theDelegateIsAttachedAtLaunch() throws {
        let delegate = try #require(UIApplication.shared.delegate as? PushAppDelegate)
        #expect(UNUserNotificationCenter.current().delegate === delegate)
    }
}
