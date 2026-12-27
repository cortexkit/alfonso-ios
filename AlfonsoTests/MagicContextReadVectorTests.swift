import CryptoKit
import Foundation
import Testing
@testable import Alfonso

/// Magic Context's app-read samples, copied byte for byte from the
/// magic-context repository at tag `mc-app-read-samples-v1` (annotated tag
/// object `7e96aeba08a0dcf1ab9e4773f467effdc2830a7f`), which names commit
/// `20d7be8c018e42deff07f1136c641130d9d11a0e`
/// (`crates/mc-module/testdata/app-read-samples/`).
///
/// Each sample is `{name, request: {method, params}, response}` for an answer,
/// or `{name, request, refusal: {code, message, detail}}` for a refusal.
/// `SHA256SUMS` pins every file. Nothing in the folder is bundled into the
/// test target (`project.yml` excludes it): its README and SHA256SUMS names
/// would collide with other sample folders' in the flat bundle.
enum MagicContextSamples {
    /// The digest of `SHA256SUMS` itself, so a file added to the folder and to
    /// the sums together is still caught.
    static let expectedSumsDigest = "187da9db4dd6f80226ae0f36a7b1ab565ca26615327fa82d7c827015187663e0"

    static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/mc-app-read-samples-v1")

    static func data(_ path: String) throws -> Data {
        try Data(contentsOf: folder.appendingPathComponent(path))
    }

    static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func sample(_ path: String) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: data(path)) as? [String: Any])
    }

    /// The sample's request parameters.
    static func params(_ path: String) throws -> NSDictionary {
        let request = try #require(sample(path)["request"] as? [String: Any])
        return try #require(request["params"] as? NSDictionary)
    }

    /// The sample's reply as a call through the fed client returns it: the
    /// served body wrapped in a result frame and read by the transport's own
    /// reply decoding for `method`.
    static func reply(_ path: String, method: FedOperation) throws -> Data {
        let response = try #require(sample(path)["response"], "\(path) is not an answer")
        return try FedManagementClient.decodeReply(
            body: JSONSerialization.data(withJSONObject: ["result": response]), method: method.rawValue)
    }

    /// The error a call through the fed client throws for a refusal sample.
    static func refusal(_ path: String, method: FedOperation) throws -> any Error {
        let refusal = try #require(sample(path)["refusal"] as? [String: Any], "\(path) is not a refusal")
        let body = try JSONSerialization.data(withJSONObject: [
            "error": ["code": refusal["code"] ?? NSNull(), "message": refusal["message"] ?? NSNull()],
        ])
        do {
            _ = try FedManagementClient.decodeReply(body: body, method: method.rawValue)
        } catch {
            return error
        }
        Issue.record("\(path) decoded as an answer")
        return CancellationError()
    }

    /// The breakdown samples, by path.
    static let breakdownAnswers = [
        "session_data.read/token-breakdown-provider.json",
        "session_data.read/token-breakdown-estimate.json",
        "session_data.read/token-breakdown-unmanaged.json",
    ]
    static let breakdownUnavailable = "session_data.read/token-breakdown-mode3-unavailable.json"
}

/// Drives Magic Context's published samples through the phone's request
/// builders and its decoders.
struct MagicContextReadVectorTests {
    /// Every file matches the tag's `SHA256SUMS`, that file is itself the
    /// published one, and the folder holds nothing the sums don't list.
    @Test func everyHeldFileMatchesThePublishedSums() throws {
        let sums = try String(decoding: MagicContextSamples.data("SHA256SUMS"), as: UTF8.self)
        #expect(MagicContextSamples.sha256(Data(sums.utf8)) == MagicContextSamples.expectedSumsDigest,
                "SHA256SUMS is not the published one")

