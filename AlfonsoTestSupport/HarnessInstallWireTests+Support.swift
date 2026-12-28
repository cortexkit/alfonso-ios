import CryptoKit
import Foundation
import SubcFed
import Testing
@testable import Alfonso

/// Third-Party Harnesses' recorded replies, read the way a live reply is: through
/// `FedManagementClient.decodeReply` and then the app's own decoder.
struct HarnessInstallSamples {
    static let desktop = HarnessInstallSamples("thalamus-harness-install-v1.2")
    /// The same with a person's own OpenCode 2 and Pi, which CortexKit takes into use.
    static let own = HarnessInstallSamples("thalamus-harness-install-v1.5")

    let folder: URL

    init(_ name: String) {
        folder = TestFolders.fixtures.appendingPathComponent("\(name)")
    }

    enum Reply {
        case body(Data)
        case refusal(FedFailure)
    }

    func names() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path)
            .filter { $0.hasSuffix(".reply.json") }.map { String($0.dropLast(".reply.json".count)) }.sorted()
    }

    func data(_ file: String) throws -> Data { try Data(contentsOf: folder.appendingPathComponent(file)) }

    func params(_ name: String) throws -> NSDictionary {
        try #require(try JSONSerialization.jsonObject(with: data("\(name).params.json")) as? NSDictionary)
    }

    func reply(_ name: String, to operation: FedOperation) throws -> Reply {
        let bytes = try data("\(name).reply.json")
        let object = try #require(try JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        if let code = object["code"] as? String {
            let detail = try object["detail"].map {
                try JSONDecoder().decode(FedJSONValue.self, from: JSONSerialization.data(withJSONObject: $0))
            }
            return .refusal(.moduleError(code: code, message: object["message"] as? String, detail: detail))
        }
        return .body(try FedManagementClient.decodeReply(body: bytes, method: operation.rawValue))
    }

    func body(_ name: String, to operation: FedOperation) throws -> Data {
        guard case .body(let data) = try reply(name, to: operation) else {
            throw ManagementCallError(message: "\(name) is a refusal")
        }
        return data
    }

    func rows(_ name: String) throws -> [HarnessProgram: ProgramRow] {
        try HarnessInstallReplies.status(body(name, to: .harnessStatus))
    }

    func row(_ name: String, _ program: HarnessProgram = .claudeCode) throws -> ProgramRow {
        try #require(try rows(name)[program])
    }

    /// The files that don't match their recorded sum, and how many were checked.
    func checkSums() throws -> (checked: Int, wrong: [String]) {
        let lines = String(decoding: try data("SHA256SUMS"), as: UTF8.self).split(separator: "\n")
        let wrong = try lines.compactMap { line -> String? in
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            try #require(parts.count == 2)
            let digest = SHA256.hash(data: try data(String(parts[1]))).map { String(format: "%02x", $0) }.joined()
            return digest == String(parts[0]) ? nil : String(parts[1])
        }
        return (lines.count, wrong)
    }
}
