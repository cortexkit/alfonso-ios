import Foundation
import SubcFed
import Testing
import UIKit
@testable import Alfonso

/// A recorded set of notices with the records and cards that belong to them,
/// as a chat holds them.
@MainActor struct NoticeSampleSet {
    /// Notices of a made-up module.
    static var modules: Self {
        .init(folder: "phone-reader-notice-records-v6", records: "02-wake-records-with-notices", riding: "04-notices-riding",
              views: "phone-reader-notice-records-v6/05-notice-views")
    }

    /// Notices of background commands, by the module that runs them.
    static var commands: Self {
        .init(folder: "phone-reader-notice-records-aft-v6", records: "02-wake-records-with-notices", riding: "03-notices-riding",
              views: "phone-reader-notice-records-aft-v6/04-notice-views")
    }

    /// The same, where Prefrontal wakes the Fonso for them.
    static var wakes: Self {
        .init(folder: "phone-reader-wake-notice-record-v2", records: "02-wake-records", riding: "04-notices-riding",
              views: "phone-reader-notice-records-aft-v6/04-notice-views")
    }

    let folder: String
    let records: String
    let riding: String
    /// Serves the cards of the set.
    let computer = ChatListComputer()
    let display: ToolDisplayStore

    private nonisolated static let fixtures = TestFolders.fixtures

    private init(folder: String, records: String, riding: String, views: String) {
        self.folder = folder
        self.records = records
        self.riding = riding
        display = ToolDisplayStore(client: computer, harness: "opencode2", session: UUID().uuidString)
        computer.answer(.displayViews) { _ in
            try FedManagementClient.decodeReply(body: Data(contentsOf: Self.fixtures.appendingPathComponent(views + ".json")),
                                                method: FedOperation.displayViews.rawValue)
        }
        let templates = Self.fixtures.appendingPathComponent(views).deletingLastPathComponent()
        computer.answer(.displayTemplate) { params in
            let asked = try #require(ToolCallJSON.encode(params))
            for name in try FileManager.default.contentsOfDirectory(atPath: templates.path)
            where name.contains("-template-") && name.hasSuffix(".request.json") {
                let request = try ToolDisplayWire.object(Data(contentsOf: templates.appendingPathComponent(name)))
                guard ToolCallJSON.encode(try #require(request["params"])) == asked else { continue }
                let reply = templates.appendingPathComponent(name.replacingOccurrences(of: ".request", with: ""))
                return try FedManagementClient.decodeReply(body: Data(contentsOf: reply),
                    method: FedOperation.displayTemplate.rawValue)
            }
            throw ManagementCallError(message: "Not a template of the set", code: "not_found")
        }
    }

    func reply(_ name: String, operation: FedOperation) throws -> Data {
        try FedManagementClient.decodeReply(
            body: Data(contentsOf: Self.fixtures.appendingPathComponent("\(folder)/\(name).json")),
                                            method: operation.rawValue)
    }

    func drawer() -> ChatListDrawer {
        ChatListDrawer(table: ChatLevelsTable.load(), templates: { [display] in await display.noticeTemplates(for: $0) })
    }

    /// One arrival of the set by itself, with its card.
    func message(_ id: String) async throws -> AgentTranscriptMessage {
        let drawing = await ChatListSample.drawing(try entries().filter { $0.id == id }, by: drawer())
        return try #require(drawing.entries.first?.message)
    }

    /// The rows of the set's page, each with what is known of it.
    func entries() throws -> [ChatListSample] {
        let page = try ToolDisplayWire.object(reply("01-page", operation: .sessionTranscriptPage))
        let known = try ToolDisplayWire.object(reply(records, operation: .recordedObjects))
        let calls = try ToolDisplayWire.object(reply(riding, operation: .recordedObjects))["calls"] as? [String: [[String: Any]]]
        let wakes = known["messages"] as? [String: [String: Any]], notices = known["notices"] as? [String: [String: Any]]
        return try #require(page["messages"] as? [[String: Any]]).flatMap { row -> [ChatListSample] in
            let id = try #require(row["messageId"] as? String), text = try #require(row["text"] as? String)
            let number = try #require(row["ordinal"] as? Int)
            func named(_ sample: ChatListSample) -> ChatListSample {
                var sample = sample
                sample.raw["message"] = id
                return sample
            }
            guard row["role"] as? String == "assistant" else {
                var facts: [String: Any] = ["notice": try #require(row["notice"])]
                facts["noticeRecord"] = notices?[id]
                var arrival = named(.arrival(text, message: number, wake: wakes?[id], facts))
                arrival.raw["id"] = id
                return [arrival]
            }
            let tool = try #require((row["parts"] as? [[String: Any]])?.first { $0["type"] as? String == "tool" })
            let key = try #require(tool["callKey"] as? String)
            return [named(.call(try #require(tool["tool"] as? String), message: number,
                input: ["path": "README.md"], ["callKey": key]))]
                + (calls?[key] ?? []).enumerated().map { named(.rode($1, message: number, number: $0)) }
                + [named(.passage(text, message: number, part: 1))]
        }
    }
}
