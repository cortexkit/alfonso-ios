import CryptoKit
import Foundation
import SubcChatAskSupport
import SubcFed
import Testing
@testable import Alfonso

/// basal's flow samples, as its real handlers serve them, recorded in its
/// repository at the annotated tag `flows-phone-v1.11` and copied here byte for
/// byte. The reply files are `result` values; the refusal files are the
/// `{error: {code, message}}` bodies a refusal arrives in.
enum FlowSamples {
    static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/flows-phone-v1")
    /// The next version's samples, with `allowed_actions`, pausing and resuming.
    static let next = folder.deletingLastPathComponent().appendingPathComponent("flows-phone-v1.13")
    /// The watch that sends only what changed.
    static let watch = folder.deletingLastPathComponent().appendingPathComponent("flows-overview-watch-v2")

    static func data(_ name: String, in folder: URL = folder) throws -> Data {
        try Data(contentsOf: folder.appendingPathComponent(name))
    }

    static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// A reply sample as the phone's client hands it to the decoders: wrapped
    /// in the transport's `result` envelope and passed through the client's
    /// own reply handling for `method`.
    static func served(_ name: String, method: FedOperation, in folder: URL = folder) throws -> Data {
        let result = try JSONSerialization.jsonObject(with: data(name, in: folder))
        let body = try JSONSerialization.data(withJSONObject: ["result": result])
        return try FedManagementClient.decodeReply(body: body, method: method.rawValue)
    }

    /// The error the phone's client raises for a refusal sample.
    static func refusal(_ name: String, method: FedOperation, in folder: URL = folder) throws -> any Error {
        do {
            _ = try FedManagementClient.decodeReply(body: data(name, in: folder), method: method.rawValue)
        } catch {
            return error
        }
        throw ManagementCallError(message: "\(name) decoded as a reply")
    }
}

