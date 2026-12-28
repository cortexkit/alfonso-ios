import Foundation
import SubcChatAskSupport
import Testing
@testable import Alfonso

enum OwnAnswerVectors {
    static let root = TestFolders.fixtures
        .appendingPathComponent("desktop-operator-v1")

    static func sample(_ name: String) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: Data(contentsOf:
            root.appendingPathComponent("\(name).json"))) as? [String: Any])
    }

    static func reply(_ name: String) throws -> Data {
        let raw = try #require(sample(name)["reply"])
        return try FedManagementClient.decodeReply(
            body: JSONSerialization.data(withJSONObject: raw), method: FedOperation.askPersistAnswer.rawValue)
    }

    static func answered(_ kind: String) throws -> AskRequest {
        let outcome = try AskReplies.formOutcome(reply("ask-persist-answer-form-\(kind)-own"))
        guard case let .answered(ask, _) = outcome else { throw ManagementCallError(message: "not answered") }
        return ask
    }

    static func open(_ kind: String) throws -> AskRequest {
        var raw = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(answered(kind))) as? [String: Any])
        for key in ["answer", "answeredAt", "answeredAtMs", "answeredBy"] { raw[key] = nil }
        var rounds = try #require(raw["rounds"] as? [[String: Any]])
        rounds[0]["answers"] = nil
        raw["rounds"] = rounds
        return try JSONDecoder().decode(AskRequest.self, from: JSONSerialization.data(withJSONObject: raw))
    }

    static func canonical(_ object: Any) throws -> Data {
        try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
    }
}
