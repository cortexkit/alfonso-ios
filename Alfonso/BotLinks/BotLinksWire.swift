import Foundation
import SignedKit
import SubcFed

enum BotLinksWire {
    static let changes: Set<FedOperation> = [
        FedOperation.chatBotsConnect, FedOperation.chatBotsRemove, FedOperation.chatBotsSwitchOn,
        FedOperation.chatPeopleLinkMe, FedOperation.chatPeopleAllow, FedOperation.chatPeopleIgnore,
        FedOperation.chatPeopleRemove, FedOperation.keyTakeBack,
    ]
    static let modules = Dictionary(uniqueKeysWithValues: (changes.union(reads)).map { operation in
        let module = switch operation {
        case .githubBot: "plexus"
        case .keyTakeBack: "claustrum"
        default: "wernicke"
        }
        return (operation.rawValue, module)
    })
    private static let reads: Set<FedOperation> = [FedOperation.githubBot, FedOperation.chatBotsList, FedOperation.chatBotsWatch]
    static let operations = Set(modules.keys)

    struct Change: Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
        let operation: FedOperation
        let module: String
        let params: [String: any Sendable]
        let check: String?

        init?(_ send: BotLinks.Send) {
            guard let operation = FedOperation(rawValue: send.operation), changes.contains(operation),
                  modules[send.operation] == send.part,
                  let envelope = RuleManagement.object(send.body), envelope["method"] as? String == send.operation,
                  let params = envelope["params"] as? [String: any Sendable] else { return nil }
            self.operation = operation
            module = send.part
            self.params = params
            check = send.checks ? BotLinksWire.check(for: operation, params: params) : nil
        }

        var description: String { "BotLinksWire.Change" }
        var debugDescription: String { description }
        var customMirror: Mirror { Mirror(self, children: [:]) }
    }

    static func check(for operation: FedOperation, params: [String: any Sendable]) -> String? {
        switch operation {
        case .chatBotsConnect:
            let agent = params["agent_id"] is String
            let key = params["credential"] is String
            switch (params["service"] as? String, agent, key) {
            case ("telegram", true, true), ("discord", true, true): return "connect_bot"
            case ("slack", true, false) where params["credential"] == nil: return "set_up_slack_bot"
            case ("slack", false, true) where params["agent_id"] == nil: return "connect_slack_workspace"
            default: return nil
            }
        case .chatPeopleLinkMe: return "make_chat_code"
        case .chatPeopleAllow:
            if params["all"] as? Bool == true, params["agent_id"] == nil { return "allow_to_ask_all" }
            if params["agent_id"] is String, params["all"] == nil { return "allow_to_ask" }
            return nil
        case .chatBotsSwitchOn: return "switch_on_bot"
        default: return nil
        }
    }

    static func heard(_ body: Data) -> BotLinks.Heard {
        guard let text = String(data: body, encoding: .utf8), case .body = answer(body) else { return .noAnswer }
        return .body(text: text)
    }

    static func answer(_ body: Data) -> BotLinks.Answer {
        guard let text = String(data: body, encoding: .utf8), let object = RuleManagement.object(text) else { return .lost }
        if object["error"] != nil
            || (object["result"] as? [String: any Sendable])?["error"] != nil { return .refused(text: text) }
        return .body(text: text)
    }

    static func answer(_ error: any Error) -> BotLinks.Answer {
        switch CallEnd(error) {
        case .answered(let body): answer(body)
        case .refused(let code, let detail, let message): refusal(code: code, detail: detail, message: message)
        case .didNotRun, .leftOut, .unknown: .lost
        }
    }

    private static func refusal(code: String, detail: FedJSONValue?, message: String?) -> BotLinks.Answer {
        // The transport exposes these members of an error frame separately.
        struct Frame: Encodable { let code: String; let message: String?; let detail: FedJSONValue? }
        guard let bytes = try? JSONEncoder().encode(Frame(code: code, message: message, detail: detail)) else { return .lost }
        return .refused(text: String(decoding: bytes, as: UTF8.self))
    }
}
