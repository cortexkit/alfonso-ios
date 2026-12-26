import Foundation
import Testing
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

@MainActor
struct ConfigPlanV4Tests {
    private func plan(_ body: [String: Any]) throws -> ConfigPlanCard.Plan {
        var card = try ConfigPlanV4Samples.card("program-only")
        card["configPlan"] = body
        return try #require(try ElicitationRecord(wire: card).configPlan)
    }

    private func blocks(_ body: [String: Any]) throws -> [ConfigPlanCard.Block] {
        ConfigPlanCard.sectionBlocks(try plan(body).sections, computer: "Studio") { $0 }
    }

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
                    #expect(ConfigPlanCard.plan(wire: notice) == nil)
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
            if let body = (sample["params"] as? [String: Any])?["config_plan"] as? [String: Any] {
                let parsed = try plan(body)
                #expect(ConfigPlanCard.isFullyShown(parsed) == approvable.contains(name), "\(name)")
                if let phone = sample["phone"] {
                    let record = try ElicitationRecord(wire: phone)
                    #expect(record.configPlan == parsed, "\(name) phone projection")
                }
                continue
            }
            if name == "missing-statement" {
                #expect(reply["error"] != nil)
                #expect(ConfigPlanCard.plan(wire: sample["params"]) == nil)
                continue
            }
            let served = try FedManagementClient.decodeReply(body: JSONSerialization.data(withJSONObject: reply), method: method)
            let result = try JSONSerialization.jsonObject(with: served)
            if name == "stale-round" || name == "statement-reused" {
                let expected: ElicitationAnswerOutcome = name == "stale-round" ? .roundChanged(currentRound: 1) : .statementReused
                #expect(try ElicitationReplyParser.answerOutcome(data: served) == expected)
            } else if requesterOnly.contains(name) {
                let record = try? ElicitationRecord(wire: result)
                #expect(record?.configPlan == nil, "\(name) is not a readable phone plan")
                if let record {
                    let store = ElicitationStore(clients: [ConfigConsentClient()], now: { Date(timeIntervalSince1970: 20) })
                    store.apply(page: ElicitationListPage(records: [record], unreadable: []))
                    let model = store.configPlanModel(for: record)
                    #expect(!model.offersApprove(record, store: store), "\(name)")
                    #expect(model.approveBlocker(record, store: store) == ConfigPlanCard.unreadable, "\(name)")
                }
                let raw = try #require((reply["result"] as? [String: Any])?["config_plan"])
                #expect(!ConfigPlanCard.isFullyShown(try #require(ConfigPlanCard.plan(wire: raw))), "\(name) requester plan")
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
                #expect(!ConfigPlanCard.isFullyShown(try #require(record.configPlan)), "\(name) Decline-only")
            }
        }
    }

    @Test func newSessionsAppliesToNewChats() throws {
        // The new-sessions card's `consent.get` projection, through the production path.
        let record = try ElicitationRecord(wire: ConfigPlanV4Samples.card("new-sessions"))
        let shown = try #require(record.configPlan)
        #expect(try plan(ConfigPlanV4Samples.body("new-sessions")) == shown)
        #expect(shown.changes.count == 1)
        let change = try #require(shown.changes.first)
        #expect(change.apply == "new_sessions")
        #expect(change.path == "settings.default_model")
        // A settings change the module takes at once but uses only for chats
        // that start afterwards; the module itself keeps running live.
        #expect(shown.sections.apply?.modules.map(\.transition) == [.live])
        #expect(ConfigPlanCard.isFullyShown(shown))
        #expect(ConfigPlanCard.applyWords(change.apply, computer: "Studio") == "Applies to new chats")
    }

    @Test func trueOnlyFlagsRequireProgramsAndAllowNoOrigin() throws {
        var original = try ConfigPlanV4Samples.body("flag-only")
        #expect(ConfigPlanCard.isFullyShown(try plan(original)))
        var flags = try #require((original["launch_manifests"] as? [[String: Any]])?.first)
        flags["program_changed_since_target"] = true
        original["launch_manifests"] = [flags]
        let decoded = try plan(original)
        #expect(ConfigPlanCard.isFullyShown(decoded))
        let manifest = try #require(decoded.sections.launchManifests.first)
        #expect(manifest.origin == nil && manifest.programs.isEmpty)
        #expect(manifest.programChangedSinceTarget && manifest.programChangedSinceActive)
        let text = try blocks(original).flatMap { $0.rows.flatMap { $0.lines.map(\.text) } }
        #expect(text.contains("Its program changed since that version. It restarts on the program now on disk."))
        #expect(text.contains("It is running an older program. It restarts on this plan's program."))
        for flag in ["program_changed_since_target", "program_changed_since_active"] {
            for invalid: Any in [false, NSNull(), 1, "true", ["future": true]] {
                var body = original
                var row = try #require((body["launch_manifests"] as? [[String: Any]])?.first)
                row[flag] = invalid
                body["launch_manifests"] = [row]
                #expect(!ConfigPlanCard.isFullyShown(try plan(body)), "\(flag): \(invalid)")
            }
        }
        for name in ["empty-manifest", "missing-programs", "false-program-flag"] {
            #expect(!ConfigPlanCard.isFullyShown(try plan(ConfigPlanV4Samples.body(name))), "\(name)")
        }
        for edit in ["unknown", "origin", "programs"] {
            var body = original
            var row = try #require((body["launch_manifests"] as? [[String: Any]])?.first)
            row[edit] = NSNull()
            body["launch_manifests"] = [row]
            #expect(!ConfigPlanCard.isFullyShown(try plan(body)), "\(edit)")
        }
    }

    /// The core service's own settings file, sent as the members that differ or as both whole files.
    @Test func ownSettingsNameEveryMemberThatDiffers() throws {
        func hidden(_ digit: String) -> [String: Any] {
            ["kind": "redacted", "digest": "sha256:" + String(repeating: digit, count: 64), "redacted": true]
        }
        func row(_ old: Any, _ new: Any) throws -> (lines: [ConfigPlanCard.Line], shown: Bool) {
            var body = try ConfigPlanV4Samples.body("program-only")
            body["policy_changes"] = [["kind": "subc_jsonc", "old": old, "new": new, "reason": "SERVICE_TEXT"]]
            let row = try #require(try blocks(body).first { $0.label == "Permissions and programs" }?.rows.first)
            #expect(row.title == "CortexKit's own settings")
            return (row.lines, ConfigPlanCard.isFullyShown(try plan(body)))
        }
        let rest = "Everything else in this file stays the same."
        let whole = try row(["port": 4100, "version": 1, "modules": ["x": ["program": "/a", "env": ["MODE": "a"]]]] as [String: Any],
                            ["port": 4200, "version": 1, "modules": ["x": ["program": "/a", "env": ["MODE": "b"]]]] as [String: Any])
        #expect(whole.shown)
        #expect(whole.lines.map(\.text) == ["modules.x.env.MODE: “a” → “b”", "port: 4100 → 4200", rest])
        let oneSided = try row(["old_only": 4100, "flag": true], ["new_only": 4200, "flag": 1])
        #expect(oneSided.shown)
        #expect(oneSided.lines.map(\.text) == ["flag: true → 1", "new_only: added, 4200", "old_only: removed, was 4100", rest])
        let secret = try row(["key": hidden("a"), "same": hidden("a")], ["key": hidden("b"), "same": hidden("a")])
        #expect(secret.shown)
        #expect(secret.lines.map(\.text) == ["key: a hidden value → a different hidden value", rest])
        let comments = try row([String: Any](), [String: Any]())
        #expect(comments.shown && comments.lines.map(\.text) == ["Only comments changed."])
        // A dot in a name would make the path ambiguous, so the members stay in one box.
        let dotted = try row(["modules": ["a.b": 1]], ["modules": ["a.b": 2]])
        #expect(dotted.shown && dotted.lines.first == .init(text: "modules", style: .valuePair(
            old: .json("{\n  \"a.b\": 1\n}"), new: .json("{\n  \"a.b\": 2\n}"))))

        let placeholder = ["redacted": true]
        for (old, new): (Any, Any) in [
            (placeholder, placeholder), (hidden("a"), hidden("b")), (["env": placeholder], ["env": placeholder]),
            (["list": [placeholder]], ["list": [placeholder]]), (["a.b": 1], ["a.b": 2]), (["": 1], ["": 2]),
            (["a": "\u{202E}"], ["a": "b"]), (NSNull(), ["port": 1]),
        ] {
            #expect(try !row(old, new).shown, "\(old) \(new)")
        }
    }

    @Test func aDeclarationWithoutADifferenceSaysSo() throws {
        var body = try ConfigPlanV4Samples.body("program-only")
        body["policy_changes"] = [["kind": "declaration", "module_id": "example-module", "old": [String: Any](), "new": [String: Any]()]]
        #expect(ConfigPlanCard.isFullyShown(try plan(body)))
        #expect(try blocks(body).flatMap { $0.rows.flatMap { $0.lines.map(\.text) } }.contains("No value in it changes."))
        body["policy_changes"] = [["kind": "declaration", "module_id": "example-module", "old": NSNull(), "new": NSNull()]]
        #expect(!ConfigPlanCard.isFullyShown(try plan(body)))
    }

    /// Accepted files, the safety level and settings that approving replaces are drawn, and an unknown shape leaves only Decline.
    @Test func whatReachesFurtherThanSingleSettingsIsShown() throws {
        let file: [String: Any] = ["module_id": "example-module", "operation": "write", "scope": "project", "scope_id": "example-project",
                                   "folder": "/home/example/repos/project", "file": ".cortexkit/example.jsonc"]
        let level: [String: Any] = ["old": "balanced", "new": "locked"]
        let replaced: [String: Any] = ["module_id": "daemon", "message": "SERVICE_TEXT", "path": "/home/example/subc.jsonc"]
        func body(_ members: [String: Any]) throws -> [String: Any] {
            var body = try ConfigPlanV4Samples.body("program-only")
            body["launch_manifests"] = nil
            return body.merging(members) { $1 }
        }
        func texts(_ members: [String: Any]) throws -> [String] {
            let plan = try plan(body(members))
            #expect(ConfigPlanCard.isFullyShown(plan), "\(members)")
            return (ConfigPlanCard.leadingBlocks(plan.sections, computer: "Studio")
                + ConfigPlanCard.sectionBlocks(plan.sections, computer: "Studio", project: { _ in "Website" }, workspace: {
                    $0 == "example-workspace" ? "Garden" : nil
                }).filter { $0.label == "Settings files" })
                .flatMap { block in block.rows.flatMap { [$0.title].compactMap { $0 } + $0.lines.map(\.text) } }
        }
        #expect(try texts(["files": [file, file.merging(["operation": "adopt", "scope": "workspace", "scope_id": "example-workspace"]) { $1 },
                                     file.merging(["operation": "removed"]) { $1 }]]) == [
            "Example module", "Project: Website", "Changes .cortexkit/example.jsonc in /home/example/repos/project",
            "Example module", "Workspace: Garden", "Accepts .cortexkit/example.jsonc in /home/example/repos/project as it was changed by hand",
            "Example module", "Project: Website", "Accepts that .cortexkit/example.jsonc is gone from /home/example/repos/project",
        ])
        // A workspace without a Fonso on this phone has no name here.
        #expect(try texts(["files": [file.merging(["scope": "workspace", "scope_id": "unknown"]) { $1 }]])[1] == "Workspace")
        #expect(try texts(["safety_level": level]) == ["Balanced → Locked"])
        #expect(try texts(["safety_level": ["old": "custom", "new": "open"]]) == ["Custom → Open"])
        #expect(try texts(["safety_level": ["old": NSNull(), "new": "careful"]]) == ["Careful"])
        #expect(try texts(["replaces_unreadable_settings": replaced]) == [
            "CortexKit's own settings on Studio can't be read. Approving replaces them completely.", "/home/example/subc.jsonc",
        ])
        #expect(ConfigPlanCard.moduleName("daemon") == "CortexKit")

        var refused: [[String: Any]] = [
            ["files": Array(repeating: file, count: 65)], ["files": NSNull()], ["safety_level": "locked"],
            ["safety_level": ["old": "balanced", "new": "strict"]], ["safety_level": ["old": "balanced", "new": "custom"]], ["safety_level": ["old": "strict", "new": "locked"]],
            ["safety_level": ["new": "locked"]], ["replaces_unreadable_settings": ["module_id": "subc"]],
            ["replaces_unreadable_settings": replaced.merging(["future": 1]) { $1 }],
            ["replaces_unreadable_settings": replaced.merging(["path": "/a\u{202E}"]) { $1 }],
        ]
        for (key, value) in [("operation", "delete"), ("scope", "user"), ("folder", ""), ("file", "a\nb"), ("future", "x")] {
            refused.append(["files": [file.merging([key: value]) { $1 }]])
        }
        for members in refused { #expect(!ConfigPlanCard.isFullyShown(try plan(body(members))), "\(members)") }
    }

    @Test func aHiddenSettingSaysWhetherItDiffers() throws {
        func change(_ old: String, _ new: String) throws -> ConfigPlanCard.Change {
            func hidden(_ digit: String) -> [String: Any] {
                ["kind": "redacted", "digest": "sha256:" + String(repeating: digit, count: 64), "redacted": true]
            }
            var body = try ConfigPlanV4Samples.body("program-only")
            body["changes"] = [["module_id": "example-module", "path": "/credential", "old": hidden(old), "new": hidden(new),
                                "old_source": "user", "new_source": "user", "apply": "live"] as [String: Any]]
            return try #require(try plan(body).changes.first)
        }
        #expect(try change("a", "b").old == .shown("a hidden value"))
        #expect(try change("a", "b").new == .shown("a different hidden value"))
        #expect(try change("a", "a").new == .shown("the same hidden value"))
    }

    @Test func launchArgumentsKeepTheirPlainBoundedShape() throws {
        let original = try ConfigPlanV4Samples.body("program-only")
        for args: Any in [Array(repeating: "--safe", count: 17), ["two words"], ["\u{1b}escape"], [String(repeating: "a", count: 257)], NSNull()] {
            var body = original
            var manifest = try #require((body["launch_manifests"] as? [[String: Any]])?.first)
            var program = try #require((manifest["programs"] as? [[String: Any]])?.first)
            program["new"] = ["program": "bin/tool", "args": args]
            manifest["programs"] = [program]
            body["launch_manifests"] = [manifest]
            #expect(!ConfigPlanCard.isFullyShown(try plan(body)))
        }
        #expect(ConfigPlanCard.isFullyShown(try plan(original)))
    }

    @Test func routeRebindDrawsItsExactSentence() throws {
        var body = try ConfigPlanV4Samples.body("route-rebind")
        #expect(!ConfigPlanCard.isFullyShown(try plan(body)))
        body["policy_changes"] = []
        let decoded = try plan(body)
        #expect(ConfigPlanCard.isFullyShown(decoded))
        #expect(decoded.sections.apply?.modules.first?.transition == .routeRebind)
        #expect(try blocks(body).flatMap { $0.rows.flatMap { $0.lines.map(\.text) } }
            .contains("This module's open connections close and reopen under the new settings."))
    }

    @Test func rollbackProgramsShowOrderedValuesAndCompareFullHashes() throws {
        var body = try ConfigPlanV4Samples.body("rollback")
        body["policy_changes"] = []
        var apply = try #require(body["apply"] as? [String: Any])
        var row = try #require((apply["rollback_programs"] as? [[String: Any]])?.first)
        // Matching visible prefixes must not make different files look equal.
        let first = String(repeating: "a", count: 64)
        let second = String(repeating: "a", count: 63) + "b"
        for hash in [first, second] {
            row["approved_then"] = ["program": "bin/tool", "sha256": first]
            row["on_disk_now"] = ["program": "bin/tool", "sha256": hash]
            apply["rollback_programs"] = [row]
            body["apply"] = apply
            let decoded = try plan(body)
            #expect(ConfigPlanCard.isFullyShown(decoded))
            #expect(decoded.sections.apply?.rollbackPrograms.first?.onDiskNow == .file(program: "bin/tool", sha256: hash))
            let block = try #require(try blocks(body).first { $0.label == "Programs on rollback" })
            let drawn = try #require(block.rows.first)
            #expect(drawn.title == "Example module: bin/tool")
            #expect(drawn.lines.map(\.text) == [
                "Approved then: bin/tool · aaaaaaaaaaaa", "On disk now: bin/tool · aaaaaaaaaaaa",
                hash == first ? "The file on disk is the one approved then." : "The file on disk differs from the one approved then.",
            ])
            #expect(drawn.lines.prefix(2).allSatisfy { $0.style == .code })
            #expect(drawn.accessibilityText?.contains("Approved then: bin/tool · \(first)") == true)
            #expect(drawn.accessibilityText?.contains("On disk now: bin/tool · \(hash)") == true)
        }
    }

    @Test func rollbackValuesFailClosedWithoutDrawingRawJSON() throws {
        let original = try ConfigPlanV4Samples.body("rollback")
        for value: Any in [NSNull(), ["redacted": true], ["nested": ["secret": "DO_NOT_DRAW"]], "DO_NOT_DRAW", 3,
                           ["program": "two words", "sha256": String(repeating: "a", count: 64)]] {
            var body = original
            body["policy_changes"] = []
            var apply = try #require(body["apply"] as? [String: Any])
            var row = try #require((apply["rollback_programs"] as? [[String: Any]])?.first)
            row["approved_then"] = value
            apply["rollback_programs"] = [row]
            body["apply"] = apply
            #expect(ConfigPlanCard.isFullyShown(try plan(body)) == (value is NSNull))
            let drawn = try #require(try blocks(body).first { $0.label == "Programs on rollback" }?.rows.first)
            #expect(drawn.lines.count == 2)
            #expect(drawn.lines[0].text == "Approved then: \(value is NSNull ? "not set" : ConfigPlanCard.hiddenText)")
            #expect(!drawn.lines.contains { $0.text.contains("DO_NOT_DRAW") || $0.text.contains("redacted") })
        }
    }

    @Test func rollbackRowsAreBoundedAndOnlyAllowedOnRollback() throws {
        let original = try ConfigPlanV4Samples.body("rollback")
        #expect(!ConfigPlanCard.isFullyShown(try plan(ConfigPlanV4Samples.body("rollback-programs-on-change"))))
        for edit in ["too-many", "too-large", "null", "missing-value", "unknown"] {
            var body = original
            body["policy_changes"] = []
            var apply = try #require(body["apply"] as? [String: Any])
            var row = try #require((apply["rollback_programs"] as? [[String: Any]])?.first)
            switch edit {
            case "too-many": apply["rollback_programs"] = Array(repeating: row, count: 65)
            case "too-large": row["on_disk_now"] = String(repeating: "x", count: 4_097)
            case "null": apply["rollback_programs"] = NSNull()
            case "missing-value": row["approved_then"] = nil
            default: row["future"] = true
            }
            if !["too-many", "null"].contains(edit) { apply["rollback_programs"] = [row] }
            body["apply"] = apply
            #expect(!ConfigPlanCard.isFullyShown(try plan(body)), "\(edit)")
        }
        var empty = original
        empty["policy_changes"] = []
        var apply = try #require(empty["apply"] as? [String: Any])
        apply["rollback_programs"] = []
        empty["apply"] = apply
        #expect(ConfigPlanCard.isFullyShown(try plan(empty)))
        let row = try #require((original["apply"] as? [String: Any])?["rollback_programs"] as? [[String: Any]]).first!
        apply["rollback_programs"] = Array(repeating: row, count: 64)
        empty["apply"] = apply
        #expect(ConfigPlanCard.isFullyShown(try plan(empty)))
        for key in ["approved_then", "on_disk_now"] {
            var bounded = row
            bounded[key] = String(repeating: "x", count: 4_094)
            apply["rollback_programs"] = [bounded]
            empty["apply"] = apply
            let decoded = try plan(empty)
            #expect(!decoded.sections.unreadable && decoded.sections.apply != nil)
            #expect(!ConfigPlanCard.isFullyShown(decoded))
        }
    }

    @Test func theApprovalGateUsesEveryNewSection() async throws {
        for name in ["flag-only", "new-sessions", "route-rebind", "rollback", "false-program-flag", "rollback-programs-on-change"] {
            let (registry, maker) = try ConfigConsentKeyTests.registry()
            let client = ConfigConsentClient()
            await client.script(.consentKeyStatus, try ConfigConsentKeyTests.reply("status_registered"))
            await registry.sessionReady(computerID: ConfigConsentKeyTests.computer, client: client)
            let store = ElicitationStore(clients: [client], now: { Date(timeIntervalSince1970: 20) }, configConsent: registry)
            var card = try ConfigPlanV4Samples.card("program-only")
            var body = try ConfigPlanV4Samples.body(name)
            body["policy_changes"] = []
            card["configPlan"] = body
            let record = try ElicitationRecord(wire: card)
            store.apply(page: ElicitationListPage(records: [record], unreadable: []))
            let model = store.configPlanModel(for: record)
            let approvable = ["flag-only", "new-sessions", "route-rebind", "rollback"].contains(name)
            #expect(model.offersApprove(record, store: store) == approvable, "\(name)")
            #expect(model.offersDecline)
            if !approvable {
                await model.approve(record, store: store)
                #expect(maker.signatures == 0)
                #expect(await client.calls(.consentAnswer).isEmpty)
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

    private func texts(_ record: ElicitationRecord) throws -> [String] {
        let sections = try #require(record.configPlan).sections
        return (ConfigPlanCard.leadingBlocks(sections, computer: "Studio")
            + ConfigPlanCard.sectionBlocks(sections, computer: "Studio") { _ in "Website" }.filter { $0.label == "Settings files" })
            .flatMap { $0.rows.flatMap { $0.lines.filter { $0.style != .detail }.map(\.text) } }
    }

    @Test func aPhoneThatDeclaresBothFeaturesShowsAndApprovesTheWholePlan() throws {
        let sample = try json("phone-approve")
        for record in try records(sample["operator_reads"]) {
            #expect(ConfigPlanCard.isFullyShown(try #require(record.configPlan)))
            #expect(try texts(record) == [
                "The settings of Example module on Studio can't be read. Approving replaces them completely.",
                "/home/example/.config/example/settings.jsonc", "Balanced → Locked",
                "Changes .cortexkit/example-module.jsonc in /home/example/repos/project",
                "Accepts .cortexkit/example-module.jsonc in /home/example/repos as it was changed by hand",
                "Accepts that .cortexkit/another-module.jsonc is gone from /home/example/repos/project",
            ])
        }
        // The recorded answer names the two features, and this phone sends both with every answer.
        let params = try #require((sample["answer"] as? [String: Any])?["params"] as? [String: Any])
        let needed = try #require(params["clientFeatures"] as? [String])
        #expect(needed == [ConfigPlanCard.feature, ConfigPlanCard.filesFeature])
        #expect(Set(needed).isSubset(of: CingulateClientFeatures.device))
    }

    /// One settings file can stand twice in a plan, in two folders of its project.
    @Test func theSameFileInTwoFoldersShowsBoth() throws {
        let card = try #require(records(json("file-moved-between-folders")["operator_reads"]).first)
        #expect(ConfigPlanCard.isFullyShown(try #require(card.configPlan)))
        #expect(try texts(card) == [
            "Accepts that .cortexkit/example-module.jsonc is gone from /home/example/repos/project",
            "Accepts .cortexkit/example-module.jsonc in /home/example/repos/project-second-checkout as it was changed by hand",
        ])
    }

    @Test func aCardWithoutTheThreeMembersOffersOnlyDecline() throws {
        for record in try records(json("phone-without-feature")["operator_reads"]) {
            #expect(!ConfigPlanCard.isFullyShown(try #require(record.configPlan)))
        }
    }

    @Test(arguments: ["files-only", "replaces-unreadable-settings-only", "safety-level-custom-before", "safety-level-unknown-before"])
    func eachMemberCanStandAlone(_ name: String) throws {
        let reads = try #require(json(name)["operator_reads"] as? [[String: Any]])
        let cards = try records(reads)
        let declared = reads.map { (($0["params"] as? [String: Any])?["clientFeatures"] as? [String]) ?? [] }
        #expect(declared.count == 2)
        for (card, features) in zip(cards, declared) {
            #expect(ConfigPlanCard.isFullyShown(try #require(card.configPlan)) == features.contains(ConfigPlanCard.filesFeature))
        }
        let shown = try #require(zip(cards, declared).first { $1.contains(ConfigPlanCard.filesFeature) }?.0)
        let words = try texts(shown)
        switch name {
        case "safety-level-custom-before": #expect(words.contains { $0.hasPrefix("Custom → ") })
        case "safety-level-unknown-before": #expect(words.count == 1 && !words[0].contains("→"))
        case "files-only": #expect(words.count == 3)
        default: #expect(words.count == 2)
        }
    }
}
