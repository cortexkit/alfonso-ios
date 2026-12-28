import CryptoKit
import Foundation
import Network
import SubcFed
import Testing
@testable import Alfonso

enum CapacityWaitSamples {
    static func data(_ name: String) throws -> Data {
        let folder = TestFolders.fixtures
            .appendingPathComponent("phone-reader-capacity-wait-v1")
        return try Data(contentsOf: folder.appendingPathComponent(name))
    }
}

enum AccountWaitSamples {
    static let folder = TestFolders.fixtures
        .appendingPathComponent("phone-reader-account-wait-v2")

    static func data(_ name: String) throws -> Data {
        try Data(contentsOf: folder.appendingPathComponent(name))
    }
}
