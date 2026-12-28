import Foundation
import Testing
@testable import Alfonso

/// The `summarizer` section samples of Magic Context's pinned app-read set.
enum SummarizerSamples {
    static let directory = MagicContextV10Samples.folder
    static let reference = MagicContextReads.SessionReference(runner: "thalamus-harness", harness: "opencode2", session: "s")

    private static func sample(_ name: String) throws -> [String: Any] {
        let data = try Data(contentsOf: directory.appendingPathComponent(name + ".json"))
        return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    static func reply(_ name: String) throws -> Data {
        let sample = try sample("summarizer-" + name)
        return try FedManagementClient.decodeReply(
            body: JSONSerialization.data(withJSONObject: #require(sample["response"])),
            method: FedOperation.sessionDataRead.rawValue)
    }

    static func watchNotice() throws -> Data {
        let sample = try sample("watch-summarizer-change")
        return try JSONSerialization.data(withJSONObject: #require(sample["response"]))
    }

    static func wireState(_ fields: [String: Any]) throws -> Data {
        try FedManagementClient.decodeReply(
            body: JSONSerialization.data(withJSONObject: ["result": ["row": ["summarizer": fields]]]),
            method: FedOperation.sessionDataRead.rawValue)
    }

    static func presentation(_ data: Data) throws -> SummarizerPresentation {
        let value = try #require(try MagicContextReads.summarizer(data))
        return .init(value: value, formatTime: { ms in
            switch ms {
            case 1799999960000, 1799999920000: "13:08"
            case 1799999990000: "13:10"
            case 1800000030000: "13:14"
            case 1800000060000: "14:30"
            default: "\(ms)"
            }
        })
    }
}
