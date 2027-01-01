import CryptoKit
import Foundation
import SubcFed
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

struct ConnectionsWireTests {
    private typealias Wire = ConnectionsWire
    private static let fixtures = TestFolders.fixtures

    private static func digest(_ bytes: Data) -> String {
        SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }

    @Test func fixtureInventoriesMatchTheProducerManifests() throws {
        let pins = [
            ("connections-app-v1", "03fcadbd94af55969c290df05e928aa5e5823baeea624327d2976323edf2b12d", [:]),
            ("person-action-rules-v1", "3a6f9f362e3440ebb1dff96f005a8a1d0d5e9bf8ec8b6fee78cf76fdf0a2e87d",
             ["README.md": "4e0963cdd3063289002c65ece5d5b28a0aa7e42ed7f903928f38e5c9eb563c23"]),
            ("connections-local-mcp-v1", "372d97fc4425071f05263a8f5992b05ee62592da0f54af06da5a31bfab476c91", [:]),
        ]
        for (name, manifestDigest, extras) in pins {
            let folder = Self.fixtures.appendingPathComponent(name)
            let manifest = try Data(contentsOf: folder.appendingPathComponent("SHA256SUMS"))
            #expect(Self.digest(manifest) == manifestDigest)
            var expected = extras
            for line in String(decoding: manifest, as: UTF8.self).split(whereSeparator: \.isNewline) {
                let columns = line.split(whereSeparator: \.isWhitespace)
                try #require(columns.count == 2)
                let file = String(columns[1])
                #expect(expected.updateValue(String(columns[0]), forKey: file) == nil)
            }
            try Self.checkDirectory(folder, expected: expected.merging(["SHA256SUMS": manifestDigest]) { _, hash in hash })
        }
    }

