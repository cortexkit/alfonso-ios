import Foundation
import Testing
import UIKit
import UserNotifications
@testable import Alfonso

enum NotificationTapWiringTestsHelpers {
    static func source(_ relativePath: String) throws -> String {
        let url = TestFolders.repository
            .appendingPathComponent(relativePath)
        return try String(contentsOf: url, encoding: .utf8)
    }
}
