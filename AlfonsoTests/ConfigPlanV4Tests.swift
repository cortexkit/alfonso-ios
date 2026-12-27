import Foundation
import SignedKit
import Testing
import UIKit
@testable import Alfonso

enum ConfigPlanV4Samples {
    static let folder = ConfigConsentSamples.fixtures.appendingPathComponent("config-plan-v4")

    static func json(_ name: String) throws -> [String: Any] {
        try ConfigConsentSamples.json(folder, name + ".json")
    }

    static func card(_ name: String) throws -> [String: Any] {
        try #require(json(name)["phone"] as? [String: Any])
    }

    static func body(_ name: String) throws -> [String: Any] {
        let params = try #require(json(name)["params"] as? [String: Any])
        return try #require(params["config_plan"] as? [String: Any])
    }
}

extension ApprovalSignedPageTests {
    @Test func settingsForNewChatsShowTheirApplicationTime() async throws {
        let phone = try SignedApprovalTestPage.phone(ConfigPlanV4Samples.card("new-sessions"))
        guard case let .settings(settings)? = phone.page?.signed?.facts else {
            Issue.record("The recorded card was not read as settings")
            return
        }
        let setting = try #require(settings.changes.first)
        #expect(settings.changes.count == 1 && setting.path == "settings.default_model")
        if case .newSessions = setting.applies {} else { Issue.record("The setting is not limited to new sessions") }
        #expect(settings.effect?.modules.map(\.transition) == [.live])
        try await SignedApprovalTestPage.host(phone) { _ in
            #expect(UIKitComparison.visibleTexts(in: phone.view).contains("Applies to new chats"))
        }
    }

    @Test func settingsLaunchFlagsSayWhatChangesAndRefuseNonBooleans() async throws {
        var wire = try ConfigPlanV4Samples.card("flag-only")
        var plan = try #require(wire["configPlan"] as? [String: Any])
        let manifests = try #require(plan["launch_manifests"] as? [[String: Any]])
        let recorded = try #require(manifests.first)
        let both = recorded.merging(["program_changed_since_target": true]) { $1 }
        plan["launch_manifests"] = [both]
        wire["configPlan"] = plan
        let phone = try SignedApprovalTestPage.phone(wire)
        phone.advance(1_000)
        try #require(phone.page?.signed?.yes != nil)
        guard case let .settings(settings)? = phone.page?.signed?.facts else {
            Issue.record("The launch flags were not read")
            return
        }
        let launch = try #require(settings.starts.first)
        #expect(launch.origin == nil && launch.programs.isEmpty)
        #expect(launch.changedSinceActive && launch.changedSinceTarget)
        var notices: [String] = []
        for flag in ["program_changed_since_target", "program_changed_since_active"] {
            plan["launch_manifests"] = [["module_id": launch.moduleID, "programs": [], flag: true] as [String: Any]]
            wire["configPlan"] = plan
            let single = try SignedApprovalTestPage.phone(wire)
            let note = try #require(single.words?.signed?.settings?.starts.first?.note)
            let sentence = ApprovalText(now: single.now).plain(note)
            try await SignedApprovalTestPage.host(single) { _ in
                #expect(UIKitComparison.visibleTexts(in: single.view).contains(sentence))
            }
            notices.append(sentence)
        }
        #expect(Set(notices).count == 2)
        for flag in ["program_changed_since_target", "program_changed_since_active"] {
            for value: Any in [false, NSNull(), 1, "true", ["future": true]] {
                plan["launch_manifests"] = [both.merging([flag: value]) { $1 }]
                wire["configPlan"] = plan
                let refused = try SignedApprovalTestPage.phone(wire)
                refused.advance(1_000)
                #expect(refused.page?.signed?.yes == nil, "\(flag): \(value)")
                #expect(refused.page?.options.contains { $0.id == "decline" } == true)
            }
        }
    }

