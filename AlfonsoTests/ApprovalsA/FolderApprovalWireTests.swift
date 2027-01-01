import CryptoKit
import Foundation
import SignedKit
import SubcFed
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

private enum FolderApprovalSampleError: Error { case malformedRecord }

struct FolderApprovalWireTests {
    @Test func confirmedProducerExportMatchesItsManifestAndInventory() throws {
        let folder = FolderApprovalSamples.v18
        let manifest = try Data(contentsOf: folder.appendingPathComponent("SHA256SUMS"))
        #expect(FolderApprovalSamples.sha256(manifest) == "67f722ef8939f505952c06b1c4ecd5986208c1bcb9b7cc163fe8071a38f375f6")
        let lines = String(decoding: manifest, as: UTF8.self).split(separator: "\n")
        #expect(lines.count == 25)
        var listed: Set<String> = []
        for line in lines {
            let parts = line.split(separator: " ")
            #expect(parts.count == 2)
            let digest = try #require(parts.first.map(String.init))
            let name = try #require(parts.last.map(String.init))
            listed.insert(name)
            let bytes = try Data(contentsOf: folder.appendingPathComponent(name))
            #expect(FolderApprovalSamples.sha256(bytes) == digest, "\(name)")
        }
        let actual = Set(try FileManager.default.contentsOfDirectory(atPath: folder.path))
        #expect(actual == FolderApprovalSamples.expectedV18Files)
        #expect(listed.union(["README.md", "SHA256SUMS"]) == actual)
        #expect(FolderApprovalSamples.sha256(try Data(
            contentsOf: folder.appendingPathComponent("approve-confirmed.json")
        )) == "f932efb0bd99aabf7f2d29f98fefa10276025d8a989eb88df44ba84972d6467b")
        #expect(FolderApprovalSamples.sha256(try Data(
            contentsOf: folder.appendingPathComponent("paired-approval-prompts.json")
        )) == "8684e8ed2e16f11d70a579ac17f1bcdc9e837945a5fb5871e2c1954d35085fa4")
    }


    @MainActor @Test func v113EnumerateExampleDecodesThroughTheProductionReplyPath() async throws {
        let record = try FolderApprovalSamples.record("projects-place-v1.13", "list", named: "list")
        #expect(record.method == FedOperation.userScopeInventory.rawValue)
        #expect(try record.paramsObject().isEmpty)
        let client = PretendFolders(try record.servedReply())
        let driver = FolderDriver(languages: ["en"])
        driver.know([.init(key: PretendFolders.key, name: "Orchard", client: client)])
        let visit = driver.open(on: PretendFolders.key)
        try await readTestProgress { driver.page(visit)?.projects.count == 2 }
        let page = try #require(driver.page(visit))
        #expect(page.projects.map { FolderMarkedText.plain($0.name) } == ["Atlas", "Field Notes"])
        #expect(page.projects.map { $0.status.map { CauseText().string($0) } } == ["Approved", nil])
        #expect(page.workspaces.map { FolderMarkedText.plain($0.name) } == ["Studio"])
        #expect(page.workspaces.map { $0.status.map { CauseText().string($0) } } == ["Approved"])
        let fieldNotes = try #require(page.projects.last)
        #expect(FolderMarkedText.plain(fieldNotes.path.flatMap(\.parts)) == "/fixture/notes")
    }

    @Test func recordedApprovalRepliesAndRefusalsUseTheProductionTransport() throws {
        let records = try FolderApprovalSamples.records("projects-place-v1.18", "approve-confirmed")
            .filter { $0.method == FedOperation.projectApproveRootConfirmed.rawValue
                || $0.method == FedOperation.workspaceApproveRootConfirmed.rawValue }
        #expect(records.count == 16)
        for record in records {
            if let refusal = record.replyCode {
                do {
                    _ = try record.servedReply()
                    Issue.record("Expected the recorded refusal to throw: \(record.name)")
                } catch { #expect(error.managementCode == refusal, "\(record.name)") }
            } else {
                let expected = try #require((JSONSerialization.jsonObject(with: record.reply) as? [String: Any])?["result"])
                let result = try JSONSerialization.jsonObject(with: record.servedReply())
                #expect(try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys])
                    == JSONSerialization.data(withJSONObject: expected, options: [.sortedKeys]))
            }
        }
    }

    @Test(arguments: ["root-checked-match-phone", "workspace-checked-expected-root-match-phone",
                      "workspace-checked-expected-root-mismatch-phone"])
    func confirmedWriteVectorsHaveExactIdentityFreeParameters(_ name: String) async throws {
        let record = try FolderApprovalSamples.record("projects-place-v1.18", "approve-confirmed", named: name)
        let client = PretendFolders(Data())
        _ = await RuleManagement.change(client, method: record.method, params: String(decoding: record.params, as: UTF8.self), dispatchAllowed: { true })
        let request = try #require(await client.frames.first)
        #expect(request.method == record.method)
        let wire = try FedManagementClient.wireParams(
            request.params.mapValues { String(decoding: $0, as: UTF8.self) }, harness: "ambient-agent", sessionID: "ambient-session",
            callerDirectory: "/ambient", method: request.method)
        let actual = try JSONDecoder().decode(FedJSONValue.self, from: wire.jsonData())
        let expected = try JSONDecoder().decode(FedJSONValue.self, from: record.params)
        // The entire object must match: no ambient identity fields or new confirmation parameters can be added here.
        #expect(actual == expected)
    }

    @Test func noForbiddenCompleteFolderOperationValueAppearsInProductionSources() throws {
        let root = TestFolders.repository
            .appendingPathComponent("Alfonso")
        let sources = try #require(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" })
        #expect(sources.count > 20)
        let forbidden: Set<String> = [
            "approve_root", "approve_project", "approve_projects",
            "approve_workspace_root", "approve_root_checked", "approve_workspace_root_checked",
        ]
        let literal = try NSRegularExpression(pattern: #""([^"\r\n]*)""#)
        for source in sources {
            let text = try String(contentsOf: source, encoding: .utf8)
            let range = NSRange(text.startIndex..., in: text)
            for match in literal.matches(in: text, range: range) {
                guard let valueRange = Range(match.range(at: 1), in: text) else { continue }
                #expect(!forbidden.contains(String(text[valueRange])), "\(source.lastPathComponent)")
            }
        }
        for operation in FedOperation.allCases {
            #expect(!forbidden.contains(operation.rawValue))
        }
    }
}

