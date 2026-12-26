import CryptoKit
import Foundation
import Testing
@testable import Alfonso

@MainActor struct CarriedToolCardsTests {
    private let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/phone-reader-carried-cards-v1")

    @Test func theSamplesMatchTheirPin() throws {
        let sums = try data("SHA256SUMS")
        #expect(digest(sums) == "14560aa1fb4edb35dd70b9ebd38294155580d5e93b25c0ca637eaa370641a734")
        #expect(try digest(data("README.md")) == "8a353eb51af6934637138ecd4e695c0b108d233b95d0fc0345b97d88bf615653")
        let lines = String(decoding: sums, as: UTF8.self).split(separator: "\n")
        #expect(lines.count == 10)
        for line in lines {
            let fields = line.split(separator: " ")
            try #require(fields.count == 2)
            let name = String(fields[1])
            #expect(try digest(data(name)) == String(fields[0]), "\(name): sample checksum differs")
        }
    }

    @Test func carriedCallsJoinTheirOwnViewsAndRecordsDespiteReusedModelIDs() throws {
        let page = AgentTranscriptDecoder.decode(try ToolDisplayWire.object(reply("01-page", .sessionTranscriptPage)))
        let calls = page.messages.flatMap(\.toolCalls)
        try #require(calls.count == 4, "01-page: both pairs of echo calls must survive decoding")
        #expect(calls.allSatisfy { $0.name == "echo" })
        #expect(calls.map(\.messageOrdinal) == [3, 3, 6, 6])
        #expect(calls.map(\.callID) == ["a", "b", "a", "b"], "The model IDs are reused in the later turn")
        try #require(calls.map(\.callKey) == ["old-a", "old-b", "old-a-reused", nil])

        let pinBase = "tp2:echo:d2ee6b5c9c4bf2a4aa8bdee274aad01bd71f31674f6ddda9b4b330a2885be18f:"
        let pins = [pinBase + "1", pinBase + "2"]
        #expect(calls.map(\.schemaPin) == [pins[0], pins[1], nil, nil])
        let requestedPins = try #require(requestParams("02-views")["pins"] as? [String])
        #expect(requestedPins == pins)

        var cache = ToolDisplayCache()
        let unavailable = try cache.mergeViews(reply("02-views", .displayViews), requested: Set(requestedPins))
        #expect(unavailable.isEmpty)
        #expect(Set(cache.views.keys) == Set(pins))

        let rowDigest = try insertTemplate("04-template-row", into: &cache)
        let pageDigest = try insertTemplate("05-template-page", into: &cache)
        let requestedKeys = try #require(requestParams("03-records")["callKeys"] as? [String])
        // The recorded request deliberately includes the keyed call with no pin.
        #expect(requestedKeys == calls.compactMap(\.callKey))
        let records = ToolCallRecordsReply.decode(try ToolDisplayWire.object(reply("03-records", .recordedObjects)))
        #expect(Set(records.calls.keys) == ["old-a", "old-b"], "03-records must omit the decoy it was asked for")
        cache.mergeRecords(records, requested: Set(requestedKeys))
        #expect(Set(cache.records.keys) == ["old-a", "old-b"])

        for (index, said) in ["Echoed from this runner", "Echoed from Model Runner"].enumerated() {
            let call = calls[index]
            let pin = try #require(call.schemaPin)
            let view = try #require(cache.views[pin], "\(call.callKey ?? "unkeyed"): no view for \(pin)")
            #expect(view.provider == "fixture-provider" && view.revision == 1)
            #expect(view.row == rowDigest && view.page == pageDigest)
            let input = try #require(ToolCallTemplateInput.row(for: call, records: cache.recordsReply))
            let fields = try #require(ToolCallJSON.decode(input.view) as? [String: Any])
            let record = try #require(fields["record"] as? [String: Any], "\(call.callKey ?? "unkeyed"): no joined record")
            #expect(record["said"] as? String == said, "\(call.callKey ?? "unkeyed"): joined another call's record")
            #expect(record["durationMs"] as? Int == 40)
            #expect(record["outcome"] as? String == "success")
        }

        for call in calls.suffix(2) {
            #expect(call.schemaPin.flatMap { cache.views[$0] } == nil)
            #expect(ToolCallTemplateInput.row(for: call, records: cache.recordsReply) == nil,
                    "\(call.callKey ?? "unkeyed"): must not inherit a card from the earlier model ID")
        }
    }

    private func data(_ name: String) throws -> Data {
        try Data(contentsOf: folder.appendingPathComponent(name))
    }

    private func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func reply(_ name: String, _ operation: FedOperation) throws -> Data {
        try FedManagementClient.decodeReply(body: data(name + ".json"), method: operation.rawValue)
    }

    private func requestParams(_ name: String) throws -> [String: Any] {
        let request = try ToolDisplayWire.object(data(name + ".request.json"))
        return try #require(request["params"] as? [String: Any], "\(name): request parameters missing")
    }

    private func insertTemplate(_ name: String, into cache: inout ToolDisplayCache) throws -> String {
        let digest = try #require(requestParams(name)["digest"] as? String, "\(name): template digest missing")
        try cache.insertTemplate(reply(name, .displayTemplate), digest: digest)
        return digest
    }
}
