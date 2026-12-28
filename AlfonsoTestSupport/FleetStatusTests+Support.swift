import Foundation
import Testing
import UIKit
@testable import Alfonso

enum FleetStatusSamples {
    static let fixtures = TestFolders.fixtures
    static func watch(_ name: String) throws -> Data {
        try Data(contentsOf: fixtures.appendingPathComponent("phone-watch-v1/fleet.status_watch/\(name).json"))
    }
    static func object(_ name: String) throws -> [String: Any] {
        try JSONSerialization.jsonObject(with: Data(contentsOf: fixtures.appendingPathComponent("fleet-two-call-v3/\(name).json"))) as! [String: Any]
    }
    static func data(_ object: Any) throws -> Data { try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) }
    static func canonical(_ data: Data) throws -> Data {
        try self.data(JSONSerialization.jsonObject(with: data))
    }
}

enum ChatStartSamples {
    static let failedText = "Couldn't start its chat. A capability this Fonso's persona requires isn't served by any module on this computer, so its plan can't be built. The team-rules module offers it but doesn't answer right now. It's tried again automatically."

    static var failed: [String: Any] {
        ["state": "failed", "code": "start_failed", "retrying": true, "text": failedText,
         "detail": "A capability this Fonso's persona requires isn't served by any module on this computer, so its plan can't be built. The team-rules module offers it but doesn't answer right now."]
    }
}
