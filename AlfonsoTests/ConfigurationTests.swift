import Foundation
import SubcFed
import Testing
import UIKit
@testable import Alfonso

enum ConfigurationSamples {
    static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures")
    static let configurationCorpus = "agent-configuration-v1/samples.json"
    static func data(_ path: String) throws -> Data { try Data(contentsOf: folder.appendingPathComponent(path)) }
    static func json(_ path: String) throws -> Any { try JSONSerialization.jsonObject(with: data(path)) }
    static func dictionary(_ path: String) throws -> [String: Any] { try #require(json(path) as? [String: Any]) }

    static func reply(_ object: Any, _ op: FedOperation) throws -> Data {
        try FedManagementClient.decodeReply(body: JSONSerialization.data(withJSONObject: object), method: op.rawValue)
    }

    static func configurationBody(_ name: String, _ op: FedOperation = .agentConfiguration) throws -> Data {
        let item = try configurationEntry(name)
        return try reply(try #require(item["reply"]), op)
    }

    static func snapshot(_ name: String = "fresh") throws -> ConfigurationWire.Snapshot {
        try ConfigurationClient.decode(configurationBody(name))
    }

    static func configurationEntry(_ name: String) throws -> [String: Any] {
        try #require(dictionary(configurationCorpus)[name] as? [String: Any])
    }

    static func skill(_ id: String = "fixture-notes", title: String = "Fixture notes", source: String = "Shared folder",
                      kind: String = "shared", effective: String? = "search", allowed: [String] = ["off", "search", "pinned"],
                      defaultDelivery: String = "search", saved: String? = nil, pin: String = "absent", reason: String? = nil,
                      says: String? = nil, need: String? = nil) -> [String: Any] {
        var row: [String: Any] = ["id": id, "title": title, "source": ["kind": kind, "label": source,
                                 "reference": "test-source:\(source)"], "effective": effective.map { $0 as Any } ?? NSNull(),
                                 "default": defaultDelivery, "allowed": allowed, "override": saved.map { $0 as Any } ?? NSNull(), "pinState": pin]
        row["reasonCode"] = reason
        row["reason"] = says
        row["personaNeed"] = need
        return row
    }

    static func skillInventory(_ revision: String, _ items: [[String: Any]], unavailable: [[String: String]] = []) -> [String: Any] {
        ["revision": revision, "items": items, "unavailableSources": unavailable]
    }

    static func skillBody(_ inventory: [String: Any]?, revision: Int = 6) throws -> Data {
        let fresh = try configurationEntry("fresh")
        let envelope = try #require(fresh["reply"] as? [String: Any])
        var result = try #require(envelope["result"] as? [String: Any])
        result["revision"] = revision
        result["skillInventory"] = inventory
        return try reply(["result": result], .agentConfiguration)
    }

    static func flowSnapshot(revision: Int, package: String, checked: Bool, inventory: [String: Any]? = nil) throws -> Data {
        let fresh = try configurationEntry("fresh")
        let envelope = try #require(fresh["reply"] as? [String: Any])
        var result = try #require(envelope["result"] as? [String: Any])
        var flows = try #require(result["flows"] as? [[String: Any]])
        // Start from the requested state, even for a package already in the initial read.
        flows.removeAll { $0["package"] as? String == package }
        flows.append(["package": package, "title": package, "checked": checked, "locked": false,
                      "state": checked ? "on" : "off", "runs": "automatic"])
        result["flows"] = flows
        result["revision"] = revision
        result["skillInventory"] = inventory
        return try reply(["result": result], .agentConfiguration)
    }

    static func catalogGroupBody(checked: Bool = true, state: String = "catalog_unavailable", revision: Int = 2,
                                 locked: Bool = false, need: String = "recommended", delivery: String = "pinned",
                                 deliveries: [String] = ["direct", "pinned", "search"]) throws -> Data {
        let group: [String: Any] = [
            "tag": "test:catalog/v1", "title": "Test tool group", "checked": checked,
            "state": state, "locked": locked, "need": need, "delivery": delivery,
            "deliveries": deliveries, "served_by": "test-provider",
            "candidates": ["test-provider", "alt-provider"], "tools": [["name": "cached_read", "unticked": true]],
        ]
        return try reply(["result": ["revision": revision, "persona": ["id": "@test/catalog"],
                                     "capabilities": [group], "flows": [], "skills": []]], .agentConfiguration)
    }

    static func plugin(_ file: String, _ name: String) throws -> Any {
        try #require(dictionary("plugin-access-v1/\(file).json")[name])
    }

    static func ability(_ stem: String, _ op: FedOperation) throws -> Data {
        try FedManagementClient.decodeReply(body: data("ability-access-v1/management/\(stem).reply.json"), method: op.rawValue)
    }
}

struct ConfigurationVectorTests {
    typealias S = ConfigurationSamples
    typealias Client = ConfigurationClient
    typealias Wire = ConfigurationWire

    @Test func skillInventoryRejectsExactDuplicatesButKeepsByteDistinctIDs() throws {
        let composed = "pkg/\u{e9}"
        let decomposed = "pkg/e\u{301}"
        let rows = [S.skill(composed, title: "Notes"), S.skill(decomposed, title: "Notes")]
        let snapshot: Wire.Snapshot = try Client.decode(S.skillBody(S.skillInventory("inventory", rows)))
        let inventory = try #require(snapshot.skillInventory)
        let keys = inventory.items.map(\.key)
        #expect(Set(keys).count == 2)
        #expect(inventory.items.map { Array($0.id.utf8) } == [Array(composed.utf8), Array(decomposed.utf8)])
        let request = Client.Configure(revision: 6, changes: [keys[0]: .init(delivery: "off"), keys[1]: .init(delivery: "pinned")],
                                       requestKey: "test", skillInventoryRevision: inventory.revision)
        let changes = try #require(request.params(agentID: "test")["changes"] as? [[String: any Sendable]])
        #expect(changes.map { Array(($0["id"] as? String ?? "").utf8) } == [Array(decomposed.utf8), Array(composed.utf8)])
        #expect(changes.map { $0["delivery"] as? String } == ["pinned", "off"])

        let duplicate: Wire.Snapshot = try Client.decode(S.skillBody(S.skillInventory("other", [rows[0], rows[0]])))
        #expect(duplicate.skillInventory == nil)
        #expect(!duplicate.capabilities.isEmpty)
    }

    @Test func configurationAndConfigureSamples() throws {
        let all = try S.dictionary(S.configurationCorpus)
        #expect(all.count == 52)
        var directions = 0
        for (name, value) in all.sorted(by: { $0.key < $1.key }) {
            let entry = try #require(value as? [String: Any])
            let request = try #require(entry["request"] as? [String: Any])
            let method = try #require(request["method"] as? String)
            let reply = try #require(entry["reply"] as? [String: Any])
            let op = try #require(FedOperation(rawValue: method))
            if op == .agentConfigurationWatch {
                for hint in reply.values {
                    let body = try JSONSerialization.data(withJSONObject: hint)
                    let read: Wire.WatchHint = try Client.decode(body)
                    #expect(read.agentId == "agent_00000002")
                }
            } else if let code = reply["code"] as? String {
                do { _ = try S.reply(reply, op); Issue.record("Decoded refusal \(name) as success") }
                catch { #expect(error.managementCode == code) }
            } else if op == .agentConfigure {
                let revision: Wire.Revision = try Client.decode(S.reply(reply, op))
                #expect(revision.revision >= 0)
            } else if op == .agentConfiguration {
                let snapshot: Wire.Snapshot = try Client.decode(S.reply(reply, op))
                #expect(!snapshot.persona.id.isEmpty)
                if name == "persona_defaults" { #expect(snapshot.revision == nil) }
                let result = try #require(reply["result"] as? [String: Any])
                directions += snapshot.allFlows.count
                try expectFlowLinks(snapshot.flows, in: result, sample: name)
                if let other = result["other"] as? [String: Any] {
                    try expectFlowLinks(snapshot.other?.flows ?? [], in: other, sample: "\(name) other.flows")
                }
            } else if op == .agentHire {
                let hire: HiringWire.Reply = try Client.decode(S.reply(reply, op))
                if name == "hire_refused_before_relay" {
                    #expect(hire.state == "refused")
                    #expect(hire.code == "item_locked")
                } else {
                    #expect(hire.state == "started")
                    #expect(hire.agentId == "agent_00000003")
                }
            } else {
                Issue.record("No decoder for \(name) (\(method))")
            }
        }
        #expect(directions == 99)
    }

    private func expectFlowLinks(_ flows: [Wire.Flow], in result: [String: Any], sample: String) throws {
        let rows = try #require((result["flows"] ?? [[String: Any]]()) as? [[String: Any]])
        #expect(flows.count == rows.count, "\(sample)")
        for (flow, row) in zip(flows, rows) {
            #expect(flow.package == row["package"] as? String, "\(sample)")
            let on = try #require(row["can_turn_on"] as? Bool)
            let off = try #require(row["can_turn_off"] as? Bool)
            #expect(flow.canTurnOn == on && flow.canTurnOff == off, "\(sample): \(flow.package)")
            #expect(flow.editable == (flow.checked ? off : on), "\(sample): \(flow.package)")
            #expect(flow.templateID == row["template_id"] as? String, "\(sample): \(flow.package)")
            #expect(flow.flowIDs == row["flow_ids"] as? [String], "\(sample): \(flow.package)")
            #expect(flow.runs == row["runs"] as? String, "\(sample): \(flow.package)")
        }
    }

    @Test func flowLinksPreservePresentEmptyAndMissingMembers() throws {
        let head = try S.snapshot("default_head_configuration")
        let docs = try #require(head.flows.first { $0.package == "docs-proposals" })
        #expect(docs.flowIDs == ["sample-docs-proposals-copy"])
        #expect(docs.templateID == nil, "a plain package has no mapping on the wire")

        let preview = try S.snapshot("persona_defaults")
        #expect(try #require(preview.flows.first { $0.package == "docs-proposals" }).flowIDs == [])
        let installed = try S.snapshot("installed_unlisted_catalog_flow")
        let catalog = try #require(installed.other?.flows?.first { $0.package == "@cortexkit/flow-memory-keeper-list" })
        #expect(catalog.templateID == "cortexkit--flow-memory-keeper-list")
        #expect(catalog.flowIDs == nil, "a mapped catalog template does not by itself confirm an instance")

        let fresh = try S.snapshot("fresh")
        let automatic = try #require(fresh.flows.first { $0.package == "board-tidy" })
        #expect(automatic.runs == "automatic" && automatic.flowIDs == ["board-tidy_5439ff4579b8eead"])
        let unknown = try #require(fresh.flows.first { $0.package == "remind-at" })
        #expect(unknown.runs == nil && unknown.flowIDs == nil)
        let onDemand = try #require(fresh.flows.first { $0.package == "phone-template" })
        #expect(onDemand.runs == "on_demand" && onDemand.flowIDs == nil && onDemand.templateID == nil)
    }

    @Test func flowRunsDecodesKnownMissingAndFutureValuesWithoutSettings() throws {
        let catalog: Wire.Snapshot = try Client.decode(S.reply(
            try #require(S.configurationEntry("after_catalog_install")["reply"]), .agentConfiguration))
        let automatic = try #require(catalog.flows.first { $0.package == "@example/hello-flow" })
        #expect(automatic.runs == "automatic")

        let entry = try S.configurationEntry("fresh")
        let envelope = try #require(entry["reply"] as? [String: Any])
        var result = try #require(envelope["result"] as? [String: Any])
        var flows = try #require(result["flows"] as? [[String: Any]])
        #expect(flows.allSatisfy { $0["settings"] == nil })
        let onDemand = try #require(flows.firstIndex { $0["package"] as? String == "phone-template" })
        let fresh: Wire.Snapshot = try Client.decode(S.reply(envelope, .agentConfiguration))
        #expect(try #require(fresh.flows.first { $0.package == "phone-template" }).runs == "on_demand")
        #expect(try #require(fresh.flows.first { $0.package == "remind-at" }).runs == nil)

        flows[onDemand]["runs"] = "future_mode"
        let board = try #require(flows.firstIndex { $0["package"] as? String == "board-tidy" })
        flows[board].removeValue(forKey: "runs")
        result["flows"] = flows
        let future: Wire.Snapshot = try Client.decode(S.reply(["result": result], .agentConfiguration))
        #expect(try #require(future.flows.first { $0.package == "phone-template" }).runs == "future_mode")
        let linked = try #require(future.flows.first { $0.package == "board-tidy" })
        #expect(linked.runs == nil && linked.flowIDs == ["board-tidy_5439ff4579b8eead"])
    }

    @Test func pluginListSwitchAndRefusals() throws {
        let list: Wire.Plugins = try Client.decode(S.reply(S.plugin("list", "granted"), .pluginAccessList))
        #expect(list.plugins.map(\.state) == ["none", "granted"])
        let empty: Wire.Plugins = try Client.decode(S.reply(S.plugin("list", "empty"), .pluginAccessList))
        #expect(empty.plugins.isEmpty)
        // The phone grants with `plugin_access.grant` but removes access with `permissions.revoke`.
        let access: Wire.Access = try Client.decode(S.reply(S.plugin("switch", "grant"), .pluginAccessGrant))
        #expect(access.state == "granted")
        let paired: Wire.Access = try Client.decode(S.reply(S.plugin("paired-grant", "reply"), .pluginAccessGrant))
        #expect(paired.state == "granted")
        for filename in ["switch-admission", "switch-confirmation-refusals", "switch-install-refusals", "switch-revoke-commit-failure", "list"] {
            let entries = try S.dictionary("plugin-access-v1/\(filename).json")
            for value in entries.values {
                guard let object = value as? [String: Any],
                      let code = (object["error"] as? [String: Any])?["code"] as? String else { continue }
                do { _ = try S.reply(object, .pluginAccessGrant); Issue.record("Decoded \(code) as success") }
                catch { #expect(error.managementCode == code) }
            }
        }
    }

    @Test func abilitySamples() throws {
        let folder = S.folder.appendingPathComponent("ability-access-v1/management")
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
        for filename in names where filename.hasSuffix(".reply.json") {
            let stem = String(filename.dropLast(".reply.json".count))
            // The phone never sends these two: Cerebellum admits them only from computers.
            if stem.hasPrefix("get.") || stem == "guides" { continue }
            let op: FedOperation = switch stem.split(separator: ".").first {
            case "list": .abilityAccessList
            case "choices": .abilityAccessChoices
            case "revoke": .abilityAccessRevoke
            default: .abilityAccessGrant
            }
            let raw = try S.dictionary("ability-access-v1/management/\(filename)")
            if let expected = raw["outcome"] as? String ?? raw["code"] as? String {
                do { _ = try S.ability(stem, op); Issue.record("Decoded \(expected) as success") }
                catch { #expect(error.managementCode == expected) }
            } else {
                let body = try S.ability(stem, op)
                switch op {
                case .abilityAccessList:
                    let list: Wire.Abilities = try Client.decode(body)
                    #expect(list.abilities.contains { $0.title == "Calendar" })
                case .abilityAccessChoices:
                    let choices: Wire.Choices = try Client.decode(body)
                    #expect(choices.sections.first?.item_noun == "calendar")
                    #expect(choices.reach_digest.hasPrefix("sha256:"))
                default:
                    let access: Wire.Access = try Client.decode(body)
                    #expect(Wire.AccessState(rawValue: access.state) != nil)
                }
            }
        }
        #expect(names.count > 30)
    }

    @Test func abilityUnavailableSamples() throws {
        let fixtures = [
            ("list.unavailable", ["ability_changed": "none", "ability_version_revoked": "granted",
                                  "platform_unlisted": "none", "reach_unenforceable": "none"]),
            ("list.unavailable-host", ["ability_host_unavailable": "none"]),
        ]
        for (name, states) in fixtures {
            let list: Wire.Abilities = try Client.decode(S.ability(name, .abilityAccessList))
            let unavailable = list.abilities.filter { $0.unavailable != nil }
            #expect(unavailable.count == states.count)
            for (reason, state) in states {
                #expect(unavailable.first { $0.unavailable == reason }?.state == state)
            }
            #expect(list.abilities.filter { $0.unavailable == nil }.map(\.title) == ["Calendar", "Contacts", "Reminders"])
        }
    }

    @Test func rolesAndMemoryAndFlowTemplates() throws {
        for name in ["before-first-read", "computer-no-pin", "computer-pin", "invalid-pin", "persona-delegate", "persona-unread"] {
            let object = try S.dictionary("worker-roles-v1/\(name).json")
            let roles: Wire.WorkerRoles = try Client.decode(S.reply(object, .workerRoles))
            #expect(roles.contracts.count == 3)
        }
        let records = try #require(S.json("project-pack-v1.3/served.json") as? [[String: Any]])
        let record = try #require(records.first { $0["case"] as? String == "get-locked" })
        let pack: Wire.ProjectPack = try Client.decode(S.reply(try #require(record["reply"]), .projectGetPack))
        #expect(pack.pack?.title == "Software engineering")
        for (file, example, state) in [("list", "memory-pack", "set"), ("field-notes", "field-notes-memory-pack", "unset"),
                                       ("rootless-default-pack", "get-pack-by-id", "set")] {
            let cases = try #require(S.json("projects-place-v1.13/\(file).json") as? [[String: Any]])
            let item = try #require(cases.first { $0["case"] as? String == example })
            let read: Wire.ProjectPack = try Client.decode(S.reply(try #require(item["reply"]), .projectGetPack))
            #expect(read.state == state)
            #expect((read.pack != nil) == (state == "set"))
        }
        let chosen = try S.dictionary("mc-app-read-samples-v42/meta-memory-pack-chosen.json")
        let context: Wire.ContextPack = try Client.decode(S.reply(try #require(chosen["response"]), .sessionDataRead))
        #expect(context.row?.memory_packs?.project?.name == "@cortexkit/memory-swe")
        let templates: FlowTemplates = try Client.decode(FlowSamples.served("templates.json", method: .flowTemplates))
        #expect(templates.templates.first { $0.name == "phone-template" }?.purpose == "A test flow.")
    }

    @Test func detailsSuppliesTheVerbatimPersonaTitle() throws {
        let report = try S.dictionary("agent-details-v1/project-report.json")
        let reply = try #require(report["reply"])
        let details: AgentDetailsPage = try Client.decode(S.reply(reply, .agentDetails))
        #expect(details.persona?.title == "SWE head")
        // The v1.20 report names a catalog persona rather than a built-in one.
        #expect(details.persona?.sourceLine == "@cortexkit/persona-swe-head 1.2.3")
    }

    @Test func reviewedPermissionCallsSendOnlyTheChosenFields() throws {
        let features = ["transient-preview", "transient-preview-once"]
        let requests: [(FedOperation, [String: any Sendable])] = [
            (.permissionsListAll, ["clientFeatures": ["email-scope"], "since_version": "held"]),
            (.permissionsRevoke, ["module": "plexus", "id": "gmail-exact"]),
            (.consentPreviewOpen, ["elicitationId": "el_1", "clientFeatures": features]),
            (.consentAnswer, ["elicitationId": "el_1", "clientFeatures": features, "choiceId": "send",
                              "previewChallenge": String(repeating: "a", count: 64)])
        ]
        for (operation, params) in requests {
            #expect(FedManagementClient.moduleOverrides[operation.rawValue] == "cingulate")
            let wire = try FedManagementClient.wireParams(params, harness: "unused", sessionID: "unused",
                                                          callerDirectory: "unused", method: operation.rawValue)
            #expect(wire == (try FedJSONObject.snapshot(params)), "\(operation.rawValue)")
        }
    }

    @Test func accessWritesHaveNoUnapprovedEnvelopeFields() throws {
        for (operation, module) in [(FedOperation.pluginAccessGrant, "plexus"), (.abilityAccessGrant, "cerebellum"), (.projectGetPack, "entorhinal")] {
            #expect(FedManagementClient.moduleOverrides[operation.rawValue] == module)
            let body = try FedManagementClient.wireParams(["project_id": "id"], harness: "unused", sessionID: "unused",
                                                          callerDirectory: "unused", method: operation.rawValue)
            #expect(body == (try FedJSONObject.snapshot(["project_id": "id"])))
        }
    }
}

@MainActor
struct ConfigurationModelTests {
    typealias S = ConfigurationSamples
    typealias Wire = ConfigurationWire

    @Test func mixedSaveNamesOnlyChangedItemsAndNeverSendsTheEffectiveFallback() async throws {
        let host = ConfigurationTestHost()
        let capped = S.skill("capped", allowed: ["search", "off"], saved: "pinned", reason: "pin_limit")
        let inherited = S.skill("untouched")
        let granted = S.skill("source/selected", kind: "plugin_package", effective: "pinned", saved: "pinned")
        let unavailable = S.skill("not-checked", effective: nil, allowed: [], reason: "source_unavailable")
        await host.serveConfiguration(try S.skillBody(S.skillInventory("rev-opaque", [capped, inherited, granted, unavailable],
            unavailable: [["kind": "project", "reasonCode": "source_unavailable", "reason": "The project's skills couldn't be read."]])))
        let model = makeModel(host)
        await model.refresh()
        let skill = Wire.ItemKey(kind: .skill, id: "source/selected")
        model.change(skill) { $0.checked = false; $0.delivery = "off" }
        model.changeSkill(.init(kind: .skill, id: "capped"), to: "pinned", reviewedRevision: "rev-opaque")
        model.changeSkill(.init(kind: .skill, id: "not-checked"), to: "off", reviewedRevision: "rev-opaque")
        model.changeSkill(.init(kind: .skill, id: "untouched"), to: "search", reviewedRevision: "rev-opaque")
        #expect(model.draft.count == 0)
        model.changeSkill(skill, to: "default", reviewedRevision: "rev-opaque")
        model.change(.init(kind: .capability, id: "web.search/v1")) { $0.checked = false }
        #expect(model.draft.count == 2)
        await model.save()

        let requests = await host.configureRequests
        try #require(requests.count == 1)
        let sent = requests[0]
        #expect(sent["agentId"] == .string("agent_00000002"))
        #expect(sent["expectedRevision"] == .integer(6))
        #expect(sent["requestKey"] != nil)
        #expect(sent["skillInventoryRevision"] == .string("rev-opaque"))
        guard case let .array(changes)? = sent["changes"], changes.count == 2,
              case let .object(toolChange) = changes[0], case let .object(skillChange) = changes[1] else {
            Issue.record("Expected one tool change and one skill change")
            return
        }
        #expect(toolChange.dictionary == ["kind": .string("capability"), "id": .string("web.search/v1"), "checked": .boolean(false)])
        #expect(skillChange.dictionary == ["kind": .string("skill"), "id": .string("source/selected"), "delivery": .string("default")])
        #expect(await host.writes == [.agentConfigure])
    }

    @Test(arguments: ["skill_inventory_stale", "skill_source_unavailable"])
    func rejectedSkillBatchLeavesUnrelatedDraftsAndDoesNotSendAGrant(_ code: String) async throws {
        let host = ConfigurationTestHost()
        let key = Wire.ItemKey(kind: .skill, id: "fixture-notes")
        let tool = Wire.ItemKey(kind: .capability, id: "web.search/v1")
        await host.serveConfiguration(try S.skillBody(S.skillInventory("before", [S.skill()])))
        let model = makeModel(host)
        await model.refresh()
        let plugin = try #require(model.plugins?.first { $0.state == "none" })
        model.switchPlugin(plugin)
        model.change(tool) { $0.checked = false }
        model.changeSkill(key, to: "off", reviewedRevision: "before")
        await host.serveConfiguration(try S.skillBody(S.skillInventory("after", [])))
        await host.refuseConfigurationOnce(code)
        await model.save()

        #expect(await host.writes == [.agentConfigure])
        #expect(model.snapshot?.skillInventory?.revision == "after")
        #expect(model.draft.items[key] == nil)
        #expect(model.draft.items[tool]?.checked == false)
        #expect(model.draft.plugins[plugin.package] == true)
        #expect(model.status == ConfigurationWords.configurationRefusal(code, computer: model.computer))
    }

    @Test(arguments: [false, true])
    func aToolsOnlySaveDoesNotSupplyASkillRevision(_ hasInventory: Bool) async throws {
        let host = ConfigurationTestHost()
        if hasInventory {
            await host.serveConfiguration(try S.skillBody(S.skillInventory("optional", [S.skill("new-row")])))
        }
        let model = makeModel(host)
        await model.refresh()
        #expect((model.snapshot?.skillInventory != nil) == hasInventory)
        model.change(.init(kind: .skill, id: "fixture-notes")) { $0.delivery = "off" }
        #expect(model.draft.count == 0)
        model.change(.init(kind: .capability, id: "web.search/v1")) { $0.checked = false }
        #expect(model.canSave)
        await model.save()
        let requests = await host.configureRequests
        try #require(requests.count == 1)
        #expect(requests[0]["skillInventoryRevision"] == nil)
    }

    @Test func watchReplacesRevokedAndRegrantedSkillsWithoutReusingAnOldDraft() async throws {
        let host = ConfigurationTestHost()
        let tool = Wire.ItemKey(kind: .capability, id: "web.search/v1")
        let skill = Wire.ItemKey(kind: .skill, id: "pkg/notes")
        let title = "Notes"
        let row = S.skill(skill.id, title: title, source: "Package A", kind: "plugin_package", saved: "pinned", pin: "pending_remove")
        await host.serveConfiguration(try S.skillBody(S.skillInventory("granted", [row])))
        let model = makeModel(host)
        model.start()
        defer { model.stop() }
        try #require(await WatchTestSupport.eventually { await host.hasConfigurationWatch })
        model.change(tool) { $0.checked = false }
        model.changeSkill(skill, to: "off", reviewedRevision: "granted")

        var noLongerPinned = row
        noLongerPinned["pinState"] = "absent"
        await host.serveConfiguration(try S.skillBody(S.skillInventory("granted", [noLongerPinned])))
        try await host.sendConfigurationNotice()
        try #require(await WatchTestSupport.eventually { model.snapshot?.skillInventory?.item(skill)?.runningPin == .absent })
        #expect(model.draft.items[tool]?.checked == false)
        #expect(model.draft.items[skill]?.delivery == "off")

        await host.serveConfiguration(try S.skillBody(S.skillInventory("revoked", [])))
        try await host.sendConfigurationNotice()
        try #require(await WatchTestSupport.eventually { model.snapshot?.skillInventory?.revision == "revoked" })
        #expect(model.snapshot?.skillInventory?.items.isEmpty == true)
        #expect(model.draft.items[skill] == nil)

        await host.serveConfiguration(try S.skillBody(S.skillInventory("regranted", [row])))
        try await host.sendConfigurationNotice()
        try #require(await WatchTestSupport.eventually { model.snapshot?.skillInventory?.revision == "regranted" })
        #expect(model.snapshot?.revision == 6)
        #expect(model.snapshot?.skillInventory?.item(skill)?.override == .pinned)
        #expect(model.draft.items[tool]?.checked == false)
        model.changeSkill(skill, to: "off", reviewedRevision: "granted")
        #expect(model.draft.items[skill] == nil)
        #expect(await host.writes.isEmpty)
    }

    @Test func configureThenPluginThenAbilityAndKeepOnlyRefusedEdit() async throws {
        let host = ConfigurationTestHost(refusePlugin: true)
        let model = makeModel(host)
        await model.refresh()
        model.change(.init(kind: .capability, id: "web.search/v1")) { $0.checked = true; $0.delivery = "pinned" }
        let plugin = try #require(model.plugins?.first)
        model.switchPlugin(plugin)
        let ability = try #require(model.abilities?.first { $0.title == "Calendar" })
        model.switchAbility(ability)
        try await waitForChoices(model, id: ability.ability)
        let section = try #require(model.abilityEdits[ability.ability]?.choices.sections.first)
        model.togglePick(try #require(section.options.first?.id), section: section, ability: ability.ability)
        #expect(model.draft.saveTitle() == "Verify it’s you to save")
        await model.save()
        #expect(await host.writes == [.agentConfigure, .pluginAccessGrant, .abilityAccessGrant])
        #expect(model.draft.count == 1)
        #expect(model.draft.plugins[plugin.package] == true)
        #expect(model.draft.saveTitle() == "Save")
        #expect(model.pluginErrors[plugin.package] == "Drive files stays off. Verifying it’s you didn’t complete.")
        #expect(model.abilities?.first { $0.ability == ability.ability }?.state == "granted")
    }

    @Test func changedElsewhereKeepsMarksThatStillApply() async throws {
        let host = ConfigurationTestHost()
        let model = makeModel(host)
        await model.refresh()
        let key = Wire.ItemKey(kind: .capability, id: "web.search/v1")
        model.change(key) { $0.delivery = "direct" }
        await host.serve("after_option_save")
        await model.refresh()
        #expect(model.snapshot?.revision == 2)
        #expect(model.draft.items[key]?.delivery == "direct")
        #expect(model.status == ConfigurationWords.changed)
    }

    @Test func configurationWatchNoticeTriggersAReadInsteadOfApplyingItsRevision() async throws {
        let host = ConfigurationTestHost()
        let model = makeModel(host)
        model.start()
        defer { model.stop() }
        for _ in 0..<200 {
            if await host.hasConfigurationWatch { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(await host.hasConfigurationWatch)
        await host.serve("after_option_save")
        try await host.sendConfigurationNotice()
        for _ in 0..<200 where model.snapshot?.revision != 2 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(await host.configurationReads == 2)
        #expect(model.snapshot?.revision == 2)
    }

    @Test func lostReplyIsReadBackWithoutResending() async throws {
        let host = ConfigurationTestHost(loseConfigurationReply: true)
        let model = makeModel(host)
        await model.refresh()
        let key = Wire.ItemKey(kind: .capability, id: "web.search/v1")
        model.change(key) { $0.checked = true; $0.delivery = "pinned" }
        var checking = false
        model.onChange = { checking = checking || model.awaitingReadBack }
        defer { model.onChange = nil }
        await model.save()
        #expect(checking)
        #expect(await host.writes == [.agentConfigure])
        #expect(await host.configurationReads == 2)
        #expect(model.status == "Saved")
        #expect(model.draft.count == 0)
    }

    @Test func aRetryReusesTheKeyForTheSameConfigurationChange() async throws {
        let host = ConfigurationTestHost(loseConfigurationReply: true, commits: false)
        let model = makeModel(host)
        await model.refresh()
        model.change(.init(kind: .capability, id: "shell.exec/v1")) { $0.checked = true }
        await model.save()
        #expect(model.status == ConfigurationWords.notSaved)
        #expect(model.draft.count == 1)
        await model.save()
        let keys = await host.requestKeys
        #expect(keys.count == 2)
        #expect(Set(keys).count == 1)
    }

    @Test func togglingAFlowSendsNoSettings() async throws {
        let host = ConfigurationTestHost()
        let saved = try S.configurationEntry("after_changes")
        let envelope = try #require(saved["reply"] as? [String: Any])
        var result = try #require(envelope["result"] as? [String: Any])
        var flows = try #require(result["flows"] as? [[String: Any]])
        let index = try #require(flows.firstIndex { $0["package"] as? String == "phone-template" })
        // Older computers include saved parameters that the phone should neither display nor send back.
        flows[index]["settings"] = ["tone": "short"]
        result["flows"] = flows
        await host.serveConfiguration(try S.reply(["result": result], .agentConfiguration))
        let model = makeModel(host)
        await model.refresh()
        let flow = try #require(model.snapshot?.flows.first { $0.package == "phone-template" })
        let page = ConfigurationPage(model: model, startRead: false)
        page.loadViewIfNeeded()
        // Open Flows by its tab, and the flow's kind under Available, as a person would.
        try Self.tapTab("Automations", in: page)
        try #require(descendants(page.view).compactMap { $0 as? UIControl }
            .first { $0.accessibilityIdentifier == "flow-group" && $0.accessibilityLabel?.hasPrefix("On demand,") == true })
            .sendActions(for: .touchUpInside)
        let views = descendants(page.view)
        let labels = views.compactMap { ($0 as? UILabel)?.text }
        #expect(labels.contains(flow.package), "the setting's package name is missing")
        #expect(!labels.contains("Tone: short"))
        let controls = views.compactMap { $0 as? UIControl }.filter { $0.accessibilityLabel?.hasPrefix(flow.title) == true }
        #expect(controls.count == 1)
        let checkbox = try #require(controls.first as? UIButton)
        checkbox.sendActions(for: .touchUpInside)
        await model.save()
        let params = try #require(await host.configuredParams)
        guard case let .array(changes)? = params["changes"], case let .object(change)? = changes.first else {
            Issue.record("Configure did not send a flow change")
            return
        }
        #expect(changes.count == 1)
        #expect(change.dictionary == ["id": .string("phone-template"), "kind": .string("flow"), "checked": .boolean(false)])
    }

    @Test(arguments: [
        ("flow_change_pending", "This automation is already waiting for setup."),
        ("flow_change_must_be_alone", "Save this automation separately from other changes."),
        ("flow_not_installed", "Install this automation in the Catalog first."),
        ("flow_unavailable", "This automation isn’t available right now."),
        ("flow_change_refused", "The Automations service refused to turn this on."),
    ])
    func flowTurnOnRefusalsShowPhoneCopy(_ sample: String, _ line: String) async throws {
        let (host, model, flow, expected) = try await stageFlowTurnOn([sample])
        let page = ConfigurationPage(model: model, startRead: false)
        page.loadViewIfNeeded()
        await model.save()

        #expect(model.draft.items[flow]?.checked == true)
        let views = descendants(page.view)
        let labels = views.compactMap { $0 as? UILabel }
        #expect(labels.contains { $0.text == line })
        let reply = try #require(S.configurationEntry(sample)["reply"] as? [String: Any])
        let remoteMessage = try #require(reply["message"] as? String)
        #expect(!labels.contains { $0.text?.contains(remoteMessage) == true })
        // No refusal code is shown on the page, including the second code that a `flow_change_refused` reply carries in its detail.
        #expect(!views.contains { ($0 as? UIButton)?.configuration?.title == "Details" })
        #expect(!labels.contains { $0.text == "version_revoked" || $0.text == sample })
        try await expectFirstFlowRequest(host, expected: expected)
    }

    @Test(arguments: [false, true])
    func unconfirmedFlowKeepsItsMarkAndReplaysOriginalRequestAfterRefresh(_ stageAnotherEdit: Bool) async throws {
        let (host, model, flow, expected) = try await stageFlowTurnOn(["flow_change_unconfirmed", "flow_change_applied"])
        let page = ConfigurationPage(model: model, startRead: false)
        page.loadViewIfNeeded()
        let waiting = "Turning this automation on is still waiting for setup. Press Save again to check."

        await model.save()
        #expect(model.status == waiting)
        #expect(model.draft.items[flow]?.checked == true)
        #expect(model.canSave)
        try await expectFirstFlowRequest(host, expected: expected)

        await host.serveConfiguration(try S.flowSnapshot(revision: 6, package: flow.id, checked: true,
                                                         inventory: S.skillInventory("skills-1", [S.skill()])))
        await model.refresh()
        #expect(model.snapshot?.revision == 6)
        #expect(model.draft.items[flow]?.checked == true)
        #expect(model.canSave)
        #expect(descendants(page.view).compactMap { $0 as? UILabel }.contains { $0.text == waiting })
        // The waiting flow sits under Automatic on the Flows tab, whose kinds start folded.
        try Self.tapTab("Automations", in: page)
        try #require(descendants(page.view).compactMap { $0 as? UIControl }
            .first { $0.accessibilityIdentifier == "flow-group" && $0.accessibilityLabel?.hasPrefix("Automatic,") == true })
            .sendActions(for: .touchUpInside)
        let views = descendants(page.view)
        let toggle = try #require(views.compactMap { $0 as? UIButton }.first { $0.accessibilityLabel == flow.id })
        #expect(!toggle.isEnabled)

        if stageAnotherEdit {
            let skill = Wire.ItemKey(kind: .skill, id: "fixture-notes")
            model.changeSkill(skill, to: "pinned", reviewedRevision: "skills-1")
            #expect(model.draft.items[skill]?.delivery == "pinned")
            #expect(model.status == waiting)
        }
        await model.save()

        let requests = await host.configureRequests
        try #require(requests.count == (stageAnotherEdit ? 3 : 2))
        #expect(requests[0].dictionary == requests[1].dictionary)
        if stageAnotherEdit {
            #expect(requests[2]["requestKey"] != requests[0]["requestKey"])
            #expect(requests[2]["expectedRevision"] == .integer(6))
            guard case let .array(changes)? = requests[2]["changes"], case let .object(change)? = changes.first else {
                Issue.record("No separate request for the newer skill change")
                return
            }
            #expect(changes.count == 1)
            #expect(change.dictionary == ["id": .string("fixture-notes"), "kind": .string("skill"), "delivery": .string("pinned")])
            #expect(requests[2]["skillInventoryRevision"] == .string("skills-1"))
        }
        #expect(model.status == "Saved")
        #expect(model.draft.count == 0)
        #expect(model.snapshot?.flows.first { $0.key == flow }?.checked == true)
    }

    @Test func lostFlowReplayKeepsTheOriginalRequestForManualSave() async throws {
        let (host, model, flow, expected) = try await stageFlowTurnOn(
            ["flow_change_unconfirmed"], loseConfigurationReply: true)
        await model.save()
        try await expectFirstFlowRequest(host, expected: expected)

        // The phone cannot tell if the replay reached the computer, and the flow still reads as off.
        await model.save()
        #expect(await host.settlementReads == 1)
        #expect(await host.configurationReads == 2)
        #expect(model.snapshot?.flows.first { $0.key == flow }?.checked == false)
        #expect(model.status == ConfigurationWords.flowUnconfirmed)
        #expect(model.draft.items[flow]?.checked == true)
        #expect(model.canSave)

        await host.serveConfiguration(try S.flowSnapshot(revision: 6, package: flow.id, checked: false))
        await model.refresh()
        let beforeManualSave = await host.configureRequests
        try #require(beforeManualSave.count == 2)
        #expect(beforeManualSave[0].dictionary == beforeManualSave[1].dictionary)
        #expect(model.snapshot?.revision == 6)
        #expect(model.status == ConfigurationWords.flowUnconfirmed)
        #expect(model.draft.items[flow]?.checked == true)
        #expect(model.canSave)

        await host.scriptConfigurationReplies(["flow_change_applied"])
        await host.serveConfiguration(try S.flowSnapshot(revision: 7, package: flow.id, checked: true))
        await model.save()
        let requests = await host.configureRequests
        try #require(requests.count == 3)
        #expect(requests[2].dictionary == beforeManualSave[0].dictionary)
        #expect(model.draft.count == 0)
        #expect(model.status == "Saved")
        #expect(model.snapshot?.flows.first { $0.key == flow }?.checked == true)
    }

    /// The page with two flows that are on nobody's list, as the computer
    /// serves it at `revision` with `on` of them turned on.
    private static func unlistedFlowsPage(revision: Int, on: Set<String> = [], tool: Bool = true) throws -> Data {
        var entry = try S.configurationEntry("installed_unlisted_catalog_flow")
        var reply = try #require(entry["reply"] as? [String: Any])
        var result = try #require(reply["result"] as? [String: Any])
        var other = try #require(result["other"] as? [String: Any])
        let sample = try #require((other["flows"] as? [[String: Any]])?.first)
        other["flows"] = ["@example/tides", "@example/birds"].map { package in
            sample.merging(["package": package, "title": package, "checked": on.contains(package), "state": on.contains(package) ? "on" : "off",
                            "can_turn_on": !on.contains(package), "can_turn_off": on.contains(package)]) { $1 }
        }
        result["other"] = other
        result["revision"] = revision
        if !tool {
            let capabilities = try #require(result["capabilities"] as? [[String: Any]])
            result["capabilities"] = capabilities.map { $0["tag"] as? String == "web.search/v1" ? $0.merging(["checked": false, "state": "off"]) { $1 } : $0 }
        }
        reply["result"] = result
        entry = reply
        return try JSONSerialization.data(withJSONObject: entry)
    }

    private static func saved(_ revision: Int) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["result": ["revision": revision, "outcome": "applied"]])
    }

    /// The computer turns a flow on that's on nobody's list only as the one
    /// change of a request. The person marks what they like and presses Save
    /// once.
    @Test func newFlowsGoOutOneByOneAfterEverythingElse() async throws {
        let (tides, birds) = (Wire.ItemKey(kind: .flow, id: "@example/tides"), Wire.ItemKey(kind: .flow, id: "@example/birds"))
        let tool = Wire.ItemKey(kind: .capability, id: "web.search/v1")
        let host = ConfigurationTestHost()
        await host.serveConfigurationEnvelope(try Self.unlistedFlowsPage(revision: 4))
        await host.scriptConfigureReplies([
            .envelope(try Self.saved(5), nextPage: try Self.unlistedFlowsPage(revision: 5, tool: false)),
            .envelope(try Self.saved(6), nextPage: try Self.unlistedFlowsPage(revision: 6, on: ["@example/birds"], tool: false)),
            .envelope(try Self.saved(7), nextPage: try Self.unlistedFlowsPage(revision: 7, on: ["@example/birds", "@example/tides"], tool: false)),
        ])
        let model = makeModel(host)
        await model.refresh()
        model.change(tides) { $0.checked = true }
        model.change(birds) { $0.checked = true }
        model.change(tool) { $0.checked = false }
        try #require(model.draft.count == 3)
        await model.save()

        let requests = await host.configureRequests
        try #require(requests.count == 3)
        #expect(requests.map { $0["expectedRevision"] } == [.integer(4), .integer(5), .integer(6)])
        let ids = requests.map { request -> [String] in
            guard case let .array(changes)? = request["changes"] else { return [] }
            return changes.compactMap { if case let .object(change) = $0, case let .string(id)? = change["id"] { id } else { nil } }
        }
        #expect(ids == [["web.search/v1"], ["@example/birds"], ["@example/tides"]])
        #expect(await Set(host.requestKeys).count == 3)
        #expect(model.draft.count == 0 && model.status == "Saved")
    }

    /// One flow's refusal concerns that flow. The other one still goes out,
    /// and the refused one stays marked with its reason.
    @Test func aRefusedNewFlowDoesntStopTheNextOne() async throws {
        let (tides, birds) = (Wire.ItemKey(kind: .flow, id: "@example/tides"), Wire.ItemKey(kind: .flow, id: "@example/birds"))
        let host = ConfigurationTestHost()
        await host.serveConfigurationEnvelope(try Self.unlistedFlowsPage(revision: 4))
        let refusal = try JSONSerialization.data(withJSONObject: ["code": "flow_unavailable", "message": "private words"])
        await host.scriptConfigureReplies([
            .envelope(refusal, nextPage: nil),
            .envelope(try Self.saved(5), nextPage: try Self.unlistedFlowsPage(revision: 5, on: ["@example/tides"])),
        ])
        let model = makeModel(host)
        await model.refresh()
        model.change(tides) { $0.checked = true }
        model.change(birds) { $0.checked = true }
        await model.save()
        #expect(await host.configureRequests.count == 2)
        #expect(model.draft.items[birds]?.checked == true && model.draft.items[tides] == nil)
        #expect(model.status == "This automation isn’t available right now.")
    }

    /// Somebody else has saved in between: what is still marked waits for
    /// another look.
    @Test func newFlowsWaitWhenTheConfigurationHasChangedMeanwhile() async throws {
        let (tides, birds) = (Wire.ItemKey(kind: .flow, id: "@example/tides"), Wire.ItemKey(kind: .flow, id: "@example/birds"))
        let host = ConfigurationTestHost()
        await host.serveConfigurationEnvelope(try Self.unlistedFlowsPage(revision: 4))
        let refusal = try JSONSerialization.data(withJSONObject: ["code": "configuration_changed", "message": "private words"])
        await host.scriptConfigureReplies([.envelope(refusal, nextPage: try Self.unlistedFlowsPage(revision: 9))])
        let model = makeModel(host)
        await model.refresh()
        model.change(tides) { $0.checked = true }
        model.change(birds) { $0.checked = true }
        await model.save()
        #expect(await host.configureRequests.count == 1)
        #expect(model.draft.count == 2 && model.status == ConfigurationWords.changed)
    }

    private func stageFlowTurnOn(_ replies: [String], loseConfigurationReply: Bool = false) async throws -> (
        ConfigurationTestHost, ConfigurationModel, Wire.ItemKey, [String: Any]
    ) {
        let entry = try S.configurationEntry(try #require(replies.first))
        let request = try #require(entry["request"] as? [String: Any])
        var params = try #require(request["params"] as? [String: Any])
        // One recording also switches a skill the way older builds did. The phone now sets a skill's delivery
        // from the skill list, so it can't make that change and the request holds only the flow.
        let changes = try #require(params["changes"] as? [[String: Any]]).filter { $0["kind"] as? String != "skill" }
        params["changes"] = changes
        let flowChange = try #require(changes.first { $0["kind"] as? String == "flow" })
        let flow = Wire.ItemKey(kind: .flow, id: try #require(flowChange["id"] as? String))
        let revision = try #require(params["expectedRevision"] as? Int)
        let host = ConfigurationTestHost(loseConfigurationReply: loseConfigurationReply)
        await host.scriptConfigurationReplies(replies)
        await host.serveConfiguration(try S.flowSnapshot(revision: revision, package: flow.id, checked: false))
        let model = makeModel(host)
        await model.refresh()
        for change in changes {
            let rawKind = try #require(change["kind"] as? String)
            let kind = try #require(Wire.ItemKey.Kind(rawValue: rawKind))
            let id = try #require(change["id"] as? String)
            let checked: Bool = try #require(change["checked"] as? Bool)
            model.change(.init(kind: kind, id: id)) { $0.checked = checked }
        }
        return (host, model, flow, params)
    }

    private func expectFirstFlowRequest(_ host: ConfigurationTestHost, expected: [String: Any]) async throws {
        let requests = await host.configureRequests
        try #require(requests.count == 1)
        var params = expected
        let key: String = try #require(await host.requestKeys.first)
        try #require(!key.isEmpty)
        params["requestKey"] = key
        let wire = try FedJSONObject.snapshot(params)
        #expect(requests[0].dictionary == wire.dictionary)
    }

    @Test func abilityRevokeAndAnUnknownValueNeverOfferAWriteControl() async throws {
        let host = ConfigurationTestHost(grantedAbility: true)
        let model = makeModel(host)
        await model.refresh()
        let calendar = try #require(model.abilities?.first { $0.title == "Calendar" })
        model.switchAbility(calendar)
        #expect(model.draft.abilities[calendar.ability] == .turnOff)
        #expect(model.draft.saveTitle() == "Save")
        let base = try S.snapshot()
        let known = try #require(base.capabilities.first { $0.editable })
        let future = Wire.Capability(tag: known.tag, title: known.title, summary: known.summary, checked: known.checked,
                                    locked: known.locked, need: known.need, state: known.state, delivery: "future",
                                    deliveries: known.deliveries, served_by: known.served_by, candidates: known.candidates, tools: known.tools,
                                    candidate_tools: known.candidate_tools)
        let snapshot = Wire.Snapshot(revision: base.revision, persona: base.persona, capabilities: [future], flows: [], other: nil)
        let unknown = makeModel(host, snapshot: snapshot)
        unknown.change(future.key) { $0.checked = !future.checked }
        #expect(unknown.draft.count == 0)
        #expect(!future.editable)
    }

    @Test func plainAbilityRevokeTurnsAccessOff() async throws {
        let host = ConfigurationTestHost(grantedAbility: true)
        let model = makeModel(host)
        await model.refresh()
        let row = try #require(model.abilities?.first { $0.title == "Calendar" })
        model.switchAbility(row)
        await model.save()

        let saved = try #require(model.abilities?.first { $0.ability == row.ability })
        #expect(!model.abilityOn(saved) && model.abilityWithdrawalLine(saved) == nil)
        #expect(model.draft.count == 0 && model.status == "Saved")
        #expect(await host.writes == [.abilityAccessRevoke])
    }

    private static let mailAbility = "@cortexkit/ability-mail-drafts"
    private static let withdrawalMessage = "Access is off. Apple Mail may still finish an email or draft that was already handed to it."

    private static func mailAbilityRow(state: String) -> [String: Any] {
        ["ability": mailAbility, "acts": true, "state": state, "title": "Apple Mail drafts", "version": "1.0.0"]
    }

    @Test func anUnconfirmedAbilityRevokeSavesTheDraftAndCheckAgainCanConfirmIt() async throws {
        let host = ConfigurationTestHost()
        var second = Self.mailAbilityRow(state: "granted")
        second["ability"] = "@test/ability-other"
        second["title"] = "Another ability"
        await host.serveAbilityList(try S.reply(["result": ["abilities": [Self.mailAbilityRow(state: "granted"), second]]], .abilityAccessList))
        let model = makeModel(host)
        await model.refresh()
        let rows = try #require(model.abilities)
        for row in rows { model.switchAbility(row) }
        model.change(.init(kind: .capability, id: "web.search/v1")) { $0.checked = true; $0.delivery = "pinned" }
        let unconfirmed = try JSONSerialization.data(withJSONObject: ["outcome": "save_unconfirmed", "message": Self.withdrawalMessage])
        let confirmed = try S.data("ability-access-v1/management/revoke.reply.json")
        await host.serveAbilityRevocations([.envelope(unconfirmed), .envelope(confirmed), .envelope(unconfirmed), .envelope(confirmed)])
        await model.save()

        let saved = try #require(model.abilities?.first { $0.ability == Self.mailAbility })
        #expect(!model.abilityOn(saved) && model.abilityWithdrawalLine(saved) == Self.withdrawalMessage)
        #expect(model.abilityErrors[saved.ability] == nil)
        #expect(model.draft.count == 0 && model.status == "Saved" && !model.awaitingReadBack)
        #expect(await host.writes == [.agentConfigure, .abilityAccessRevoke, .abilityAccessRevoke])

        await model.recheckAbility(Self.mailAbility)
        let stillWaiting = try #require(model.abilities?.first { $0.ability == Self.mailAbility })
        #expect(model.abilityWithdrawalLine(stillWaiting) == Self.withdrawalMessage)
        await model.recheckAbility(Self.mailAbility)
        let finished = try #require(model.abilities?.first { $0.ability == Self.mailAbility })
        #expect(!model.abilityOn(finished) && model.abilityWithdrawalLine(finished) == nil)
        let requests = await host.abilityRevokeRequests
        #expect(requests.count == 4 && requests[0] == requests[2] && requests[0] == requests[3])
    }

    @Test(arguments: ["plain-list", "unconfirmed-list", "unconfirmed-receipt"])
    func aLostAbilityRevokeReadsBackItsWithdrawal(_ source: String) async throws {
        let host = ConfigurationTestHost()
        await host.serveAbilityList(try S.reply(["result": ["abilities": [Self.mailAbilityRow(state: "granted")]]], .abilityAccessList))
        let model = makeModel(host)
        await model.refresh()
        let row = try #require(model.abilities?.first)
        model.switchAbility(row)
        var listed = Self.mailAbilityRow(state: "none")
        if source == "unconfirmed-list" { listed["withdrawal"] = "unconfirmed" }
        await host.serveAbilityList(try S.reply(["result": ["abilities": [listed]]], .abilityAccessList))
        let recorded = source == "unconfirmed-receipt" ? try JSONSerialization.data(withJSONObject: [
            "outcome": "save_unconfirmed", "message": Self.withdrawalMessage,
        ]) : nil
        await host.serveAbilityRevocations([.lost(recorded: recorded)])
        await model.save()

        let saved = try #require(model.abilities?.first)
        let line: String? = switch source {
        case "unconfirmed-list": "Access is off. Work that was already started may still finish."
        case "unconfirmed-receipt": Self.withdrawalMessage
        default: nil
        }
        #expect(!model.abilityOn(saved) && model.abilityWithdrawalLine(saved) == line)
        #expect(model.draft.count == 0 && model.status == "Saved" && !model.awaitingReadBack)
        #expect(await host.settlementReads == 1)
        #expect(await host.writes == [.abilityAccessRevoke])
    }

    @Test func anInitiallyUnconfirmedAbilityOffersCheckAgainUntilTurnOnIsStaged() async throws {
        let host = ConfigurationTestHost()
        var listed = Self.mailAbilityRow(state: "none")
        listed["withdrawal"] = "unconfirmed"
        listed["message"] = Self.withdrawalMessage
        await host.serveAbilityList(try S.reply(["result": ["abilities": [listed]]], .abilityAccessList))
        let model = makeModel(host)
        await model.refresh()
        let page = ConfigurationPage(model: model, startRead: false)
        page.loadViewIfNeeded()
        try Self.tapTab("Abilities", in: page)
        func checkAgain() -> UIButton? {
            descendants(page.view).compactMap { $0 as? UIButton }.first { $0.configuration?.title == "Check again" }
        }
        func hasMessage() -> Bool { descendants(page.view).contains { ($0 as? UILabel)?.text == Self.withdrawalMessage } }
        let toggle = try #require(descendants(page.view).compactMap { $0 as? UIButton }.first { $0.accessibilityLabel == "Apple Mail drafts" })
        #expect(toggle.isEnabled && toggle.accessibilityValue == "Off")
        #expect(checkAgain()?.isEnabled == true && hasMessage())
        toggle.sendActions(for: .touchUpInside)
        #expect(checkAgain() == nil && !hasMessage())
        model.discard()
        #expect(checkAgain()?.isEnabled == true && hasMessage())
        #expect(await host.writes.isEmpty)
    }

    @Test func repickingAnAlreadyGrantedAbilityNeedsTheCheck() async throws {
        let model = makeModel(ConfigurationTestHost(grantedAbility: true))
        await model.refresh()
        let item = try #require(model.abilities?.first { $0.title == "Calendar" })
        model.openChoices(item)
        try await waitForChoices(model, id: item.ability)
        let added = try #require(model.abilityEdits[item.ability]?.choices.sections.first)
        let option = try #require(added.options.last)
        model.togglePick(option.id, section: added, ability: item.ability)
        #expect(model.draft.saveTitle() == "Verify it’s you to save")
        model.togglePick(option.id, section: added, ability: item.ability)
        #expect(model.draft.saveTitle() == "Save")
    }

    @Test(arguments: [
        (false, "helper_unverified",
         "Calendar stays off. Alfonso couldn’t verify the Calendar reader on home-mac. Update Browser and Computer Use there."),
        (true, "helper_revision_mismatch",
         "Calendar stays on. The Calendar reader and Browser and Computer Use are different versions on home-mac. "
             + "Update Browser and Computer Use there."),
    ])
    func readerGrantRefusalUsesCurrentMatchingState(granted: Bool, reason: String, line: String) async throws {
        let host = ConfigurationTestHost(grantedAbility: granted)
        await host.serveAbilityRefusal(try Self.readerRefusal(reason, token: "cap/calendar.read@1"), for: .abilityAccessGrant)
        let model = makeModel(host)
        await model.refresh()
        let item = try #require(model.abilities?.first { $0.title == "Calendar" })
        if granted { model.openChoices(item) } else { model.switchAbility(item) }
        try await waitForChoices(model, id: item.ability)
        let section = try #require(model.abilityEdits[item.ability]?.choices.sections.first)
        model.togglePick(try #require(section.options.last?.id), section: section, ability: item.ability)

        await model.save()

        #expect(await host.writes == [.abilityAccessGrant])
        #expect(model.abilityErrors[item.ability] == line)
        #expect(model.abilities?.first { $0.ability == item.ability }?.state == item.state)
    }

    @Test(arguments: [
        (#"{"detail":{"reason":"helper_unverified","token":"cap/calendar.read@1"},"outcome":"ability_store_unavailable"}"#,
         "Alfonso couldn’t verify the Calendar reader on home-mac. Update Browser and Computer Use there."),
        (#"{"detail":{"reason":"helper_revision_mismatch","token":"cap/calendar.read@1"},"outcome":"ability_store_unavailable"}"#,
         "The Calendar reader and Browser and Computer Use are different versions on home-mac. "
             + "Update Browser and Computer Use there."),
    ])
    func readerChoicesRefusalUsesRecordedWireBody(reply: String, line: String) async throws {
        let body = Data(reply.utf8)
        let withState = try await abilityChoicesRefusalLine(body)
        #expect(withState == "Calendar stays off. " + line)

        let refusal = try Self.decodedChoicesRefusal(body)
        let withoutState = ConfigurationWords.abilityRefusal(refusal, title: "Calendar", computer: "home-mac",
                                                             on: true, noun: nil, currentAbility: nil)
        #expect(withoutState == line)
    }

    @Test(arguments: [
        ("cap/mail.read@1", "helper_unverified",
         "Alfonso couldn’t verify the Mail reader on home-mac. Update Browser and Computer Use there."),
        ("cap/messages.read@1", "helper_revision_mismatch",
         "The Messages reader and Browser and Computer Use are different versions on home-mac. Update Browser and Computer Use there."),
        ("cap/contacts.read@1", "helper_unverified",
         "Alfonso couldn’t verify the Contacts reader on home-mac. Update Browser and Computer Use there."),
        ("cap/reminders.read@1", "helper_unverified",
         "Alfonso couldn’t verify the Reminders reader on home-mac. Update Browser and Computer Use there."),
    ])
    func readerChoicesRefusalNamesItsStoreWithoutBorrowingState(token: String, reason: String, line: String) async throws {
        let actual = try await abilityChoicesRefusalLine(Self.readerRefusal(reason, token: token))
        #expect(actual == line)
    }

    @Test func readerRefusalOmitsPrefixForACatalogAbilityWithTheSameTitle() async throws {
        let host = ConfigurationTestHost()
        let listed: [String: Any] = ["ability": "@example/mail-reader", "title": "Mail", "state": "none",
                                     "version": "1.0.0", "acts": false]
        await host.serveAbilityList(try S.reply(["result": ["abilities": [listed]]], .abilityAccessList))
        let reply = try Self.readerRefusal("helper_unverified", token: "cap/mail.read@1")
        let actual = try await abilityChoicesRefusalLine(reply, title: "Mail", host: host)
        #expect(actual == "Alfonso couldn’t verify the Mail reader on home-mac. Update Browser and Computer Use there.")
    }

    @Test func readerRefusalOmitsPrefixForAnUnknownToken() throws {
        let body = try Self.readerRefusal("helper_unverified", token: "cap/calendar.read@2")
        let refusal = try Self.decodedChoicesRefusal(body)
        let current = Wire.Ability(ability: "@cortexkit/ability-calendar", acts: false, state: "granted", title: "Calendar",
                                   version: "1.0.0", unavailable: nil)
        let line = ConfigurationWords.abilityRefusal(refusal, title: "Calendar", computer: "home-mac",
                                                     on: true, noun: nil, currentAbility: current)
        #expect(line == "Alfonso couldn’t verify the Calendar reader on home-mac. Update Browser and Computer Use there.")
    }

    @Test func sourceMissingStillUsesMissingSourceWording() async throws {
        let reply = try S.data("ability-access-v1/management/ability_store_unavailable.source_missing.reply.json")
        let actual = try await abilityChoicesRefusalLine(reply)
        #expect(actual == "Calendar stays off: what it reads isn’t on home-mac.")

        let refusal = try Self.decodedChoicesRefusal(reply)
        let unnamed = ConfigurationWords.abilityRefusal(refusal, title: "Calendar", computer: nil,
                                                        on: true, noun: nil, currentAbility: nil)
        #expect(unnamed == "Calendar stays off: what it reads isn’t on Unnamed computer.")
    }

    private static func readerRefusal(_ reason: String, token: String) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["outcome": "ability_store_unavailable",
                                                    "detail": ["reason": reason, "token": token]])
    }

    private static func decodedChoicesRefusal(_ body: Data) throws -> ManagementCallError {
        let error = #expect(throws: ManagementCallError.self) {
            try FedManagementClient.decodeReply(body: body, method: FedOperation.abilityAccessChoices.rawValue)
        }
        return try #require(error)
    }

    private func abilityChoicesRefusalLine(_ reply: Data, title: String = "Calendar",
                                           host: ConfigurationTestHost = .init()) async throws -> String {
        await host.serveAbilityRefusal(reply, for: .abilityAccessChoices)
        let model = makeModel(host)
        await model.refresh()
        let item = try #require(model.abilities?.first { $0.title == title })
        model.switchAbility(item)
        for _ in 0..<100 where model.choicesLoading != nil { try await Task.sleep(for: .milliseconds(5)) }
        return try #require(model.abilityErrors[item.ability])
    }

    @Test func unavailableGrantedCanOnlyBeTurnedOff() async throws {
        let host = ConfigurationTestHost(grantedAbility: true)
        await host.serveAbilityList(try S.ability("list.unavailable", .abilityAccessList))
        let model = makeModel(host)
        let page = ConfigurationPage(model: model, startRead: false)
        page.loadViewIfNeeded()
        await model.refresh()
        try Self.tapTab("Abilities", in: page)
        let item = try #require(model.abilities?.first { $0.unavailable == "ability_version_revoked" })
        let buttons = descendants(page.view).compactMap { $0 as? UIButton }
        let check = try #require(buttons.first { $0.accessibilityLabel == item.title && $0.accessibilityValue == "On" })
        #expect(check.isEnabled)
        let open = descendants(page.view).compactMap { $0 as? UIControl }.first {
            !($0 is UIButton) && ($0.accessibilityLabel?.contains("The publisher withdrew this version.") == true)
        }
        #expect(open == nil)
        model.openChoices(item)
        #expect(model.expandedAbility == nil)
        model.switchAbility(item)
        #expect(model.draft.abilities[item.ability] == .turnOff)
        model.switchAbility(item)
        #expect(model.draft.abilities[item.ability] == .turnOff)
    }

    @Test func unavailableOffCannotBeTurnedOn() async throws {
        let host = ConfigurationTestHost()
        await host.serveAbilityList(try S.ability("list.unavailable", .abilityAccessList))
        let model = makeModel(host)
        let page = ConfigurationPage(model: model, startRead: false)
        page.loadViewIfNeeded()
        await model.refresh()
        try Self.tapTab("Abilities", in: page)
        let item = try #require(model.abilities?.first { $0.unavailable == "ability_changed" })
        let buttons = descendants(page.view).compactMap { $0 as? UIButton }
        let checks = buttons.filter { $0.accessibilityLabel == item.title && $0.accessibilityValue == "Off" }
        #expect(checks.count == 3)
        #expect(checks.allSatisfy { !$0.isEnabled })
        model.switchAbility(item)
        #expect(!model.abilityOn(item))
        #expect(model.draft.abilities[item.ability] == nil)
    }

    @Test func becomingUnavailableDropsPendingGrantAndPickChangesButKeepsRevoke() async throws {
        let host = ConfigurationTestHost(grantedAbility: true)
        let model = makeModel(host)
        let fixture = try S.dictionary("ability-access-v1/management/list.unavailable.reply.json")
        let result = try #require(fixture["result"] as? [String: Any])
        let rows = try #require(result["abilities"] as? [[String: Any]])
        var available = rows
        for index in available.indices { available[index].removeValue(forKey: "unavailable") }
        await host.serveAbilityList(try S.reply(["result": ["abilities": available]], .abilityAccessList))
        await model.refresh()
        let off = try #require(model.abilities?.first { $0.ability.hasSuffix("sample-changed") })
        let granted = try #require(model.abilities?.first { $0.ability.hasSuffix("sample-revoked") })
        model.switchAbility(off)
        try await waitForChoices(model, id: off.ability)
        #expect(model.draft.abilities[off.ability]?.on == true)
        model.openChoices(granted)
        try await waitForChoices(model, id: granted.ability)
        let section = try #require(model.abilityEdits[granted.ability]?.choices.sections.first)
        let option = try #require(section.options.last)
        model.togglePick(option.id, section: section, ability: granted.ability)
        #expect(model.draft.abilities[granted.ability]?.on == true)
        await host.serveAbilityList(try S.ability("list.unavailable", .abilityAccessList))
        await model.refresh()
        #expect(model.draft.abilities[off.ability] == nil)
        #expect(model.draft.abilities[granted.ability] == nil)
        #expect(model.expandedAbility == nil)
        let nowGranted = try #require(model.abilities?.first { $0.ability == granted.ability })
        model.switchAbility(nowGranted)
        #expect(model.draft.abilities[granted.ability] == .turnOff)
        await model.refresh()
        #expect(model.draft.abilities[granted.ability] == .turnOff)
    }

    @Test func abilityUnavailableDrawsApprovedMessagesThenRemedies() async throws {
        let host = ConfigurationTestHost()
        let model = makeModel(host)
        let page = ConfigurationPage(model: model, startRead: false)
        page.loadViewIfNeeded()
        try Self.tapTab("Abilities", in: page)
        let fixtures = [
            ("list.unavailable", [
                ["This ability is being replaced or removed on home-mac. Try again in a moment."],
                ["The publisher withdrew this version.",
                 "Remove it, or install a fixed version from the Catalog page."],
                 ["Browser and Computer Use can't enforce this ability's access limits on home-mac.",
                 "Use this ability on a computer where Browser and Computer Use can enforce its access limits."],
                 ["The publisher doesn't list support for home-mac's platform.",
                 "Use this ability on a computer that it supports."],
            ]),
            ("list.unavailable-host", [
                ["Installed abilities aren't available in this build of Browser and Computer Use.",
                 "Use a built-in ability, or update Browser and Computer Use."],
            ]),
        ]
        for (name, blocks) in fixtures {
            await host.serveAbilityList(try S.ability(name, .abilityAccessList))
            await model.refresh()
            let labels = descendants(page.view).compactMap { ($0 as? UILabel)?.text }
            let expected = blocks.flatMap { $0 }
            #expect(labels.filter { expected.contains($0) } == expected)
            for block in blocks {
                let start = try #require(labels.firstIndex(of: block[0]))
                #expect(Array(labels.dropFirst(start).prefix(block.count)) == block)
            }
        }
    }

    @Test func abilityUnknownUnavailableDrawsFallbackUntilNextListClearsIt() async throws {
        let host = ConfigurationTestHost()
        let model = makeModel(host)
        let page = ConfigurationPage(model: model, startRead: false)
        page.loadViewIfNeeded()
        try Self.tapTab("Abilities", in: page)
        var row: [String: Any] = [
            "ability": "@acme/ability-sample", "acts": false, "state": "none", "title": "Package sample",
            "version": "1.0.0", "unavailable": "future_reason",
        ]
        await host.serveAbilityList(try S.reply(["result": ["abilities": [row]]], .abilityAccessList))
        await model.refresh()
        #expect(model.abilities?.first?.unavailable == "future_reason")
        let fallback = "This ability can't be used right now."
        func labels() -> [String] { descendants(page.view).compactMap { ($0 as? UILabel)?.text } }
        #expect(labels().contains(fallback))

        row.removeValue(forKey: "unavailable")
        await host.serveAbilityList(try S.reply(["result": ["abilities": [row]]], .abilityAccessList))
        await model.refresh()
        #expect(labels().contains("Package sample"))
        #expect(!labels().contains(fallback))
    }

    @Test func configurationWordsNameTheServingComputer() {
        #expect(ConfigurationWords.configurationRefusal(nil, computer: "Studio") == "Studio refused the change. Nothing was saved.")
        #expect(ConfigurationWords.busy("Studio") == "A service on Studio is starting or busy. Try again in a moment.")
    }

    @Test func configurationModelUsesItsAgentComputerNameOrTheUnnamedLabel() throws {
        let snapshot = try S.snapshot()
        #expect(makeModel(ConfigurationTestHost(), snapshot: snapshot).computer == "home-mac")
        #expect(ConfigurationModel(preview: snapshot, personaTitle: "SWE head").computer == "Unnamed computer")
    }

    @Test func anOutageKeepsTheCheckButGreysTheRow() throws {
        let snapshot = try S.snapshot("provider_down")
        let row = try #require(snapshot.allCapabilities.first { $0.state == "provider_down" && $0.checked })
        let model = makeModel(ConfigurationTestHost(), snapshot: snapshot)
        model.change(row.key) { $0.checked = false }
        #expect(row.checked)
        #expect(!row.editable)
        #expect(model.draft.count == 0)
        let page = ConfigurationPage(model: model, startRead: false)
        page.loadViewIfNeeded()
        let control = try #require(descendants(page.view).compactMap { $0 as? UIButton }.first { $0.accessibilityLabel == row.title })
        #expect(!control.isEnabled)
    }

    @Test func catalogUnavailableGroupSwitchWritesOnlySavedCheck() async throws {
        let host = ConfigurationTestHost(commits: false)
        await host.serveConfiguration(try S.catalogGroupBody())
        let model = makeModel(host)
        await model.refresh()
        let page = ConfigurationPage(model: model, startRead: false)
        page.loadViewIfNeeded()

        for checked in [true, false] {
            let snapshot = try #require(model.snapshot)
            let group = try #require(snapshot.capabilities.first)
            let revision = try #require(snapshot.revision)
            #expect(group.checked == checked)
            let views = descendants(page.view)
            #expect(views.contains { ($0 as? UILabel)?.text == "Couldn’t list these tools right now." })
            let button = try #require(views.compactMap { $0 as? UIButton }.first { $0.accessibilityLabel == group.title })
            #expect(button.isEnabled && button.accessibilityValue == (checked ? "On" : "Off"))
            button.sendActions(for: .touchUpInside)
            #expect(model.canSave)

            await host.serveConfiguration(try S.catalogGroupBody(checked: !checked, revision: revision + 1))
            await model.save()
            let params = try #require(await host.configuredParams)
            guard case let .array(changes)? = params["changes"], case let .object(change)? = changes.first else {
                Issue.record("Configure did not send a capability change")
                return
            }
            #expect(changes.count == 1)
            #expect(change.dictionary == ["kind": .string("capability"), "id": .string(group.tag), "checked": .boolean(!checked)])
            let after = try #require(model.snapshot?.capabilities.first)
            #expect(model.snapshot?.revision == revision + 1 && after.checked == !checked)
            #expect(after.delivery == group.delivery && after.served_by == group.served_by && after.tools == group.tools)
            #expect(model.draft.count == 0)
        }
        #expect(await host.writes == [.agentConfigure, .agentConfigure])
    }

    @Test(arguments: [Wire.Change(delivery: "direct"), Wire.Change(servedBy: "alt-provider"), Wire.Change(untickedTools: [])])
    func catalogUnavailableBlocksDetailEditsBeforeAndAfterRefresh(_ detail: Wire.Change) async throws {
        let host = ConfigurationTestHost()
        let available: Wire.Snapshot = try ConfigurationClient.decode(S.catalogGroupBody(state: "served"))
        let model = makeModel(host, snapshot: available)
        let group = try #require(available.capabilities.first)
        // A group change and a detail change were staged while the list was available.
        model.change(group.key) { $0 = detail; $0.checked = false }
        try #require(model.canSave)
        await host.serveConfiguration(try S.catalogGroupBody())
        await model.refresh()
        #expect(model.snapshot?.capabilities.first?.state == "catalog_unavailable")
        #expect(model.draft.items[group.key]?.checked == false)
        #expect(!model.canSave)
        await model.save()
        #expect(await host.writes.isEmpty)

        model.discard()
        model.change(group.key) { $0 = detail; $0.checked = false }
        #expect(model.draft.count == 0)
        await model.save()
        #expect(await host.writes.isEmpty)
    }

    @Test func aHeldToolEditDoesNotSwallowTheGroupToggle() async throws {
        let host = ConfigurationTestHost()
        let ready: Wire.Snapshot = try ConfigurationClient.decode(S.catalogGroupBody(state: "served"))
        let model = makeModel(host, snapshot: ready)
        let group = try #require(ready.capabilities.first)
        model.change(group.key) { $0.delivery = "direct" }
        try #require(model.canSave)
        await host.serveConfiguration(try S.catalogGroupBody())
        await model.refresh()
        let page = ConfigurationPage(model: model, startRead: false)
        page.loadViewIfNeeded()
        let control = try #require(descendants(page.view).compactMap { $0 as? UIButton }.first { $0.accessibilityLabel == group.title })
        try #require(control.isEnabled)
        control.sendActions(for: .touchUpInside)
        #expect(model.draft.items[group.key] == Wire.Change(checked: false, delivery: "direct"))
        #expect(model.hold != nil)
        #expect(!model.canSave)
        await model.save()
        #expect(await host.writes.isEmpty)

        await host.serveConfiguration(try S.catalogGroupBody(state: "served"))
        await model.refresh()
        #expect(model.hold == nil && model.canSave)
        #expect(model.draft.items[group.key] == Wire.Change(checked: false, delivery: "direct"))
    }

    /// Save is off while the draft holds something that can't be saved now, and the page says what. An edit to a row that the
    /// person can no longer change at all is dropped, because nobody could take it back.
    @Test func aChangeThatCantBeSavedNowSaysWhyOrGoes() async throws {
        let host = ConfigurationTestHost()
        let ready: Wire.Snapshot = try ConfigurationClient.decode(S.catalogGroupBody(state: "served"))
        let model = makeModel(host, snapshot: ready)
        let key = try #require(ready.capabilities.first).key
        model.change(key) { $0.delivery = "direct" }
        try #require(model.canSave && model.hold == nil)

        for (body, line) in [
            (try S.catalogGroupBody(state: "served", deliveries: ["pinned", "search"]),
             "Test tool group isn't offered anymore. Take the change back, or choose something else."),
            (try S.catalogGroupBody(state: "provider_down"), "\(ModuleNames.name(for: "test-provider")) isn’t running right now."),
        ] {
            await host.serveConfiguration(body)
            await model.refresh()
            #expect(model.hold == line)
            #expect(!model.canSave && model.draft.items[key] == Wire.Change(delivery: "direct"))
        }
        await host.serveConfiguration(try S.catalogGroupBody(state: "served"))
        await model.refresh()
        #expect(model.canSave && model.hold == nil)

        await host.serveConfiguration(try S.catalogGroupBody(state: "served", locked: true))
        await model.refresh()
        #expect(model.draft.count == 0 && model.hold == nil)
    }

    @Test func aComputerWithoutRevisionsSaysThatItIsTooOld() throws {
        let base: Wire.Snapshot = try ConfigurationClient.decode(S.catalogGroupBody(state: "served"))
        let model = makeModel(ConfigurationTestHost(), snapshot: .init(
            revision: nil, persona: base.persona, capabilities: base.capabilities, flows: [], other: nil))
        #expect(model.hold == nil, "there is nothing to save yet")
        model.change(try #require(base.capabilities.first).key) { $0.checked = false }
        #expect(model.hold == "This needs a newer CortexKit on home-mac." && !model.canSave)
    }

    @Test func catalogUnavailableDoesNotUnlockReadOnlyGroups() async throws {
        let host = ConfigurationTestHost()
        let liveRows = try [S.catalogGroupBody(locked: true), S.catalogGroupBody(need: "mandatory"),
                            S.catalogGroupBody(need: "future_need"), S.catalogGroupBody(delivery: "future_delivery"),
                            S.catalogGroupBody(state: "provider_down"), S.catalogGroupBody(state: "future_state")]
        let preview: Wire.Snapshot = try ConfigurationClient.decode(S.catalogGroupBody())
        let models = try liveRows.map { makeModel(host, snapshot: try ConfigurationClient.decode($0)) }
            + [ConfigurationModel(preview: preview, personaTitle: "Sample")]
        for model in models {
            let group = try #require(model.snapshot?.capabilities.first)
            let page = ConfigurationPage(model: model, startRead: false)
            page.loadViewIfNeeded()
            #expect(!descendants(page.view).compactMap { $0 as? UIButton }.contains { $0.accessibilityLabel == group.title && $0.isEnabled })
            model.change(group.key) { $0.checked = false }
            #expect(model.draft.count == 0)
            await model.save()
        }
        #expect(await host.writes.isEmpty)
    }

    @Test func aDirectToolClashHoldsSaveUntilOneToolIsUnchecked() throws {
        let base = try S.snapshot()
        func capability(_ id: String, _ module: String) -> Wire.Capability {
            .init(tag: id, title: id, summary: nil, checked: false, locked: false, need: "optional", state: "served",
                  delivery: "direct", deliveries: ["direct"], served_by: module, candidates: [module],
                  tools: [.init(name: "grep", unticked: false)], candidate_tools: nil)
        }
        let first = capability("First", "aft"), second = capability("Second", "acme-code")
        let snapshot = Wire.Snapshot(revision: 0, persona: base.persona, capabilities: [first, second], flows: [], other: nil)
        let model = makeModel(ConfigurationTestHost(), snapshot: snapshot)
        model.change(first.key) { $0.checked = true }
        model.change(second.key) { $0.checked = true }
        #expect(model.hold == "Uncheck one grep first")
        #expect(!model.canSave)
        model.change(second.key) { $0.untickedTools = ["grep"] }
        #expect(model.hold == nil)
        #expect(model.canSave)
    }

    @Test func leavingPromptsBeforeDiscardingAndPreviewHasNoSave() throws {
        let host = ConfigurationTestHost()
        let snapshot = try S.snapshot()
        let model = makeModel(host, snapshot: snapshot)
        model.change(.init(kind: .capability, id: "shell.exec/v1")) { $0.checked = true }
        #expect(model.discardTitle == "Discard 1 change?")
        #expect(model.draft.count == 1)
        model.discard()
        #expect(model.discardTitle == nil)
        #expect(model.draft.count == 0)
        let preview = ConfigurationPage(model: .init(preview: try S.snapshot("persona_defaults"), personaTitle: "SWE head"), startRead: false)
        preview.loadViewIfNeeded()
        #expect(!descendants(preview.view).compactMap { $0 as? UIButton }.contains { $0.configuration?.title == "Save" })
    }

    static func makeModel(_ host: ConfigurationTestHost, snapshot: Wire.Snapshot? = nil) -> ConfigurationModel {
        ConfigurationModel(client: .init(management: host),
                           agent: .init(id: "agent_00000002", name: "CKIOS", persona: "SWE head", computer: "home-mac", elsewhere: false),
                           snapshot: snapshot)
    }

    private func makeModel(_ host: ConfigurationTestHost, snapshot: Wire.Snapshot? = nil) -> ConfigurationModel {
        Self.makeModel(host, snapshot: snapshot)
    }

    func waitForChoices(_ model: ConfigurationModel, id: String) async throws {
        // Half a second wasn't enough on a busy computer.
        for _ in 0..<1_000 where model.abilityEdits[id] == nil { try await Task.sleep(for: .milliseconds(5)) }
        try #require(model.abilityEdits[id] != nil)
    }

    private func descendants(_ view: UIView) -> [UIView] { Self.descendants(view) }

    static func descendants(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(descendants) }

    /// Activates a tab of the page's tab item the way a tap does.
    static func tapTab(_ title: String, in page: UIViewController) throws {
        page.view.layoutIfNeeded()
        let strip = try #require(descendants(page.view).compactMap { $0 as? ConfigurationTabStrip }.first)
        let button = try #require(descendants(strip).compactMap { $0 as? UIButton }.first { $0.accessibilityLabel == title },
                                  "No \(title) tab")
        button.sendActions(for: .touchUpInside)
    }
}

actor ConfigurationTestHost: ManagementClient {
    typealias S = ConfigurationSamples
    enum AbilityRevokeReply: Sendable { case envelope(Data), lost(recorded: Data?) }
    /// A whole recorded answer to a save, with the page the computer shows from then on, or an answer that never arrives.
    enum ConfigureReply: Sendable { case envelope(Data, nextPage: Data?), lost }
    private var current = "fresh"
    private var configurationOverride: Data?
    private var configurationEnvelope: Data?
    private var configureReplies: [ConfigureReply] = []
    private var configurationReplies: [String] = []
    private var configurationRefusal: String?
    private var configureGate: ConfigurationReplyGate?
    private var abilityList: Data?
    private var abilityRefusals: [FedOperation: Data] = [:]
    private var abilityRevocations: [AbilityRevokeReply] = []
    private var recordedAbilityRevocation: Data?
    let refusePlugin: Bool
    let loseConfigurationReply: Bool
    let commits: Bool
    let grantedAbility: Bool
    private(set) var writes: [FedOperation] = []
    private(set) var requestKeys: [String] = []
    private(set) var configureRequests: [FedJSONObject] = []
    private(set) var abilityRevokeRequests: [FedJSONObject] = []
    private(set) var configurationReads = 0
    private(set) var settlementReads = 0
    private(set) var configuredParams: FedJSONObject?
    private var watchContinuation: AsyncStream<ManagementWatchEvent>.Continuation?
    var hasConfigurationWatch: Bool { watchContinuation != nil }

    init(refusePlugin: Bool = false, loseConfigurationReply: Bool = false, commits: Bool = true, grantedAbility: Bool = false) {
        self.refusePlugin = refusePlugin
        self.loseConfigurationReply = loseConfigurationReply
        self.commits = commits
        self.grantedAbility = grantedAbility
    }

    func serve(_ name: String) { current = name }

    func serveConfiguration(_ body: Data) { configurationOverride = body }

    /// Answers every page read with a whole recorded reply, a refusal included, read the way a computer's reply is.
    func serveConfigurationEnvelope(_ reply: Data) { configurationEnvelope = reply }
    func scriptConfigureReplies(_ replies: [ConfigureReply]) { configureReplies = replies }

    func scriptConfigurationReplies(_ names: [String]) { configurationReplies = names }
    func refuseConfigurationOnce(_ code: String) { configurationRefusal = code }
    func holdConfigureReply(_ gate: ConfigurationReplyGate) { configureGate = gate }

    func serveAbilityList(_ reply: Data) { abilityList = reply }

    func serveAbilityRefusal(_ reply: Data, for operation: FedOperation) { abilityRefusals[operation] = reply }

    func serveAbilityRevocations(_ replies: [AbilityRevokeReply]) { abilityRevocations = replies }

    func watch(method: String, params: [String: any Sendable]) async throws -> any ManagementWatch {
        #expect(method == FedOperation.agentConfigurationWatch.rawValue)
        #expect(params["agentId"] as? String == "agent_00000002")
        let stream = AsyncStream<ManagementWatchEvent>.makeStream()
        watchContinuation = stream.continuation
        return ConfigurationTestWatch(events: stream.stream, continuation: stream.continuation)
    }

    func sendConfigurationNotice() throws {
        let hint = try S.configurationEntry("watch_hint")
        let reply = try #require(hint["reply"] as? [String: Any])
        let changed = try #require(reply["changed"])
        watchContinuation?.yield(.notice(try JSONSerialization.data(withJSONObject: changed)))
    }

    func sendConfigurationNotice(_ body: Data) { watchContinuation?.yield(.notice(body)) }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        switch FedOperation(rawValue: method) {
        case .agentConfiguration:
            configurationReads += 1
            if let configurationEnvelope {
                return try FedManagementClient.decodeReply(body: configurationEnvelope, method: method)
            }
            if let configurationOverride { return configurationOverride }
            return try S.configurationBody(current)
        case .pluginAccessList: return try S.reply(S.plugin("list", "granted"), .pluginAccessList)
        case .abilityAccessList: return try abilityList ?? S.ability(grantedAbility ? "list.granted" : "list.none", .abilityAccessList)
        case .abilityAccessChoices:
            if let reply = abilityRefusals[.abilityAccessChoices] {
                return try FedManagementClient.decodeReply(body: reply, method: method)
            }
            return try S.ability(grantedAbility ? "choices.granted" : "choices.ungranted", .abilityAccessChoices)
        case .flowTemplates: return try FlowSamples.served("templates.json", method: .flowTemplates)
        case .workerRoles: return try S.reply(S.json("worker-roles-v1/persona-delegate.json"), .workerRoles)
        default: throw ManagementCallError(message: "Unexpected read \(method)")
        }
    }

    func callTracked(method: String, params: [String: any Sendable]) async throws -> ManagementTrackedReply {
        let operation = try #require(FedOperation(rawValue: method))
        writes.append(operation)
        let body: Data
        switch operation {
        case .agentConfigure:
            requestKeys.append(try #require(params["requestKey"] as? String))
            let wire = try FedManagementClient.wireParams(params, harness: "unused", sessionID: "unused",
                                                          callerDirectory: "unused", method: method)
            configuredParams = wire
            configureRequests.append(wire)
            if let gate = configureGate {
                configureGate = nil
                await gate.wait()
            }
            if let code = configurationRefusal {
                configurationRefusal = nil
                throw FedFailure.moduleError(code: code, message: "Untrusted detail")
            }
            if !configureReplies.isEmpty {
                do {
                    guard case let .envelope(reply, nextPage) = configureReplies.removeFirst() else { throw FedFailure.disconnected }
                    if let nextPage { configurationEnvelope = nextPage }
                    body = try FedManagementClient.decodeReply(body: reply, method: method)
                } catch {
                    throw ManagementTrackedCallError(effect: "effect", underlying: error)
                }
                break
            }
            if !configurationReplies.isEmpty {
                let entry = try S.configurationEntry(configurationReplies.removeFirst())
                body = try S.reply(try #require(entry["reply"]), operation)
                break
            }
            if commits { current = "after_changes" }
            if loseConfigurationReply { throw ManagementTrackedCallError(effect: "effect", underlying: FedFailure.disconnected) }
            body = try S.configurationBody("configure", .agentConfigure)
        case .pluginAccessGrant:
            #expect(Set(params.keys) == ["agent_id", "package"])
            body = if refusePlugin {
                try S.reply(S.plugin("switch-confirmation-refusals", "operator_declined"), operation)
            } else { try S.reply(S.plugin("switch", "grant"), operation) }
        case .abilityAccessGrant:
            #expect(Set(params.keys) == ["agent_id", "ability", "reach_digest", "picks"])
            body = if let reply = abilityRefusals[operation] {
                try FedManagementClient.decodeReply(body: reply, method: method)
            } else { try S.ability("grant", operation) }
        case .abilityAccessRevoke:
            #expect(Set(params.keys) == ["agent_id", "ability"])
            abilityRevokeRequests.append(try FedJSONObject.snapshot(params))
            if abilityRevocations.isEmpty {
                body = try S.ability("revoke", operation)
            } else {
                switch abilityRevocations.removeFirst() {
                case .envelope(let envelope): body = try FedManagementClient.decodeReply(body: envelope, method: method)
                case .lost(let recorded):
                    recordedAbilityRevocation = recorded
                    throw ManagementTrackedCallError(effect: "effect", underlying: FedFailure.disconnected)
                }
            }
        default: throw ManagementCallError(message: "Unexpected write \(method)")
        }
        return ManagementTrackedReply(body: body, effect: "effect")
    }

    func settledOutcome(ofEffect effect: String, method: String, timeout: Duration) async throws -> Data {
        settlementReads += 1
        if method == FedOperation.abilityAccessRevoke.rawValue, let recordedAbilityRevocation {
            return try FedManagementClient.decodeReply(body: recordedAbilityRevocation, method: method)
        }
        throw FedFailure.indeterminateMutation
    }
}

struct ConfigurationReplyGate: Sendable {
    private let events: AsyncStream<Void>
    private let open: AsyncStream<Void>.Continuation

    init() { (events, open) = AsyncStream.makeStream() }

    func wait() async { for await _ in events {} }
    func release() { open.finish() }
}

private struct ConfigurationTestWatch: ManagementWatch {
    let events: AsyncStream<ManagementWatchEvent>
    let continuation: AsyncStream<ManagementWatchEvent>.Continuation
    func cancel() async { continuation.finish() }
}
