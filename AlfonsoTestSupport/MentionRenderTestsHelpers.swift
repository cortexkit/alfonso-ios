import AvatarKit
import Foundation
import SubcChatAskSupport
import SwiftUI
import Testing
import UIKit
@testable import Alfonso

@MainActor
enum MentionRenderTestsHelpers {
    static let size = CGSize(width: 390, height: 844)

    static let styles: [(String, UIUserInterfaceStyle)] = [("light", .light), ("dark", .dark)]

    // MARK: The fleet

    struct Fleet {
        let creatures: [String: UIImage]
        func target(_ name: String, detail: String) -> MentionTarget {
            .agent(name, detail: detail, creature: creatures[name])
        }
        var source: MentionSuggestionSource {
            let targets = [("ALE", "studio"), ("ALFONSO", "home-server"), ("SUKI", "studio"), ("OPAL", "laptop"), ("MO", "laptop")]
                .map { target($0.0, detail: $0.1) }
            return { MentionSuggestions.fleet(targets, prefix: $0) }
        }
    }

    /// Real creatures: two wild ones from the avatar package's fixtures and
    /// three classic ones from the genomes the room renders use.
    static func fleet() async throws -> Fleet {
        let renderer = AvatarRenderer()
        var creatures: [String: UIImage] = [:]
        let wild = TestFolders.fixtures
            .appendingPathComponent("avatarkit-wild-v1")
        for (name, file) in [("ALFONSO", "wild-port-0007.hex"), ("SUKI", "wild-port-0005.hex")] {
            let genome = try String(contentsOf: wild.appendingPathComponent(file), encoding: .utf8)
            let avatar = ResolvedAgentAvatar(
                agentId: name, fingerprint: "mention-render-\(name)",
                genome: genome.trimmingCharacters(in: .whitespacesAndNewlines), type: wildAvatarType, version: 1)
            let request = AvatarRenderer.Request(avatar: avatar, size: CGSize(width: 96, height: 96), scale: 3)
            await renderer.prepare([request])
            creatures[name] = try #require(renderer.image(request))
        }
        for (name, seed) in [("ALE", "9874ac90a64ce488cbf0ac1a21a3ce95"),
                             ("OPAL", "abcdef01234567899876543210fedcba"),
                             ("MO", "123456789abcdef00fedcba987654321")] {
            let avatar = ResolvedAgentAvatar(
                agentId: name, fingerprint: "mention-render-\(name)",
                genome: String(repeating: seed, count: 64), type: classicAvatarType, version: 2)
            let request = AvatarRenderer.Request(avatar: avatar, size: CGSize(width: 96, height: 96), scale: 3)
            await renderer.prepare([request])
            creatures[name] = try #require(renderer.image(request))
        }
        return Fleet(creatures: creatures)
    }

    /// A chat of `messages`, oldest first, as (role, text), on a computer that
    /// `other` answers everything else for.
    static func chat(_ messages: [(String, String)], other: any ManagementClient) -> ChatListHost {
        ChatListHost(chat: ChatListComputer(messages.enumerated().map { index, message in
            message.0 == "user" ? .person(message.1, message: index + 1) : .passage(message.1, message: index + 1)
        } + [.chat(isWorking: false)]), other: other)
    }

    // MARK: Rooms

