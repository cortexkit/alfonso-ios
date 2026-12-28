import CryptoKit
import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Agent Coordination's tagged `agent-configuration-v1.13` samples in public
/// prefrontal include each capability's `candidate_tools` (since v1.12), so a
/// Served by change shows the new module's tools before Save.
@Suite struct ConfigurationServedByTests {
    typealias Wire = ConfigurationWire
    static let folder = "agent-configuration-v1.13"

    static func entry(_ name: String) throws -> [String: Any] {
        try #require(ConfigurationSamples.dictionary("\(folder)/samples.json")[name] as? [String: Any])
    }

    static func snapshot(_ name: String) throws -> Wire.Snapshot {
        try ConfigurationClient.decode(ConfigurationSamples.reply(try #require(entry(name)["reply"]), .agentConfiguration))
    }

    static func capability(_ tag: String, in snapshot: Wire.Snapshot) throws -> Wire.Capability {
        try #require(snapshot.allCapabilities.first { $0.tag == tag })
    }

    static func digest(_ url: URL) -> String? {
        (try? Data(contentsOf: url)).map { SHA256.hash(data: $0).map { String(format: "%02x", $0) }.joined() }
    }

    @Test func theSamplesMatchTheirSums() throws {
        let base = ConfigurationSamples.folder.appendingPathComponent(Self.folder)
        let sums = try String(contentsOf: base.appendingPathComponent("SHA256SUMS"), encoding: .utf8)
        let lines = sums.split(separator: "\n").map { $0.split(separator: " ", omittingEmptySubsequences: true) }
        // The sums cover samples.json only; the README is pinned by its digest.
        #expect(lines.count == 1)
        #expect(Self.digest(base.appendingPathComponent("SHA256SUMS")) == "a839279c51dd138bbccf7e918fbac00654a4169c2b2f921e4e36aed8f18179be")
        #expect(Self.digest(base.appendingPathComponent("README.md")) == "97dce0091e437bea12968bcb1caf82d547648a9d584b32284fdf43d0e6666820")
        for line in lines {
            try #require(line.count == 2)
            let data = try Data(contentsOf: base.appendingPathComponent(String(line[1])))
            let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            #expect(digest == String(line[0]), "\(line[1])")
        }
    }

    @Test func aServedByChangeListsTheNewModulesToolsAllChecked() throws {
        let item = try Self.capability("code.read/v1", in: Self.snapshot("fresh"))
        #expect(item.served_by == "fixture-read")
        #expect(item.tools(servedBy: nil) == item.tools)
        #expect(item.tools(servedBy: "fixture-read") == item.tools)
        #expect(item.tools(servedBy: "fixture-conflict") == [.init(name: "web", unticked: false)])
    }

    @Test func aCandidateWhoseToolsCantBeReadListsNoneAndTakesNoUnticks() throws {
        let snapshot = try Self.snapshot("fresh")
        let item = try Self.capability("web.search/v1", in: snapshot)
        #expect(item.candidates.contains("fixture-web-unreadable"))
        #expect(item.tools(servedBy: "fixture-web-unreadable") == nil)
        #expect(snapshot.permits(.init(servedBy: "fixture-web-unreadable"), for: item.key))
        #expect(!snapshot.permits(.init(servedBy: "fixture-web-unreadable", untickedTools: ["web"]), for: item.key))
    }

    @Test func untickingIsCheckedAgainstTheNewModulesTools() throws {
        let snapshot = try Self.snapshot("fresh")
        let item = try Self.capability("code.read/v1", in: snapshot)
        #expect(snapshot.permits(.init(servedBy: "fixture-conflict", untickedTools: ["web"]), for: item.key))
        // A tool only the old module has: the computer refuses it `invalid_params`.
        #expect(!snapshot.permits(.init(servedBy: "fixture-conflict", untickedTools: ["read"]), for: item.key))
        // Nothing unticked on the new module sends no tool names.
        #expect(snapshot.remaining(.init(servedBy: "fixture-conflict", untickedTools: []), for: item.key)
                == .init(servedBy: "fixture-conflict"))
        // Switching back to the serving module leaves nothing to save.
        #expect(snapshot.remaining(.init(servedBy: "fixture-read"), for: item.key)?.isEmpty == true)
    }

    @Test func theWriteMatchesTheRecordedServedByChange() throws {
        let request = try #require(Self.entry("configure_served_by_change")["request"] as? [String: Any])
        #expect(request["method"] as? String == FedOperation.agentConfigure.rawValue)
        let params = try #require(request["params"] as? [String: Any])
        let recorded = try #require((params["changes"] as? [[String: Any]])?.first)
        let sent = Wire.Change(servedBy: "fixture-conflict", untickedTools: ["web"])
            .params(for: .init(kind: .capability, id: "code.read/v1"))
        #expect(NSDictionary(dictionary: sent as [String: Any]) == NSDictionary(dictionary: recorded))
        let reply = try #require(Self.entry("configure_served_by_change")["reply"] as? [String: Any])
        #expect((reply["result"] as? [String: Any])?["revision"] as? Int == 4)
    }

    /// The tagged v1.10 set has no candidate lists: a Served by change there
    /// still hides the tools, so nothing can be unticked on the new module.
    @Test func computersWithoutCandidateListsKeepTheToolsHidden() throws {
        let snapshot = try ConfigurationSamples.snapshot("fresh")
        let item = try Self.capability("code.read/v1", in: snapshot)
        #expect(item.candidate_tools == nil)
        let other = try #require(item.candidates.first { $0 != item.served_by })
        #expect(item.tools(servedBy: other) == nil)
        #expect(!snapshot.permits(.init(servedBy: other, untickedTools: []), for: item.key))
    }

    @Test @MainActor func theAbilityFlowSampleShowsItsLockAndWhereItComesFrom() throws {
        let snapshot = try Self.snapshot("ability_flow")
        let flow = try #require(snapshot.flows.first { $0.package == "@example/flow-watch" })
        #expect(flow.fromAbility == "@example/ability-watch")
        #expect(flow.checked && flow.switchLocked && !flow.editable)
        #expect(!snapshot.permits(.init(checked: false), for: flow.key))
        #expect(ConfigurationWords.comesWith(flow, abilities: []) == "Comes with @example/ability-watch")
        let model = ConfigurationModelTestsHelpers.makeModel(ConfigurationTestHost(), snapshot: snapshot)
        model.change(flow.key) { $0.checked = false }
        #expect(!model.canSave && model.draft.items[flow.key] == nil)
    }

    @Test func theRefusedAbilityFlowChangeSaysNothingWasSaved() throws {
        let reply = try #require(try Self.entry("ability_flow_change_refused")["reply"] as? [String: Any])
        #expect(reply["code"] as? String == "item_locked")
        do {
            _ = try ConfigurationSamples.reply(reply, .agentConfigure)
            Issue.record("The refused ability flow change decoded as a success")
        } catch {
            #expect(error.managementCode == "item_locked")
            #expect(ConfigurationWords.configurationRefusal(error.managementCode, computer: "Studio")
                == "One of the items you changed can’t be changed. Nothing was saved.")
        }
    }

