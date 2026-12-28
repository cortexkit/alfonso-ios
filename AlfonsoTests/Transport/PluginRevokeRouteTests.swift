import Foundation
import SubcFed
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Turning a plugin off is routed to Approvals' tracked `permissions.revoke`, naming only the plugin list's
/// `permission_id`. Written against the model's long-standing surface so it also runs on the build before the
/// route moved, where it fails because that build sent `plugin_access.revoke`.
@MainActor
struct PluginRevokeRouteTests {
    @Test func turningAPluginOffSendsOnlyTheListedPermissionToApprovals() async throws {
        let host = PluginRouteHost()
        let model = ConfigurationModel(
            client: .init(management: host),
            agent: .init(id: "agent_00000002", name: "CORAL", persona: "SWE head", computer: "home-mac", elsewhere: false))
        await model.refresh()
        let notion = try #require(model.plugins?.first { $0.state == "granted" })
        model.switchPlugin(notion)
        #expect(model.draft.count == 1)
        await model.save()
        let writes = await host.writes
        #expect(writes.map(\.method) == [FedOperation.permissionsRevoke.rawValue])
        #expect(writes.first?.body == (try FedJSONObject.snapshot(["module": "plexus", "id": "plx_387a6c0d4f98124cfd13d66e"])))
        #expect(FedManagementClient.moduleOverrides[FedOperation.permissionsRevoke.rawValue] == "cingulate")
    }
}

private actor PluginRouteHost: ManagementClient {
    typealias S = ConfigurationSamples

    struct Write: Sendable {
        let method: String
        let body: FedJSONObject
    }

    private(set) var writes: [Write] = []

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        switch FedOperation(rawValue: method) {
        case .agentConfiguration: return try S.configurationBody("fresh")
        case .pluginAccessList: return try S.reply(S.plugin("list", "granted"), .pluginAccessList)
        default: throw ManagementCallError(message: "Unexpected read \(method)")
        }
    }

    func callTracked(method: String, params: [String: any Sendable]) async throws -> ManagementTrackedReply {
        // The production request preparation, so identity fields would show up here.
        let body = try FedManagementClient.wireParams(params, harness: "unused", sessionID: "unused",
                                                      callerDirectory: "unused", method: method)
        writes.append(Write(method: method, body: body))
        guard method == FedOperation.permissionsRevoke.rawValue else {
            throw ManagementTrackedCallError(effect: nil, underlying: ManagementCallError(message: "Unexpected write \(method)", code: "unexpected"))
        }
        let reply = try JSONSerialization.data(withJSONObject: ["result": ["outcome": "revoked"]])
        return ManagementTrackedReply(body: try FedManagementClient.decodeReply(body: reply, method: method), effect: "effect")
    }
}
