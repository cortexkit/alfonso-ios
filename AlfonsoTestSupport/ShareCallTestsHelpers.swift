import CryptoKit
import Foundation
import SubcFed
import Testing
@testable import Alfonso

enum ShareCallTestsHelpers {
    static let caller = ShareCaller(
        harness: "ck-app", sessionId: "ckios-test", callerDirectory: "/var/mobile/Alfonso")

    static func agentShare(_ id: String = FedShareCodec.mintShareID(), computer: String = "k1") -> ShareInboxItem {
        ShareInboxItem(
            id: id, createdAt: Date(),
            target: .agent(agentId: "a1", session: "ses_chat", harness: "opencode", computer: computer),
            text: "Look\n\n[Page](https://example.com)", state: .notSent,
            route: ShareTargets.Route(module: "occipital", harness: "opencode"))
    }

    static func roomShare(_ id: String = FedShareCodec.mintShareID(), computer: String = "k1") -> ShareInboxItem {
        ShareInboxItem(
            id: id, createdAt: Date(), target: .room(roomId: "room_1", computer: computer),
            text: "For the room", state: .notSent)
    }

    static func folder(_ name: String) -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("\(name)-\(UUID().uuidString)", isDirectory: true)
    }
}
