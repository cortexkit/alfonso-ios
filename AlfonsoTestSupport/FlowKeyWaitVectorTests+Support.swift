import Foundation
import Testing
@testable import Alfonso

enum FlowKeyWaitSamples {
    static let folder = TestFolders.fixtures
        .appendingPathComponent("flows-phone-v1-key-wait")

    static func data(_ name: String) throws -> Data {
        try Data(contentsOf: folder.appendingPathComponent(name))
    }

    static func served(_ name: String, method: FedOperation = .flowOverview) throws -> Data {
        let record = try #require(JSONSerialization.jsonObject(with: data(name)) as? [String: Any])
        let request = try #require(record["request"] as? [String: Any])
        #expect(request["method"] as? String == method.rawValue)
        let response = try #require(record["response"])
        return try FedManagementClient.decodeReply(body: JSONSerialization.data(withJSONObject: response), method: method.rawValue)
    }

    static func overviewRow(_ name: String) throws -> FlowSummary {
        let overview = try JSONDecoder().decode(FlowOverview.self, from: served(name))
        try #require(overview.flows.count == 1)
        return try #require(overview.flows.first)
    }

    enum Event: String, CaseIterable {
        case waiting, ended, deadline

        var firstFile: String { "overview-first-\(rawValue).json" }

        var reason: String? {
            switch self {
            case .waiting: nil
            case .ended: "keys_ended"
            case .deadline: "keys_deadline_elapsed"
            }
        }

        var firstLine: String {
            switch self {
            case .waiting: "Waiting for key access"
            case .ended: "Not installed. Access to a required key ended or was refused."
            case .deadline: "Not installed. The time to get key access ran out."
            }
        }

        var updateLine: String {
            switch self {
            case .waiting: "Version 2 is waiting for key access."
            case .ended: "Update not installed. Access to a required key ended or was refused."
            case .deadline: "Update not installed. The time to get key access ran out."
            }
        }
    }
}