        var listed: Set<String> = []
        for line in sums.split(separator: "\n") {
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            try #require(parts.count == 2, "unreadable SHA256SUMS line: \(line)")
            let path = String(parts[1])
            listed.insert(path)
            #expect(MagicContextSamples.sha256(try MagicContextSamples.data(path)) == String(parts[0]),
                    "\(path) differs from SHA256SUMS")
        }
        #expect(listed.count == 26, "SHA256SUMS pins 26 samples")

        var held: Set<String> = []
        let enumerator = try #require(FileManager.default.enumerator(
            at: MagicContextSamples.folder, includingPropertiesForKeys: [.isRegularFileKey]))
        for case let url as URL in enumerator {
            guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true
            else { continue }
            held.insert(url.standardizedFileURL.path.replacingOccurrences(
                of: MagicContextSamples.folder.standardizedFileURL.path + "/", with: ""))
        }
        #expect(held == listed.union(["SHA256SUMS", "README.md"]), """
            the folder holds a file the sums don't list: \
            \(held.symmetricDifference(listed.union(["SHA256SUMS", "README.md"])))
            """)
    }

    // MARK: Requests

    /// The breakdown request the phone builds for each standalone sample is
    /// the published body, byte for byte in meaning: the same members, the
    /// same values, and none of this device's identity, which Magic Context
    /// would refuse as unknown keys.
    @Test func theBreakdownRequestsEqualThePublishedOnes() throws {
        for path in MagicContextSamples.breakdownAnswers {
            let published = try MagicContextSamples.params(path)
            let session = try #require(published["session"] as? [String: String])
            let built = MagicContextReads.tokenBreakdownParams(
                runner: try #require(session["runner"]), harness: try #require(session["harness"]), session: try #require(session["session"]))
            let sent = try FedManagementClient.wireParams(
                built, harness: "ck-app", sessionID: "ckios-x", callerDirectory: "/ambient",
                method: FedOperation.sessionDataRead.rawValue).jsonData()
            #expect(try JSONSerialization.jsonObject(with: sent) as? NSDictionary == published, "\(path)")
        }
    }

    /// The views request equals the published one, without ambient identity.
    @Test func theCacheWhyRequestEqualsThePublishedOne() throws {
        let published = try MagicContextV10Samples.params("cache-why-views.json")
        let session = try #require(published["session"] as? [String: String])
        let views = try #require(published["views"] as? [UInt64])
        let built = try MagicContextReads.cacheWhyParams(
            runner: try #require(session["runner"]), harness: try #require(session["harness"]), session: try #require(session["session"]),
            views: views)
        let sent = try FedManagementClient.wireParams(
            built, harness: "ck-app", sessionID: "ckios-x", callerDirectory: "/ambient",
            method: FedOperation.contextCacheWhy.rawValue).jsonData()
        #expect(try JSONSerialization.jsonObject(with: sent) as? NSDictionary == published)
    }

    /// Without the operations in the identity-free list, the client would add
    /// this device's identity, and the body would no longer be the published
    /// one. Shown on the same request, so the check above is known to be able
    /// to fail.
    @Test func ambientIdentityWouldChangeTheBody() throws {
        let published = try MagicContextSamples.params(MagicContextSamples.breakdownAnswers[0])
        let sent = try FedManagementClient.wireParams(
            MagicContextReads.tokenBreakdownParams(runner: "opencode", harness: "opencode", session: "ses"),
            harness: "ck-app", sessionID: "ckios-x", callerDirectory: "/ambient",
            method: "not.identity_free").jsonData()
        #expect(try JSONSerialization.jsonObject(with: sent) as? NSDictionary != published)
        #expect(FedManagementClient.identityFreeOperations.contains(FedOperation.sessionDataRead.rawValue))
        #expect(FedManagementClient.identityFreeOperations.contains(FedOperation.contextCacheWhy.rawValue))
        #expect(FedManagementClient.verbatimReplyOperations.contains(FedOperation.sessionDataRead.rawValue))
        #expect(FedManagementClient.verbatimReplyOperations.contains(FedOperation.contextCacheWhy.rawValue))
        #expect(FedManagementClient.moduleOverrides[FedOperation.sessionDataRead.rawValue] == "magic-context")
        #expect(FedManagementClient.moduleOverrides[FedOperation.contextCacheWhy.rawValue] == "magic-context")
    }

    /// An invalid batch is rejected before reaching the transport.
    @Test func cacheWhyRequestsRejectInvalidViewBatches() throws {
        let invalid: [[UInt64]] = [[], [1, 1], Array(0...100)]
        for views in invalid {
            #expect(throws: (any Error).self) {
                try MagicContextReads.cacheWhyParams(runner: "opencode", harness: "opencode", session: "s", views: views)
            }
        }
        let views = (0..<100).map(UInt64.init)
        let params = try MagicContextReads.cacheWhyParams(runner: "opencode", harness: "opencode", session: "s", views: views)
        #expect(params["views"] as? [UInt64] == views)
    }

    // MARK: Replies

    @Test func theProviderTotalDecodes() throws {
        let reply = try MagicContextReads.tokenBreakdown(MagicContextSamples.reply(
            "session_data.read/token-breakdown-provider.json", method: .sessionDataRead))
        #expect(reply.version == nil)
        #expect(!reply.isUnchanged)
        let row = try #require(reply.row)
        #expect(row.isManaged)
        #expect(row.total == .init(tokens: 80, source: "provider"))
        #expect(row.unattributed == 80)
        #expect(row.estimationSource == "legacy_estimate")
        #expect(row.asOf == .init(stepRef: nil, atMs: nil))
        #expect(row.contextWindow == .init(tokens: nil, source: nil))
        #expect(SessionDiagnosticsPresentation.window(row) == nil, "no window is reported, so none is shown")
        #expect(!SessionDiagnosticsPresentation.totalIsEstimate(row))
        #expect(row.parts.map(\.part) == [
            "system_prompt", "tool_definitions", "memory", "project_docs", "user_profile",
            "history_summaries", "history_raw", "tool_calls_results", "last_user_message",
        ])
        #expect(row.parts[0] == .init(part: "system_prompt", tokens: 0, count: nil, estimate: false))
        #expect(row.parts[1] == .init(part: "tool_definitions", tokens: nil, count: nil, estimate: true),
                "a part with no count stays nil, not zero")
        #expect(row.parts[2] == .init(part: "memory", tokens: 0, count: 0, estimate: true))
    }

    @Test func theEstimatedTotalDecodes() throws {
        let reply = try MagicContextReads.tokenBreakdown(MagicContextSamples.reply(
            "session_data.read/token-breakdown-estimate.json", method: .sessionDataRead))
        let row = try #require(reply.row)
        #expect(row.isManaged)
        #expect(row.total == .init(tokens: 0, source: "estimate"))
        #expect(SessionDiagnosticsPresentation.totalIsEstimate(row))
        #expect(row.unattributed == 0)
        #expect(row.parts.count == 9)
    }

    @Test func theUnmanagedSessionDecodes() throws {
        let reply = try MagicContextReads.tokenBreakdown(MagicContextSamples.reply(
            "session_data.read/token-breakdown-unmanaged.json", method: .sessionDataRead))
        let row = try #require(reply.row)
        #expect(!row.isManaged)
        #expect(row.total == nil)
        #expect(row.contextWindow == nil)
        #expect(row.parts.isEmpty)
        #expect(row.unattributed == nil)
        #expect(row.estimationSource == nil)
    }

    /// A mode-3 session's breakdown is refused with a code the page reads as
    /// unavailable, and the refusal reaches the caller as that code.
    @Test func theModeThreeRefusalReadsAsUnavailable() throws {
        let error = try MagicContextSamples.refusal(MagicContextSamples.breakdownUnavailable, method: .sessionDataRead)
        #expect(error.managementCode == "app_op_unavailable")
        #expect(SessionContextReads.isLasting(error))
    }

    @Test func viewDecisionsDecodeEveryField() throws {
        let reply = try MagicContextReads.cacheWhy(MagicContextV10Samples.reply(
            "cache-why-views.json", method: .contextCacheWhy))
        #expect(reply.state == "ready")
        #expect(reply.missing == [8])
        let decision = try #require(reply.decisions.first)
        #expect(reply.decisions.count == 7)
        #expect(decision.viewVersion == 1)
        #expect(decision.viewChecksum == "e615510e918d655c957a3c7f89dc77177d10aba205cfa7cec43e22555c1eb27e")
        #expect(decision.atMs == 1_699_999_580_000)
        #expect(decision.status == "applied")
        #expect(decision.cause == "over_limit")
        #expect(decision.changes == .init(model: .init(prev: nil, new: "provider/model"), systemPrompt: nil, toolSet: nil))
        #expect(decision.droppedCount == 0)
        #expect(decision.droppedTokens == 0)
        #expect(decision.emergency == false)
        #expect(decision.identityDelta == ["model"])
        #expect(decision.inputTokens == nil)
        #expect(decision.materialized == false)
    }

    @Test func missingViewsDecodeWithoutADecision() throws {
        let reply = try MagicContextReads.cacheWhy(MagicContextV10Samples.reply(
            "cache-why-views-missing.json", method: .contextCacheWhy))
        #expect(reply.state == "ready")
        #expect(reply.decisions.isEmpty)
        #expect(reply.missing == [47])
        #expect(reply.retention.days == 30)
        #expect(reply.retention.oldestAtMs == 1_699_999_580_000)
    }

    // MARK: Wording

    /// An unusual window source is said in plain words, the model's own
    /// window gets no note, unknown parts and sources keep their names,
    /// unknown view causes get neutral words, and an estimate is marked.
    @Test func openValuesAreShownGenerically() {
        #expect(SessionDiagnosticsPresentation.windowSource("usage") == nil)
        #expect(SessionDiagnosticsPresentation.windowSource("overflow")
                == "a smaller size learned from a refused request")
        #expect(SessionDiagnosticsPresentation.windowSource("provider_hint") == "reported as provider hint")
        #expect(SessionDiagnosticsPresentation.windowSource(nil) == nil)
        #expect(SessionDiagnosticsPresentation.modelLine(model: "claude-opus-5-5", provider: "anthropic")
                == "Claude Opus 5.5 · Anthropic")
        #expect(SessionDiagnosticsPresentation.modelLine(model: "gpt-6.1-sol", provider: nil) == "GPT-6.1 Sol")
        #expect(SessionDiagnosticsPresentation.partName("skills_index") == "Skills index")
        #expect(SessionDiagnosticsPresentation.viewReason("tag_identity_repair") == "Context and Memory Manager built the history for another reason")
        #expect(SessionDiagnosticsPresentation.tokens(18_200, estimate: true)
                == "≈" + SessionDiagnosticsPresentation.tokens(18_200))
        #expect(SessionDiagnosticsPresentation.tokens(18_200, estimate: false)
                == SessionDiagnosticsPresentation.tokens(18_200))
    }
}
