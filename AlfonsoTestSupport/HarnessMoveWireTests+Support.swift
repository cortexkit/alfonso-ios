import Foundation
import Testing
import UIKit
@testable import Alfonso

enum HarnessMoveSamples {
    static let directory = TestFolders.fixtures
        .appendingPathComponent("harness-switch-app-v1", isDirectory: true)
    static let agentID = "switch-app-head"

    struct Sample {
        let method: String
        let params: Data
        let replies: [Data]
    }

    static func sample(_ name: String, in folder: URL = directory) throws -> Sample {
        let raw = try Data(contentsOf: folder.appendingPathComponent("\(name).json"))
        let root = try #require(JSONSerialization.jsonObject(with: raw) as? [String: Any])
        let request = try #require(root["request"] as? [String: Any])
        let replies = try #require(root["replies"] as? [[String: Any]])
        return Sample(method: try #require(request["method"] as? String),
                      params: try data(try #require(request["params"])), replies: try replies.map(data))
    }

    static func data(_ object: Any) throws -> Data {
        try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }

    static func reply(_ data: Data, method: String) throws -> Data {
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let body = object["code"] == nil ? try self.data(["result": object]) : data
        return try FedManagementClient.decodeReply(body: body, method: method)
    }

    static func record(_ name: String, in folder: URL = directory) throws -> HarnessMoveRecord {
        let sample = try sample(name, in: folder)
        let body = try reply(try #require(sample.replies.first), method: sample.method)
        return try #require(try HarnessMoveWire.status(body))
    }

    static func statusNames(in folder: URL = directory) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted().compactMap {
            guard $0.hasPrefix("status-"), $0.hasSuffix(".json") else { return nil }
            return String($0.dropLast(5))
        }
    }
}

/// Prefrontal's `agent.switch_targets` samples (tag `harness-switch-targets-v1`),
/// copied byte for byte with their `SHA256SUMS` and pinned in project.yml.
enum HarnessMoveTargetSamples {
    static let directory = HarnessMoveSamples.directory.deletingLastPathComponent()
        .appendingPathComponent("harness-switch-targets-v1", isDirectory: true)
    static let names = ["targets-agent-moving", "targets-antigravity-offered", "targets-model-runner",
                        "targets-move-unavailable", "targets-thalamus-opencode2"]
    static let order = ["opencode2", "claude-code", "antigravity", "broca"]

    static func sample(_ name: String) throws -> HarnessMoveSamples.Sample {
        try HarnessMoveSamples.sample(name, in: directory)
    }

    static func options(_ name: String) throws -> [HarnessMoveOption] {
        let sample = try sample(name)
        return try HarnessMoveWire.options(HarnessMoveSamples.reply(try #require(sample.replies.first), method: sample.method))
    }

    private static let openCode = HarnessMoveWords.Destination(harness: "opencode2", runner: "thalamus-harness", title: "OpenCode 2")
    private static let claudeCode = HarnessMoveWords.Destination(harness: "claude-code", runner: "thalamus-harness", title: "Claude Code")
    private static let antigravity = HarnessMoveWords.Destination(harness: "antigravity", runner: "thalamus-harness", title: "Antigravity")
    private static let modelRunner = HarnessMoveWords.Destination(harness: "broca", runner: "broca", title: "Model Runner")

    private static func offered(_ destination: HarnessMoveWords.Destination) -> HarnessMoveWords.TargetRow {
        .init(destination: destination, offered: true, current: false, note: nil)
    }

    private static func refused(_ destination: HarnessMoveWords.Destination, _ note: String,
                                current: Bool = false) -> HarnessMoveWords.TargetRow {
        .init(destination: destination, offered: false, current: current, note: note)
    }

    /// What the sheet shows for each sample, for a Fonso named Lark.
    static let rows: [String: [HarnessMoveWords.TargetRow]] = [
        "targets-thalamus-opencode2": [
            refused(openCode, "Lark already runs on OpenCode 2.", current: true),
            offered(claudeCode), refused(antigravity, "Moving there isn’t supported yet."), offered(modelRunner),
        ],
        "targets-antigravity-offered": [
            refused(openCode, "Lark already runs on OpenCode 2.", current: true),
            offered(claudeCode), offered(antigravity), offered(modelRunner),
        ],
        "targets-model-runner": [
            refused(openCode, "Moving there isn’t supported yet."),
            refused(claudeCode, "Moving there isn’t supported yet."),
            refused(antigravity, "Moving there isn’t supported yet."),
            refused(modelRunner, "Lark already runs on Model Runner.", current: true),
        ],
        "targets-agent-moving": [openCode, claudeCode, antigravity, modelRunner].map {
            Self.refused($0, "Not available right now.")
        },
        "targets-move-unavailable": [
            refused(openCode, "Lark already runs on OpenCode 2.", current: true),
            offered(claudeCode),
            refused(antigravity, "Moving there isn’t supported yet."),
            refused(modelRunner, "Not available on Studio right now. Model Runner isn’t ready for it."),
        ],
    ]
}
