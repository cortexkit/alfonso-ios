import SubcChatAskSupport
import SubcFed
import Testing
import UIKit
@testable import Alfonso

enum HireDecisionFixture {
    static func json(_ value: Any) throws -> Data { try JSONSerialization.data(withJSONObject: value) }

    static func reply(_ key: String, folder: String = "hire-app-v1", operation: FedOperation) throws -> Data {
        let url = TestFolders.fixtures.appendingPathComponent("\(folder)/samples.json")
        let corpus = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let sample = try #require(corpus[key] as? [String: Any])
        return try FedManagementClient.decodeReply(body: json(try #require(sample["reply"])), method: operation.rawValue)
    }

    static func body(_ key: String) throws -> Data { try reply(key, operation: .askGet) }

    static func extract(_ key: String, from data: Data) throws -> Data {
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        return try json(try #require(object[key]))
    }

    static func pending(_ key: String, folder: String = "hire-app-v1", index: Int = 0) throws -> Data {
        let result = try reply(key, folder: folder, operation: .askListPendingForUser)
        let rows = try #require(JSONSerialization.jsonObject(with: result) as? [[String: Any]])
        return try json(try #require(rows.indices.contains(index) ? rows[index] : nil))
    }

    static func rewrite(_ data: Data, with transform: (inout [String: Any]) -> Void) throws -> Data {
        var object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        transform(&object)
        return try json(object)
    }
}

actor HireDecisionTestClient: ManagementClient {
    private let open: Data
    private let updated: Data?
    private let answer: Data?
    private let file: Data?
    private(set) var params: [String: String] = [:]
    private(set) var revision: Int?

    init(_ open: Data, updated: Data? = nil, answer: Data? = nil, file: Data? = nil) {
        self.open = open
        self.updated = updated
        self.answer = answer
        self.file = file
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        switch method {
        case FedOperation.askGet.rawValue: return self.params.isEmpty ? open : updated ?? open
        case FedOperation.askListPendingForUser.rawValue: return Data("[]".utf8)
        case FedOperation.askPersistAnswer.rawValue:
            revision = try #require(params["expectedRevision"] as? Int)
            self.params = params.compactMapValues { $0 as? String }
            #expect(Set(params.keys) == Set(self.params.keys).union(["expectedRevision"]))
            if let answer { return answer }
            let record = try JSONSerialization.jsonObject(with: try #require(updated))
            return try HireDecisionFixture.json(["ok": true, "request": record])
        case FedOperation.askAttachmentContent.rawValue:
            return try #require(file)
        default:
            throw ManagementCallError(message: "Unexpected call: \(method)")
        }
    }
}
