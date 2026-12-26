import Foundation
import Testing
@testable import Alfonso

struct ToolVersionSamplesTests {
    private static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/phone-reader-tool-versions-v6")
    private static let samplePin = "tp2:bash:a01c778c12f0cec0590c938ca0c5f24a72e6bc54342935ce61a6b0595828482b:2"

    @MainActor @Test func aVersionedPinSurvivesTheDecodeAndTheKeptFile() async throws {
        let page = try Self.page()
        let call = try #require(page.messages.flatMap(\.toolCalls).first)
        let pin = try #require(call.schemaPin)
        #expect(pin.utf8.elementsEqual(Self.samplePin.utf8))
        let entry = try #require(ChatTranscriptFixture.entries(of: page.messages).first { $0.kind == .call })
        #expect(entry.message.toolCalls.first?.schemaPin == pin)

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("designs.json")
        var cache = ToolDisplayCache()
        _ = try cache.mergeViews(Self.reply("02-views", .displayViews), requested: [pin])
        let view = try #require(cache.views[pin])
        ToolDesignCopies(file: file).keep(cache)
        #expect(await ChatScreenSupport.eventually { FileManager.default.fileExists(atPath: file.path) })
        #expect(ToolDesignCopies(file: file).held.views == [Self.samplePin: view])
    }

    @Test func viewsGrowUnderTheSamePinWithoutRollingBack() throws {
        let page = try Self.page()
        let call = try #require(page.messages.flatMap(\.toolCalls).first)
        let pin = try #require(call.schemaPin)
        var cache = ToolDisplayCache()

        try Self.expectRequest("02-views", .displayViews, ToolDisplayRequest.views([pin]))
        let original = try Self.reply("02-views", .displayViews)
        let unavailable = try cache.mergeViews(original, requested: [pin])
        #expect(unavailable.isEmpty)
        let initial = try #require(cache.views[pin])
        #expect(initial.revision == 1)
        let initialSchema = try Self.recordSchema(initial)
        #expect(initialSchema["revision"] as? Int == 1)
        let initialFields = try #require(initialSchema["fields"] as? [String: String])
        #expect(initialFields == ["exitCode": "integer"])
        #expect(initialSchema["completion_fields"] == nil)

        try Self.expectRequest("04-views-grown", .displayViews,
                               ToolDisplayRequest.views([pin], held: [pin: initial.revision]))
        let grown = try Self.reply("04-views-grown", .displayViews)
        let unavailableAfterGrowth = try cache.mergeViews(grown, requested: [pin])
        #expect(unavailableAfterGrowth.isEmpty)
        let updated = try #require(cache.views[pin])
        #expect(updated.revision == 2)
        let updatedSchema = try Self.recordSchema(updated)
        #expect(updatedSchema["revision"] as? Int == 2)
        #expect(updatedSchema["fields"] as? [String: String] == initialFields)
        #expect(updatedSchema["completion_fields"] as? [String: String] == ["tail": "text_lines"])

        _ = try cache.mergeViews(original, requested: [pin])
        #expect(cache.views == [pin: updated])
    }

    @Test func bothRecordRepliesJoinTheOriginalCallKey() throws {
        let page = try Self.page()
        let call = try #require(page.messages.flatMap(\.toolCalls).first)

        let initial = try Self.joinedCompletion("03-records", for: call)
        #expect(initial["outcome"] as? String == "success")
        #expect(initial["exitCode"] as? Int == 0)
        #expect(initial["durationMs"] as? Int == 61_200)
        #expect(initial["tail"] == nil)

        var updated = try Self.joinedCompletion("05-records-grown", for: call)
        let tail = updated.removeValue(forKey: "tail") as? [[String: String]]
        #expect(tail == [
            ["text": "test result: ok. 12 passed; 0 failed", "tone": "muted"],
        ])
        #expect(try Self.canonicalJSON(updated) == Self.canonicalJSON(initial))
    }

    private static func page() throws -> AgentTranscriptPage {
        AgentTranscriptDecoder.decode(try ToolDisplayWire.object(reply("01-page", .sessionTranscriptPage)))
    }

    private static func recordSchema(_ view: ToolDisplayView) throws -> [String: Any] {
        let object = try ToolDisplayWire.object(Data(view.json.utf8))
        return try #require(object["recordSchema"] as? [String: Any])
    }

    private static func joinedCompletion(_ file: String, for call: AgentToolCall) throws -> [String: Any] {
        let records = ToolCallRecordsReply.decode(try ToolDisplayWire.object(reply(file, .recordedObjects)))
        return try joinedCompletion(for: call, records: records)
    }

    private static func joinedCompletion(for call: AgentToolCall, records: ToolCallRecordsReply) throws -> [String: Any] {
        let input = try #require(ToolCallTemplateInput.row(for: call, records: records))
        let view = try ToolDisplayWire.object(Data(input.view.utf8))
        return try #require(view["completion"] as? [String: Any])
    }

    private static func expectRequest(_ file: String, _ operation: FedOperation,
                                      _ params: [String: any Sendable]) throws {
        let expected = try JSONSerialization.jsonObject(with: data(file + ".request.json"))
        let actual: [String: Any] = ["method": operation.rawValue, "params": params]
        #expect(try canonicalJSON(actual) == canonicalJSON(expected), "\(file) request differs from the sample")
    }

    private static func canonicalJSON(_ object: Any) throws -> Data {
        try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
    }

    private static func reply(_ file: String, _ operation: FedOperation) throws -> Data {
        try FedManagementClient.decodeReply(body: data(file + ".json"), method: operation.rawValue)
    }

    private static func data(_ file: String) throws -> Data {
        try Data(contentsOf: folder.appendingPathComponent(file))
    }
}

extension ToolVersionSamplesTests {
    /// The maker of a tool can add fields to a call that is over. The record
    /// that says them comes with the chat, and until then the call keeps the
    /// one it has.
    @MainActor @Test func aGrownViewKeepsTheHeldRecordUntilTheFullerOneComes() async throws {
        func records(_ file: String) throws -> [String: ToolCallRecord] {
            ToolCallRecordsReply.decode(try ToolDisplayWire.object(Self.reply(file, .recordedObjects))).calls
        }
        func enqueue(_ file: String, on client: ToolDisplayFake) async throws {
            await client.enqueueBody(String(decoding: try Self.data(file + ".json"), as: UTF8.self), for: .displayViews)
        }
        let call = try #require(Self.page().messages.flatMap(\.toolCalls).first)
        let pin = try #require(call.schemaPin)
        let client = ToolDisplayFake()
        let store = ToolDisplayStore(client: client, harness: "opencode2", session: "ses_head")
        store.updateShownCalls([call])
        store.setOnScreen(true)
        defer { store.setOnScreen(false) }
        try await enqueue("02-views", on: client)
        await store.refresh()
        #expect(store.view(for: pin)?.revision == 1)
        store.receive(records: try records("03-records"))
        let initial = try Self.joinedCompletion(for: call, records: store.cache.recordsReply)
        #expect(initial["tail"] == nil)

        try await enqueue("04-views-grown", on: client)
        await store.refresh()
        #expect(store.view(for: pin)?.revision == 2)
        let held = try Self.joinedCompletion(for: call, records: store.cache.recordsReply)
        #expect(try Self.canonicalJSON(held) == Self.canonicalJSON(initial))
        store.receive(records: try records("05-records-grown"))
        let updated = try Self.joinedCompletion(for: call, records: store.cache.recordsReply)
        #expect(updated["tail"] as? [[String: String]] == [
            ["text": "test result: ok. 12 passed; 0 failed", "tone": "muted"],
        ])
    }
}
