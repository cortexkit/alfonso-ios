import Foundation
import SubcFed
import Testing
@testable import Alfonso

struct RequestContextReplyTests {
    @Test func openCodeKeepsTheOldPlanUntilThePendingGenerationApplies() async throws {
        let original = try await plan("01-opencode2-in-force")
        #expect(original.generation == 0)
        #expect(original.asPlanned)
        #expect(original.system.text == "Frozen OpenCode 2 system")
        #expect(original.system.items == nil)
        #expect(original.newestStep?.atMs == 1_794_460_090_630)
        #expect(original.newestStep?.replyMessageId == nil)
        #expect(original.pending == nil)
        #expect(original.appliedAtMs == nil)

        let read = try #require(original.tools.first { $0.name == "read" })
        #expect(read.provider == "aft")
        #expect(read.description == "read from aft")
        #expect(read.tokens == .init(count: 71, exact: false))
        let schema = try JSONDecoder().decode(FedJSONValue.self, from: Data(
            #"{"properties":{"alpha_param":{"type":"integer"},"zeta_param":{"type":"string"}},"type":"object"}"#.utf8))
        #expect(read.inputSchema == schema)

        let pending = try await plan("02-opencode2-pending")
        #expect(pending.generation == 0)
        #expect(pending.system == original.system)
        #expect(pending.tools == original.tools)
        #expect(pending.pending == .init(generation: 1, notes: [
            "From now on you review changes; you no longer build them.",
            "Tool \"bash\" is no longer available. Do not call it.",
        ]))

        let applied = try await plan("03-opencode2-applied")
        #expect(applied.generation == 1)
        #expect(applied.system.text == "Changed OpenCode 2 system")
        #expect(applied.tools.map(\.name) == original.tools.map(\.name).filter { $0 != "bash" })
        #expect(applied.pending == nil)
    }

    @Test func claudeCodeAndPiKeepToolOrderAndDoNotInventStepFacts() async throws {
        let claude = try await plan("04-claude-code-in-force")
        #expect(claude.generation == 0)
        #expect(claude.system.text == "Frozen Claude Code system")
        #expect(claude.tools.map(\.name) == ["echo", "knowhow", "schema_probe"])
        #expect(claude.tools.map(\.provider) == ["prefrontal-core", "prefrontal-core", "sample-tools"])
        #expect(claude.newestStep?.atMs == 1_794_460_089_171)

        let pi = try await plan("11-pi-in-force")
        #expect(pi.generation == 0)
        #expect(pi.system.text == "Frozen Pi system")
        #expect(pi.tools.map(\.name) == [
            "read", "bash", "edit", "ask", "browser_use", "computer_use", "knowhow", "sidekick",
        ])
        #expect(pi.newestStep == nil)
    }

    @Test func brocaKeepsSystemByteRangesAndPendingGenerationWithoutNotes() async throws {
        let applied = try await plan("08-broca-applied")
        #expect(applied.generation == 1)
        #expect(applied.system.text == "You are a synthetic agent (second).\n\nUse bash from aft for shell commands.")
        #expect(applied.system.items == [
            .init(provider: "prefrontal-core", preset: "head", start: 0, end: 35),
            .init(provider: "aft", preset: "worker", start: 37, end: 74),
        ])
        #expect(applied.tools.map(\.name) == ["bash", "read", "board"])
        #expect(applied.appliedAtMs == 1_790_000_000_200)
        #expect(applied.newestStep == .init(atMs: 1_790_000_000_210, replyMessageId: "g27fbb229a420b28b.20"))
        #expect(applied.pending == nil)

        let pending = try await plan("09-broca-pending")
        #expect(pending.generation == 1)
        #expect(pending.pending == .init(generation: 2, notes: nil))
        #expect(pending.system == applied.system)
        #expect(pending.tools == applied.tools)
    }

    @Test(arguments: [
        ("05-no-plan", RequestContextReply.noPlan),
        ("06-awaiting-plan-applied", .contextNotReady),
        ("07-pi-unsupported", .unsupported),
        ("10-broca-no-plan", .noPlan),
        ("12-too-large-runner", .tooLarge),
        ("13-too-large-reply", .tooLarge),
    ])
    func refusalsUseTheirCode(_ fixture: String, _ expected: RequestContextReply) async throws {
        #expect(try await reply(from: fixture) == expected)
    }

    @Test func anUnknownRefusalIsStillThrown() async {
        let body = Data(#"{"code":"provider_unavailable","message":"Runner unreachable"}"#.utf8)
        do {
            _ = try await RequestContextReply.read(using: WireReply(body: body), harness: "opencode2", session: "ses_head")
            Issue.record("Expected the unknown refusal to be thrown")
        } catch {
            #expect(error.managementCode == "provider_unavailable")
        }
    }

    private func plan(_ fixture: String) async throws -> RequestContextReply.Plan {
        let reply = try await reply(from: fixture)
        guard case .plan(let plan) = reply else {
            Issue.record("Expected a plan in \(fixture), got \(reply)")
            throw MissingPlan()
        }
        return plan
    }

    private struct MissingPlan: Error {}

    private func reply(from fixture: String) async throws -> RequestContextReply {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/phone-reader-request-context-v2/\(fixture).json")
        let client = WireReply(body: try Data(contentsOf: url))
        return try await RequestContextReply.read(using: client, harness: "opencode2", session: "ses_head")
    }

    private struct WireReply: ManagementClient {
        let body: Data

        func call(method: String, params: [String: any Sendable]) async throws -> Data {
            try FedManagementClient.decodeReply(body: body, method: method)
        }
    }
}
