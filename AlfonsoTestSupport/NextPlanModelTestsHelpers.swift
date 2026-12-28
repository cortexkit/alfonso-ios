import Foundation
import SubcFed
import Testing
import UIKit
@testable import Alfonso

@MainActor
enum NextPlanModelTestsHelpers {
    static let agent = "agent_00000011"

    /// The fleet's row for the agent, with the plan from the fleet sample.
    static func row(busy: Bool = false, plan: Bool = true, replacing: [String: Any] = [:]) throws -> AgentFleetRow {
        var core: [String: Any] = ["agentId": agent, "residence": ["harness": "opencode2", "state": "active"],
                                   "activity": busy ? "busy" : "idle"]
        if plan {
            let fleet = try #require(try NextPlanSamples.view("fleet-status").replies.first?["agents"] as? [[String: Any]])
            let original = try #require(fleet.first?["plan"] as? [String: Any])
            core["plan"] = original.merging(replacing) { _, value in value }
        }
        let decoded = try JSONDecoder().decode(AgentFleetCoreRow.self, from: JSONSerialization.data(withJSONObject: core))
        let identity = AgentFleetIdentityRow(agentId: agent, displayName: "ALE", tag: "ale", labels: [],
                                             role: "assistant", avatar: nil, project: nil, workspace: nil)
        return AgentFleetRow(identity: identity, core: decoded)
    }

    static func eventually(_ condition: @MainActor () -> Bool) async -> Bool {
        for _ in 0..<400 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return condition()
    }
}
