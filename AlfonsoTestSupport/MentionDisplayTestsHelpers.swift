import SwiftUI
import Testing
import UIKit
import SubcChatAskSupport
@testable import Alfonso

@MainActor
enum MentionDisplayTestsHelpers {
    static let snapshot = MentionDisplaySnapshot(items: [
        .init(target: .agent("ALE", detail: "", creature: nil), agentID: "agent_ale"),
        .init(target: .agent("SUKI", detail: "", creature: nil), agentID: "agent_suki"),
        .init(target: .person("Robin", detail: ""), agentID: nil),
    ])
}
