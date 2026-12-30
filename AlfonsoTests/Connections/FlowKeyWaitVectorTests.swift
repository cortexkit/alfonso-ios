import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

struct FlowKeyWaitVectorTests {
    @Test func theRecordedRepliesAndReadmeMatchTheirPinnedDigests() throws {
        let sums = try FlowKeyWaitSamples.data("SHA256SUMS")
        #expect(FlowSamples.sha256(sums) == "47d2dd815f86a7d0df13e5a6e5b6b00d39c978e11bcf319f2143db114239299d")
        #expect(FlowSamples.sha256(try FlowKeyWaitSamples.data("README.md"))
                == "5a00adfffef8cb22286339f948736fefecf6e309bf46e350b2983c3e237439a0")
        let lines = String(decoding: sums, as: UTF8.self).split(separator: "\n")
        #expect(lines.count == 10)
        var listed: Set<String> = ["SHA256SUMS", "README.md"]
        for line in lines {
            let parts = line.split(separator: " ")
            try #require(parts.count == 2, "unreadable SHA256SUMS line: \(line)")
            let file = String(parts[1])
            #expect(FlowSamples.sha256(try FlowKeyWaitSamples.data(file)) == String(parts[0]), "\(file) differs from SHA256SUMS")
            listed.insert(file)
        }
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: FlowKeyWaitSamples.folder.path)) == listed)
    }

    @Test(arguments: FlowKeyWaitSamples.Event.allCases)
    func firstInstallUsesTheStateLineWithoutAServingVersion(_ event: FlowKeyWaitSamples.Event) throws {
        let flow = try FlowKeyWaitSamples.overviewRow(event.firstFile)
        #expect(flow.projected == true)
        #expect(flow.state == FlowState.pendingApproval)
        #expect(flow.waitingOn == (event == .waiting ? "keys" : nil))
        #expect(flow.installDeclineReason == event.reason)
        #expect(FlowPresentation.statusWithVersion(FlowPresentation.cardStatus(flow, audience: "", agentName: { _ in nil }),
                                                   for: flow) == event.firstLine)
        #expect(FlowPresentation.updateNotice(flow) == nil)
        #expect(!FlowPresentation.offersUninstall(flow, computerServesUninstall: true))
    }

    @Test(arguments: FlowKeyWaitSamples.Event.allCases, [false, true])
    func theServingStateAndVersionStaySeparateFromTheUpdate(_ event: FlowKeyWaitSamples.Event, details: Bool) throws {
        let flow = if details {
            try FlowDetails(reply: FlowKeyWaitSamples.served("details-update-\(event.rawValue).json", method: .flowDetails)).flow
        } else {
            try FlowKeyWaitSamples.overviewRow("overview-update-\(event.rawValue).json")
        }
        #expect(flow.projected == nil)
        #expect(flow.state == FlowState.enabled)
        #expect(flow.waitingOn == nil)
        #expect(flow.updatePending?.waitingOn == (event == .waiting ? "keys" : nil))
        #expect(flow.updatePending?.version == (event == .waiting ? 2 : nil))
        #expect(flow.installDeclineReason == event.reason)
        #expect(FlowPresentation.statusWithVersion(FlowPresentation.cardStatus(flow, audience: "", agentName: { _ in nil }),
                                                   for: flow) == "Running · Version 1")
        #expect(FlowPresentation.updateNotice(flow) == .init(text: event.updateLine, tone: event == .waiting ? .warning : .failure))
        #expect(FlowPresentation.offersUninstall(flow, computerServesUninstall: true))
    }

    @Test(arguments: FlowKeyWaitSamples.Event.allCases)
    func theInstallHistoryUsesTheEntryReasonRatherThanTheFlowReason(_ event: FlowKeyWaitSamples.Event) throws {
        let details = try FlowDetails(reply: FlowKeyWaitSamples.served("details-update-\(event.rawValue).json", method: .flowDetails))
        let serving = try #require(details.installs.last)
        #expect(serving.version == 1)
        #expect(serving.reason == nil)
        #expect(FlowPresentation.installStateLabel(serving) == "Approved")
        if event != .waiting {
            let failed = try #require(details.installs.first)
            #expect(failed.version == 2)
            #expect(failed.state == "declined")
            #expect(failed.reason == event.reason)
            #expect(FlowPresentation.installStateLabel(failed) == "Not installed")
        }
    }

    @Test func unknownMarkersDecodeWithoutShowingTheirCodes() throws {
        let reply = Data("""
        {"as_of_ms":0,"flows":[
            {"flow_id":"first","state":"pending_approval","owner":"agent_1","projected":true,
             "waiting_on":"keys","install_decline_reason":"future_reason"},
            {"flow_id":"update","state":"enabled","version":1,"install_decline_reason":"future_reason"},
            {"flow_id":"pending","state":"pending_approval","owner":"agent_1","projected":false,
             "waiting_on":"future_wait"},
            {"flow_id":"serving","state":"enabled","version":1,
             "update_pending":{"version":2,"card_id":"card:present","waiting_on":"future_wait"}}
        ]}
        """.utf8)
        let flows = try JSONDecoder().decode(FlowOverview.self, from: reply).flows
        try #require(flows.count == 4)
        let first = flows[0], update = flows[1], pending = flows[2], serving = flows[3]
        #expect(first.installDeclineReason == "future_reason")
        #expect(first.waitingOn == "keys")
        #expect(FlowPresentation.stateLabel(first) == "Not installed.")
        // The owner would otherwise make this copy eligible for Uninstall.
        #expect(!FlowPresentation.offersUninstall(first, computerServesUninstall: true))
        #expect(update.installDeclineReason == "future_reason")
        #expect(FlowPresentation.updateNotice(update) == .init(text: "Update not installed.", tone: .failure))
        #expect(pending.projected == false)
        #expect(pending.waitingOn == "future_wait")
        #expect(FlowPresentation.stateLabel(pending) == "Waiting for approval")
        #expect(FlowPresentation.offersUninstall(pending, computerServesUninstall: true))
        #expect(serving.updatePending?.waitingOn == "future_wait")
        #expect(FlowPresentation.updateNotice(serving) == .init(text: "Version 2 is waiting for approval.", tone: .warning))

        let history = try JSONDecoder().decode([FlowInstall].self, from: Data("""
        [{"version":1,"state":"declined","reason":"future_reason"},{"version":2,"state":"declined"}]
        """.utf8))
        #expect(history.map(FlowPresentation.installStateLabel) == ["Declined", "Declined"])
    }

    @Test func theRevokedManagedCopyKeepsTheLegacyPresentation() throws {
        let flow = try FlowKeyWaitSamples.overviewRow("overview-revoked-legacy-module.json")
        #expect(flow.projected == nil)
        #expect(flow.waitingOn == nil)
        #expect(flow.installDeclineReason == nil)
        #expect(flow.managedBy?.kind == "module")
        #expect(flow.managedBy?.module == "magic-context")
        #expect(FlowPresentation.cardStatus(flow, audience: "", agentName: { _ in nil }) == "Waiting for approval")
        #expect(FlowPresentation.tone(flow) == .attention)
        #expect(FlowPresentation.currentVersion(flow) == nil)
        #expect(FlowPresentation.updateNotice(flow) == nil)
        #expect(!FlowPresentation.offersUninstall(flow, computerServesUninstall: true))
    }
}
