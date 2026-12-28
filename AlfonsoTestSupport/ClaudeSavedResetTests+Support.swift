import CryptoKit
import Foundation
import SubcFed
import Testing
import UIKit
@testable import Alfonso

enum ClaudeResetSamples {
    static let folder = TestFolders.fixtures
        .appendingPathComponent("quota-phone-v3.1")

    static func data(_ name: String) throws -> Data {
        try Data(contentsOf: folder.appendingPathComponent(name + ".json"))
    }

    static func saved() throws -> QuotaSavedResets {
        try JSONDecoder().decode(QuotaSavedResets.self, from: data("usage-get-row-saved-resets"))
    }

    static func entry() throws -> QuotaEntry {
        // The recorded JSON is the savedResets member, not a whole usage row.
        let row = Data(#"{"provider":"claude","account":"synthetic-claude-account","savedResets":"#.utf8)
            + (try data("usage-get-row-saved-resets")) + Data("}".utf8)
        return try JSONDecoder().decode(QuotaEntry.self, from: row)
    }

    static func refusal(_ name: String) throws -> FedFailure {
        struct Body: Decodable {
            let code: String
            let message: String?
            let detail: FedJSONValue?
        }
        let body = try JSONDecoder().decode(Body.self, from: data(name))
        return .moduleError(code: body.code, message: body.message, detail: body.detail)
    }

    static func defaults() -> UserDefaults {
        UserDefaults(suiteName: "claude-reset-tests-\(UUID().uuidString)")!
    }
}
