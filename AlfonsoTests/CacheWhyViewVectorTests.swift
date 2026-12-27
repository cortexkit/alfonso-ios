import Foundation
import Testing
@testable import Alfonso

/// Shared v18 replies and v1.1 rows for decoder, store and rendering checks.
enum CacheWhyViewVectors {
    static let words: [(cause: String, sentence: String)] = [
        ("over_limit", "Context and Memory Manager built the history because the context was full."),
        ("explicit_flush", "Context and Memory Manager built the history because a flush was requested."),
        ("cache_lost", "Context and Memory Manager built the history because the prompt cache was lost."),
        ("history_changed", "Context and Memory Manager built the history because the conversation history changed."),
        ("history_refresh", "Context and Memory Manager built the history to refresh it."),
        ("execute", "Context and Memory Manager built the history to apply its changes."),
        ("some_future_cause", "Context and Memory Manager built the history for another reason."),
    ]

    static func response() throws -> [String: Any] {
        let sample = try MagicContextV10Samples.sample("cache-why-views.json")
        let envelope = try #require(sample["response"] as? [String: Any])
        return try #require(envelope["result"] as? [String: Any])
    }

    static func decode(_ response: [String: Any]) throws -> Data {
        try FedManagementClient.decodeReply(
            body: JSONSerialization.data(withJSONObject: ["result": response]),
            method: FedOperation.contextCacheWhy.rawValue)
    }

    /// Synthetic versions use a real decision's shape; published samples stay unchanged.
    static func reply(versions: [UInt64], missing: [UInt64] = []) throws -> Data {
        var response = try response()
        let template = try #require((response["decisions"] as? [[String: Any]])?.first)
        response["decisions"] = versions.map { version in
            var decision = template
            decision["view_version"] = version
            return decision
        }
        response["missing"] = missing
        return try decode(response)
    }

    static func rows(feed: Bool) throws -> [CacheStepRow] {
        let folder = UsageCacheCausesVectors.folder.deletingLastPathComponent()
            .appendingPathComponent("usage-cache-causes-v1.1")
        let data = try Data(contentsOf: folder.appendingPathComponent(feed ? "reply-feed-read.json" : "reply-cache-steps.json"))
        let payload = try FedManagementClient.decodeReply(
            body: data, method: (feed ? FedOperation.usageStepsRead : .usageCacheSteps).rawValue)
        return try UsageCacheCausesVectors.rows(payload, feed: feed)
    }
}

extension MagicContextReadVectorTests {
    @Test func everyViewCauseAndStatusUsesApprovedWords() throws {
        let reply = try MagicContextReads.cacheWhy(MagicContextV10Samples.reply("cache-why-views.json", method: .contextCacheWhy))
        #expect(reply.decisions.map(\.cause) == CacheWhyViewVectors.words.map(\.cause))
        #expect(reply.decisions.map(\.status) == ["applied", "applied", "accepted", "refused", "undelivered", "offered", "accepted"])
        for (decision, expected) in zip(reply.decisions, CacheWhyViewVectors.words) {
            let text = SessionDiagnosticsPresentation.reason(decision)
            #expect(text.hasPrefix(expected.sentence))
            #expect(text.contains("The rebuilt history was refused.") == (decision.status == "refused"))
            #expect(text.contains("The rebuilt history wasn’t delivered.") == (decision.status == "undelivered"))
        }
        #expect(SessionDiagnosticsPresentation.viewReason("publication") == "Context and Memory Manager built the history for another reason")
    }