    /// Older app builds ticked standalone skills with a bare `checked` flag. Their
    /// replies still decode as a saved revision, while this build's Skills tab sends
    /// a delivery for the skill rather than a checkbox.
    @Test func olderAppSkillTicksDecodeAndThisAppSendsSkillDeliveries() throws {
        let base = ConfigurationSamples.folder.appendingPathComponent(Self.folder)
        let manifest = try String(contentsOf: base.appendingPathComponent("SKILL-TICKS.SHA256SUMS"), encoding: .utf8)
        let tickData = try Data(contentsOf: base.appendingPathComponent("skill-ticks.json"))
        let tickDigest = SHA256.hash(data: tickData).map { String(format: "%02x", $0) }.joined()
        #expect(manifest == "\(tickDigest)  skill-ticks.json\n")
        let object = try #require(JSONSerialization.jsonObject(with: tickData) as? [String: Any])
        #expect(Set(object.keys) == ["old_tick_off", "old_tick_on"])
        for (name, checked) in [("old_tick_off", false), ("old_tick_on", true)] {
            let entry = try #require(object[name] as? [String: Any])
            let request = try #require(entry["request"] as? [String: Any])
            #expect(request["method"] as? String == FedOperation.agentConfigure.rawValue)
            let params = try #require(request["params"] as? [String: Any])
            let change = try #require((params["changes"] as? [[String: Any]])?.first)
            #expect(change["kind"] as? String == "skill" && change["checked"] as? Bool == checked)
            #expect(change["delivery"] == nil && params["skillInventoryRevision"] == nil)
            let reply = try #require(entry["reply"] as? [String: Any])
            let saved: Wire.Revision = try ConfigurationClient.decode(ConfigurationSamples.reply(reply, .agentConfigure))
            #expect(saved.revision == 2)
        }
        for delivery in ["off", "search", "pinned"] {
            let sent = Wire.Change(delivery: delivery).params(for: .init(kind: .skill, id: "@example/sample-agenda"))
            #expect(sent["delivery"] as? String == delivery && sent["kind"] as? String == "skill" && sent["checked"] == nil)
        }
    }
}
