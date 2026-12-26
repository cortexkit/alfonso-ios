import Foundation
import SubcFed
import Testing
@testable import Alfonso

struct PhonePresenceTests {
    @Test func everyVisibilityCombinationIsConservative() {
        for active in [false, true] {
            for locked in [false, true] {
                for agent in [nil, "registry-agent"] as [String?] {
                    for chat in [false, true] {
                        let report = PhonePresenceDecision(sceneActive: active, locked: locked,
                                                           focusedAgentID: agent, chatPageOnScreen: chat).report
                        #expect(report.state == (locked ? .locked : active ? .active : .background))
                        #expect(report.focus == (active && !locked && chat ? agent.map { [$0] } : nil))
                        #expect(report.params["shows_inline"] as? [String] == [])
                        #expect(report.params["ttl_ms"] as? Int == 120_000)
                        #expect(report.state.rawValue != "idle")
                    }
                }
            }
        }
    }

    @Test func exactRequestPassesThroughTheRealManagementParamBuilder() throws {
        for report in [PhonePresenceReport(state: .active, focus: ["registry-agent"]),
                       PhonePresenceReport(state: .active, focus: nil),
                       PhonePresenceReport(state: .background, focus: nil),
                       PhonePresenceReport(state: .locked, focus: nil)] {
            let wire = try FedManagementClient.wireParams(
                report.params, harness: "must-not-leak", sessionID: "must-not-leak",
                callerDirectory: "must-not-leak", method: FedOperation.presenceReport.rawValue)
            let expected: [String: Any] = report.focus == nil
                ? ["state": report.state.rawValue, "shows_inline": [String](), "ttl_ms": 120_000]
                : ["state": "active", "focus": ["registry-agent"], "shows_inline": [String](), "ttl_ms": 120_000]
            #expect(try wire == FedJSONObject.snapshot(expected))
            #expect(FedManagementClient.moduleOverrides[FedOperation.presenceReport.rawValue] == "cingulate")
            #expect(FedManagementClient.verbatimReplyOperations.contains(FedOperation.presenceReport.rawValue))
        }
    }

    @Test func simulatorReporterHasNoDeliveryImplementation() throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Alfonso/Presence/PhonePresenceReporter.swift")
        let source = try String(contentsOf: file, encoding: .utf8)
        let simulator = try #require(source.components(separatedBy: "#if targetEnvironment(simulator)").dropFirst().first)
        let stub = try #require(simulator.components(separatedBy: "#else").first)
        #expect(!source.components(separatedBy: "#else")[0].contains(".call("))
        #expect(stub.contains("func setSceneActive(_ active: Bool) {}"))
        #expect(stub.contains("func setLocked(_ locked: Bool) {}"))
        #expect(stub.contains("func setChat(agentID: String?) {}"))
        #expect(stub.contains("func setCovered(_ covered: Bool) {}"))
        #expect(!stub.contains("PresenceDelivery("))
        #expect(!stub.contains(".call("))
        let device = try #require(simulator.components(separatedBy: "#else").dropFirst().first)
        #expect(device.contains("delivery = PresenceDelivery("))
        #expect(device.contains("#endif"))
    }
}
