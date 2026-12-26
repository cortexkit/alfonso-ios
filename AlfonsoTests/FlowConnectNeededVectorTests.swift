import Foundation
import Testing
@testable import Alfonso

private enum FlowConnectNeededSamples {
    static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/flows-phone-v1-connect-needed")

    static func data(_ name: String) throws -> Data {
        try Data(contentsOf: folder.appendingPathComponent(name))
    }
}

struct FlowConnectNeededVectorTests {
    @Test func recordedFilesMatchTheirPinnedDigests() throws {
        let sums = try FlowConnectNeededSamples.data("SHA256SUMS")
        #expect(FlowSamples.sha256(sums) == "f8b98876363153591ff21eba75ee05477d773f490599033dac75b091829e9d18")
        #expect(FlowSamples.sha256(try FlowConnectNeededSamples.data("README.md"))
                == "54259de1c64a5abbdc92c80ae7b79f46462536118b5f6c0224e3d4d9ca88476a")
        let lines = String(decoding: sums, as: UTF8.self).split(separator: "\n")
        #expect(lines.count == 8)
        var listed: Set<String> = ["SHA256SUMS", "README.md"]
        for line in lines {
            let parts = line.split(separator: " ")
            try #require(parts.count == 2, "unreadable SHA256SUMS line: \(line)")
            let file = String(parts[1])
            #expect(FlowSamples.sha256(try FlowConnectNeededSamples.data(file)) == String(parts[0]), "\(file) differs from SHA256SUMS")
            listed.insert(file)
        }
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: FlowConnectNeededSamples.folder.path)) == listed)
    }

    @Test(arguments: [
        "overview-first-waiting.json",
        "overview-update-waiting.json",
        "overview-deadline.json",
        "overview-granted-mid-wait.json",
        "overview-two-connections-one-granted.json",
        "overview-bound-unavailable.json",
        "overview-replacement-attempt.json",
        "details-update-waiting.json"
    ])
    func recordedReplyDecodesWithoutRefusal(_ name: String) throws {
        let method: FedOperation = name.hasPrefix("details-") ? .flowDetails : .flowOverview
        let record = try #require(JSONSerialization.jsonObject(with: FlowConnectNeededSamples.data(name)) as? [String: Any])
        let request = try #require(record["request"] as? [String: Any])
        #expect(request["method"] as? String == method.rawValue)
        let response = try #require(record["response"])
        let reply = try FedManagementClient.decodeReply(body: JSONSerialization.data(withJSONObject: response), method: method.rawValue)
        if method == .flowDetails {
            _ = try FlowDetails(reply: reply)
        } else {
            let overview = try JSONDecoder().decode(FlowOverview.self, from: reply)
            #expect(overview.flows.count == 1)
        }
    }
}
