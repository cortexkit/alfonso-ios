import SubcChatAskSupport
import Testing
import UIKit
@testable import Alfonso

enum AskRecipientSamples {
    static let folder = ServedSampleFolder(
        name: "ask-recipient-v1", manifest: "4c73af5f04254645e6281776af1a2d60c3f0d39c7d105b8c167f0c9844dab897")
    static let ada = AskRecipient(agentID: "agent_bbbbbbbb", name: "Ada")

    /// The recorded reply, as the phone's transport hands it on. The question
    /// has the same id in each, so that one can follow on the other.
    static func reply(_ name: String) throws -> Data {
        let reply = try ServedSampleFolder.bytes(folder.object(name, ["reply"]))
        let body = try FedManagementClient.decodeReply(body: reply, method: FedOperation.askGet.rawValue)
        guard name != "get-without-member" else { return body }
        return try HireDecisionFixture.rewrite(body) { $0["requestID"] = "ask_hire" }
    }

    /// The question after Ada passed it on to the person.
    static func passedOn() throws -> Data { try reply("get-person") }

    static func change(_ name: String, _ change: (inout [String: Any]) -> Void) throws -> Data {
        try HireDecisionFixture.rewrite(reply(name), with: change)
    }
}