// MARK: - Recorded samples

struct FolderApprovalSampleRecord {
    let name: String
    let method: String
    let params: Data
    let reply: Data
    let replyCode: String?

    fileprivate init(_ value: FolderApprovalRawValue) throws {
        guard case let .object(record, _) = value,
              case let .object(request, _)? = record["request"],
              let name = record["case"]?.string,
              let method = request["method"]?.string,
              let params = record["params"] ?? request["params"],
              let reply = record["reply"]
        else { throw FolderApprovalSampleError.malformedRecord }
        self.name = name
        self.method = method
        self.params = params.raw
        self.reply = reply.raw
        struct Code: Decodable { let code: String? }
        replyCode = try JSONDecoder().decode(Code.self, from: reply.raw).code
    }

    func paramsObject() throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: params) as? [String: Any])
    }

    func servedReply() throws -> Data {
        try FedManagementClient.decodeReply(body: reply, method: method)
    }
}

enum FolderApprovalSamples {
    static let fixtures = TestFolders.fixtures
    static let v13 = fixtures.appendingPathComponent("projects-place-v1.13")
    static let v18 = fixtures.appendingPathComponent("projects-place-v1.18")
    static let expectedV18Files: Set<String> = [
        "README.md", "SHA256SUMS", "alfonso-writes.json", "approve-confirmed.json",
        "avatar-version-refusal.json", "catalog-defaults.json", "create-workspace.json",
        "domain-writes.json", "field-notes.json", "folder-writes.json", "get-pack-unknown-project.json", "list.json",
        "pack-request-keys.json", "paired-approval-prompts.json", "paired-folder-approval.json",
        "phone-assignment.json", "phone-creation.json", "plain-folder-approval.json", "project-writes.json", "register-project-id-prefix.json",
        "rootless-default-pack.json", "rootless-explicit-id.json", "rootless-projects.json",
        "rootless-sharing-unavailable.json", "rootless-sharing.json", "shared-folder-removal.json", "shared-repositories.json",
    ]

