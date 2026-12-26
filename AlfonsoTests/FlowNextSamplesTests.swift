import Foundation
import Testing
@testable import Alfonso

/// Automations' samples of tag `flows-phone-v1.13`: every row says
/// what a person may do with it (`allowed_actions`), and a phone may pause and
/// resume.
struct FlowNextSamplesTests {
    private static let folder = FlowSamples.folder.deletingLastPathComponent()
        .appendingPathComponent("flows-phone-v1.13")

    private static func names(_ prefix: String) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path)
            .filter { $0.hasPrefix(prefix) && $0 != "overview-watch.json" }.sorted()
    }

    private static func served(_ name: String, method: FedOperation) throws -> (data: Data, object: [String: Any]) {
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: folder.appendingPathComponent(name)))
        let body = try JSONSerialization.data(withJSONObject: ["result": object])
        return (try FedManagementClient.decodeReply(body: body, method: method.rawValue), try #require(object as? [String: Any]))
    }

    @Test func everyListAndPageStillReads() throws {
        let overviews = try Self.names("overview"), details = try Self.names("details")
        #expect(overviews.count == 16 && details.count == 15)
        for name in overviews {
            let (data, object) = try Self.served(name, method: .flowOverview)
            let rows = try #require(object["flows"] as? [[String: Any]])
            #expect(try JSONDecoder().decode(FlowOverview.self, from: data).flows.map(\.flowId)
                    == rows.compactMap { $0["flow_id"] as? String }, "\(name)")
        }
        for name in details {
            let (data, object) = try Self.served(name, method: .flowDetails)
            let flow = try #require(object["flow"] as? [String: Any] ?? object)
            #expect(try FlowDetails(reply: data).flow.flowId == flow["flow_id"] as? String, "\(name)")
        }
        for name in try Self.names("templates") {
            _ = try JSONDecoder().decode(FlowTemplates.self, from: Self.served(name, method: .flowTemplates).data)
        }
    }
}
