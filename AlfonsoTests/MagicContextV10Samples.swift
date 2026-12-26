import Foundation
import Testing
import UIKit
@testable import Alfonso

/// Magic Context's own recorded requests and replies for the reads the phone
/// makes, copied byte for byte from the magic-context repository's tag
/// `mc-app-read-samples-v42`, with every file checked against the pin in project.yml.
/// The older v1 set stays for standalone token breakdowns and refusal replies
/// that the newer collection doesn't record.
enum MagicContextV10Samples {
    static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/mc-app-read-samples-v42")

    static func data(_ path: String) throws -> Data {
        try Data(contentsOf: folder.appendingPathComponent(path))
    }

    static func sample(_ path: String) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: data(path)) as? [String: Any])
    }

    static func params(_ path: String) throws -> NSDictionary {
        let request = try #require(sample(path)["request"] as? [String: Any])
        return try #require(request["params"] as? NSDictionary)
    }

    /// The responses already contain the management result envelope. Replay
    /// those bytes through the transport before using a read's own decoder.
    static func reply(_ path: String, method: FedOperation) throws -> Data {
        let sample = try sample(path)
        let request = try #require(sample["request"] as? [String: Any])
        #expect(request["method"] as? String == method.rawValue)
        return try FedManagementClient.decodeReply(
            body: JSONSerialization.data(withJSONObject: #require(sample["response"])),
            method: method.rawValue)
    }
}