    @Test func viewReasonKeepsChangesDropsEmergencyAndOpenValues() throws {
        var response = try CacheWhyViewVectors.response()
        var decisions = try #require(response["decisions"] as? [[String: Any]])
        decisions[0]["changes"] = ["model": ["prev": "model/a", "new": "model/b"], "system_prompt": true, "tool_set": true]
        decisions[0]["dropped_count"] = 4
        decisions[0]["dropped_tokens"] = 12_000
        decisions[0]["emergency"] = true
        decisions[0]["input_tokens"] = 83_000
        decisions[0]["materialized"] = true
        decisions[0]["status"] = "future_status"
        response["decisions"] = decisions
        let decision = try #require(MagicContextReads.cacheWhy(CacheWhyViewVectors.decode(response)).decisions.first)
        #expect(decision.status == "future_status")
        #expect(decision.inputTokens == 83_000)
        #expect(decision.materialized == true)
        #expect(SessionDiagnosticsPresentation.reason(decision) == """
            Context and Memory Manager built the history because the context was full, in an emergency pass. \
            Changed: model model/a → model/b, system prompt, tools. Dropped 4 messages (12k tokens).
            """)
    }

    @Test func publishedTooManyViewsRefusalIsDecodedAndPreventedLocally() async throws {
        let sample = try MagicContextV10Samples.sample("cache-why-views-too-many.json")
        do {
            _ = try FedManagementClient.decodeReply(
                body: JSONSerialization.data(withJSONObject: #require(sample["response"])),
                method: FedOperation.contextCacheWhy.rawValue)
            Issue.record("the 101-view refusal was accepted")
        } catch { #expect(error.managementCode == "invalid_params") }
        let client = MagicContextFakeClient()
        do {
            _ = try await client.magicContextCacheWhy(runner: "r", harness: "h", session: "s", views: Array(0...100))
            Issue.record("an invalid batch reached the transport")
        } catch { #expect(error.managementCode == "invalid_params") }
        #expect(client.calls.isEmpty)
    }
}

extension UsageCacheCausesVectorTests {
    @Test func evidenceSamplesMatchThePublishedManifest() throws {
        let folder = UsageCacheCausesVectors.folder.deletingLastPathComponent().appendingPathComponent("usage-cache-causes-v1.1")
        let sums = try Data(contentsOf: folder.appendingPathComponent("SHA256SUMS"))
        #expect(UsageCacheCausesVectors.sha256(sums) == "5deb7af036f3110baa7593cb3aff1b60f5eade65ac07407752e686f1099397f3")
        for line in String(decoding: sums, as: UTF8.self).split(separator: "\n") {
            let fields = line.split(whereSeparator: \.isWhitespace)
            try #require(fields.count == 2)
            #expect(UsageCacheCausesVectors.sha256(try Data(contentsOf: folder.appendingPathComponent(String(fields[1])))) == String(fields[0]))
        }
    }

    @Test(arguments: [false, true])
    func evidenceRowsDecodeViewVersionsAndJoinThePublishedDecision(feed: Bool) throws {
        let rows = try CacheWhyViewVectors.rows(feed: feed)
        #expect(rows.count == 15)
        let changed = try #require(rows.first { $0.cause == "view_changed" })
        #expect(changed.viewVersion == 2)
        let decisions = try MagicContextReads.cacheWhy(MagicContextV10Samples.reply("cache-why-views.json", method: .contextCacheWhy)).decisions
        let joined = try #require(decisions.first { $0.viewVersion == changed.viewVersion })
        #expect(joined.cause == "explicit_flush")
        #expect(SessionDiagnosticsPresentation.reason(joined) == "Context and Memory Manager built the history because a flush was requested.")
        #expect(rows.first { $0.stepRef == "expired-evidence" }?.viewVersion == nil)
        let olderRows = try UsageCacheCausesVectors.rows(feed: feed)
        if feed {
            #expect(olderRows.first { $0.cause == "view_changed" }?.viewVersion == 2)
            #expect(olderRows.allSatisfy { $0.viewVersion != nil })
        } else {
            #expect(olderRows.allSatisfy { $0.viewVersion == nil })
        }
    }

    @Test func viewVersionsDecodeTheFullUnsignedIntegerRange() throws {
        for value in ["0", "18446744073709551615"] {
            let json = "{\"harness\":\"pi\",\"session\":\"s\",\"step_ref\":\"m\",\"occurred_at_ms\":1,\"prompt\":1,\"verdict\":\"bust\",\"prompt_dropped\":false,\"view_version\":\(value)}"
            let row = try JSONDecoder().decode(CacheStepRow.self, from: Data(json.utf8))
            #expect(row.viewVersion == UInt64(value))
        }
        for value in ["-1", "1.5", "\"2\""] {
            let json = "{\"harness\":\"pi\",\"session\":\"s\",\"step_ref\":\"m\",\"occurred_at_ms\":1,\"prompt\":1,\"verdict\":\"bust\",\"prompt_dropped\":false,\"view_version\":\(value)}"
            #expect(throws: (any Error).self) { try JSONDecoder().decode(CacheStepRow.self, from: Data(json.utf8)) }
        }
    }
}

extension MagicContextReadVectorTests {
    @Test func unsafeViewVersionsCannotPoisonASupportedBatch() throws {
        let params = try MagicContextReads.cacheWhyParams(runner: "r", harness: "pi", session: "s",
                                                         views: [1, UInt64.max, 9_007_199_254_740_991])
        #expect(params["views"] as? [UInt64] == [1, 9_007_199_254_740_991])
        let wire = try FedManagementClient.wireParams(params, harness: "ambient", sessionID: "ambient", callerDirectory: "/ambient",
                                                     method: FedOperation.contextCacheWhy.rawValue).jsonData()
        #expect(String(decoding: wire, as: UTF8.self).contains("9007199254740991"))
        #expect(!String(decoding: wire, as: UTF8.self).contains("18446744073709551615"))
        #expect(throws: (any Error).self) {
            try MagicContextReads.cacheWhyParams(runner: "r", harness: "pi", session: "s", views: [UInt64.max])
        }
    }
}

extension SessionContextReadsTests {
    @Test(arguments: [false, true])
    func publishedEvidenceRowsAskOnlyForTheirChangedView(feed: Bool) async throws {
        let client = MagicContextFakeClient()
        client.script(.sessionDataRead, [try Self.breakdownReply()])
        client.script(.contextCacheWhy, [.reply(try MagicContextV10Samples.reply("cache-why-views.json", method: .contextCacheWhy))])
        let store = makeStore(client, clock: ContextReadsClock())
        store.noteSteps(try CacheWhyViewVectors.rows(feed: feed))
        let reading = Task { await store.run() }
        defer { reading.cancel() }
        try await settle { store.reasons[2] != nil }
        #expect(client.calls(.contextCacheWhy).count == 1)
        #expect(client.calls(.contextCacheWhy).first?.params["views"] as? [UInt64] == [2])
        #expect(store.reasons.count == 1)
        #expect(store.reasons[2]?.cause == "explicit_flush")
    }

    @Test func transientReasonFailureRetriesOnRefreshButMissingViewsDoNot() async throws {
        let client = MagicContextFakeClient()
        client.script(.sessionDataRead, [try Self.breakdownReply()])
        client.script(.contextCacheWhy, [
            .refusal(ManagementCallError(message: "temporarily disconnected", code: "disconnected")),
            try Self.cacheWhy(explaining: [1], missing: [2]),
        ])
        let clock = ContextReadsClock()
        let store = makeStore(client, clock: clock)
        let rows = [Self.changedStep(1), Self.changedStep(2)]
        store.noteSteps(rows)
        let reading = Task { await store.run() }
        defer { reading.cancel() }
        try await settle { client.calls(.contextCacheWhy).count == 1 }
        try await drain()
        #expect(!store.reasonsUnavailable)
        #expect(store.reasons.isEmpty)
        clock.advance(.seconds(10))
        store.noteSteps(rows + [Self.step("next", at: 3)])
        try await settle { store.reasons[1] != nil }
        #expect(client.calls(.contextCacheWhy).count == 2)
        #expect(store.reasons[2] == nil)
        clock.advance(.seconds(10))
        store.noteSteps(rows + [Self.step("later", at: 4)])
        try await settle { client.calls(.sessionDataRead).count == 3 }
        try await drain()
        #expect(client.calls(.contextCacheWhy).count == 2)
    }
}
