import CryptoKit
import Foundation
import SubcFed
import Testing
@testable import Alfonso

/// Chat Views' recorded relay replies for the person's commands, copied byte
/// for byte from occipital's tag `phone-commands-v4` (pinned in project.yml,
/// which checks every file against the tag). Each step has its request file
/// beside its reply; the set's README says what each one is.
enum PhoneCommandSamples {
    static let folder = TestFolders.fixtures
        .appendingPathComponent("phone-commands-v4")

    static func data(_ name: String) throws -> Data {
        try Data(contentsOf: folder.appendingPathComponent(name))
    }

    /// A recorded reply, unwrapped the way the transport unwraps it. A
    /// refusal throws as the transport throws it.
    static func reply(_ name: String, method: FedOperation) throws -> Data {
        try FedManagementClient.decodeReply(body: data(name + ".json"), method: method.rawValue)
    }

    static func preview(_ name: String) throws -> UserCommandPreview {
        try UserCommandPreview.decode(reply(name, method: .commandsPreview))
    }

    /// The params of a relay step's `{method, params}` request file.
    static func params(_ name: String, method: FedOperation) throws -> NSDictionary {
        let request = try #require(JSONSerialization.jsonObject(with: data(name + ".request.json")) as? [String: Any])
        #expect(request["method"] as? String == method.rawValue)
        return try #require(request["params"] as? NSDictionary)
    }

    /// The OpenCode 2 head's subject, as its recorded details name it.
    static var subject: UserCommandSubject {
        get throws {
            try #require(UserCommandSubject.fromDetails(reply("02-details-opencode2", method: .sessionDetails)))
        }
    }
}

enum CommandSettingsSamples {
    static func list(args: String, title: String = "Settings", extraCommandMembers: String = "",
                     alongside entries: [[String: Any]] = []) throws -> Data {
        let command = try JSONSerialization.jsonObject(with: Data("""
        {"module":"example","command":{"id":"settings","subject":"session","title":"\(title)",
         "summary":"Sets an example value.","args":\(args),"effects":["reversible"],"run":{}\(extraCommandMembers)}}
        """.utf8))
        return try JSONSerialization.data(withJSONObject: ["commands": [command] + entries])
    }

    // Contract refusal body. The message is intentionally not suitable for showing to a person.
    static func refusal(field: String, code: String = "invalid_params") -> Data {
        Data(#"{"code":"\#(code)","message":"Internal module validation text","detail":{"field":"\#(field)"}}"#.utf8)
    }
}
