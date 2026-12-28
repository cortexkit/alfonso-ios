import Foundation
import SubcFed
import Testing
@testable import Alfonso

enum CausesBesideTestsHelpers {
    static let fixtures = SignedSample.fixtures

    static func json(_ file: String) throws -> Any { try JSONSerialization.jsonObject(with: Data(contentsOf: fixtures.appendingPathComponent(file))) }

    static func object(_ file: String) throws -> [String: Any] { try #require(try json(file) as? [String: Any], "\(file)") }

    static func data(_ value: Any) throws -> Data { try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .fragmentsAllowed]) }

    /// The same answer as an older module gives it. A `detail` that held nothing but causes wasn't there.
    static func withoutCauses(_ value: Any) -> Any {
        if let list = value as? [Any] { return list.map(withoutCauses) }
        guard let object = value as? [String: Any] else { return value }
        var kept = object.filter { $0.key != "causes" }.mapValues(withoutCauses)
        if object["causes"] == nil, let detail = kept["detail"] as? [String: Any], detail.isEmpty, (object["detail"] as? [String: Any])?["causes"] != nil {
            kept["detail"] = nil
        }
        return kept
    }

    static func unsaid(_ flow: FlowSummary) -> FlowSummary {
        var flow = flow
        flow.causes = nil
        flow.disabled?.causes = nil
        return flow
    }
}
