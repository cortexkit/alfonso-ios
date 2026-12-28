import Testing
import UIKit
@testable import Alfonso

enum PhoneOperationsPictureFixture {
    static let computer = "home-mac"
    static let chatID = "chat"
    static let uploadsID = "uploads"

    static func answer() -> PhoneOperations {
        let chat = module(chatID, "Chat Views", "on", groups: [
            .init(id: "read", title: "Read chats", description: "Read conversations and their messages.", state: "on", operations: []),
            .init(id: "send", title: "Send messages", description: "Send messages in chats and reply to earlier messages.", state: "on", operations: []),
            .init(id: uploadsID, title: "Uploads", description: "Send and manage files attached to chats.", state: "mixed", operations: [
                operation("upload.begin", "Start an upload", "Open an upload for a file."),
                operation("upload.part", "Send a file part", "Send one part of a file being uploaded."),
                operation("upload.status", "Check an upload", "See which parts of an upload have arrived."),
                operation("upload.abort", "Cancel an upload", "Stop an upload before it finishes.", state: "off"),
                operation("upload.finish_batch", nil, "Finish a batch of uploads.", state: "off"),
                operation("voice.message", "Make a voice message", nil, state: "unavailable", reason: "requires_unavailable",
                          requires: [.init(module: "voice", surface: "tool", name: "message")]),
            ]),
        ], operations: [
            operation("chat.rename", "Rename a chat", "Change the name shown for a chat."),
            operation("chat.read", "Mark a chat as read", "Clear the unread marker for a chat.", state: "off"),
        ])
        return PhoneOperations(modules: [
            module("agent", "Agent Coordination", "mixed"), chat,
            module("context", "Context and Memory Manager", "mixed", viewOnly: true),
            module("voice", "Voice and Media", "on"), module("approvals", "Approvals", "on"),
            module("projects", "Fonsos and Projects", "mixed", viewOnly: true),
            module("vault", "Credential Vault", "mixed"), module("automation", "Automations", "off"),
        ])
    }

    static func module(_ id: String, _ displayName: String, _ state: String, viewOnly: Bool = false,
                       groups: [PhoneOperations.Group] = [], operations: [PhoneOperations.Operation] = []) -> PhoneOperations.Module {
        .init(id: id, displayName: displayName, state: state, viewOnly: viewOnly, groups: groups, operations: operations)
    }

    private static func operation(_ name: String, _ title: String?, _ description: String?, state: String = "on",
                                  reason: String? = nil, requires: [PhoneOperations.Requirement] = []) -> PhoneOperations.Operation {
        .init(name: name, surface: "tool", title: title, description: description, kind: "change", state: state,
              reason: reason, requires: requires)
    }
}
