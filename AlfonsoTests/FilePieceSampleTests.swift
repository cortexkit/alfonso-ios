import Foundation
import Testing
@testable import Alfonso

/// Agent Coordination's recorded `operator.file_read_range`: the pieces of one
/// file and each refusal. The recording is a preview (`-pretag`) that the
/// service may still change, so `project.yml` doesn't pin it.
struct FilePieceSampleTests {
    private static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/operator-file-read-v1.1")

    private static func sample(_ name: String) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(
            with: Data(contentsOf: folder.appendingPathComponent("\(name).json"))) as? [String: Any])
    }

    /// Serves one recorded piece or refusal and keeps the request.
    private actor Recorded: ManagementClient {
        let answer: Result<Data, ManagementCallError>
        private(set) var method: String?
        private(set) var params: [String: any Sendable] = [:]

        init(_ answer: Result<Data, ManagementCallError>) { self.answer = answer }

        func call(method: String, params: [String: any Sendable]) async throws -> Data {
            (self.method, self.params) = (method, params)
            return try FedManagementClient.decodeReply(body: answer.get(), method: method)
        }
    }

    private static func read(_ sample: [String: Any], from client: Recorded) async throws -> Data {
        let params = try #require((sample["request"] as? [String: Any])?["params"] as? [String: Any])
        return try await client.fileReadRange(
            path: #require(params["path"] as? String),
            ArtifactByteRange(offset: #require(params["offset"] as? Int), length: #require(params["length"] as? Int)),
            sha256: #require(params["sha256"] as? String))
    }

    @Test(arguments: ["range-first-piece", "range-second-piece", "range-last-short-piece", "range-end-of-file"])
    func aPieceIsItsBytes(name: String) async throws {
        let sample = try Self.sample(name), body = try #require(sample["body"] as? [String: Any])
        let bytes = try Data(contentsOf: Self.folder.appendingPathComponent(#require(body["file"] as? String)))
        let client = Recorded(.success(bytes))
        #expect(try await Self.read(sample, from: client) == bytes)
        let request = try #require(sample["request"] as? [String: Any])
        #expect(await client.method == request["method"] as? String)
        #expect(await NSDictionary(dictionary: client.params) == NSDictionary(dictionary: try #require(request["params"] as? [String: Any])))
    }

    /// Every refusal ends the read under its own code. Only a file that has
    /// changed is read again, which `DocumentReadVectorTests` covers.
    @Test func everyRefusalKeepsItsCode() async throws {
        let names = try FileManager.default.contentsOfDirectory(atPath: Self.folder.path)
            .filter { $0.hasPrefix("range-refusal-") }.map { String($0.dropLast(5)) }.sorted()
        #expect(names.count == 11)
        var codes: Set<String> = []
        for name in names {
            let sample = try Self.sample(name), reply = try #require(sample["reply"] as? [String: Any])
            let code = try #require(reply["code"] as? String)
            let client = Recorded(.failure(ManagementCallError(message: reply["message"] as? String ?? "", code: code)))
            await #expect("\(name)") { try await Self.read(sample, from: client) } throws: { $0.managementCode == code }
            codes.insert(code)
        }
        #expect(codes.isSuperset(of: ["file_changed", "file_missing", "file_too_large", "path_denied", "range_too_large"]))
    }
}
