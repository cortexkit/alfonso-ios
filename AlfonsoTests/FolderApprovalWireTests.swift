import CryptoKit
import Foundation
import SubcFed
import Testing
@testable import Alfonso

struct FolderApprovalWireTests {
    @Test func confirmedProducerExportMatchesItsManifestAndInventory() throws {
        let folder = FolderApprovalSamples.v17
        let manifest = try Data(contentsOf: folder.appendingPathComponent("SHA256SUMS"))
        #expect(FolderApprovalSamples.sha256(manifest) == "d5b1c6fc7ae0e7a2fff08b1b240d97ea673bba5f4ac8f93b9a9c6e4c5f793c85")
        let lines = String(decoding: manifest, as: UTF8.self).split(separator: "\n")
        #expect(lines.count == 23)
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
        #expect(actual == FolderApprovalSamples.expectedV17Files)
        #expect(listed.union(["README.md", "SHA256SUMS"]) == actual)
        #expect(FolderApprovalSamples.sha256(try Data(
            contentsOf: folder.appendingPathComponent("approve-confirmed.json")
        )) == "f932efb0bd99aabf7f2d29f98fefa10276025d8a989eb88df44ba84972d6467b")
        #expect(FolderApprovalSamples.sha256(try Data(
            contentsOf: folder.appendingPathComponent("paired-approval-prompts.json")
        )) == "8684e8ed2e16f11d70a579ac17f1bcdc9e837945a5fb5871e2c1954d35085fa4")
    }

    @Test func v113EnumerateExampleDecodesThroughTheProductionReplyPath() throws {
        let record = try FolderApprovalSamples.record("projects-place-v1.13", "list", named: "list")
        #expect(record.method == FedOperation.userScopeInventory.rawValue)
        #expect(try record.paramsObject().isEmpty)
        let inventory = try FolderApprovalInventory.decode(record.servedReply())
        #expect(inventory.projectRows.map(\.displayName) == ["Atlas", "Field Notes"])
        #expect(inventory.projectRows.map(\.status) == [.approved, .unapproved])
        #expect(inventory.workspaceRows.map(\.displayName) == ["Studio"])
        #expect(inventory.workspaceRows.map(\.status) == [.approved])
        let fieldNotes = try #require(inventory.projectRows.last)
        #expect(fieldNotes.displayPath == "/fixture/notes")
        #expect(fieldNotes.target == .project(
            projectID: "pj-notes", root: "/fixture/notes",
            registrationEpoch: "00000000000000000000000000000003"))
    }

    @Test func everyConfirmedMethodExampleUsesTheProductionReplyAndReceiptDecoders() throws {
        let records = try FolderApprovalSamples.records("projects-place-v1.17", "approve-confirmed")
            .filter { $0.method == FedOperation.projectApproveRootConfirmed.rawValue
                || $0.method == FedOperation.workspaceApproveRootConfirmed.rawValue }
        #expect(records.count == 16)
        for record in records {
            let params = try record.paramsObject()
            if let refusal = record.replyCode {
                do {
                    _ = try record.servedReply()
                    Issue.record("Expected the recorded refusal to throw: \(record.name)")
                } catch {
                    #expect(error.managementCode == refusal, "\(record.name)")
                    #expect(!FolderApprovalRefusal.message(for: error).contains(refusal))
                }
                continue
            }
            let served = try record.servedReply()
            if record.method == FedOperation.projectApproveRootConfirmed.rawValue {
                let target = FolderApprovalTarget.project(
                    projectID: "unused",
                    root: try #require(params["root"] as? String),
                    registrationEpoch: try #require(params["expected_registration_epoch"] as? String))
                _ = try FolderApprovalWire.projectReceipt(served, for: target)
            } else {
                let workspaceID = try #require(params["workspaceId"] as? String)
                let fileID = try #require(params["expected_file_id"] as? String)
                // The two same-path records serve the project path instead. The folder of the last ones was renamed.
                let displayedRoot = params["expected_root"] as? String
                    ?? (record.name == "workspace-checked-on-same-path-phone" ? "/fixture/single" : "/fixture/studio")
                let target = FolderApprovalTarget.workspace(
                    workspaceID: workspaceID, fileID: fileID, root: displayedRoot)
                _ = try FolderApprovalWire.workspaceReceipt(served, for: target)
            }
        }
    }

    @Test(arguments: ["root-checked-match-phone", "workspace-checked-expected-root-match-phone",
                      "workspace-checked-expected-root-mismatch-phone"])
    func confirmedWriteVectorsHaveExactIdentityFreeParameters(_ name: String) throws {
        let record = try FolderApprovalSamples.record("projects-place-v1.17", "approve-confirmed", named: name)
        let params = try record.paramsObject()
        let target: FolderApprovalTarget
        if record.method == FedOperation.projectApproveRootConfirmed.rawValue {
            #expect(record.method == "approve_root_confirmed")
            target = .project(
                projectID: "not-sent",
                root: try #require(params["root"] as? String),
                registrationEpoch: try #require(params["expected_registration_epoch"] as? String))
        } else {
            #expect(record.method == "approve_workspace_root_confirmed")
            target = .workspace(
                workspaceID: try #require(params["workspaceId"] as? String),
                fileID: try #require(params["expected_file_id"] as? String),
                root: try #require(params["expected_root"] as? String))
        }
        let request = FolderApprovalWire.request(for: target)
        #expect(request.method == record.method)
        let wire = try FedManagementClient.wireParams(
            request.params, harness: "ambient-agent", sessionID: "ambient-session",
            callerDirectory: "/ambient", method: request.method)
        let actual = try JSONDecoder().decode(FedJSONValue.self, from: wire.jsonData())
        let expected = try JSONDecoder().decode(FedJSONValue.self, from: record.params)
        #expect(actual == expected)
        let object = try #require(JSONSerialization.jsonObject(with: wire.jsonData()) as? [String: Any])
        #expect(Set(object.keys) == Set(params.keys))
        #expect(object["harness"] == nil)
        #expect(object["session"] == nil)
        #expect(object["sessionId"] == nil)
        #expect(object["callerDirectory"] == nil)
        #expect(object["confirm"] == nil)
        #expect(object["actor"] == nil)
        #expect(object["requestKey"] == nil)
        #expect(object["request_key"] == nil)
    }

    @Test func noForbiddenCompleteFolderOperationValueAppearsInProductionSources() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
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

enum FolderApprovalSampleError: Error {
    case malformedRecord
}

enum FolderApprovalSamples {
    static let fixtures = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().appendingPathComponent("Fixtures")
    static let v13 = fixtures.appendingPathComponent("projects-place-v1.13")
    static let v17 = fixtures.appendingPathComponent("projects-place-v1.17")
    static let expectedV17Files: Set<String> = [
        "README.md", "SHA256SUMS", "alfonso-writes.json", "approve-confirmed.json",
        "avatar-version-refusal.json", "catalog-defaults.json", "create-workspace.json",
        "domain-writes.json", "field-notes.json", "folder-writes.json", "get-pack-unknown-project.json", "list.json",
        "pack-request-keys.json", "paired-approval-prompts.json", "paired-folder-approval.json",
        "plain-folder-approval.json", "project-writes.json", "register-project-id-prefix.json",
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

    static var minimalInventory: Data {
        Data(#"{"projects":[{"name":"Project","projectId":"pj-one","roots":["/fixture/project"],"rootRecords":[{"root":"/fixture/project","identity":"bound","registrationEpoch":"00000000000000000000000000000001","approval":{"state":"unapproved","journalSeq":null}}]}],"workspaces":[{"name":"Workspace","workspaceId":"wk-one","root":"/fixture/workspace","fileId":"unix:1:1","approval":{"state":"unapproved","journalSeq":null}}]}"#.utf8)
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

// MARK: - Receipt and refusal tables

extension FolderApprovalWireTests {
    @Test func validReceiptsAcceptRealBooleansAndZeroGenerationWithoutApprovingARow() throws {
        let target = FolderApprovalTarget.project(
            projectID: "pj-one", root: "/fixture/project",
            registrationEpoch: "00000000000000000000000000000001")
        let body = Data(#"{"canonicalRoot":"/fixture/project","generation":0,"noop":true,"registrationEpoch":"00000000000000000000000000000001"}"#.utf8)
        let receipt = try FolderApprovalWire.projectReceipt(body, for: target)
        #expect(receipt.noop)
        #expect(receipt.generation == 0)

        // A receipt, even a valid no-op, does not mutate inventory presentation.
        let inventory = try FolderApprovalInventory.decode(FolderApprovalSamples.minimalInventory)
        let row = try #require(inventory.projectRows.first { $0.target == target })
        #expect(row.status == .unapproved)
        #expect(!row.showsApproved)

        let workspaceTarget = FolderApprovalTarget.workspace(
            workspaceID: "wk-one", fileID: "unix:1:1", root: "/fixture/workspace")
        let workspaceBody = Data(#"{"approval":{"journalSeq":null,"state":"approved"},"generation":0,"noop":true,"root":"/fixture/workspace","workspaceId":"wk-one"}"#.utf8)
        let workspace = try FolderApprovalWire.workspaceReceipt(workspaceBody, for: workspaceTarget)
        #expect(workspace.noop)
        #expect(workspace.generation == 0)
    }

    @Test(arguments: ["0", "1", "\"false\"", "null"])
    func projectReceiptRequiresARealBooleanNoop(_ value: String) {
        let target = FolderApprovalTarget.project(
            projectID: "pj-one", root: "/fixture/project",
            registrationEpoch: "00000000000000000000000000000001")
        let body = Data("{\"canonicalRoot\":\"/fixture/project\",\"generation\":1,\"noop\":\(value),\"registrationEpoch\":\"00000000000000000000000000000001\"}".utf8)
        #expect(throws: (any Error).self) { _ = try FolderApprovalWire.projectReceipt(body, for: target) }
    }

    @Test(arguments: ["-1", "1.5", "true", "\"1\"", "null"])
    func receiptGenerationMustBeANonnegativeInteger(_ value: String) {
        let target = FolderApprovalTarget.project(
            projectID: "pj-one", root: "/fixture/project",
            registrationEpoch: "00000000000000000000000000000001")
        let body = Data("{\"canonicalRoot\":\"/fixture/project\",\"generation\":\(value),\"noop\":false,\"registrationEpoch\":\"00000000000000000000000000000001\"}".utf8)
        #expect(throws: (any Error).self) { _ = try FolderApprovalWire.projectReceipt(body, for: target) }
    }

    @Test func wrongOrUnknownProjectReceiptsStayUnconfirmed() {
        let target = FolderApprovalTarget.project(
            projectID: "pj-one", root: "/fixture/é",
            registrationEpoch: "00000000000000000000000000000001")
        func body(root: String, epoch: String) -> Data {
            Data("{\"canonicalRoot\":\"\(root)\",\"generation\":1,\"noop\":false,\"registrationEpoch\":\"\(epoch)\"}".utf8)
        }
        #expect(throws: FolderApprovalWire.ReceiptError.rootChanged) {
            _ = try FolderApprovalWire.projectReceipt(body(
                root: "/fixture/other", epoch: "00000000000000000000000000000001"), for: target)
        }
        #expect(throws: FolderApprovalWire.ReceiptError.registrationChanged) {
            _ = try FolderApprovalWire.projectReceipt(body(
                root: "/fixture/é", epoch: "00000000000000000000000000000002"), for: target)
        }
        // Swift considers these strings equal; the receipt does not byte-match.
        #expect(throws: FolderApprovalWire.ReceiptError.rootChanged) {
            _ = try FolderApprovalWire.projectReceipt(body(
                root: "/fixture/e\u{301}", epoch: "00000000000000000000000000000001"), for: target)
        }
        #expect(throws: (any Error).self) {
            _ = try FolderApprovalWire.projectReceipt(Data(#"{"canonicalRoot":"/fixture/é","generation":1,"noop":false}"#.utf8), for: target)
        }
    }

    @Test func wrongWorkspaceReceiptIdentityRootOrStateStaysUnconfirmed() {
        let target = FolderApprovalTarget.workspace(
            workspaceID: "wk-one", fileID: "unix:1:1", root: "/fixture/workspace")
        func body(id: String, root: String, state: String) -> Data {
            Data("{\"approval\":{\"state\":\"\(state)\"},\"generation\":1,\"noop\":false,\"root\":\"\(root)\",\"workspaceId\":\"\(id)\"}".utf8)
        }
        #expect(throws: FolderApprovalWire.ReceiptError.workspaceChanged) {
            _ = try FolderApprovalWire.workspaceReceipt(body(
                id: "wk-other", root: "/fixture/workspace", state: "approved"), for: target)
        }
        #expect(throws: FolderApprovalWire.ReceiptError.fileRootChanged) {
            _ = try FolderApprovalWire.workspaceReceipt(body(
                id: "wk-one", root: "/fixture/other", state: "approved"), for: target)
        }
        #expect(throws: FolderApprovalWire.ReceiptError.notApproved) {
            _ = try FolderApprovalWire.workspaceReceipt(body(
                id: "wk-one", root: "/fixture/workspace", state: "unapproved"), for: target)
        }
        #expect(throws: (any Error).self) {
            _ = try FolderApprovalWire.workspaceReceipt(Data(#"{"generation":1,"noop":false}"#.utf8), for: target)
        }
    }

    @Test(arguments: [
        ("operator_approval_stale", FolderApprovalRefusal.stale),
        ("operator_declined", FolderApprovalRefusal.declined),
        ("operator_presence_unavailable", FolderApprovalRefusal.confirmationUnavailable),
        ("operator_confirmation_busy", FolderApprovalRefusal.confirmationUnavailable),
        ("write_not_permitted", FolderApprovalRefusal.refused),
        ("invalid_params", FolderApprovalRefusal.outdated),
        ("unrecognized_definite_refusal", FolderApprovalRefusal.refused),
    ])
    func typedRefusalCodesUseOnlyFixedCopy(_ pair: (String, String)) {
        let errors: [any Error] = [
            ManagementCallError(message: "private producer prose", code: pair.0),
            FedFailure.moduleError(code: pair.0),
        ]
        for error in errors {
            let message = FolderApprovalRefusal.message(for: error)
            #expect(message == pair.1)
            #expect(!message.contains(pair.0))
            #expect(!message.contains("private producer prose"))
        }
    }

    @Test func transportAndDecodeFailuresAreNotTypedRefusals() {
        let errors: [any Error] = [
            FedFailure.disconnected,
            ManagementCallError(message: "operator_declined with private detail", malformedReply: true),
            FolderApprovalSampleError.malformedRecord,
        ]
        for error in errors {
            #expect(error.managementCode == nil)
            #expect(FolderApprovalRefusal.message(for: error) == FolderApprovalRefusal.unconfirmed)
            #expect(!FolderApprovalRefusal.message(for: error).contains("private detail"))
        }
    }
}

// MARK: - Offers and selected-computer reads

extension FolderApprovalWireTests {
    @MainActor @Test func eachNewMethodNeedsItsOwnPositiveInjectedOffer() async throws {
        let projectMethod = FedOperation.projectApproveRootConfirmed.rawValue
        let workspaceMethod = FedOperation.workspaceApproveRootConfirmed.rawValue
        for offered in [Set<String>([projectMethod]), [workspaceMethod], []] {
            let client = FolderApprovalTestClient(inventory: FolderApprovalSamples.minimalInventory)
            let model = FolderApprovalModel(client: client, offerCheck: { _, operation in
                offered.contains(operation.rawValue)
            })
            await model.refresh()
            #expect(model.state == .loaded)
            let project = try #require(model.projectRows.first)
            let workspace = try #require(model.workspaceRows.first)
            let projectAction = model.action(for: project)
            let workspaceAction = model.action(for: workspace)
            if offered.contains(projectMethod) {
                #expect(projectAction == .approve(try #require(project.target)))
            } else {
                #expect(projectAction == .unavailable)
                #expect(model.message(for: projectAction) == FolderApprovalModel.unavailableMessage)
            }
            if offered.contains(workspaceMethod) {
                #expect(workspaceAction == .approve(try #require(workspace.target)))
            } else {
                #expect(workspaceAction == .unavailable)
                #expect(model.message(for: workspaceAction) == FolderApprovalModel.unavailableMessage)
            }
            #expect(await client.writes.isEmpty)
            #expect(await client.calls.map(\.method) == [FedOperation.userScopeInventory.rawValue])
            #expect(await client.calls.first?.parameterKeys.isEmpty == true)
        }
    }

    @MainActor @Test func legacyOnlyOffersNeverEnableApproveOrWrite() async throws {
        let client = FolderApprovalTestClient(inventory: FolderApprovalSamples.minimalInventory)
        let oldOnly: Set<String> = ["approve_root_checked", "approve_workspace_root_checked"]
        let model = FolderApprovalModel(client: client, offerCheck: { _, operation in
            oldOnly.contains(operation.rawValue)
        })
        await model.refresh()
        #expect(model.action(for: try #require(model.projectRows.first)) == .unavailable)
        #expect(model.action(for: try #require(model.workspaceRows.first)) == .unavailable)
        #expect(model.offered.isEmpty)
        #expect(await client.writes.isEmpty)
    }

    @MainActor @Test func nonLiveClientsNeverUseOptimisticAvailabilityAsAnOffer() async throws {
        let client = FolderApprovalTestClient(
            inventory: FolderApprovalSamples.minimalInventory,
            optimisticOffers: [
                FedOperation.projectApproveRootConfirmed.rawValue,
                FedOperation.workspaceApproveRootConfirmed.rawValue,
            ])
        let model = FolderApprovalModel(client: client)
        await model.refresh()
        #expect(model.offered.isEmpty)
        #expect(model.action(for: try #require(model.projectRows.first)) == .unavailable)
        #expect(model.action(for: try #require(model.workspaceRows.first)) == .unavailable)
        #expect(await client.availabilityProbes.isEmpty)
        #expect(await client.writes.isEmpty)
    }
}

actor FolderApprovalTestClient: ManagementClient {
    struct Call: Sendable {
        let method: String
        let parameterKeys: Set<String>
    }

    private let inventory: Data?
    private let optimisticOffers: Set<String>
    private(set) var calls: [Call] = []
    private(set) var writes: [Call] = []
    private(set) var availabilityProbes: [String] = []

    init(inventory: Data?, optimisticOffers: Set<String> = []) {
        self.inventory = inventory
        self.optimisticOffers = optimisticOffers
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        calls.append(Call(method: method, parameterKeys: Set(params.keys)))
        guard method == FedOperation.userScopeInventory.rawValue, let inventory else {
            throw ManagementCallError(message: "Unexpected or unavailable read")
        }
        return inventory
    }

    func callTracked(method: String, params: [String: any Sendable]) async throws -> ManagementTrackedReply {
        writes.append(Call(method: method, parameterKeys: Set(params.keys)))
        throw ManagementCallError(message: "Unexpected write")
    }

    func callTracked(
        method: String, params: [String: any Sendable], dispatchAllowed: (@Sendable () -> Bool)?
    ) async throws -> ManagementTrackedReply {
        writes.append(Call(method: method, parameterKeys: Set(params.keys)))
        throw ManagementCallError(message: "Unexpected write")
    }

    func isOperationAvailable(_ method: String) async -> Bool {
        availabilityProbes.append(method)
        return optimisticOffers.contains(method)
    }
}