extension MagicContextReadVectorTests {
    @Test func v10FilesMatchThePublishedManifest() throws {
        let sums = try MagicContextV10Samples.data("SHA256SUMS")
        #expect(MagicContextSamples.sha256(sums) == "35a5df2feec7c97d6e58ee799833a633a29c1b6cd58aead91de6ad0b59b96e2e")
        var listed: Set<String> = []
        for line in String(decoding: sums, as: UTF8.self).split(separator: "\n") {
            let fields = line.split(whereSeparator: \.isWhitespace)
            try #require(fields.count == 2)
            let path = String(fields[1])
            listed.insert(path)
            #expect(try MagicContextSamples.sha256(MagicContextV10Samples.data(path)) == String(fields[0]))
        }
        #expect(listed.count == 211)
        #expect(listed.isSuperset(of: ["fed-phone-context-states.json", "fed-phone-context-states-unchanged.json"]))
        #expect(listed.isSuperset(of: ["token-breakdown.json", "token-breakdown-long.json", "cache-why-views.json",
                                       "search.json", "meta.json", "states.json", "compartment.json", "watch.json"]))
        let held = try FileManager.default.contentsOfDirectory(atPath: MagicContextV10Samples.folder.path)
        #expect(Set(held) == listed.union(["README.md", "SHA256SUMS"]))
    }

    @Test func v10RequestsEqualThePublishedJSONObjects() throws {
        let breakdown = MagicContextReads.tokenBreakdownParams(runner: "thalamus-harness", harness: "opencode2", session: "s")
        let cacheWhy = try MagicContextReads.cacheWhyParams(
            runner: "thalamus-harness", harness: "opencode2", session: "s",
            views: [7, 6, 5, 4, 3, 2, 1, 8])
        let search = MagicContextReads.searchParams(
            query: "needle", runner: "thalamus-harness", harness: "opencode2", session: "s", sources: ["message"])
        for (path, method, built) in [
            ("token-breakdown.json", FedOperation.sessionDataRead, breakdown),
            ("cache-why-views.json", FedOperation.contextCacheWhy, cacheWhy),
            ("search.json", FedOperation.contextSearch, search),
        ] {
            let sent = try FedManagementClient.wireParams(
                built, harness: "ck-app", sessionID: "ckios-x", callerDirectory: "/ambient",
                method: method.rawValue).jsonData()
            #expect(try JSONSerialization.jsonObject(with: sent) as? NSDictionary == MagicContextV10Samples.params(path),
                    "\(path): request params differ")
        }
    }

    @Test func v10BreakdownDecodesEveryPartAndOpaqueVersion() throws {
        let reply = try MagicContextReads.tokenBreakdown(MagicContextV10Samples.reply("token-breakdown.json", method: .sessionDataRead))
        #expect(reply.state == "ready")
        #expect(!reply.isUnchanged)
        #expect(reply.version == "mca1:540fd3eb62a8bd93a5b1e854cab23746b3d6b29ae1f7976c10239c1a3f1aefa2")
        let row = try #require(reply.row)
        #expect(row.isManaged)
        #expect(row.asOf == .init(stepRef: "m3", atMs: 30))
        #expect(row.total == .init(tokens: 80, source: "provider"))
        #expect(row.contextWindow == .init(tokens: 99_000, source: "usage"))
        #expect(row.unattributed == 0)
        #expect(row.estimationSource == "runner")
        #expect(!SessionDiagnosticsPresentation.totalIsEstimate(row))
        #expect(SessionDiagnosticsPresentation.window(row) == 99_000)
        #expect(row.parts == [
            .init(part: "system_prompt", tokens: 120, count: nil, estimate: false),
            .init(part: "tool_definitions", tokens: nil, count: nil, estimate: true),
            .init(part: "memory", tokens: 0, count: 0, estimate: false),
            .init(part: "project_docs", tokens: 12, count: nil, estimate: false),
            .init(part: "user_profile", tokens: 0, count: nil, estimate: false),
            .init(part: "history_summaries", tokens: 44, count: nil, estimate: false),
            .init(part: "history_raw", tokens: 3, count: nil, estimate: false),
            .init(part: "tool_calls_results", tokens: 712, count: nil, estimate: false),
            .init(part: "reasoning", tokens: 1_001, count: nil, estimate: false),
            .init(part: "last_user_message", tokens: 0, count: nil, estimate: false),
            .init(part: "user_messages", tokens: 3, count: nil, estimate: false),
            .init(part: "notices", tokens: 9, count: nil, estimate: false),
            .init(part: "notes", tokens: 11, count: nil, estimate: false),
        ])
    }

    @MainActor
    @Test func v10ReasoningAndLastUserMessageArePresentedByName() throws {
        let reply = try MagicContextReads.tokenBreakdown(MagicContextV10Samples.reply("token-breakdown.json", method: .sessionDataRead))
        let row = try #require(reply.row)
        let reasoning = try #require(row.parts.first { $0.part == "reasoning" })
        #expect(reasoning.tokens == 1_001)
        #expect(!reasoning.estimate)
        #expect(SessionDiagnosticsPresentation.partName(reasoning.part) == "Reasoning")
        #expect(SessionContextCard.name(reasoning) == "Reasoning")
        for style in [UIUserInterfaceStyle.light, .dark] {
            let traits = UITraitCollection(userInterfaceStyle: style)
            func color(_ part: String) -> CGColor { SessionContextCard.color(for: part).resolvedColor(with: traits).cgColor }
            let moss = AgentPagePalette.UIColors.moss.resolvedColor(with: traits).withAlphaComponent(0.78)
            #expect(color(reasoning.part) == moss.cgColor)
            for part in ["unknown_part", "history_summaries", "history_raw"] { #expect(color(reasoning.part) != color(part)) }
        }

        #expect(row.parts.firstIndex { $0.part == "last_user_message" } == 9)
        let lastUser = try #require(row.parts.first { $0.part == "last_user_message" })
        #expect(lastUser.tokens == 0)
        #expect(SessionContextCard.name(lastUser) == "Your last message")
        for style in [UIUserInterfaceStyle.light, .dark] {
            let traits = UITraitCollection(userInterfaceStyle: style)
            let brick = AgentPagePalette.UIColors.brick.resolvedColor(with: traits).withAlphaComponent(0.42)
            #expect(SessionContextCard.color(for: lastUser.part).resolvedColor(with: traits).cgColor == brick.cgColor)
        }
        #expect(row.parts.first { $0.part == "history_raw" }?.tokens == 3)
    }

    @MainActor
    @Test func v10RunnerNotesArePresentedByNameWithADistinctTone() throws {
        let reply = try MagicContextReads.tokenBreakdown(MagicContextV10Samples.reply("token-breakdown.json", method: .sessionDataRead))
        let row = try #require(reply.row)
        let notes = try #require(row.parts.first { $0.part == "notes" })
        #expect(notes.tokens == 11)
        #expect(!notes.estimate)
        #expect(SessionDiagnosticsPresentation.partName(notes.part) == "Runner notes")
        #expect(SessionContextCard.name(notes) == "Runner notes")
        for style in [UIUserInterfaceStyle.light, .dark] {
            let traits = UITraitCollection(userInterfaceStyle: style)
            let ink = AgentPagePalette.UIColors.ink.resolvedColor(with: traits).withAlphaComponent(0.62)
            #expect(SessionContextCard.color(for: notes.part).resolvedColor(with: traits).cgColor == ink.cgColor)
        }
        let notices = try #require(row.parts.first { $0.part == "notices" })
        #expect(SessionDiagnosticsPresentation.partName(notices.part) == "Notices")
        #expect(SessionContextCard.name(notices) == "Notices")
        let yours = try #require(row.parts.first { $0.part == "user_messages" })
        #expect(SessionContextCard.name(yours) == "Your messages")
        // Every part v10 serves has its own colour, none of them the grey
        // kept for parts this build doesn't know.
        for style in [UIUserInterfaceStyle.light, .dark] {
            let traits = UITraitCollection(userInterfaceStyle: style)
            func color(_ part: String) -> CGColor { SessionContextCard.color(for: part).resolvedColor(with: traits).cgColor }
            let unknown = color("unknown_part")
            for (index, part) in row.parts.enumerated() {
                #expect(color(part.part) != unknown, "\(part.part) is drawn as an unknown part")
                for other in row.parts.dropFirst(index + 1) {
                    #expect(color(part.part) != color(other.part), "\(part.part) and \(other.part) share a colour")
                }
            }
        }
    }

    @Test func v18ViewsJoinRunnerDecisionsAndReportRetention() throws {
        let reply = try MagicContextReads.cacheWhy(MagicContextV10Samples.reply("cache-why-views.json", method: .contextCacheWhy))
        #expect(reply.state == "ready")
        #expect(reply.decisions.map(\.viewVersion) == [1, 2, 3, 4, 5, 6, 7])
        #expect(reply.missing == [8])
        #expect(reply.retention.days == 30)
        #expect(reply.retention.oldestAtMs == 1_699_999_580_000)
    }

    @Test func v10SearchDecodesEverySessionQualifiedUTF8HitAndCursor() throws {
        let reply = try MagicContextReads.search(MagicContextV10Samples.reply("search.json", method: .contextSearch))
        #expect(reply.hits.count == 50)
        #expect(reply.nextCursor == "mca2:a46037918e4c9799806368b4c314d1bb00881a020bbe2f5032f4c842e03c2c76:beb0c6f7a0b5ed8d,50,50,50")
        for (index, hit) in reply.hits.enumerated() {
            #expect(hit.session == .init(runner: "thalamus-harness", harness: "opencode2", session: "s"))
            #expect(hit.messageID == "m\(index + 1)")
            #expect(hit.atMs == Int64((index + 1) * 10))
            #expect(hit.role == "assistant")
            #expect(hit.source == "message")
            #expect(hit.snippet == "été 🦀 needle \(index + 1)")
            #expect(hit.matchRanges == [[11, 17]])
            #expect(hit.highlightRanges.map { String(hit.snippet[$0]) } == ["needle"])
        }
    }
}

extension MagicContextReadVectorTests {
    @Test func phoneContextStatesTransportSendsOnlyRecordedParams() throws {
        let method = FedOperation.contextStates
        #expect(FedManagementClient.moduleOverrides[method.rawValue] == "magic-context")
        let ready = try MagicContextReads.contextStates(MagicContextV10Samples.reply(
            "fed-phone-context-states.json", method: method))
        for (path, version) in [("fed-phone-context-states.json", nil),
                                ("fed-phone-context-states-unchanged.json", try #require(ready.version))] {
            let recorded = MagicContextReads.contextStatesParams(
                runner: "thalamus-harness", harness: "opencode2", session: "s-tools", messageIDs: ["m1"], ifVersion: version)
            let sent = try FedManagementClient.wireParams(
                recorded, harness: "ck-app", sessionID: "ckios-x", callerDirectory: "/ambient",
                method: method.rawValue).jsonData()
            #expect(try JSONSerialization.jsonObject(with: sent) as? NSDictionary == MagicContextV10Samples.params(path))
        }
    }
}
