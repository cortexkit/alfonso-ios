import Foundation
import SignedKit
import SubcFed
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

struct BotLinksWireTests {
    static func fixture(_ path: String) throws -> [String: Any] {
        let url = TestFolders.repository.appending(path: "AlfonsoTests/Fixtures/\(path)")
        return try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }

    @Test func recordedChatAndGitHubBodiesGoThroughUnchanged() throws {
        let chats = try Self.fixture("bot-links-v1-pretag/operations.json")
        let samples = try #require(chats["samples"] as? [[String: Any]])
        for sample in samples {
            guard let reply = sample["reply"] as? [String: Any], reply["frame"] as? String == "response",
                  let body = reply["body"], let request = sample["request"] as? [String: Any] else { continue }
            let method = try #require(request["method"] as? String)
            guard BotLinksWire.operations.contains(method) else { continue }
            let data = try JSONSerialization.data(withJSONObject: body)
            let decoded = try FedManagementClient.decodeReply(body: data, method: method)
            #expect(decoded == data)
            #expect(BotLinksWire.answer(decoded) == .body(text: String(decoding: data, as: UTF8.self)))
        }
        let github = try Self.fixture("github-bot-state-v1-pretag/waiting-for-approval.json")
        let reply = try #require(github["reply"] as? [String: Any])
        let body = try JSONSerialization.data(withJSONObject: #require(reply["body"]))
        let decoded = try FedManagementClient.decodeReply(body: body, method: FedOperation.githubBot.rawValue)
        #expect(BotLinksWire.heard(decoded) == .body(text: String(decoding: body, as: UTF8.self)))
    }

    @Test func routesAndWireParametersBelongToTheirServingModules() throws {
        #expect(FedOperation(rawValue: "chat_bots.set_agent") == nil)
        for method in BotLinksWire.operations {
            let module = switch method {
            case "github.bot": "plexus"
            case "key.take_back": "claustrum"
            default: "wernicke"
            }
            #expect(FedManagementClient.moduleOverrides[method] == module)
            #expect(FedManagementClient.keepsServedKeys(method))
            let params = try FedManagementClient.wireParams([:], harness: "x", sessionID: "x", callerDirectory: "x", method: method)
            #expect(params.dictionary.isEmpty)
        }
    }

    @Test func theRecordedRefusalIsPassedToTheRulesNotShownAsAnError() throws {
        let chats = try Self.fixture("bot-links-v1-pretag/operations.json")
        let samples = try #require(chats["samples"] as? [[String: Any]])
        let row = try #require(samples.first { $0["name"] as? String == "verify_refused" })
        let reply = try #require(row["reply"] as? [String: Any])
        let recorded = try #require(reply["body"] as? [String: String])
        let code = try #require(recorded["code"])
        let error = FedFailure.moduleError(code: code, message: recorded["message"] ?? "", detail: nil)
        guard case .refused(let text) = BotLinksWire.answer(error) else { Issue.record("Expected the recorded refusal"); return }
        let actual = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: String]
        #expect(actual == recorded)
    }

    @Test func checksNameOnlyTheActionThePersonSaw() {
        #expect(BotLinksWire.check(for: .chatBotsConnect, params: ["service": "discord", "agent_id": "a", "credential": "b"]) == "connect_bot")
        #expect(BotLinksWire.check(for: .chatBotsConnect, params: ["service": "telegram", "agent_id": "a", "credential": "b"]) == "connect_bot")
        #expect(BotLinksWire.check(for: .chatBotsConnect, params: ["service": "slack", "agent_id": "a"]) == "set_up_slack_bot")
        #expect(BotLinksWire.check(for: .chatBotsConnect, params: ["service": "slack", "credential": "b"]) == "connect_slack_workspace")
        #expect(BotLinksWire.check(for: .chatBotsConnect, params: ["service": "slack", "agent_id": "a", "credential": "b"]) == nil)
        #expect(BotLinksWire.check(for: .chatPeopleLinkMe, params: [:]) == "make_chat_code")
        #expect(BotLinksWire.check(for: .chatPeopleAllow, params: ["agent_id": "a"]) == "allow_to_ask")
        #expect(BotLinksWire.check(for: .chatPeopleAllow, params: ["all": true]) == "allow_to_ask_all")
        #expect(BotLinksWire.check(for: .chatBotsSwitchOn, params: [:]) == "switch_on_bot")
        #expect(BotLinksWire.check(for: .chatPeopleIgnore, params: [:]) == nil)
    }

    @Test func recordedDepositAndTakeBackKeepTheReceipt() throws {
        let phone = try Self.fixture("chat-bot-key-v1-pretag/phone.json")
        let body = try #require(phone["body"] as? [String: Any])
        var result = try #require(body["result"] as? [String: String])
        let incarnation = String(repeating: "a", count: 32)
        result["incarnation"] = incarnation
        let id = try #require(result["id"])
        let frame = try JSONSerialization.data(withJSONObject: ["result": result])
        let bytes = try FedManagementClient.decodeReply(body: frame, method: FedOperation.keyDeposit.rawValue)
        #expect(KeyDepositClient.decodeReply(bytes) == .saved(id: id, incarnation: incarnation))

        let takeBack = try Self.fixture("chat-bot-key-v1-pretag/phone-take-back.json")
        for (name, value) in takeBack {
            let record = try #require(value as? [String: Any])
            let reply = try JSONSerialization.data(withJSONObject: #require(record["body"]))
            let decoded = try FedManagementClient.decodeReply(body: reply, method: FedOperation.keyTakeBack.rawValue)
            let text = String(decoding: reply, as: UTF8.self)
            #expect(BotLinksWire.answer(decoded) == (name == "remove" ? .body(text: text) : .refused(text: text)))
        }
    }

    @Test func pastedMaterialDoesNotAppearInDebugOutput() {
        let material = SealedKey.Material.namedFields(["bot_token": "a-pasted-placeholder"])
        #expect(!String(describing: material).contains("a-pasted-placeholder"))
        #expect(!String(reflecting: material).contains("a-pasted-placeholder"))
        #expect(Mirror(reflecting: material).children.isEmpty)
    }
}
