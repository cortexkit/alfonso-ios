import Foundation
import SignedKit
import SubcFed
import Testing
import UIKit
@testable import Alfonso

/// Refusals with the reasons that a computer gives for them, recorded or made up for the test.
enum ReasonSamples {
    /// A code that the shared words don't have, so only the words of its group are there.
    static let unknownPermission = #"{"code":"moon_is_full","group":"permission"}"#
    static let stopping = #"{"code":"module_stopping","group":"wait"}"#
    static let keyRefused = #"{"module":"colliculus","code":"key_refused","group":"sign_in"}"#

    static func object(_ file: String) throws -> [String: Any] {
        let url = SignedSample.fixtures.appendingPathComponent(file)
        return try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any], "\(file)")
    }

    static func detail(_ members: String = "", causes: String...) throws -> FedJSONValue {
        let rest = members.isEmpty ? "" : "," + members
        return try JSONDecoder().decode(FedJSONValue.self, from: Data(#"{"causes":[\#(causes.joined(separator: ","))]\#(rest)}"#.utf8))
    }

    /// `body` is a refusal's `{code, message, detail}`. Without its causes it's what an older computer sends.
    static func error(_ body: [String: Any], withCauses: Bool = true) throws -> FedFailure {
        struct Body: Decodable { let code: String, message: String, detail: FedJSONValue? }
        var body = body
        if !withCauses, var detail = body["detail"] as? [String: Any] {
            detail["causes"] = nil
            body["detail"] = detail.isEmpty ? nil : detail
        }
        let refusal = try JSONDecoder().decode(Body.self, from: JSONSerialization.data(withJSONObject: body))
        return .moduleError(code: refusal.code, message: refusal.message, detail: refusal.detail)
    }

    static func reason(_ causes: String..., module: String) -> RefusalReason {
        RefusalReason(causes: Trouble.Causes(object: Data(#"{"causes":[\#(causes.joined(separator: ","))]}"#.utf8)), module: module)
    }
}