    static func roomReply() throws -> Data {
        let fixture = TestFolders.fixtures
            .appendingPathComponent("rooms-operator-v1/lifecycle/read.json")
        let sample = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: fixture)) as? [String: Any])
        var reply = try #require(sample["reply"] as? [String: Any])
        var snapshot = try #require(reply["snapshot"] as? [String: Any])
        var room = try #require(snapshot["room"] as? [String: Any])
        room["title"] = "Release"
        room["roomId"] = "rm_mentions"
        // A channel, where a post that names someone offers the Urgent switch.
        room["mode"] = "channel"
        snapshot["room"] = room
        let members: [(String, String, String, String)] = [
            ("Robin", "ck-operator", "operator", "human"),
            ("ALE", "opencode", "ses_ale", "member"),
            ("SUKI", "opencode", "ses_suki", "member"),
        ]
        snapshot["members"] = members.map { name, harness, session, role in
            ["ackCursor": 0, "createdAt": 1_800_000_003_000, "displayName": name,
             "identity": ["harness": harness, "sessionId": session], "lastRoute": NSNull(), "role": role,
             "roomId": "rm_mentions", "rsvp": "accepted", "servedSeq": 0, "signalWatermark": 0,
             "updatedAt": 1_800_000_003_000] as [String: Any]
        }
        snapshot["enteredMembers"] = members.map { ["harness": $0.1, "sessionId": $0.2] }
        reply["snapshot"] = snapshot
        reply["events"] = [[
            "actionable": true, "author": ["harness": "opencode", "kind": "member", "sessionId": "ses_suki"],
            "body": ["text": "The migration plan is up. I left the stored values for last."], "createdAt": 1_800_000_004_000,
            "kind": "post", "roomId": "rm_mentions", "seq": 1,
        ] as [String: Any]]
        reply["servedSeq"] = 1
        return try JSONSerialization.data(withJSONObject: reply)
    }

    struct RoomClient: ManagementClient {
        let reply: Data
        func call(method: String, params: [String: any Sendable]) async throws -> Data { reply }
    }

    struct RoomRender {
        let window: UIWindow
        let controller: RoomScreenController
        let field: ComposerTextField
    }

    /// The room screen on a channel whose members are the reader, ALE and
    /// SUKI, with ALFONSO, OPAL and MO elsewhere in the fleet.
    static func openRoom(fleet: Fleet, style: UIUserInterfaceStyle) async throws -> RoomRender {
        let directory = AgentCreatureDirectory()
        directory.update([
            .init(agentID: "agent_ale", name: "ALE", harness: "opencode", session: "ses_ale", creature: fleet.creatures["ALE"]),
            .init(agentID: "agent_suki", name: "SUKI", harness: "opencode", session: "ses_suki", creature: fleet.creatures["SUKI"]),
            .init(agentID: "agent_alfonso", name: "ALFONSO", harness: "opencode", session: "ses_alfonso", creature: fleet.creatures["ALFONSO"]),
            .init(agentID: "agent_opal", name: "OPAL", harness: "opencode", session: "ses_opal", creature: fleet.creatures["OPAL"]),
            .init(agentID: "agent_mo", name: "MO", harness: "opencode", session: "ses_mo", creature: fleet.creatures["MO"]),
        ])
        let model = RoomsViewModel(clients: [RoomClient(reply: try roomReply())], computerKeys: ["render-computer"],
                                   creatures: directory)
        let window = try window(style: style)
        window.traitOverrides.preferredContentSizeCategory = .large
        let screen = RoomScreenController(model: model, roomId: "rm_mentions")
        let host = UINavigationController(rootViewController: screen)
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.frame = window.bounds
        host.view.layoutIfNeeded()
        for _ in 0..<150 {
            if model.snapshot != nil,
               let field = descendants(screen.view).compactMap({ $0 as? ComposerTextField }).first,
               !(field.superview?.isHidden ?? true), ancestorsVisible(field) { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        try await Task.sleep(for: .milliseconds(500))
        let field = try #require(descendants(screen.view).compactMap { $0 as? ComposerTextField }.first)
        return RoomRender(window: window, controller: screen, field: field)
    }

    // MARK: Drawing

    static func window(style: UIUserInterfaceStyle) throws -> UIWindow {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size)
        window.overrideUserInterfaceStyle = style
        return window
    }

    static func descendants(_ view: UIView) -> [UIView] {
        [view] + view.subviews.flatMap(descendants)
    }

    static func ancestorsVisible(_ view: UIView) -> Bool {
        var current: UIView? = view
        while let next = current {
            if next.isHidden { return false }
            current = next.superview
        }
        return true
    }
}
