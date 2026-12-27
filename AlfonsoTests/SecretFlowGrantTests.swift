import CryptoKit
import Foundation
import Testing
import UIKit
@testable import Alfonso

@MainActor
enum SecretListFlowVectors {
    struct Case {
        let name: String
        let body: Data
    }

    static func cases() throws -> [Case] {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/secret-list-flow-vectors-v1/secret-list-flow-v1.json")
        let data = try Data(contentsOf: url)
        try #require(hash(data) == "f375497e666d8d83f9d31dfd5c631b6852aadff0b047e38eec6b36949648a7b7")
        let root = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        try #require(root["v"] as? String == "ck-secret-list-flow-vectors/v1")
        let rows = try #require(root["cases"] as? [[String: Any]])
        try #require(rows.count == 4)
        return try rows.map { row in
            let name = try #require(row["case"] as? String)
            let encoded = try #require(row["reply_b64url"] as? String)
            let bytes = try #require(Base64URL.decode(encoded))
            let expectedHash = try #require(row["reply_sha256"] as? String)
            try #require(hash(bytes) == expectedHash, "\(name): reply bytes changed")
            let request = try #require(row["request"] as? [String: Any])
            try #require(request["method"] as? String == "secret.list")
            return Case(name: name, body: try FedManagementClient.decodeReply(body: bytes, method: "secret.list"))
        }
    }

    static func body(_ name: String) throws -> Data {
        try #require(try cases().first { $0.name == name }).body
    }

    private static func hash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

@MainActor
@Suite(.serialized)
struct SecretFlowGrantTests {
    @Test func theTaggedWorkerGrantNamesItsHeadInTheHolderAndVoiceOver() throws {
        let entries = try SecretReply.list(from: SecretWorkerSamples.secretListBody())
        let grant = try #require(entries.first?.grants.first)
        #expect(grant.agentID == .named("agent_x"))
        #expect(grant.scope.kind == "worker")
        #expect(grant.scope.ref == "W")
        let creature = UIImage(systemName: "hare.fill")
        let directory = SecretUseSamples.directory(creature: creature)
        let agent = try #require(SecretPresentation.agent(grant) { directory.entry(agentID: $0) })
        #expect(SecretPresentation.holder(grant, agent: agent) == "A worker of ALF")
        #expect(SecretGrantRow(grant: grant, agent: agent, isRevoking: false, revoke: {}).accessibilityLabel
            == "A worker of ALF")
        #expect(agent.creature === creature)
        #expect(agent.tint == directory.entry(agentID: "agent_x")?.tint)
        let unknown = SecretPresentation.agent(grant) { _ in nil }
        #expect(SecretPresentation.holder(grant, agent: unknown) == "A worker of a Fonso this phone doesn't know")
    }

