import Foundation
import Testing
@testable import Alfonso

@MainActor
struct GrantAnswerRoutingTests {
    private typealias Object = [String: Any]

    private func recording(_ version: String) throws -> Object {
        let path = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/grant-card-\(version)/cases.json")
        return try #require(JSONSerialization.jsonObject(with: Data(contentsOf: path)) as? Object)
    }

    private func phone(_ name: String = "use-one-repository", version: String = "v2.3") throws -> Object {
        let cases = try #require(try recording(version)["cases"] as? [Object])
        return try #require(cases.first { $0["case"] as? String == name })
    }

    private func pending(_ sample: Object) throws -> Object {
        let get = try #require(sample["get"] as? Object)
        let reply = try #require(get["reply"] as? Object)
        return try #require(reply["result"] as? Object)
    }

    private func body(_ value: Any) throws -> ConfigConsentClient.Reply {
        .body(try JSONSerialization.data(withJSONObject: value))
    }

    @Test func bellUsesTheVerifiedPermissionInsteadOfTheServedTitle() throws {
        var wire = try pending(phone("use-mixed"))
        wire["title"] = "Not the title"
        wire["prompt"] = "Not the question"
        let record = try ElicitationRecord(wire: wire)
        let summary = ElicitationScreen.attentionSummary(record, directory: AgentCreatureDirectory(),
            members: SecretVaultMembers(memberIDs: []), computerNames: ["Studio", "Laptop"])
        #expect(summary.asker == "Service Connections asks")
        let rows = try #require(record.permissionCard).rows
        try #require(rows.count > 1)
        #expect(summary.title == "Allow this access? \(rows.count) permissions.")
        #expect(summary.question == nil && summary.expiresAtMs == record.expiresAtMs)
    }

    @Test func onlyADeviceRequestsBothKindsOfPermissionCard() async throws {
        let grouped = try phone("use-mixed")
        let wire = try pending(grouped)
        let client = ConfigConsentClient()
        await client.script(.consentListPending, try body(["result": ["records": [], "revision": "empty"]]))
        await client.script(.consentGet, try body(["result": wire]))
        _ = try await client.pendingConsents()
        _ = try await client.elicitation(id: #require(wire["elicitationId"] as? String))
        let reads = await client.requests
        try #require(reads.map(\.method) == [FedOperation.consentListPending.rawValue, FedOperation.consentGet.rawValue])
        let list = try #require(grouped["list"] as? Object)
        let params = try #require(list["params"] as? Object)
        let features = try #require(params["clientFeatures"] as? [String])
        try #require(Set(features) == ["grant-card", "grant-card-groups"])
        // A card with saved keys, with several records or with a choice of how long needs its own feature in every read.
        for flag in features + ["grant-card-secrets", "grant-card-batch", "grant-card-alternatives"] {
            #expect(CingulateClientFeatures.device.filter { $0 == flag }.count == 1)
        }
        for read in reads {
            let declared = try #require(read.params["clientFeatures"] as? [String])
            #if targetEnvironment(simulator)
            #expect(declared == ["option-group", "served-time"])
            #else
            #expect(declared == CingulateClientFeatures.device + ["transient-preview", "transient-preview-once"])
            #endif
        }
        #expect(await client.calls(.consentAnswer).isEmpty)
    }
}