    @Test func settingsRollbackProgramsKeepTheirFullHashesAndRefuseAnUnreadableValue() async throws {
        var wire = try ConfigPlanV4Samples.card("rollback")
        var plan = try #require(wire["configPlan"] as? [String: Any])
        plan["policy_changes"] = []
        var effect = try #require(plan["apply"] as? [String: Any])
        let programs = try #require(effect["rollback_programs"] as? [[String: Any]])
        var row = try #require(programs.first)
        let first = String(repeating: "a", count: 64)
        let second = String(repeating: "a", count: 63) + "b"
        row["approved_then"] = ["program": "bin/tool", "sha256": first]
        row["on_disk_now"] = ["program": "bin/tool", "sha256": second]
        effect["rollback_programs"] = [row]
        plan["apply"] = effect
        wire["configPlan"] = plan
        let phone = try SignedApprovalTestPage.phone(wire)
        guard case let .settings(settings)? = phone.page?.signed?.facts else {
            Issue.record("The rollback plan was not read")
            return
        }
        let rollback = try #require(settings.effect?.programs.first)
        #expect(rollback.approvedThen == .file(program: "bin/tool", sha256: first))
        #expect(rollback.onDiskNow == .file(program: "bin/tool", sha256: second))

        row["approved_then"] = ["nested": ["secret": "DO_NOT_DRAW"]]
        effect["rollback_programs"] = [row]
        plan["apply"] = effect
        wire["configPlan"] = plan
        let refused = try SignedApprovalTestPage.phone(wire)
        refused.advance(1_000)
        #expect(refused.page?.signed?.yes == nil)
        #expect(refused.page?.options.contains { $0.id == "decline" } == true)
        try await SignedApprovalTestPage.host(refused) { _ in
            #expect(!UIKitComparison.visibleTexts(in: refused.view).contains { $0.contains("DO_NOT_DRAW") })
        }
    }
}

