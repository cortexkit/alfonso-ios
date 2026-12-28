import CryptoKit
import Foundation
import SubcFed
import Testing
@testable import Alfonso

/// insula's samples for two people in one ChatGPT workspace, recorded in its
/// repository at the annotated tag `quota-wire-v4` and copied here byte for
/// byte. The two `usage-get-*` files are `usage.get` reply bodies, one row per
/// person and one merged row; the rest are one seat's saved-reset request,
/// its replies and its two refusals.
enum QuotaPersonSamples {
    static let folder = TestFolders.fixtures
        .appendingPathComponent("quota-wire-v4")
    static let workspace = "workspace-synthetic-shared"
    static let seatA = "person-synthetic-first"
    static let seatB = "person-synthetic-second"

    static func twoSeats() throws -> Data { try data("usage-get-seats.json") }
    static func personUnknown() throws -> Data { try data("usage-get-merged.json") }

    static func data(_ name: String) throws -> Data {
        try Data(contentsOf: folder.appendingPathComponent(name))
    }

    /// A `usage.get` sample as the live client hands it to the Quotas page,
    /// after lifting the reply's `result`.
    static func served(_ body: Data) throws -> Data {
        try FedManagementClient.decodeReply(body: body, method: FedOperation.usageGet.rawValue)
    }

    /// A recorded refusal as the phone's client throws it: insula's code,
    /// message and detail.
    static func refusal(_ name: String) throws -> FedFailure {
        struct Body: Decodable {
            let code: String
            let message: String?
            let detail: FedJSONValue?
        }
        let body = try JSONDecoder().decode(Body.self, from: data(name))
        return FedFailure.moduleError(code: body.code, message: body.message, detail: body.detail)
    }

    static func rows(_ data: Data) throws -> [[String: Any]] {
        let body = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        return try #require(body["result"] as? [[String: Any]])
    }

    static func reply(_ rows: [[String: Any]]) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["completeProviders": ["codex"], "result": rows])
    }
}