    private static func checkDirectory(_ folder: URL, expected: [String: String]) throws {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .isDirectoryKey]
        let entries = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys))
        let names = Set(expected.keys.map { String($0.prefix { $0 != "/" }) })
        #expect(Set(entries.map(\.lastPathComponent)) == names)
        for entry in entries {
            let values = try entry.resourceValues(forKeys: keys)
            try #require(values.isSymbolicLink == false)
            let name = entry.lastPathComponent
            if let hash = expected[name] {
                try #require(values.isRegularFile == true)
                #expect(try digest(Data(contentsOf: entry)) == hash, "\(name)")
            } else {
                try #require(names.contains(name) && values.isDirectory == true)
                let nested = expected.filter { $0.key.hasPrefix(name + "/") }
                let children = nested.map { (String($0.key.dropFirst(name.count + 1)), $0.value) }
                try checkDirectory(entry, expected: Dictionary(uniqueKeysWithValues: children))
            }
        }
    }

    /// The overview also counts usable and held tools and says when a service changed its list.
    /// None of that may hide a connection.
    @Test(arguments: ["held", "none-held", "changed"])
    func overviewWithToolCountsKeepsEveryConnection(_ sample: String) throws {
        let data = try Data(contentsOf: Self.fixtures.appendingPathComponent("connections-app-v1/overview-tools-\(sample).json"))
        let served = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let rows = try #require(served["connections"] as? [[String: Any]])
        #expect(rows.contains { $0["tools"] != nil })
        let overview = try Self.decode(Wire.Overview.self, body: data, operation: .connectionsOverview)
        #expect(overview.connections.map(\.id) == rows.compactMap { $0["connection_id"] as? String })
        #expect(!overview.hasUnreadableRows)
    }

    @Test func overviewReadsOnlyDirectNonRevokedConnections() throws {
        let fixture = try Self.fixture("connections-app-v1/phone-overview.json")
        let target = (fixture["bind"] as? [String: Any])?["target"] as? [String: Any]
        #expect(target?["module_id"] as? String == "plexus")
        let reply = try #require(fixture["reply"] as? [String: Any])
        let overview = try Self.decode(Wire.Overview.self, frame: reply, operation: .connectionsOverview)
        #expect(overview.connections.map(\.id) == ["brave", "disabled-connection", "needs-key",
                                                   "pending-connection", "plugin-ck__linear", "plugin-ck__mcp"])
        #expect(overview.connections.map(\.state) == [.active, .disabled, .authRequired, .pending, .active, .active])
        #expect(overview.connections.first?.account == "work")
        #expect(overview.connections.last?.name == "Demo MCP")
        #expect(!overview.hasUnreadableRows)
        #expect(!String(reflecting: overview).contains("apikey:brave:work"))
        #expect(!String(reflecting: overview).contains("https://Mcp.example.com/team-a/"))
    }

    @Test func twoServersForOneProviderKeepTheirOwnAccounts() throws {
        let data = try Data(contentsOf: Self.fixtures.appendingPathComponent("connections-app-v1/overview-two-addresses.json"))
        let overview = try Self.decode(Wire.Overview.self, body: data, operation: .connectionsOverview)
        #expect(!overview.hasUnreadableRows)
        #expect(overview.connections.map(\.id) == ["plugin-ck__mcp_team_a", "plugin-ck__mcp_team_b"])
        #expect(overview.connections.map(\.name) == ["Team A", "Team B"])
        #expect(overview.connections.map(\.account) == ["team-a", nil])
        #expect(overview.connections.map(\.state) == [.active, .authRequired])
    }

    /// One GitHub key serves several connections of the same name.
    @Test func connectionsOfOneNameSayWhatEachIsFor() throws {
        let data = try Data(contentsOf: Self.fixtures.appendingPathComponent("connections-app-v1/overview-github-purposes.json"))
        let overview = try Self.decode(Wire.Overview.self, body: data, operation: .connectionsOverview)
        #expect(!overview.hasUnreadableRows)
        #expect(overview.connections.map(\.displayTitle) == [
            "GitHub · Issues", "GitHub Actions", "GitHub · Issue comments", "GitHub · Pull request comments",
            "GitHub · Pull requests", "GitHub · Releases",
        ])
    }

    @Test func aLocalServerNobodyAddedIsNotAConnectionOrAnUnreadableRow() throws {
        let data = try Data(contentsOf: Self.fixtures.appendingPathComponent("connections-local-mcp-v1/overview.json"))
        let overview = try Self.decode(Wire.Overview.self, body: data, operation: .connectionsOverview)
        #expect(overview.connections.map(\.id) == ["plugin-added__acme_files"])
        #expect(overview.connections.map(\.name) == ["Files"])
        #expect(!overview.hasUnreadableRows)
    }

    @Test func onlyANotAddedRowWithoutAConnectionIDIsSkipped() throws {
        let sample = try Self.fixture("connections-local-mcp-v1/overview.json")
        let rows = try #require(sample["connections"] as? [[String: Any]])
        try #require(rows.count == 2 && rows[1]["state"] as? String == "not_added" && rows[1]["owner"] == nil)
        var notAddedWithID = rows[1]
        notAddedWithID["connection_id"] = "plugin-adapter__acme_notes"
        var missingOwner = rows[1]
        missingOwner["state"] = "active"
        for variant in [notAddedWithID, missingOwner] {
            var body = sample
            body["connections"] = [rows[0], variant]
            let data = try JSONSerialization.data(withJSONObject: body)
            let overview = try Self.decode(Wire.Overview.self, body: data, operation: .connectionsOverview)
            #expect(overview.connections.map(\.id) == ["plugin-added__acme_files"])
            #expect(overview.hasUnreadableRows, "\(variant)")
        }
    }

    @Test func policiesListKeepsOwnSettingSeparateFromEffectivePolicyAndDecodesRules() throws {
        let list = try Self.decode(Wire.PolicyList.self, frame: Self.appOp("policies_list"), operation: .policiesList)
        #expect(list.policies.map(\.action) == ["inspect", "navigate", "send", "*"])
        let inspect = try #require(list.policies.first)
        #expect(inspect.setting == .inherited && inspect.inForce == .block && inspect.defaultEffect == .allow)
        let send = list.policies[2]
        #expect(send.title == "Send mail" && send.words?.to == "send mail to")
        #expect(send.supportedTargetKinds == [.email])
        let wildcard = try #require(list.policies.last)
        #expect(wildcard.setting == .explicit(.block) && wildcard.inForce == nil && wildcard.defaultEffect == nil)
        #expect(list.rulesOmitted == nil && !list.hasUnreadableRows)
        // The refusal comes first, and stops the permission below it.
        #expect(list.rules.map(\.effect) == [.deny, .allow])
        #expect(list.rules.map(\.holder) == [.anyLocal, .anyLocal])
        #expect(list.rules.map(\.id) == ["plxr_fixture_deny", "plxr_fixture"])
        #expect(list.rules.last?.subject == .targeted(.init(kind: .email, scope: .exact, value: "bob@example.com")))
    }

    @Test func malformedAvailabilityIsNotPermissionToUseAnAction() throws {
        for invalid in [NSNull(), "false", 1] as [Any] {
            var policy = ConnectionsFixture.policy(setting: "allow")
            policy["available"] = invalid
            var rule = ConnectionsFixture.rule()
            rule["available"] = invalid
            let reply = ConnectionsFixture.policies([policy, ConnectionsFixture.policy(action: "inspect")], rules: [rule])
            let list = try JSONDecoder().decode(Wire.PolicyList.self, from: reply)
            #expect(list.hasUnreadableRows && !list.isComplete)
            #expect(list.policies.map(\.action) == ["inspect"] && list.rules.isEmpty)
            #expect(list.policies.first?.available == true)
        }
    }

    @Test func auditUsesOnlyCodedVerdictReasonAndOutcome() throws {
        let page = try Self.decode(Wire.AuditPage.self, frame: Self.appOp("audit_list"), operation: .auditList)
        #expect(page.nextCursor == nil && !page.hasUnreadableRows)
        // The newest first: two cards that nobody answered, then the call that ran.
        #expect(page.entries.count == 3)
        let entry = try #require(page.entries.last)
        #expect(entry.id == 6 && entry.timestampMs == 1_767_484_800_000)
        #expect(entry.title == "Send mail" && entry.holder == .agent("agent-a"))
        #expect(entry.verdict == .allowed && entry.reasonCode == "credential_resolved" && entry.outcome == nil)
        #expect(!entry.completed)
        #expect(entry.targets.map(\.kind) == [.email] && entry.targets.map(\.value) == ["bob@example.com"])
        #expect(!String(reflecting: entry).contains("a Fonso (agent-a)"))
        #expect(!String(reflecting: entry).contains("The call passed the safety checks"))
    }

    /// A card that nobody answered says why, instead of only "Refused".
    @Test func aCardThatNobodyAnsweredSaysWhy() throws {
        let page = try Self.decode(Wire.AuditPage.self, frame: Self.appOp("audit_list"), operation: .auditList)
        #expect(!page.hasUnreadableRows && page.entries.map(\.verdict) == [.refused, .refused, .allowed])
        #expect(page.entries.map(\.refusalReason) == ["The approval was withdrawn", "The approval expired", nil])
    }

    /// The row of a call that waited stays where it is and says how the waiting ended.
    @Test func aCallThatWaitedKeepsItsRowInTheHistory() throws {
        let recording = try Self.fixture("person-action-rules-v1/history-of-calls-that-asked.json")
        func page(_ name: String) throws -> Wire.AuditPage {
            let reply = try #require((recording[name] as? [String: Any])?["reply"])
            let page = try Self.decode(Wire.AuditPage.self, body: JSONSerialization.data(withJSONObject: reply), operation: .auditList)
            #expect(!page.hasUnreadableRows, "\(name)")
            return page
        }
        let first = try page("first_page"), answered = try page("first_page_again"), older = try page("second_page_after_an_answer")
        #expect(first.entries.map(\.verdict) == [.held, .held] && answered.entries.map(\.verdict) == [.allowed, .held])
        #expect(first.entries.map(\.id) == answered.entries.map(\.id) && answered.entries.map(\.completed) == [true, false])
        #expect(older.entries.map(\.refusalReason) == ["You declined", nil])
        let ended = try page("ended_without_an_answer")
        #expect(ended.entries.map(\.refusalReason) == ["The approval expired", nil, "The approval was withdrawn"])
    }

    @Test(arguments: ["policies_set", "policies_set_allow", "policies_set_check_declined"])
    func recordedPolicySetOutcomes(_ name: String) throws {
        let result = try Self.decode(Wire.PolicySetOutcome.self, frame: Self.appOp(name), operation: .policiesSet)
        #expect(result == (name == "policies_set_check_declined" ? .declined : .set))
    }

    @Test func recordedRuleAddOutcomes() throws {
        let cases: [(String, Wire.RuleAddOutcome)] = [
            ("rules_add", .added(ruleID: "plxr_fixture")),
            ("rules_add_deny", .added(ruleID: "plxr_fixture_deny")),
            ("rules_add_unchanged", .unchanged(ruleID: "plxr_fixture")),
            ("check_declined", .declined),
        ]
        for (name, expected) in cases {
            #expect(try Self.decode(Wire.RuleAddOutcome.self, frame: Self.appOp(name), operation: .rulesAdd) == expected)
        }
    }

    @MainActor @Test func everyActionNamesTheSameRuleInPermissionsAndTheRevokeSheet() async throws {
        let recording = try Self.fixture("person-action-rules-v1/wildcard-action-rule.json")
        func body(_ key: String) throws -> [String: Any] {
            let exchange = try #require(recording[key] as? [String: Any])
            let reply = try #require(exchange["reply"] as? [String: Any])
            return try #require(reply["body"] as? [String: Any])
        }
        let permissions = try #require(try body("permissions_list")["result"] as? [String: Any])
        let rows = try #require(permissions["grants"] as? [[String: Any]])
        let inventory = ConnectionsFixture.permissionList(rows)
        let client = ConnectionsFixtureClient()
        await client.respond(.connectionsOverview, .body(ConnectionsFixture.overview([
            ConnectionsFixture.row(id: "shared", name: "Test Mail", account: "work"),
        ])))
        await client.respond(.policiesList, .body(ConnectionsFixture.data(try body("policies_list"))))
        await client.respond(.permissionsListAll, .body(inventory))
        let driver = ConnectionsFixture.permissionDriver(client)
        let model = ConnectionsModel()
        model.permissions = driver
        defer { model.close() }
        model.updateComputers([client.source], accountID: "signed-in")
        model.open()
        model.show(.init(computerID: client.id, connectionID: "shared"))
        try await readTestProgress {
            model.policies.value != nil && !driver.serviceRules(on: client.id).isEmpty && model.operations.contains(.permissionsRevoke)
        }
        let added = try #require(try body("rules_add_wildcard")["rule_id"] as? String)
        let rule = try #require(model.policies.value?.uniqueRule(for: added))
        #expect(rule.action == "*" && rule.subject == .wholeAction && rule.title == "All tools")
        #expect(rule.subjectTitle == "Every action")
        #expect(rule.subtitle(holder: model.holderName(rule.holder)) == "Any Fonso")
        let page = try #require(model.presentation)
        guard model.askToRemove(rule, in: page) === driver else {
            Issue.record("The recorded all-actions rule did not match Permissions")
            return
        }
        try await readTestProgress { if case .question? = driver.asking() { return true }; return false }
        guard case let .question(question) = driver.asking() else { return }
        let says = PermissionSays(now: .now)
        #expect(says(question.title).text == "Revoke this permission?")
        #expect(question.paragraphs.flatMap { says($0) }.contains { $0.text.contains("Test Mail (work): All tools") })
        #expect(await client.writes.isEmpty)
    }

    @MainActor @Test func recordedRuleRemovalLeavesTheOtherHolderInBothLists() async throws {
        let recording = try Self.fixture("person-action-rules-v1/rule-id-join.json")
        func exchange(_ key: String) throws -> [String: Any] {
            try #require(recording[key] as? [String: Any])
        }
        func frame(_ key: String) throws -> [String: Any] {
            try #require(try exchange(key)["reply"] as? [String: Any])
        }
        func body(_ key: String) throws -> [String: Any] {
            try #require(try frame(key)["body"] as? [String: Any])
        }
        func added(_ key: String) throws -> String {
            let result = try Self.decode(Wire.RuleAddOutcome.self, frame: frame(key), operation: .rulesAdd)
            guard case .added(let id) = result else { throw CocoaError(.coderReadCorrupt) }
            return id
        }
        // The recording starts at the provider. On the phone Permissions wraps
        // the same rows in its cross-module inventory before returning them.
        func grants(_ stage: String) throws -> Data {
            let reply = try #require(try body("permissions_list_" + stage)["result"] as? [String: Any])
            let rows = try #require(reply["grants"] as? [[String: Any]])
            return ConnectionsFixture.permissionList(rows, version: stage)
        }
        let agent = try added("rules_add_agent")
        let everyone = try added("rules_add_any_local")
        let revoke = try exchange("permissions_revoke")
        let request = try #require(revoke["request"] as? [String: Any])
        #expect(request["params"] as? [String: String] == ["id": agent])
        let client = ConnectionsFixtureClient()
        await client.respond(.connectionsOverview, .body(ConnectionsFixture.overview([ConnectionsFixture.row(id: "shared")])))
        await client.respond(.policiesList, .body(ConnectionsFixture.data(try body("policies_list_before"))))
        await client.respond(.permissionsListAll, .body(try grants("before")))
        let outcome = try #require(try body("permissions_revoke")["result"] as? [String: Any])
        await client.respond(.permissionsRevoke, .body(ConnectionsFixture.data(outcome)))
        let driver = ConnectionsFixture.permissionDriver(client)
        let model = ConnectionsModel()
        model.permissions = driver
        defer { model.close() }
        model.updateComputers([client.source], accountID: "signed-in")
        model.open()
        model.show(.init(computerID: client.id, connectionID: "shared"))
        try await readTestProgress {
            model.policies.value != nil && driver.serviceRules(on: client.id).count == 2 && model.operations.contains(.permissionsRevoke)
        }
        let page = try #require(model.presentation)
        let before = try #require(model.policies.value)
        #expect(before.rules.count == 2 && Set(driver.serviceRules(on: client.id).map(\.id)) == [agent, everyone] && agent != everyone)
        let rule = try #require(before.uniqueRule(for: agent))
        let other = try #require(before.uniqueRule(for: everyone))
        #expect(rule.holder == .agent("agent-a") && other.holder == .anyLocal)
        guard model.askToRemove(rule, in: page) === driver else {
            Issue.record("The recorded agent rule must be removable")
            return
        }
        try await readTestProgress { if case .question? = driver.asking() { return true }; return false }
        guard case let .question(question) = driver.asking() else { return }
        let choice = try #require(question.choices.first)
        await client.respond(.policiesList, .body(ConnectionsFixture.data(try body("policies_list_after"))))
        await client.respond(.permissionsListAll, .body(try grants("after")))
        driver.tell(.confirm(id: question.id, choice: choice.id))
        try await readTestProgress { driver.asking() == nil }
        // The question closes with the tap, before the removal has gone out.
        try #require(await WatchTestSupport.eventually { await !client.writes.isEmpty })
        model.reloadPolicies(for: page.key)
        try await readTestProgress { model.policies.value?.rules == [other] }
        let writes = await client.writes
        #expect(writes.count == 1)
        let write = try #require(writes.first)
        #expect(write.method == FedOperation.permissionsRevoke.rawValue)
        #expect(write.params as? [String: String] == ["module": "plexus", "id": agent])
        #expect(driver.serviceRules(on: client.id).filter { if case .offered = $0.removable { true } else { false } }.map(\.id) == [everyone])
    }

    @Test func recordedRefusalsUseTheirCodeFieldAndActualModuleRoute() throws {
        let cases: [(String, FedOperation, String, Wire.Refusal.Field?)] = [
            ("not_admitted", .policiesList, "caller_not_allowed", nil),
            ("check_unavailable", .rulesAdd, "operator_confirmation_unavailable", nil),
            ("policies_set_check_unavailable", .policiesSet, "operator_confirmation_unavailable", nil),
            ("invalid_kind", .rulesAdd, "invalid_request", nil),
            ("invalid_scope", .rulesAdd, "invalid_request", nil),
            ("invalid_value", .rulesAdd, "invalid_target_value", .targetValue),
            ("public_mail_domain", .rulesAdd, "public_mail_domain", .targetValue),
            ("target_kind_not_declared", .rulesAdd, "target_kind_not_declared", .targetKind),
            ("unknown_connection", .policiesList, "unknown_connection", nil),
            ("foreign_connection", .policiesList, "unknown_connection", nil),
            ("unknown_action", .rulesAdd, "unknown_action", nil),
            ("store_failure", .policiesList, "store_failure", nil),
        ]
        for (name, operation, code, field) in cases {
            let frame = try Self.appOp(name)
            #expect(frame["type"] as? String == "Error")
            let body = try #require(frame["body"] as? [String: Any])
            let recordedCode = try #require(body["code"] as? String)
            // The SDK turns Error frames into FedFailure before reply decoding.
            // Use the same route attribution and structured refusal reader as the live call.
            let failure = FedFailure.moduleError(code: recordedCode, message: body["message"] as? String,
                                                 detail: ManagementCallError.decodeDetail(body["detail"]))
            let error = Self.source(for: operation).attributing(failure)
            let refusal = try #require(Wire.Refusal(error))
            #expect(error.managementModuleSource?.moduleID == "plexus")
            #expect(refusal.code == code && refusal.field == field, "\(name)")
            #expect(Wire.Refusal(failure) == nil)
            #expect(Wire.Refusal(ManagementModuleSource(moduleID: "cingulate", prefrontalModuleID: "prefrontal")
                .attributing(failure)) == nil)
        }
    }

    @Test func unknownAndMalformedRuleFieldsStayNeutralOnAMixedList() throws {
        let body = Data(#"""
        {"policies":[
          {"action":"send","title":"Send mail","setting":"future","in_force":"block",
           "targets":["web.host","future","email"]},
          {"action":"read","title":"Read","targets":[],"in_force":"future"},
          {"action":"create","title":"Create","targets":["future"],"setting":[],"in_force":"allow"}
        ],"rules_omitted":3,"rules":[
          {"id":"a","action":"send","title":"Send mail","holder":{"kind":"module","module_id":"example"},"effect":"allow"},
          {"id":"b","action":"send","title":"Send mail","holder":{"kind":"paired","label":"Office"},"effect":"deny"},
          {"id":"c","action":"send","title":"Send mail","holder":{"kind":"any"},"effect":"future",
           "target":{"kind":"future","scope":"domain","value":"private"}},
          {"id":"d","action":"send","title":"Send mail","holder":{"kind":"agent"},"effect":"deny",
           "target":{"kind":"email","scope":"future","value":"private"}},
          {"id":"e","action":"send","title":"Send mail","holder":{"kind":"agent","agent_id":"local"},
           "effect":"deny","target":{"kind":"email","scope":"exact","value":null}},
          42
        ]}
        """#.utf8)
        let list = try Self.decode(Wire.PolicyList.self, body: body, operation: .policiesList)
        #expect(list.rulesOmitted == 3 && list.hasUnreadableRows)
        #expect(list.policies.map(\.setting) == [.unknown, .unknown, .unknown])
        #expect(list.policies.map(\.inForce) == [.block, nil, .allow])
        #expect(list.policies.map(\.declaresTargets) == [true, false, true])
        #expect(list.policies.map(\.supportedTargetKinds) == [[.webHost, .email], [], []])
        #expect(list.rules.map(\.id) == ["a", "b", "c", "d", "e"])
        #expect(list.rules.map(\.holder) == [.module("example"), .paired(label: "Office"), .unknown, .unknown, .agent("local")])
        #expect(list.rules.map(\.effect) == [.allow, .deny, nil, .deny, .deny])
        #expect(list.rules.map(\.subject) == [.wholeAction, .wholeAction, .unavailable, .unavailable, .unavailable])
    }

    @Test func auditCursorAndCodedExecutionAreIndependentOfVerdict() throws {
        let body = Data(#"""
        {"entries":[
          {"journal_id":9,"ts":10,"title":"Send mail","holder":{"kind":"paired","label":"hidden-label"},
           "targets":[{"kind":"email","value":"a@b.example","rule_id":"rule"}],
           "verdict_code":"allowed","outcome_code":"failed","message":"hidden-message","preview":"hidden-preview"},
          {"journal_id":8,"ts":11,"title":"Send mail","holder":{"kind":"module"},"targets":[],
           "verdict_code":"allowed","outcome_code":"completed"},
          {"journal_id":7,"ts":12,"title":"Send mail","holder":{"kind":"future"},"targets":[],
           "verdict_code":"held","outcome_code":"completed"},
          {"journal_id":6,"ts":13,"title":"Send mail","holder":{"kind":"future"},"targets":[],
           "verdict_code":"future","outcome_code":"future"}
        ],"next_cursor":71}
        """#.utf8)
        let page = try Self.decode(Wire.AuditPage.self, body: body, operation: .auditList)
        #expect(!page.hasUnreadableRows && page.nextCursor == 71)
        #expect(page.entries.map(\.holder) == [.paired(label: nil), .module(nil), .unknown, .unknown])
        #expect(page.entries.map(\.verdict) == [.allowed, .allowed, .held, .unknown])
        #expect(page.entries.map(\.outcome) == [.failed, .completed, .completed, .unknown])
        #expect(page.entries.map(\.completed) == [false, true, false, false])
        #expect(page.entries.first?.targets.first?.ruleID == "rule")
        #expect(!String(reflecting: page).contains("hidden-"))
        #expect(try Self.params(.audit(connectionID: "shared", limit: .full, cursor: page.nextCursor))
            == FedJSONObject.snapshot(["connection_id": "shared", "limit": 50, "cursor": 71]))
    }

    @Test func outboundReadsAndPolicySetUseOnlyThePhoneRequestFields() throws {
        #expect(try Self.params(.overview) == FedJSONObject.snapshot([:]))
        #expect(try Self.params(.policies(connectionID: "Opaque-ID"))
            == FedJSONObject.snapshot(["connection_id": "Opaque-ID"]))
        #expect(try Self.params(.audit(connectionID: "Opaque-ID", limit: .recent, cursor: nil))
            == FedJSONObject.snapshot(["connection_id": "Opaque-ID", "limit": 5]))
        #expect(try Self.params(.audit(connectionID: "Opaque-ID", limit: .full, cursor: 0))
            == FedJSONObject.snapshot(["connection_id": "Opaque-ID", "limit": 50, "cursor": 0]))
        #expect(try Self.params(.setPolicy(connectionID: "Opaque-ID", action: "*", effect: .askFirst))
            == FedJSONObject.snapshot(["connection_id": "Opaque-ID", "action": "*", "effect": "ask_first"]))
        #expect(try operation(.overview, matching: .connectionsOverview).schedulesAsRead)
        #expect(try operation(.policies(connectionID: "Opaque-ID"), matching: .policiesList).schedulesAsRead)
        #expect(try operation(.audit(connectionID: "Opaque-ID", limit: .recent, cursor: nil), matching: .auditList).schedulesAsRead)
        #expect(try operation(.setPolicy(connectionID: "Opaque-ID", action: "*", effect: .askFirst), matching: .policiesSet).isMutation)
    }

    private func operation(_ request: Wire.Request, matching expected: FedOperation) throws -> FedOperation {
        let actual = try #require(FedOperation(rawValue: request.method))
        #expect(actual == expected)
        #expect(Wire.moduleOverrides[request.method] == "plexus")
        return actual
    }

    @Test func outboundRulesUsePlexusHoldersAndPreserveTargetBytesExceptForTrimming() throws {
        let agent = try Wire.RuleAdd(connectionID: "shared", action: "send", holder: .agent("Agent-ID"),
                                     target: .init(kind: .email, scope: .exact, value: " \tBob@Example.COM\n"), effect: .allow)
        #expect(try operation(.addRule(agent), matching: .rulesAdd).isMutation)
        #expect(try Self.params(.addRule(agent)) == FedJSONObject.snapshot([
            "connection_id": "shared", "action": "send", "effect": "allow",
            "holder": ["kind": "agent", "agent_id": "Agent-ID"],
            "target": ["kind": "email", "scope": "exact", "value": "Bob@Example.COM"],
        ]))
        let site = try Wire.RuleAdd(connectionID: "shared", action: "browse", holder: .anyLocal,
                                    target: .init(kind: .webHost, scope: .domain, value: " Example.COM "), effect: .deny)
        #expect(try Self.params(.addRule(site)) == FedJSONObject.snapshot([
            "connection_id": "shared", "action": "browse", "effect": "deny", "holder": ["kind": "any_local"],
            "target": ["kind": "web.host", "scope": "domain", "value": "Example.COM"],
        ]))
        let wholeAction = try Wire.RuleAdd(connectionID: "shared", action: "browse", holder: .anyLocal,
                                           target: .init(kind: .webHost, scope: .exact, value: "  \n"), effect: .allow)
        #expect(try Self.params(.addRule(wholeAction)) == FedJSONObject.snapshot([
            "connection_id": "shared", "action": "browse", "effect": "allow", "holder": ["kind": "any_local"],
        ]))
        let everyAction = try Wire.RuleAdd(connectionID: "shared", action: "*", holder: .anyLocal, target: nil, effect: .deny)
        #expect(try Self.params(.addRule(everyAction)) == FedJSONObject.snapshot([
            "connection_id": "shared", "action": "*", "effect": "deny", "holder": ["kind": "any_local"],
        ]))
        let composed = Wire.Target(kind: .email, scope: .exact, value: "\u{e9}@example.com")
        let decomposed = Wire.Target(kind: .email, scope: .exact, value: "e\u{301}@example.com")
        #expect(composed != decomposed)
    }

    @Test func invalidParametersCannotProduceARequest() {
        #expect(throws: Wire.InvalidRequest.blankConnection) { try Self.params(.policies(connectionID: " ")) }
        #expect(throws: Wire.InvalidRequest.blankAction) {
            try Self.params(.setPolicy(connectionID: "shared", action: "", effect: .allow))
        }
        #expect(throws: Wire.InvalidRequest.blankAgent) {
            try Wire.RuleAdd(connectionID: "shared", action: "*", holder: .agent(" "), target: nil, effect: .allow)
        }
        #expect(throws: Wire.InvalidRequest.wildcardTarget) {
            try Wire.RuleAdd(connectionID: "shared", action: "*", holder: .anyLocal,
                             target: .init(kind: .webHost, scope: .exact, value: "example.com"), effect: .allow)
        }
        #expect(Wire.TargetKind(rawValue: "unknown") == nil)
    }

    @Test func aMissingPairedKeyCallsNeitherClient() async throws {
        let office = CountingClient()
        let home = CountingClient()
        let paired: [(id: String, client: any ManagementClient)] = [("office", office), ("home", home)]
        let request = Wire.Request.policies(connectionID: "shared")
        for key in ["no-longer-paired", "Home"] {
            let client = Wire.client(forComputerKey: key, among: paired)
            #expect(client == nil)
            _ = try await client?.call(method: request.method, params: request.checkedParams())
        }
        #expect(await office.calls == 0)
        #expect(await home.calls == 0)
        let client = try #require(Wire.client(forComputerKey: "home", among: paired))
        _ = try await client.call(method: request.method, params: request.checkedParams())
        #expect(await office.calls == 0)
        #expect(await home.calls == 1)
    }

    private actor CountingClient: ManagementClient {
        private(set) var calls = 0

        func call(method: String, params: [String: any Sendable]) async throws -> Data {
            calls += 1
            return Data()
        }
    }

    private static func params(_ request: Wire.Request) throws -> FedJSONObject {
        try FedManagementClient.wireParams(request.checkedParams(), harness: "unused", sessionID: "unused",
                                           callerDirectory: "unused", method: request.method)
    }

    private static func fixture(_ path: String) throws -> [String: Any] {
        let data = try Data(contentsOf: fixtures.appendingPathComponent(path))
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private static func appOp(_ name: String) throws -> [String: Any] {
        let record = try #require(try fixture("person-action-rules-v1/app-ops.json")[name] as? [String: Any])
        return record["reply"] as? [String: Any] ?? record
    }

    private static func source(for operation: FedOperation) -> ManagementModuleSource {
        let source = FedManagementClient.moduleSource(for: operation.rawValue)
        #expect(source.moduleID == "plexus" && !source.isPrefrontal)
        return source
    }

    private static func decode<Reply: Decodable>(
        _ type: Reply.Type, frame: [String: Any], operation: FedOperation
    ) throws -> Reply {
        #expect(frame["type"] as? String == "Response")
        let body = try JSONSerialization.data(withJSONObject: #require(frame["body"]))
        return try decode(type, body: body, operation: operation)
    }

    private static func decode<Reply: Decodable>(
        _ type: Reply.Type, body: Data, operation: FedOperation
    ) throws -> Reply {
        let decoded = try FedManagementClient.decodeReply(body: body, method: operation.rawValue, source: source(for: operation))
        return try JSONDecoder().decode(type, from: decoded)
    }
}
