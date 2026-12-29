import Foundation
import SubcFed
import Testing
import UIKit
@testable import Alfonso

@MainActor
enum HeadModelWireTestsHelpers {
    static func setModelSample(_ name: String) throws -> [String: Any] {
        try HeadModelSamples.object(HeadModelSamples.runnerHeadFolder.appendingPathComponent("\(name).json"))
    }

    static func model(_ client: HeadModelFakeClient, computerName: String? = nil) -> CreaturePanelModel {
        CreaturePanelModel(
            client: client, agentID: "agent_11111111", harness: "opencode2", session: "s",
            runner: { nil }, modelNames: nil, computerName: computerName)
    }

    /// A details sample's reply as the transport hands it over, optionally
    /// with another speed for the head's model.
    static func detailsBody(_ name: String, tier: String? = nil, pending: Int? = nil, applied: [String: String]? = nil) throws -> Data {
        var reply = try #require(try setModelSample(name)["reply"] as? [String: Any])
        if let pending { reply["pendingPlanChanges"] = pending }
        if let applied { reply["appliedRunnerHeadModel"] = applied }
        if let tier, var model = reply["runnerHeadModel"] as? [String: Any] {
            model["service_tier"] = tier
            reply["runnerHeadModel"] = model
        }
        return try FedManagementClient.decodeReply(
            body: JSONSerialization.data(withJSONObject: ["result": reply]), method: FedOperation.agentDetails.rawValue)
    }

    /// As prefrontal 0.1.5 and older say that another model waits: with the one that still runs beside it.
    static func detailsThatWait(tier: String = "fast") throws -> Data {
        try detailsBody("details-runner-head", tier: tier, pending: 1,
                        applied: ["provider": "anthropic", "model": "claude-sonnet-4-6", "service_tier": "standard"])
    }

    static func setModelBody(_ name: String) throws -> Data {
        try FedManagementClient.decodeReply(
            body: JSONSerialization.data(withJSONObject: ["result": try #require(try setModelSample(name)["reply"])]),
            method: FedOperation.runnerHeadSetModel.rawValue)
    }
}