struct FlowVectorTests {
    @Test func theFlowSamplesMatchTheirPinnedDigests() throws {
        let sums = try FlowSamples.data("SHA256SUMS")
        #expect(FlowSamples.sha256(sums) == "31f231c9d084d3d84d209ac92aafd5b53354eb71a415f8929e4d965f92c52b6d",
                "flows-phone-v1.11's SHA256SUMS changed")
        let lines = String(decoding: sums, as: UTF8.self).split(separator: "\n")
        #expect(lines.count == 46, "SHA256SUMS no longer lists the forty-six samples")
        // The producer README accompanies the vectors but is not listed in SHA256SUMS.
        #expect(FlowSamples.sha256(try FlowSamples.data("README.md"))
                == "723e0d565998a051e6efe5d3a6f3b1b133cc724317c8632398d20dc27f13ee07")
        var listed: Set<String> = ["SHA256SUMS", "README.md"]
        for line in lines {
            let parts = line.split(separator: " ")
            try #require(parts.count == 2, "unreadable SHA256SUMS line: \(line)")
            listed.insert(String(parts[1]))
            #expect(FlowSamples.sha256(try FlowSamples.data(String(parts[1]))) == String(parts[0]),
                    "\(parts[1]) differs from SHA256SUMS")
        }
        let held = try FileManager.default.contentsOfDirectory(atPath: FlowSamples.folder.path)
        #expect(Set(held) == listed, "the sample folder differs from the pinned vector and README inventory")
    }

    /// A template can advance independently of a copy already in use.
    @Test func catalogTemplateAndServingCopyKeepTheirOwnVersions() throws {
        let templates = try JSONDecoder().decode(FlowTemplates.self, from: FlowSamples.served(
            "templates-catalog-template.json", method: .flowTemplates))
        let template = try #require(templates.templates.first)
        let copy = try FlowDetails(reply: FlowSamples.served("details-catalog-template.json", method: .flowDetails)).flow
        #expect(template.name == "cortexkit--flow-remind-at")
        #expect(copy.template == template.name)
        #expect(template.version == 2 && copy.version == 1)
        #expect(copy.madeBy == FlowMaker(kind: "module", module: "prefrontal"))
    }

    @Test func allOverviewAndDetailsRowsReachTheReader() throws {
        let files = try FileManager.default.contentsOfDirectory(atPath: FlowSamples.folder.path)
        // watchSampleReadBodiesDecodeChangingDisplayMetadata checks both bodies in the watch recording.
        let lists = files.filter { $0.hasPrefix("overview") && $0 != "overview-watch.json" }
        let pages = files.filter { $0.hasPrefix("details") }
        #expect(lists.count == 16 && pages.count == 13)
        for file in lists {
            let body = try FlowSamples.served(file, method: .flowOverview)
            let expected = try #require((JSONSerialization.jsonObject(with: body) as? [String: Any])?["flows"] as? [[String: Any]])
            let actual = try JSONDecoder().decode(FlowOverview.self, from: body)
            #expect(!expected.isEmpty && actual.flows.count == expected.count, "\(file) lost a row")
            #expect(actual.flows.map(\.flowId) == expected.compactMap { $0["flow_id"] as? String }, "\(file) changed identity")
        }
        for file in pages {
            let body = try FlowSamples.served(file, method: .flowDetails)
            let id = try #require((JSONSerialization.jsonObject(with: body) as? [String: Any])?["flow_id"] as? String)
            let actual = try FlowDetails(reply: body)
            #expect(actual.flow.flowId == id, "\(file) changed identity")
        }
    }

    /// The automation operations go to basal, the module that runs flows. Sent to
    /// the executive module, the catalog lookup fails on the phone and the
    /// screens read as if no computer offered flows.
    @Test func theFlowOperationsGoToBasal() {
        for operation in [FedOperation.flowOverview, .flowOverviewWatch, .flowDetails, .flowDisable, .flowEnable, .flowUninstall, .flowTemplates] {
            #expect(FedManagementClient.moduleOverrides[operation.rawValue] == "basal",
                    "\(operation.rawValue) isn't routed to basal")
        }
    }

    /// Every reply sample decodes, through the client's own reply handling,
    /// with the values the screens draw from. The replies pass through
    /// unchanged: camelizing them would hide every snake_case field from the
    /// decoders and rename the manifest's keys.
    @Test func everyFlowReplySampleDecodes() throws {
        let decoder = JSONDecoder()
        let overview = try decoder.decode(
            FlowOverview.self, from: FlowSamples.served("overview.json", method: .flowOverview))
        #expect(overview.asOfMs == 1_777_593_600_000)
        #expect(overview.flows.map(\.flowId)
                == ["flow-phone-global", "flow-phone-other", "flow-phone-owned", "flow-phone-workspace"])
        #expect(overview.flows.map(\.audience?.kind) == ["global", "agent", nil, "workspace"])
        #expect(overview.flows[1].audience?.id == "agent_phone_other")
        #expect(overview.flows[2].owner == "agent_phone_owner")
        #expect(overview.flows[2].lastRun == FlowLastRun(atMs: 1_777_593_600_002, outcome: "failed"))
        #expect(overview.flows[3].audience == FlowAudience(
            kind: "workspace", id: "workspace_phone_synthetic", name: "Synthetic workspace"))
        #expect(overview.flows.allSatisfy { $0.state == FlowState.enabled && $0.disabled == nil })
        #expect(overview.flows.allSatisfy { $0.installHold == nil })
        #expect(overview.flows[0].trigger == "on plexus pull_request_review")
        #expect(overview.flows[0].purpose == "A test flow." && overview.flows[0].version == 1)
        #expect(!overview.membershipUnavailable, "a complete list read as missing its workspace flows")

        let byAgent = try decoder.decode(
            FlowOverview.self, from: FlowSamples.served("overview-by-agent.json", method: .flowOverview))
        #expect(byAgent.flows.map(\.flowId) == ["flow-phone-global", "flow-phone-owned", "flow-phone-workspace"])
        #expect(!byAgent.membershipUnavailable)

        let partial = try decoder.decode(
            FlowOverview.self,
            from: FlowSamples.served("overview-membership-unavailable.json", method: .flowOverview))
        #expect(partial.flows.map(\.flowId) == ["flow-phone-global", "flow-phone-owned"])
        #expect(partial.membershipUnavailable, "a list missing its workspace flows read as complete")

        let details = try FlowDetails(reply: FlowSamples.served("details.json", method: .flowDetails))
        #expect(details.explanation == "Exercises the declared trigger and grants for a test, without additional effects.")
        #expect(details.changes == nil)
        #expect(details.flow.flowId == "flow-phone-owned" && details.flow.audience == nil)
        #expect(details.flow.owner == "agent_phone_owner")
        #expect(details.flow.installHold == nil)
        #expect(details.installs.count == 1)
        let install = try #require(details.installs.first)
        #expect(install.version == 1 && install.state == "approved" && install.approval?.kind == "card")
        #expect(install.requestedBy == "agent_phone_owner" && install.requestedAtMs == 1_777_593_600_000)
        #expect(install.decidedAtMs == 1_777_593_600_001)
        #expect(install.codeHash == String(repeating: "0", count: 64))
        let run = try #require(details.runs.first)
        #expect(run.runId == "run-phone-failed" && run.trigger == "schedule" && run.outcome == "failed")
        #expect(run.admittedAtMs == 1_777_593_600_001 && run.endedAtMs == 1_777_593_600_002)
        #expect(run.errorKind == "script" && run.error == "Synthetic failure second line")
        let manifestData = try #require(details.manifest)
        let manifest = try #require(try JSONSerialization.jsonObject(with: manifestData) as? [String: Any])
        let sinks = try #require(manifest["sinks"] as? [[String: Any]])
        #expect(sinks.first?["digest_max"] as? String == "piggyback", "the manifest's keys were renamed")
        #expect(manifest["title"] as? String == "Synthetic flow")
        #expect(details.manifestText?.contains("\"digest_max\"") == true)

        for (name, outcome) in [("uninstall.json", FlowUninstallOutcome.uninstalled),
                                ("uninstall-repeat.json", .alreadyUninstalled)] {
            let reply = try decoder.decode(
                FlowUninstallReply.self, from: FlowSamples.served(name, method: .flowUninstall))
            #expect(reply.flowId == "flow-phone-owned" && reply.removed)
            #expect(FlowUninstallOutcome(reply: reply) == outcome, "\(name) read as the wrong outcome")
        }
    }

    @Test func heldSamplesDecodeThroughProductionReplyHandling() throws {
        let samples: [(String, Int64?)] = [("", 1_777_593_540_000), ("-no-since", nil)]
        for (suffix, since) in samples {
            let overview = try JSONDecoder().decode(FlowOverview.self, from: FlowSamples.served(
                "overview-held\(suffix).json", method: .flowOverview))
            let summary = try #require(overview.flows.first)
            let details = try FlowDetails(reply: FlowSamples.served("details-held\(suffix).json", method: .flowDetails))
            for flow in [summary, details.flow] {
                #expect(flow.state == FlowState.enabled)
                #expect(flow.installHold == FlowInstallHold(reason: "catalog_status_stale", sinceMs: since))
            }
        }
        let unknown = Data(#"{"flow_id":"f","state":"enabled","install_hold":{"reason":"new_reason"}}"#.utf8)
        #expect(try JSONDecoder().decode(FlowSummary.self, from: unknown).installHold?.reason == "new_reason")
    }

    @Test func catalogUpdateSamplesKeepTheServingCopyAndItsInstallHistory() throws {
        let cases: [(String, Int, String, FlowPresentation.UpdateNotice.Tone)] = [
            ("open", 4, "Version 4 is waiting for approval.", .warning),
            ("vault-failed", 5, "Version 5 needs a key from the vault.", .failure),
        ]
        for (sample, pendingVersion, text, tone) in cases {
            let overview = try JSONDecoder().decode(FlowOverview.self, from: FlowSamples.served(
                "overview-catalog-update-\(sample).json", method: .flowOverview))
            let details = try FlowDetails(reply: FlowSamples.served(
                "details-catalog-update-\(sample).json", method: .flowDetails))
            let row = try #require(overview.flows.first)
            #expect(overview.flows == [details.flow])
            for flow in [row, details.flow] {
                #expect(flow.state == FlowState.enabled)
                #expect(FlowPresentation.currentVersion(flow) == 3)
                #expect(flow.updatePending?.version == pendingVersion)
                #expect(FlowPresentation.updateNotice(flow) == .init(text: text, tone: tone))
            }
            #expect(details.installs.map(\.version) == [3, 2, 1])
            #expect(details.installs.map(\.state) == ["approved", "approved", "approved"])
        }

        for (sample, serving, history) in [("approved", 1, [1]), ("no-growth", 3, [3, 2, 1])] {
            let details = try FlowDetails(reply: FlowSamples.served("details-catalog-\(sample).json", method: .flowDetails))
            #expect(details.flow.state == FlowState.enabled)
            #expect(FlowPresentation.currentVersion(details.flow) == serving)
            #expect(details.flow.updatePending == nil)
            #expect(FlowPresentation.updateNotice(details.flow) == nil)
            #expect(details.installs.map(\.version) == history)
            #expect(details.installs.allSatisfy { $0.state == "approved" && $0.approval?.kind == "flow_install" })
        }
    }

    @Test func anUnknownOrMalformedUpdateDoesNotReplaceTheCopyState() throws {
        func decode(_ fields: [String: Any]) throws -> [FlowSummary] {
            let row = ["flow_id": "catalog-copy", "state": "disabled"].merging(fields) { _, field in field }
            let overview = try FedManagementClient.decodeReply(body: JSONSerialization.data(withJSONObject: [
                "result": ["as_of_ms": 25_000, "flows": [row]],
            ]), method: FedOperation.flowOverview.rawValue)
            let details = try FedManagementClient.decodeReply(body: JSONSerialization.data(withJSONObject: ["result": row]),
                                                               method: FedOperation.flowDetails.rawValue)
            return try JSONDecoder().decode(FlowOverview.self, from: overview).flows + [FlowDetails(reply: details).flow]
        }

        let failure = try decode(["version": 3, "update_pending": ["version": 5, "code": "future_failure", "message": "Raw prose"]])
        for flow in failure {
            #expect(FlowPresentation.statusWithVersion(FlowPresentation.cardStatus(flow, audience: "", agentName: { _ in nil }),
                                                       for: flow) == "Paused · Version 3")
            #expect(FlowPresentation.updateNotice(flow) == .init(text: "Version 5 couldn’t request approval.", tone: .failure))
        }

        let malformed: [Any] = [NSNull(), true, ["version": "4", "card_id": "a-card"],
                                ["version": 4, "card_id": false], ["version": 4, "card_id": " \n"],
                                ["version": 0, "card_id": "a-card"], ["version": 4]]
        for update in malformed {
            for flow in try decode(["version": 3, "update_pending": update]) {
                #expect(flow.state == FlowState.disabled && FlowPresentation.currentVersion(flow) == 3)
                #expect(FlowPresentation.updateNotice(flow) == nil)
            }
        }

        let card: [String: Any] = ["version": 4, "card_id": "a-card"]
        for flow in try decode(["update_pending": card]) {
            #expect(FlowPresentation.currentVersion(flow) == nil)
            #expect(FlowPresentation.updateNotice(flow)?.text == "Version 4 is waiting for approval.")
        }
        for state in [FlowState.pendingApproval, FlowState.removed] {
            for flow in try decode(["version": 3, "state": state, "update_pending": card]) {
                #expect(FlowPresentation.currentVersion(flow) == nil)
                #expect(FlowPresentation.updateNotice(flow) == nil)
            }
        }
    }

    @Test func holdWordingUsesComputerAndAcceptsUnknownReasons() {
        let hold = FlowInstallHold(reason: "catalog_status_stale", sinceMs: 60_000)
        #expect(FlowPresentation.holdLine(hold, computerName: "Studio") == "Waiting for Studio to confirm this version")
        #expect(FlowPresentation.holdLine(hold, computerName: nil) == "Waiting for the computer to confirm this version")
        #expect(FlowPresentation.holdLine(hold, computerName: " ") == "Waiting for the computer to confirm this version")
        let detail = FlowPresentation.holdDetail(hold, computerName: "Studio")
        #expect(detail.hasPrefix("Waiting for Studio to confirm this version. Nothing runs until then. Held since "))
        #expect(detail.hasSuffix("."))
        let unknown = FlowInstallHold(reason: "new_reason")
        #expect(FlowPresentation.holdLine(unknown, computerName: "Studio") == "Not running for now")
        #expect(FlowPresentation.holdDetail(unknown, computerName: nil)
                == "Not running for now, for a reason that this app doesn’t know.")
    }

    @Test func templateAndCopySamplesUseTheLiveDecoders() throws {
        let decoder = JSONDecoder()
        let overview = try decoder.decode(FlowOverview.self, from: FlowSamples.served(
            "overview-copies-and-removed.json", method: .flowOverview))
        #expect(overview.removedCount == 2)
        #expect(overview.removedNextCursor == "WzE3Nzc1OTM2MDAwMDIsInBob25lLXJlbW92ZWQtbmV3ZXIiXQ")
        #expect(overview.flows.filter { $0.state == FlowState.removed }.map(\.flowId) == ["phone-removed-newer"])
        let copy = try #require(overview.flows.first { $0.version == 2 })
        #expect(copy.template == "phone-template" && copy.icon == "bell")
        #expect(copy.name?.parts == [.init(text: "Quick for Owner at "), .init(timeMs: 1_777_595_400_000)])
        #expect(copy.madeBy == FlowMaker(kind: "module", module: "prefrontal"))
        #expect(copy.params?["tone"] == .string("short"))
        #expect(overview.flows.first?.persona?.package == "phone-persona")
        #expect(overview.flows.first?.persona?.title == nil)
        let current = try FlowDetails(reply: FlowSamples.served("details-copy-display.json", method: .flowDetails))
        #expect(current.flow.name == copy.name && current.flow.icon == copy.icon)
        let older = try FlowDetails(reply: FlowSamples.served("details-copy-no-display.json", method: .flowDetails))
        #expect(older.flow.template == "phone-template" && older.flow.name == nil && older.flow.icon == nil)

        let catalog = try decoder.decode(FlowTemplates.self, from: FlowSamples.served("templates.json", method: .flowTemplates))
        #expect(catalog.templates.first?.madeBy.personas == ["docs"])
        #expect(catalog.templates.first?.madeBy.personaTitles == nil)
        let template = try #require(catalog.templates.last)
        #expect(template.name == "phone-template" && template.icon == "bell" && template.copies == 2)
        #expect(template.madeBy.agents == true && template.version == 2)
        #expect(template.params.map(\.type) == ["enum", "integer", "timestamp"])
        #expect(template.params.map(\.title) == ["Tone", "Limit", "When"])
        #expect(template.params[0].labels == ["short": "Quick", "long": "Detailed"])
        #expect(template.params[1].min == 1 && template.params[1].max == 5)
        #expect(template.params[2].maxAhead == "1d")
    }

    @Test func personaTitlesDecodeFromThePinnedOverviewAndCatalog() throws {
        let decoder = JSONDecoder()
        let reply = try FlowSamples.served("overview-persona-title.json", method: .flowOverview)
        let overview = try decoder.decode(FlowOverview.self, from: reply)
        let persona = try #require(overview.flows.first?.persona)
        #expect(persona.id == "docs")
        #expect(persona.title == "Docs Helper")

        // A details reply serves the same summary fields at its root, beside the manifest and runs.
        let root = try #require(try JSONSerialization.jsonObject(with: reply) as? [String: Any])
        let row = try #require((root["flows"] as? [[String: Any]])?.first)
        let details = try FlowDetails(reply: JSONSerialization.data(withJSONObject: row))
        #expect(details.flow.persona == persona)

        let catalog = try decoder.decode(FlowTemplates.self, from: FlowSamples.served(
            "templates-persona-title.json", method: .flowTemplates))
        let makers = try #require(catalog.templates.first?.madeBy)
        #expect(makers.personas == ["docs"])
        #expect(makers.personaTitles == ["docs": "Docs Helper"])
    }

    @Test func personaOffSamplesKeepTheBindingAndTheSeparateDisableActor() throws {
        let overview = try JSONDecoder().decode(FlowOverview.self, from: FlowSamples.served(
            "overview-persona-off.json", method: .flowOverview))
        #expect(Set(overview.flows.compactMap(\.disabled?.by)) == ["owner", "persona"])
        for actor in ["owner", "switch"] {
            let details = try FlowDetails(reply: FlowSamples.served(
                "details-persona-\(actor)-disabled.json", method: .flowDetails))
            let row = try #require(overview.flows.first { $0.flowId == details.flow.flowId })
            #expect(details.flow.persona == row.persona)
            #expect(row.persona?.off == true && row.persona?.sourceKind == "module")
            #expect(details.flow.disabled == row.disabled)
        }
    }

    /// The managed copies decode through the production decoder: the two
    /// ensured copies carry who keeps them, the two own copies omit it, and
    /// only the unmanaged own copy without a persona binding offers Uninstall.
    @Test func managedCopiesDecodeAndHideUninstall() throws {
        let decoder = JSONDecoder()
        let persona = try decoder.decode(FlowOverview.self, from: FlowSamples.served(
            "overview-managed-by-persona.json", method: .flowOverview))
        let personaFlow = try #require(persona.flows.first)
        #expect(personaFlow.managedBy == FlowManagedBy(kind: "persona", personaID: "alfonso", title: "Alfonso"))
        #expect(personaFlow.managedBy?.kind == "persona")
        #expect(!FlowPresentation.offersUninstall(personaFlow, computerServesUninstall: true))

        let module = try decoder.decode(FlowOverview.self, from: FlowSamples.served(
            "overview-managed-by-module.json", method: .flowOverview))
        let moduleFlow = try #require(module.flows.first)
        #expect(moduleFlow.managedBy == FlowManagedBy(kind: "module", module: "magic-context"))
        #expect(!FlowPresentation.offersUninstall(moduleFlow, computerServesUninstall: true))

        let remind = try decoder.decode(FlowOverview.self, from: FlowSamples.served(
            "overview-own-remind-at.json", method: .flowOverview))
        #expect(try #require(remind.flows.first).managedBy == nil)

        let own = try decoder.decode(FlowOverview.self, from: FlowSamples.served(
            "overview-own-docs-proposals.json", method: .flowOverview))
        let ownFlow = try #require(own.flows.first)
        #expect(ownFlow.managedBy == nil)
        #expect(FlowPresentation.offersUninstall(ownFlow, computerServesUninstall: true))

        // A details reply carries the same summary fields at its root.
        let details = try FlowDetails(reply: FlowSamples.served(
            "details-persona-owner-disabled.json", method: .flowDetails))
        #expect(details.flow.managedBy?.kind == "module")
        #expect(!FlowPresentation.offersUninstall(details.flow, computerServesUninstall: true))

        // An unknown manager still decodes and still hides Uninstall.
        let future = try decoder.decode(FlowSummary.self, from: Data(#"""
        {"flow_id":"f","state":"enabled","audience":{"kind":"agent","id":"a"},"owner":"a",
         "managed_by":{"kind":"future_kind"}}
        """#.utf8))
        #expect(future.managedBy?.kind == "future_kind")
        #expect(!FlowPresentation.offersUninstall(future, computerServesUninstall: true))
    }

    @Test func triggerAndStopFactsAreIndependentOfTheCopyNameAndEachOther() throws {
        func first(_ filename: String) throws -> FlowSummary {
            let body = try FlowSamples.served(filename, method: .flowOverview)
            return try #require(JSONDecoder().decode(FlowOverview.self, from: body).flows.first)
        }
        let cron = try first("overview-own-cron.json")
        #expect(cron.when?.schedule?.cron == "30 9 * * 1-5")
        #expect(cron.when?.schedule?.tz == "Europe/Madrid")
        #expect(cron.when?.repeats == true)
        let reminder = try first("overview-own-remind-at.json")
        #expect(reminder.when?.singleTime == "2026-05-01T00:30:00Z")
        #expect(reminder.madeBy == FlowMaker(kind: "agent", agentID: "agent_phone_owner"))
        #expect(reminder.owner == reminder.madeBy?.agentID)
        #expect(reminder.expiresAtMs == 1_777_597_200_000)
        let proposal = try first("overview-own-docs-proposals.json")
        #expect(proposal.when?.events == [.init(module: "plexus", name: "pull_request_review")])
        #expect(proposal.when?.repeats == true && proposal.ends == nil)
        let matching = try first("overview-first-match.json")
        #expect(matching.when == proposal.when && matching.ends == "first_match")
        let detail = try FlowDetails(reply: FlowSamples.served("details-first-match.json", method: .flowDetails))
        #expect(detail.flow == matching)
        let catalog = try FlowDetails(reply: FlowSamples.served("details-catalog-template.json", method: .flowDetails))
        #expect(catalog.flow.when?.schedule?.interval == "1m")
        #expect(catalog.flow.when?.singleTime == nil)
    }

    @Test func aFutureScheduleDoesNotHideTheFlow() throws {
        let flow = try JSONDecoder().decode(FlowSummary.self, from: Data(#"""
        {"flow_id":"f","state":"enabled","when":{"schedule":"tomorrow"},"ends":"future"}
        """#.utf8))
        #expect(flow.flowId == "f" && flow.state == "enabled")
        #expect(flow.when == nil && flow.ends == "future")
    }

    @Test func watchSampleReadBodiesDecodeChangingDisplayMetadata() throws {
        let raw = try JSONSerialization.jsonObject(with: FlowSamples.data("overview-watch.json"))
        let root = try #require(raw as? [String: Any])
        for (frame, read, title, icon) in [("snapshot", "read", "Watch Synthetic agent (2)", "bell"),
                                          ("changed", "changedRead", "Watching Synthetic agent (2)", "eye")] {
            let watch = try #require(root[frame] as? [String: Any])
            let body = try #require(watch["body"])
            let result = try JSONSerialization.data(withJSONObject: ["result": body])
            let served = try FedManagementClient.decodeReply(body: result, method: FedOperation.flowOverview.rawValue)
            let snapshot = try JSONDecoder().decode(FlowOverview.self, from: served)
            let readData = try JSONSerialization.data(withJSONObject: #require(root[read]))
            #expect(snapshot == (try JSONDecoder().decode(FlowOverview.self, from: readData)))
            let copy = try #require(snapshot.flows.first { $0.template != nil })
            #expect(copy.name?.text == title)
            #expect(copy.version == 1 && copy.madeBy?.kind == "operator" && copy.icon == icon)
            #expect(copy.when?.events == [.init(module: "plexus", name: "pull_request_review")])
        }
    }

    @Test func newWireKindsRemainStrings() throws {
        let flow = try JSONDecoder().decode(FlowSummary.self, from: Data(#"""
        {"flow_id":"f","state":"unknown","persona":{"id":"a","package":"p","source_kind":"fleet"},
         "made_by":{"kind":"another_maker"},"name":{"text":"Fallback","parts":[{"future":"part"}]}}
        """#.utf8))
        #expect(flow.persona?.sourceKind == "fleet" && flow.madeBy?.kind == "another_maker")
        #expect(flow.name?.text == "Fallback")
        let templates = try JSONDecoder().decode(FlowTemplates.self, from: Data(#"""
        {"templates":[{"name":"p","version":1,"copies":0,"made_by":{},"params":[{"name":"p","type":"new_type"}]}]}
        """#.utf8))
        #expect(templates.templates.first?.params.first?.type == "new_type")
    }

    /// States and audience kinds a newer basal adds decode as themselves,
    /// never failing the row.
    @Test func unknownFlowStatesAndKindsDecodeAsStrings() throws {
        let body: [String: Any] = ["as_of_ms": 5, "flows": [[
            "flow_id": "f", "title": "F", "purpose": NSNull(), "version": 2, "owner": NSNull(),
            "audience": ["kind": "team", "id": "t1"], "state": "quarantined",
            "disabled": ["by": "someone_new", "reason": "because"], "trigger": NSNull(),
            "last_run": ["at_ms": 4, "outcome": "engine_mismatch"],
        ]]]
        let overview = try JSONDecoder().decode(
            FlowOverview.self, from: JSONSerialization.data(withJSONObject: body))
        let flow = try #require(overview.flows.first)
        #expect(flow.state == "quarantined" && flow.audience?.kind == "team")
        #expect(flow.disabled == FlowDisable(by: "someone_new", reason: "because"))
        #expect(FlowPresentation.stateLabel(flow.state) == "Quarantined")
        #expect(FlowPresentation.tone(flow.state) == .other)
        #expect(FlowPresentation.audienceLabel(of: flow) { _ in nil } == "Team")
        #expect(FlowPresentation.runOutcomeLabel("engine_mismatch") == "Engine mismatch")
    }

    /// Every refusal sample maps, by its code alone, to its sentence.
    @Test func everyFlowRefusalMapsToItsSentence() throws {
        let sentences: [(String, FedOperation, String, String)] = [
            ("refusal-details-invalid-params.json", .flowDetails, "invalid_params",
             "The computer didn't accept the request. This version of Alfonso may not match the computer's version."),
            ("refusal-details-not-found.json", .flowDetails, "not_found",
             "The computer no longer has this automation."),
            ("refusal-details-not-permitted.json", .flowDetails, "not_permitted",
             "The computer lets only its owner manage automations, and didn't accept this request as theirs."),
            ("refusal-details-operator-carrier-required.json", .flowDetails, "operator_carrier_required",
             "The computer couldn't confirm this request came from your paired phone, so it refused it."),
            // flow.enable's refusal of an uninstalled flow. The page of a paused
            // flow has its own sentence for it. This is the one for uninstalling.
            ("refusal-enable-flow-removed.json", .flowUninstall, "flow_removed",
             "This automation was uninstalled, so it can't be turned back on."),
            ("refusal-overview-not-permitted.json", .flowOverview, "not_permitted",
             "The computer lets only its owner manage automations, and didn't accept this request as theirs."),
            ("refusal-overview-operator-carrier-required.json", .flowOverview, "operator_carrier_required",
             "The computer couldn't confirm this request came from your paired phone, so it refused it."),
            ("refusal-uninstall-managed-by-core.json", .flowUninstall, "managed_by_core",
             "Agent Coordination manages this automation as part of a Fonso's persona or a package, so it can't be uninstalled here. Change that configuration on the computer instead."),
            ("refusal-uninstall-not-found.json", .flowUninstall, "not_found",
             "The computer no longer has this automation."),
            ("refusal-uninstall-not-permitted.json", .flowUninstall, "not_permitted",
             "The computer lets only its owner manage automations, and didn't accept this request as theirs."),
            ("refusal-uninstall-operator-carrier-required.json", .flowUninstall, "operator_carrier_required",
             "The computer couldn't confirm this request came from your paired phone, so it refused it."),
        ]
        let refusalFiles = try FileManager.default.contentsOfDirectory(atPath: FlowSamples.folder.path)
            .filter { $0.hasPrefix("refusal-") }
        #expect(Set(refusalFiles) == Set(sentences.map(\.0)), "a refusal sample has no sentence here")
        for (name, method, code, sentence) in sentences {
            let error = try FlowSamples.refusal(name, method: method)
            #expect(error.managementCode == code, "\(name) lost its code")
            let outcome = FlowUninstallOutcome(failure: error)
            #expect(outcome == .refused(code: code))
            #expect(outcome.message == sentence, "\(name) read as “\(outcome.message)”")
        }
        #expect(FlowRefusal.sentence(for: "brand_new") == "The computer refused the request.")
        #expect(FlowRefusal.sentence(for: "brand_new", computerName: "Studio") == "Studio refused the request.")
        #expect(!FlowRefusal.sentence(for: "brand_new").contains("brand_new"), "a raw code reached the screen")
    }

    /// Each request body is exactly the keys basal documents, which refuses
    /// any other: none of the identity fields other calls carry.
    @Test func theFlowRequestsCarryOnlyTheirDocumentedKeys() throws {
        func sentKeys(_ params: [String: any Sendable], _ method: FedOperation) throws -> Set<String> {
            let wire = try FedManagementClient.wireParams(
                params, harness: "ck-app", sessionID: "ckios-x", callerDirectory: "/tmp/x",
                method: method.rawValue)
            let object = try #require(try JSONSerialization.jsonObject(with: wire.jsonData()) as? [String: Any])
            return Set(object.keys)
        }
        #expect(try sentKeys(FlowOverviewQuery().params, .flowOverview) == [])
        #expect(try sentKeys(FlowOverviewQuery(agentID: "agent_a", workspaceID: "w", includeRemoved: true).params,
                             .flowOverview) == ["agent_id", "workspace_id", "include_removed"])
        #expect(try sentKeys(["flow_id": "f", "runs": 20], .flowDetails) == ["flow_id", "runs"])
        for operation in [FedOperation.flowDisable, .flowEnable, .flowUninstall] {
            #expect(try sentKeys(["flow_id": "f"], operation) == ["flow_id"])
        }
        #expect(try sentKeys([:], .flowTemplates) == [])
        #expect(try sentKeys(FlowOverviewQuery(includeRemoved: true, removedLimit: 50, removedCursor: "opaque").params,
                             .flowOverview) == ["include_removed", "removed_limit", "removed_cursor"])
        #expect(try sentKeys(FlowOverviewQuery(onlyRemoved: true, removedLimit: 50, removedCursor: "opaque").params,
                             .flowOverview) == ["only_removed", "removed_limit", "removed_cursor"])
        #expect(try sentKeys(["changes": true, "agent_id": "agent_a"], .flowOverviewWatch) == ["changes", "agent_id"])
    }
}
