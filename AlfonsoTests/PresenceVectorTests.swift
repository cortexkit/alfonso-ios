import CryptoKit
import Foundation
import Testing
@testable import Alfonso

struct PresenceVectorTests {
    static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/presence-v1")

    @Test func sampleManifestAndAllBytesMatchTheProducer() throws {
        let manifest = try Data(contentsOf: Self.folder.appendingPathComponent("SHA256SUMS"))
        #expect(SHA256.hash(data: manifest).map { String(format: "%02x", $0) }.joined()
                == "9bb85e38455bb6cb8ff1c42b294cd3b89081ce48cf11b0c6cedac702ce3ac5aa")
        let lines = String(decoding: manifest, as: UTF8.self).split(separator: "\n")
        #expect(lines.count == 19)
        for line in lines {
            let fields = line.split(whereSeparator: \.isWhitespace)
            let data = try Data(contentsOf: Self.folder.appendingPathComponent(String(fields[1])))
            #expect(SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() == String(fields[0]))
        }
    }

    static func reply(_ name: String) throws -> Data {
        let data = try Data(contentsOf: folder.appendingPathComponent(name + ".json"))
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        return try JSONSerialization.data(withJSONObject: #require(object["response"]))
    }

    @Test func taggedPhoneReplyDecodesThroughTheLiveClient() throws {
        let body = try FedManagementClient.decodeReply(body: Self.reply("report-phone"),
                                                       method: FedOperation.presenceReport.rawValue)
        let receipt = try JSONDecoder().decode(PhonePresenceReceipt.self, from: body)
        #expect(receipt.deviceID == "phone:0123456789abcdef0123456789abcdef")
        #expect(receipt.expiresAtMilliseconds == 1_700_000_001_000)
    }

    @Test func taggedRefusalsAreReadByCodeNotMessage() throws {
        let samples = ["refuse-device-caller", "refuse-device-computer", "refuse-device-simulator",
                       "refuse-focus", "refuse-shows-inline", "refuse-state", "refuse-ttl-ms", "refuse-read"]
        for sample in samples {
            do {
                _ = try FedManagementClient.decodeReply(body: Self.reply(sample),
                                                       method: FedOperation.presenceReport.rawValue)
                Issue.record("refusal decoded as success: \(sample)")
            } catch let error as ManagementCallError {
                let expected = sample.hasPrefix("refuse-device-") ? "presence_device_not_allowed"
                    : sample == "refuse-read" ? "presence_read_not_allowed" : "invalid_params"
                #expect(error.code == expected)
            }
        }
        let body = Data(#"{"error":{"code":"presence_device_not_allowed","message":"different wording"}}"#.utf8)
        do {
            _ = try FedManagementClient.decodeReply(body: body, method: FedOperation.presenceReport.rawValue)
            Issue.record("refusal decoded as success")
        } catch let error as ManagementCallError {
            #expect(error.code == "presence_device_not_allowed")
        }
    }
}