    static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func records(_ tag: String, _ file: String) throws -> [FolderApprovalSampleRecord] {
        let url = fixtures.appendingPathComponent(tag).appendingPathComponent("\(file).json")
        let data = try Data(contentsOf: url)
        // Validate with Foundation as well as retaining each recorded value's raw bytes.
        _ = try JSONSerialization.jsonObject(with: data)
        var parser = FolderApprovalRawJSONParser(data)
        let value = try parser.parse()
        guard case let .array(records, _) = value else { throw FolderApprovalSampleError.malformedRecord }
        return try records.map(FolderApprovalSampleRecord.init)
    }

    static func record(_ tag: String, _ file: String, named name: String) throws -> FolderApprovalSampleRecord {
        try #require(try records(tag, file).first { $0.name == name })
    }

}

// MARK: - Raw JSON ranges

/// The fixture files contain many exchanges in one array. This small reader
/// retains each value's original bytes so decodeReply sees the recorded reply,
/// not a semantically equivalent object serialized again by the test.
fileprivate enum FolderApprovalRawValue {
    case object([String: FolderApprovalRawValue], raw: Data)
    case array([FolderApprovalRawValue], raw: Data)
    case string(String, raw: Data)
    case scalar(raw: Data)

    var raw: Data {
        switch self {
        case let .object(_, raw), let .array(_, raw), let .string(_, raw), let .scalar(raw): raw
        }
    }

    var string: String? {
        if case let .string(value, _) = self { value } else { nil }
    }
}

fileprivate struct FolderApprovalRawJSONParser {
    private let bytes: [UInt8]
    private var index = 0

    init(_ data: Data) { bytes = Array(data) }

    mutating func parse() throws -> FolderApprovalRawValue {
        whitespace()
        let value = try parseValue()
        whitespace()
        guard index == bytes.count else { throw FolderApprovalSampleError.malformedRecord }
        return value
    }

    private mutating func parseValue() throws -> FolderApprovalRawValue {
        whitespace()
        guard index < bytes.count else { throw FolderApprovalSampleError.malformedRecord }
        switch bytes[index] {
        case 123: return try parseObject()
        case 91: return try parseArray()
        case 34:
            let start = index
            let value = try parseString()
            return .string(value, raw: slice(from: start))
        default:
            let start = index
            while index < bytes.count {
                let byte = bytes[index]
                if byte == 44 || byte == 93 || byte == 125 || isWhitespace(byte) { break }
                index += 1
            }
            guard index > start else { throw FolderApprovalSampleError.malformedRecord }
            return .scalar(raw: slice(from: start))
        }
    }

    private mutating func parseObject() throws -> FolderApprovalRawValue {
        let start = index
        try expect(123)
        whitespace()
        var fields: [String: FolderApprovalRawValue] = [:]
        if consume(125) { return .object(fields, raw: slice(from: start)) }
        while true {
            whitespace()
            let key = try parseString()
            whitespace()
            try expect(58)
            fields[key] = try parseValue()
            whitespace()
            if consume(125) { break }
            try expect(44)
        }
        return .object(fields, raw: slice(from: start))
    }

    private mutating func parseArray() throws -> FolderApprovalRawValue {
        let start = index
        try expect(91)
        whitespace()
        var values: [FolderApprovalRawValue] = []
        if consume(93) { return .array(values, raw: slice(from: start)) }
        while true {
            values.append(try parseValue())
            whitespace()
            if consume(93) { break }
            try expect(44)
        }
        return .array(values, raw: slice(from: start))
    }

    private mutating func parseString() throws -> String {
        let start = index
        try expect(34)
        while index < bytes.count {
            switch bytes[index] {
            case 34:
                index += 1
                return try JSONDecoder().decode(String.self, from: slice(from: start))
            case 92:
                index += 2
            default:
                index += 1
            }
        }
        throw FolderApprovalSampleError.malformedRecord
    }

    private mutating func expect(_ expected: UInt8) throws {
        guard index < bytes.count, bytes[index] == expected else { throw FolderApprovalSampleError.malformedRecord }
        index += 1
    }

    private mutating func consume(_ expected: UInt8) -> Bool {
        guard index < bytes.count, bytes[index] == expected else { return false }
        index += 1
        return true
    }

    private mutating func whitespace() {
        while index < bytes.count, isWhitespace(bytes[index]) { index += 1 }
    }

    private func isWhitespace(_ byte: UInt8) -> Bool {
        byte == 32 || byte == 9 || byte == 10 || byte == 13
    }

    private func slice(from start: Int) -> Data {
        Data(bytes[start..<index])
    }
}
