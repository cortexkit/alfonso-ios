import Foundation
import Testing
@testable import Alfonso

struct CatalogSignInTests {
    private typealias Object = [String: Any]
    private let team = "https://example.test/team/mcp"
    private let other = "https://example.test/other/mcp"
    private let notion = "https://mcp.notion.com/mcp"

    @Test func theVaultChecksTheWholeAddress() throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/connect-flow-v1/connect-describe.json")
        let fixture = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? Object)
        let cases = try #require(fixture["cases"] as? [String: Object])
        let sample = try #require(cases["phone_mcp_resources"])
        let request = try #require(CatalogSignIns.Request.batches([team, other, notion, team]).first)
        #expect(request.params as NSDictionary == (try #require(sample["params"] as? NSDictionary)))
        let body = try #require(sample["body"] as? Object)
        let result = try #require(body["result"])
        var report = CatalogSignIns()
        try report.receive(JSONSerialization.data(withJSONObject: result), for: request)
        #expect(report.status(at: team) == .connected)
        #expect(report.status(at: notion) == .connected)
        #expect(report.status(at: other) == .notSignedIn)
        for variant in [team + "/", team.uppercased(), team + "?a", "https://example.test:443/team/mcp"] {
            #expect(report.status(at: variant) == .unknown)
        }
        var partial = CatalogSignIns()
        let onlyOther = try #require(CatalogSignIns.Request.batches([other]).first)
        try partial.receive(JSONSerialization.data(withJSONObject: result), for: onlyOther)
        #expect(partial.status(at: team) == .unknown)
        #expect(partial.status(at: other) == .notSignedIn)
    }

    @Test func browserProvidersNeverOfferAKeyFormRegardlessOfSignInStatus() throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/connect-flow-v1.4/connect-describe.json")
        let fixture = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? Object)
        let cases = try #require(fixture["cases"] as? [String: Object])
        let sample = try #require(cases["phone"])
        let requests = CatalogSignIns.Request.batches([], providers: ["google-workspace", "slack"])
        try #require(requests.count == 1)
        #expect(requests[0].params as NSDictionary == (try #require(sample["params"] as? NSDictionary)))
        let body = try #require(sample["body"] as? Object)
        let result = try JSONSerialization.data(withJSONObject: #require(body["result"]))
        var report = CatalogSignIns()
        try report.receive(result, for: requests[0])
        #expect(report.providers == ["google-workspace": .init(name: "Google Workspace", status: .connected, keyForm: nil),
                                     "slack": .init(name: "Slack", status: .notSignedIn, keyForm: nil)])
        for id in requests[0].providers {
            #expect(report.keyForm(for: id, resource: nil, operationAvailable: true) == nil)
        }
    }

    @Test func keyReadinessComesFromTheRequestedProviderOnly() throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/connect-flow-v1/connect-describe.json")
        let fixture = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? Object)
        let cases = try #require(fixture["cases"] as? [String: Object])
        let sample = try #require(cases["phone_connected"])
        let providers = ["appstoreconnect", "openai", "cursor", "unknown-id", "openai"]
        let requests = CatalogSignIns.Request.batches([], providers: providers)
        try #require(requests.count == 1)
        #expect(requests[0].params as NSDictionary == (try #require(sample["params"] as? NSDictionary)))
        let body = try #require(sample["body"] as? Object)
        let result = try JSONSerialization.data(withJSONObject: #require(body["result"]))
        var report = CatalogSignIns()
        try report.receive(result, for: requests[0])
        #expect(report.providers == ["openai": .init(name: "OpenAI (API Key)", status: .connected, keyForm: nil),
                                     "appstoreconnect": .init(name: "App Store Connect", status: .needsKey,
                                                              keyForm: .appStoreConnect)])
        var limited = CatalogSignIns()
        let onlyUnknown = try #require(CatalogSignIns.Request.batches([], providers: ["cursor"]).first)
        try limited.receive(result, for: onlyUnknown)
        #expect(limited.providers.isEmpty)
    }

    @Test func eachMixedLookupFitsBothLimitsAndRetainsOnlyExactAddresses() {
        let providers = (0..<66).map { "key-\($0)" }
        let addresses = (0..<33).map { team + "/\($0)" }
        let batches = CatalogSignIns.Request.batches(addresses + [team + "/0"], providers: providers + ["mcp"] + providers)
        #expect(batches.map { $0.providers.count } == [32, 32, 4])
        #expect(batches.map { $0.addresses.count } == [32, 1, 0])
        #expect(batches.flatMap(\.addresses) == addresses)
        #expect(batches.flatMap(\.providers).filter { $0 != "mcp" } == providers)
        for batch in batches {
            #expect(batch.providers.contains("mcp") == !batch.addresses.isEmpty)
            #expect((batch.params["resources"] != nil) == !batch.addresses.isEmpty)
        }
    }

    @Test func invalidAddressesNeverJoinTheLookup() {
        let invalid = ["", "word", "ftp://example.test", "http://example.test", "https://", "https:///path",
                       "https://@example.test", "https://a@example.test", "https://example.test:99999",
                       team + "#", team + "#section", team + "\\x", team + " ", team + "\n"]
        let local = ["http://localhost:9000", "http://127.0.0.1", "http://[::1]:8080", team + "?a=1"]
        let valid = local + (0..<60).map { team + "/\($0)" } + [other]
        let batches = CatalogSignIns.Request.batches(invalid + valid + local)
        #expect(batches.map { $0.addresses.count } == [32, 32, 1])
        #expect(batches.flatMap(\.addresses) == valid)
        #expect(CatalogSignIns.Request.batches(invalid).isEmpty)
    }

    @Test func aProviderFlagNeverStandsInForAnAddress() throws {
        let request = try #require(CatalogSignIns.Request.batches([team]).first)
        let provider: Object = ["mode": "browser", "connected": true]
        for value in [Object(), [other:["connected":true]], [team:["connected":1]], [team:["connected":"true"]]] {
            var report = CatalogSignIns()
            let reply: Object = ["providers":["mcp":provider], "resources":value]
            let body = try JSONSerialization.data(withJSONObject: reply)
            try? report.receive(body, for: request)
            #expect(report.status(at: team) == .unknown)
        }
    }
}
