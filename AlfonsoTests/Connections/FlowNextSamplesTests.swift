import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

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

    private static func served(_ name: String, method: FedOperation, in folder: URL = folder) throws -> (data: Data, object: [String: Any]) {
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
            let (data, object) = try Self.served(name, method: .flowTemplates)
            let rows = try #require(object["templates"] as? [[String: Any]])
            #expect(try JSONDecoder().decode(FlowTemplates.self, from: data).templates.map(\.name) == rows.compactMap { $0["name"] as? String }, "\(name)")
        }
    }

    /// A limit is a number for a whole number and a text such as "5m" for a duration.
    @Test func aTemplateWithADurationKeepsTheWholeList() throws {
        let folder = Self.folder.deletingLastPathComponent().appendingPathComponent("flows-phone-v1.15-pretag")
        let templates = try JSONDecoder().decode(FlowTemplates.self, from: Self.served("templates.json", method: .flowTemplates, in: folder).data).templates
        #expect(templates.map(\.name) == ["phone-persona", "phone-template", "synthetic-self"])
        #expect(templates.last?.params.map(\.title) == ["Check every"])
    }

    /// A reminder is named by the first words of its note, a watch by what it watches, and both keep their kind and settings.
    @Test func copiesOfOneTemplateHaveNamesOfTheirOwn() throws {
        let folder = Self.folder.deletingLastPathComponent().appendingPathComponent("flows-phone-v1-instance-titles")
        let overview = try JSONDecoder().decode(FlowOverview.self, from: Self.served("overview-instance-titles.json", method: .flowOverview, in: folder).data)
        #expect(overview.unreadable == 0)
        func name(_ flow: FlowSummary) -> String { FlowPresentation.name(flow, template: nil, dates: FlowDateText(now: Date(timeIntervalSince1970: 1_777_593_600), zoneID: "Europe/Madrid")) }
        #expect(overview.flows.map(name).sorted() == [
            "Email the team", "Order replacement filters", "Watch a pull request, issue or release", "example/lanterns issue #42"])
        let details = try FlowDetails(reply: Self.served("details-reminder.json", method: .flowDetails, in: folder).data)
        #expect(name(details.flow) == "Order replacement filters")
    }
}
