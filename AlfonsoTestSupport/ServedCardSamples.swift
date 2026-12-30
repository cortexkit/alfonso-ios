import CryptoKit
import Foundation
import Testing
@testable import Alfonso

/// A set of recorded samples under `Fixtures/`, read from the source folder
/// rather than the test bundle.
struct ServedSampleFolder {
    typealias Object = [String: Any]
    let name: String
    /// The digest of the folder's `SHA256SUMS`, as its producer published it.
    let manifest: String

    var url: URL {
        TestFolders.fixtures.appendingPathComponent("\(name)")
    }

    func object(_ file: String, _ path: [String] = []) throws -> Object {
        var object = try Self.parsed(Data(contentsOf: url.appendingPathComponent("\(file).json")))
        for key in path { object = try #require(object[key] as? Object, "\(file).json has no \(key)") }
        return object
    }

    /// Checks that the folder holds the published files, unchanged and no others.
    func checkManifest() throws {
        func digest(_ file: String) throws -> String {
            Hex.lowercase(Data(SHA256.hash(data: try Data(contentsOf: url.appendingPathComponent(file)))))
        }
        #expect(try digest("SHA256SUMS") == manifest)
        var listed: Set<String> = []
        let sums = try String(contentsOf: url.appendingPathComponent("SHA256SUMS"), encoding: .utf8)
        for row in sums.split(whereSeparator: \.isNewline) {
            let parts = row.split(separator: " ", omittingEmptySubsequences: true)
            let path = String(try #require(parts.last)), file = path.hasPrefix("./") ? String(path.dropFirst(2)) : path
            #expect(try digest(file) == String(parts[0]), "\(file) changed")
            listed.insert(file)
        }
        // Some producers list their README, and some don't.
        let held = try Set(FileManager.default.contentsOfDirectory(atPath: url.path)).subtracting(["README.md"])
        #expect(held == listed.subtracting(["README.md"]).union(["SHA256SUMS"]))
    }

    static func parsed(_ data: Data) throws -> Object { try #require(JSONSerialization.jsonObject(with: data) as? Object) }
    static func bytes(_ object: Any) throws -> Data { try JSONSerialization.data(withJSONObject: object) }

    /// A recorded card read, through the phone's transport and card readers.
    static func card(get reply: Object) throws -> ElicitationRecord {
        let body = try FedManagementClient.decodeReply(body: bytes(reply), method: FedOperation.consentGet.rawValue)
        return try ElicitationRecord(wire: JSONSerialization.jsonObject(with: body))
    }

    /// The same for a recorded list. Every row must be readable.
    static func cards(list reply: Object) throws -> [ElicitationRecord] {
        let body = try FedManagementClient.decodeReply(body: bytes(reply), method: FedOperation.consentListPending.rawValue)
        let page = try #require(try CingulateListReply(raw: JSONSerialization.jsonObject(with: body)).page)
        #expect(page.unreadable.isEmpty)
        return page.records
    }

    /// The same for an item of the card watch.
    static func card(watch item: Object) throws -> ElicitationRecord {
        let notice = try JSONDecoder().decode(ConsentWatchNotice.self, from: bytes(item))
        #expect(notice.type == ConsentWatchNotice.changed)
        return try ElicitationRecord(wire: #require(item["card"]))
    }
}

/// A computer that serves recorded card replies, each as the bytes of the
/// whole reply, and keeps every answer the phone sends.
actor ServedCardComputer: ManagementClient {
    private var list: Data
    private var card: Data?
    private var answer: Data?
    private(set) var answers: [[String: any Sendable]] = []

    init(list: Data) { self.list = list }

    func serve(list: Data) { self.list = list }
    func serve(card: Data) { self.card = card }
    func serve(answer: Data) { self.answer = answer }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        let reply: Data?
        switch method {
        case FedOperation.consentListPending.rawValue: reply = list
        case FedOperation.consentGet.rawValue: reply = card
        case FedOperation.consentAnswer.rawValue:
            answers.append(params)
            reply = answer
        default: reply = nil
        }
        guard let reply else { throw ManagementCallError(message: "not served by this fixture: \(method)") }
        return try FedManagementClient.decodeReply(body: reply, method: method)
    }
}
