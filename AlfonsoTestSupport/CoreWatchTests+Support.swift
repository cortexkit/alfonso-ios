import CryptoKit
import Foundation
import Testing
@testable import Alfonso

/// The prefrontal service's watch samples (git tag `phone-watch-v1.11` in the
/// prefrontal repository, where the prefrontal service is built), one
/// folder per operation, read from their source folder rather than the test
/// bundle.
enum CoreWatchVectors {
    static let root = TestFolders.fixtures
        .appendingPathComponent("phone-watch-v1")

    static func data(_ file: String) throws -> Data {
        try Data(contentsOf: root.appendingPathComponent(file))
    }

    static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