    @Test func pinnedAgentGrantNamesTheAgentNotItsScopeRef() throws {
        let body = try SecretListFlowVectors.body("api_key_agent_and_flow")
        let grant = try #require(try SecretReply.list(from: body).first?.grants.first)
        #expect(grant.agentID == .named("agent-A"))
        #expect(grant.scope.ref == "H")
        let creature = UIImage(systemName: "hare.fill")
        let directory = SecretUseSamples.directory(creature: creature)
        var lookedUp: [String] = []
        let agent = try #require(SecretPresentation.agent(grant) {
            lookedUp.append($0)
            return directory.entry(agentID: $0)
        })
        #expect(lookedUp == ["agent-A"])
        #expect(SecretPresentation.holder(grant, agent: agent) == "ALF")
        #expect(agent.note == nil)
        #expect(agent.creature === creature)
        #expect(agent.tint == directory.entry(agentID: "agent-A")?.tint)
    }

    @Test(arguments: ["unlisted-agent", "", "future:agent/42"])
    func unknownAgentGrantKeepsTheRawOpenID(_ id: String) throws {
        let grant = try agentGrant(agentID: id)
        #expect(grant.agentID == .named(id))
        let directory = SecretUseSamples.directory()
        let agent = try #require(SecretPresentation.agent(grant) { directory.entry(agentID: $0) })
        #expect(SecretPresentation.holder(grant, agent: agent) == id)
        #expect(agent.note == "Not one of your Fonsos.")
        #expect(agent.creature == nil)
    }

    @Test func nullAgentGrantSaysNoAgentWasNamed() throws {
        let grant = try agentGrant(agentID: NSNull())
        #expect(grant.agentID == .unnamed)
        var lookedUp: [String] = []
        let agent = try #require(SecretPresentation.agent(grant) { lookedUp.append($0); return nil })
        #expect(lookedUp.isEmpty)
        #expect(SecretPresentation.holder(grant, agent: agent) == "No Fonso was named")
        #expect(agent.note == nil)
        #expect(agent.creature == nil)
    }

    @Test(arguments: ["head", "worker", "future-scope"])
    func missingAgentIDKeepsOlderVaultWording(_ kind: String) throws {
        let grant = try agentGrant(agentID: nil, scopeKind: kind)
        #expect(grant.agentID == .missing)
        let agent = SecretPresentation.agent(grant) { _ in
            Issue.record("A scope ref must never be looked up as an agent id")
            return nil
        }
        #expect(agent == nil)
        let expected = kind == "head" ? "A Fonso" : kind == "worker" ? "A worker" : "Something on the computer"
        #expect(SecretPresentation.holder(grant, agent: agent) == expected)
    }

    @Test(arguments: [("head", "ALF"), ("worker", "A worker of ALF"), ("future-scope", "ALF")])
    func namedGrantUsesItsSignedScopeToNameTheHolder(_ kind: String, _ expected: String) throws {
        let grant = try agentGrant(agentID: "agent-A", scopeKind: kind)
        let directory = SecretUseSamples.directory()
        let agent = try #require(SecretPresentation.agent(grant) { directory.entry(agentID: $0) })
        #expect(SecretPresentation.holder(grant, agent: agent) == expected)
    }

    @Test(arguments: ["unlisted-agent", "", "future:agent/42"])
    func aWorkerOfAnUnknownAgentSaysSo(_ id: String) throws {
        let grant = try agentGrant(agentID: id, scopeKind: "worker")
        let agent = try #require(SecretPresentation.agent(grant) { _ in nil })
        #expect(SecretPresentation.holder(grant, agent: agent) == "A worker of a Fonso this phone doesn't know")
    }

    @Test func aWorkerWithANullAgentKeepsTheUnnamedWording() throws {
        let grant = try agentGrant(agentID: NSNull(), scopeKind: "worker")
        let agent = try #require(SecretPresentation.agent(grant) { _ in nil })
        #expect(SecretPresentation.holder(grant, agent: agent) == "No Fonso was named")
    }

    @Test(arguments: ["head", "worker"])
    func coverageOfTheAgentAndWorkersKeepsTheHeadWording(_ kind: String) throws {
        let grant = try agentGrant(agentID: "agent-A", scopeKind: kind, coverage: "agent_and_workers")
        let directory = SecretUseSamples.directory()
        let agent = try #require(SecretPresentation.agent(grant) { directory.entry(agentID: $0) })
        #expect(SecretPresentation.holder(grant, agent: agent) == "ALF and its workers")
    }

    @Test func wronglyTypedAgentIDIsNotAnOlderOrUnnamedGrant() throws {
        #expect(throws: SecretReplyFault.self) { try agentGrant(agentID: 42) }
    }

    private func agentGrant(
        agentID: Any?, scopeKind: String = "head", coverage: String = "scope"
    ) throws -> SecretGrantSummary {
        let body = try SecretListFlowVectors.body("api_key_agent_and_flow")
        var root = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        var secrets = try #require(root["secrets"] as? [[String: Any]])
        var grants = try #require(secrets[0]["grants"] as? [[String: Any]])
        grants[0]["agent_id"] = agentID
        grants[0]["coverage"] = coverage
        var scope = try #require(grants[0]["scope"] as? [String: Any])
        scope["kind"] = scopeKind
        grants[0]["scope"] = scope
        secrets[0]["grants"] = grants
        root["secrets"] = secrets
        return try #require(try SecretReply.list(from: JSONSerialization.data(withJSONObject: root)).first?.grants.first)
    }

    @Test func decodesAllFourPinnedVaultRepliesFromTheirExactBytes() throws {
        let cases = try SecretListFlowVectors.cases()
        #expect(Set(cases.map(\.name)) == [
            "api_key_flow_grant", "api_key_flow_grant_used", "api_key_agent_and_flow", "site_login_flow_grant",
        ])
        for vector in cases {
            let entries = try SecretReply.list(from: vector.body)
            let entry = try #require(entries.first)
            #expect(entries.count == 1)
            #expect(entry.name == (vector.name == "site_login_flow_grant" ? "login" : "key"))
            #expect(entry.grants.count == (vector.name == "api_key_agent_and_flow" ? 1 : 0))
            #expect(entry.flowGrants == [SecretFlowGrantSummary(
                grantID: "01HF7YB0000000000000000001", flowID: "daily-fetch", version: 7,
                installID: "install-A", methods: vector.name == "site_login_flow_grant" ? [] : ["GET"],
                lastUsedMillis: vector.name == "api_key_flow_grant_used" ? 1_700_000_003_000 : nil)])
        }
    }

    @Test func malformedFlowRowsAreSkippedWithoutLosingOtherGrantsOrSecrets() throws {
        let entry = try fixtureEntry()
        let valid = try #require((entry["flow_grants"] as? [[String: Any]])?.first)
        var malformed: [Any] = [NSNull(), 42, ["grant_id": "missing-flow"]]
        var wrongDuration = valid
        wrongDuration["duration"] = "permanent"
        malformed.append(wrongDuration)
        for field in ["grant_id", "duration", "flow", "methods", "last_use_ms"] {
            var row = valid
            row[field] = NSNull()
            malformed.append(row)
        }
        for version in [true, 7.5, -1, "7", 0] as [Any] {
            var row = valid
            var flow = try #require(row["flow"] as? [String: Any])
            flow["version"] = version
            row["flow"] = flow
            malformed.append(row)
        }
        for field in ["flow_id", "install_id"] {
            var row = valid
            var flow = try #require(row["flow"] as? [String: Any])
            flow[field] = ""
            row["flow"] = flow
            malformed.append(row)
        }
        for values in [["GET", 7] as [Any], [""], "GET"] as [Any] {
            var row = valid
            row["methods"] = values
            malformed.append(row)
        }
        for value in [true, 1.5, -1, "1700000003000"] as [Any] {
            var row = valid
            row["last_use_ms"] = value
            malformed.append(row)
        }
        var first = entry
        first["flow_grants"] = malformed + [valid]
        var second = entry
        second["name"] = "second-secret"
        let entries = try decode([first, second])
        #expect(entries.map(\.name) == ["key", "second-secret"])
        #expect(entries.map { $0.grants.count } == [1, 1])
        #expect(entries.map { $0.flowGrants.count } == [1, 1])
    }

    @Test func missingAndEmptyFlowArraysAreCompatibleWithOlderLists() throws {
        var entry = try fixtureEntry()
        entry.removeValue(forKey: "flow_grants")
        #expect(try decode([entry]).first?.flowGrants == [])
        entry["flow_grants"] = []
        #expect(try decode([entry]).first?.flowGrants == [])
        var row = try #require((fixtureEntry()["flow_grants"] as? [[String: Any]])?.first)
        row["methods"] = []
        entry["flow_grants"] = [row]
        #expect(try decode([entry]).first?.flowGrants.first?.methods == [])
    }

    @Test func flowDetailsUseTheAgentLastUsedFormatting() throws {
        let used = try #require(SecretReply.list(from: SecretListFlowVectors.body("api_key_flow_grant_used"))
            .first?.flowGrants.first)
        #expect(SecretPresentation.flowHolder(used) == "The automation daily-fetch may use it")
        #expect(SecretPresentation.flowGrantDetails(used, now: Date(timeIntervalSince1970: 1_700_000_123))
            == "Version 7 · GET only · Last used 2 min ago")
        let unused = SecretFlowGrantSummary(
            grantID: "g", flowID: "f", version: 2, installID: "i", methods: ["GET", "POST"], lastUsedMillis: nil)
        #expect(SecretPresentation.flowGrantDetails(unused, now: .now) == "Version 2 · GET, POST only")
        let login = try #require(SecretReply.list(from: SecretListFlowVectors.body("site_login_flow_grant"))
            .first?.flowGrants.first)
        #expect(SecretPresentation.flowGrantDetails(login, now: .now) == "Version 7")
        #expect(SecretPresentation.flowGrantDetails(used, now: Date(timeIntervalSince1970: 1_700_000_010))
            == "Version 7 · GET only · Last used just now")
    }

    @Test func flowOnlyAndMixedPermissionsSuppressTheEmptyLineAndSearchByFlowID() throws {
        for name in ["api_key_flow_grant", "api_key_agent_and_flow", "site_login_flow_grant"] {
            let entries = try SecretReply.list(from: SecretListFlowVectors.body(name))
            let hasPermissions = entries.allSatisfy { $0.hasGrants }
            #expect(hasPermissions)
            #expect(SecretPresentation.filter(entries, query: "DAILY-FETCH") == entries)
            #expect(SecretPresentation.filter(entries, query: "install-A").isEmpty)
        }
        var entry = try fixtureEntry()
        entry["grants"] = []
        entry["flow_grants"] = []
        #expect(try decode([entry]).first?.hasGrants == false)
        entry = try fixtureEntry()
        entry["flow_grants"] = []
        #expect(try decode([entry]).first?.hasGrants == true)
    }

    @Test func openingReadsOnlyTheVaultComputerAndPreservesTheFlowsFilter() async throws {
        let vault = SecretFakeVault()
        let other = SecretFakeVault()
        let sample = try flowOverview()
        await vault.always(.flowOverview, .body(sample))
        let model = FlowsModel(computers: [
            .init(id: "other", name: "Other", client: other), .init(id: "vault", name: "Vault", client: vault),
        ])
        model.setFilter(.workspace(id: "saved-workspace"))
        let selected = try #require(try await model.installedFlow(
            flowID: "flow-phone-global", version: 1, computerID: "vault"))
        #expect(selected.flow.flowId == "flow-phone-global")
        #expect(selected.computer.id == "vault")
        #expect(model.filter == .workspace(id: "saved-workspace"))
        #expect(model.served.isEmpty)
        #expect(await other.calls.isEmpty)
        #expect(await vault.calls.filter { $0.method == "flow.overview" }.count == 1)
        #expect(try await model.installedFlow(flowID: "flow-phone-global", version: 2, computerID: "vault")?.flow.id == nil)
        #expect(try await model.installedFlow(flowID: "missing", version: 1, computerID: "vault")?.flow.id == nil)
    }

    @Test func failedReadsAreNotReportedAsMissingInstallations() async throws {
        let vault = SecretFakeVault()
        await vault.always(.flowOverview, .lost)
        let model = FlowsModel(computers: [.init(id: "vault", name: "Vault", client: vault)])
        for computerID in ["vault", "unpaired"] {
            do {
                _ = try await model.installedFlow(flowID: "flow-phone-global", version: 1, computerID: computerID)
                Issue.record("a failed read or missing computer was treated as a missing installation")
            } catch {}
        }
    }

    private func fixtureEntry() throws -> [String: Any] {
        let root = try #require(try JSONSerialization.jsonObject(
            with: SecretListFlowVectors.body("api_key_agent_and_flow")) as? [String: Any])
        return try #require((root["secrets"] as? [[String: Any]])?.first)
    }

    private func decode(_ rows: [[String: Any]]) throws -> [SecretListEntry] {
        try SecretReply.list(from: JSONSerialization.data(withJSONObject: ["secrets": rows]))
    }

    private func flowOverview() throws -> String {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/flows-phone-v1/overview.json")
        return String(decoding: try Data(contentsOf: url), as: UTF8.self)
    }
}
