import SubcFed
import Testing
import UIKit
@testable import Alfonso

@MainActor
enum ConfigurationFlowsTestsHelpers {
    typealias Wire = ConfigurationWire

    typealias Facts = ConfigurationFlowFacts

    static let now = Date(timeIntervalSince1970: 1_777_593_600)

    // MARK: Helpers

    static func facts(_ copies: [FlowSummary], phase: AgentFlowsModel.Phase? = .read, failed: Bool = false,
                      incomplete: Bool = false, snapshot: Wire.Snapshot? = nil) -> Facts {
        let names = ["cedar": "Cedar"]
        return Facts(.init(agentID: "cedar", agentDisplayName: "Cedar", snapshot: snapshot, personaTitle: "SWE head",
                           flows: phase, copies: copies, lastReadFailed: failed, membershipUnavailable: incomplete,
                           templates: [:], computerName: "Studio", dates: FlowDateText(now: now, zoneID: "UTC"), now: now,
                           agentName: { names[$0] }))
    }

    static func snapshot(_ flows: [Wire.Flow], other: [Wire.Flow] = []) -> Wire.Snapshot {
        Wire.Snapshot(revision: 1, persona: .init(id: "swe-head", version: nil), capabilities: [], flows: flows,
                      other: .init(capabilities: nil, flows: other))
    }

    static func live(_ computer: MadeOfComputer, computerName: String = "Studio") -> ConfigurationModel {
        ConfigurationModel(client: .init(management: computer),
                           agent: .init(id: "cedar", name: "CORAL", persona: "SWE head", computer: computerName, elsewhere: false))
    }

    static func copy(_ id: String, title: String? = nil, template: String? = nil, state: String = FlowState.enabled,
                     purpose: String? = nil, expires: Int64? = nil, owner: String = "cedar") -> [String: Any] {
        var flow = FlowComputer.flow(id, title: title, state: state, owner: owner)
        flow["template"] = template ?? NSNull()
        if let purpose { flow["purpose"] = purpose }
        if let expires { flow["expires_at_ms"] = expires }
        return flow
    }

    static func overview(_ flows: [[String: Any]], membership: String? = nil) -> Data {
        FlowComputer.overview(flows, membership: membership)
    }

    /// Waits, up to three seconds, for `condition` to hold.
    static func until(_ condition: () async -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        for _ in 0..<150 {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(await condition(), "the page never reached the expected state", sourceLocation: sourceLocation)
    }
}