@MainActor
struct ConfigPlanV4Tests {
    @Test func everyV4SampleReplaysThroughProductionDecoders() throws {
        let expectedNames: Set<String> = [
            "approve", "change-all-sections", "decline", "empty-manifest", "empty-plan", "expiry",
            "false-program-flag", "filing", "flag-only", "layer-file-only", "malformed-layer-file-old",
            "missing-apply", "missing-programs", "missing-statement", "new-sessions", "over-cap-list",
            "person-notices-two-rounds", "phone-get", "phone-list", "phone-reopened", "program-only",
            "report-unverified", "requester-await", "requester-get", "rollback-programs-on-change", "rollback",
            "route-rebind", "second-answer", "stale-round", "statement-reused", "unknown-transition", "withdraw",
            "wrong-filer",
        ]
        let files = try FileManager.default.contentsOfDirectory(at: ConfigPlanV4Samples.folder, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }.map { $0.deletingPathExtension().lastPathComponent }
        #expect(Set(files) == expectedNames)
        let approvable: Set<String> = ["flag-only", "layer-file-only", "new-sessions", "program-only"]
        let refused: Set<String> = ["empty-manifest", "empty-plan", "false-program-flag", "malformed-layer-file-old",
                                    "missing-apply", "missing-programs", "missing-statement", "over-cap-list",
                                    "rollback-programs-on-change", "unknown-transition", "wrong-filer"]
        let requesterOnly: Set<String> = ["expiry", "report-unverified", "requester-await", "requester-get", "withdraw"]
        for name in files.sorted() {
            let sample = try ConfigPlanV4Samples.json(name)
            if name == "person-notices-two-rounds" {
                let notices = try #require(sample["notices"] as? [[String: Any]])
                #expect(notices.count == 4)
                for notice in notices {
                    #expect(throws: (any Error).self) { try ElicitationRecord(wire: notice) }
                }
                continue
            }
            let reply = try #require(sample["reply"] as? [String: Any])
            let method = try #require(sample["method"] as? String)
            #expect((reply["error"] != nil) == refused.contains(name), "\(name) refusal verdict")
            if let error = reply["error"] as? [String: Any] {
                let code = name == "wrong-filer" ? "elicitation_requester_refused" : "elicitation_invalid_request"
                #expect(error["code"] as? String == code, "\(name)")
                #expect(throws: ManagementCallError.self) {
                    try FedManagementClient.decodeReply(body: JSONSerialization.data(withJSONObject: reply), method: method)
                }
            }
            // A filing submits a plan; the signed-page tests open the card that Approvals returns to the phone.
            if (sample["params"] as? [String: Any])?["config_plan"] != nil || name == "missing-statement" { continue }
            let served = try FedManagementClient.decodeReply(body: JSONSerialization.data(withJSONObject: reply), method: method)
            let result = try JSONSerialization.jsonObject(with: served)
            if name == "stale-round" || name == "statement-reused" {
                let expected: ElicitationAnswerOutcome = name == "stale-round" ? .roundChanged(currentRound: 1) : .statementReused
                #expect(try ElicitationReplyParser.answerOutcome(data: served) == expected)
            } else if requesterOnly.contains(name) {
                // A requester receipt has `config_plan`, not the phone’s served `configPlan`.
                let wire = try #require(reply["result"] as? [String: Any])
                #expect(wire["config_plan"] is [String: Any] && wire["configPlan"] == nil, "\(name)")
            } else {
                let record: ElicitationRecord
                if name == "phone-list" {
                    let page = try ElicitationReplyParser.page(from: result)
                    #expect(page.unreadable.isEmpty && page.records.count == 1)
                    record = try #require(page.records.first)
                    // The pending-list revision is opaque to the phone: decoding
                    // must keep its `:config-plan` suffix unchanged.
                    let list = try CingulateListReply(raw: result)
                    let expectedRevision = try #require((reply["result"] as? [String: Any])?["revision"] as? String)
                    #expect(list.revision == expectedRevision)
                    #expect(list.revision.hasSuffix(":config-plan"))
                } else if ["approve", "decline", "second-answer"].contains(name) {
                    let outcome = try ElicitationReplyParser.answerOutcome(data: served)
                    guard case let .settled(settled) = outcome else {
                        Issue.record("\(name) did not decode as a settled answer")
                        continue
                    }
                    record = settled
                } else {
                    record = try ElicitationRecord(wire: result)
                }
                #expect(record.isConfigPlan && record.served != nil, "\(name)")
            }
        }
    }
}


/// Cards whose plan writes or accepts settings files, sets a safety level or
/// replaces settings that can't be read, as Cingulate's own handler answers.
@MainActor
struct ConfigPlanFilesSampleTests {
    private static let folder = ConfigConsentSamples.fixtures.appendingPathComponent("config-plan-files-v1")

    private func json(_ name: String) throws -> [String: Any] {
        try ConfigConsentSamples.json(Self.folder, name + ".json")
    }

    /// The phone reads of one sample: the list, the card and the watch.
    private func records(_ reads: Any?) throws -> [ElicitationRecord] {
        try (#require(reads as? [[String: Any]])).map { read in
            if let item = read["item"] as? [String: Any] { return try ElicitationRecord(wire: item["card"] as Any) }
            let result = try #require((read["reply"] as? [String: Any])?["result"])
            guard read["method"] as? String == "consent.list_pending" else { return try ElicitationRecord(wire: result) }
            let page = try ElicitationReplyParser.page(from: result)
            #expect(page.unreadable.isEmpty)
            return try #require(page.records.first)
        }
    }

    @Test(arguments: ["phone-approve", "file-moved-between-folders", "phone-without-feature", "files-only",
                      "replaces-unreadable-settings-only", "safety-level-custom-before", "safety-level-unknown-before"])
    func fileAndSafetyPlanRecordingsKeepTheirPhoneCards(_ name: String) throws {
        let cards = try records(json(name)["operator_reads"])
        try #require(!cards.isEmpty)
        #expect(cards.allSatisfy { $0.isConfigPlan && $0.isPending && $0.served != nil })
    }
}
