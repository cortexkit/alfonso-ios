import Foundation
import SignedKit
@testable import Alfonso
@testable import AlfonsoBase

/// What a runner says about another model, in the form of `session.model_change_costs`, and the facts of a chat beside it.
@MainActor
enum ModelChangeSamples {
    static let opus = HeadModelPick(provider: "anthropic", model: "claude-opus-5-6", variant: "xhigh")
    static let gpt = HeadModelPick(provider: "openai", model: "gpt-5.6", variant: "high")
    static let running = ModelChoosing.Facts.Turn.running(runID: "run-1")
    /// Monday, 28 December 2026, 18:00 in Madrid.
    static let limited = ModelChoosing.Facts.Turn.waitingForLimit(runID: "run-1", resetsAtMs: 1_798_477_200_000)

    static func facts(_ turn: ModelChoosing.Facts.Turn, languages: [String] = ["en"]) -> ModelChoosing.Facts {
        .init(languages: languages, fonso: "Juniper", picked: .init(selection: gpt.selection, name: "GPT-5.6", full: "GPT-5.6 · high"),
              current: .init(selection: opus.selection, name: "Claude Opus 5.6", full: "Claude Opus 5.6 · xhigh"),
              pays: .plan(name: "ChatGPT"), turn: turn, computer: "Studio")
    }

    static func costs(ask: Bool = true, basis: String? = "basis-1", nextStep: [[String: any Sendable]]? = nil,
                      nextRun: [[String: any Sendable]]? = nil) throws -> Data {
        let both: [[String: any Sendable]] = [
            ["code": "reasoning_lost", "values": [String: Int]()], ["code": "cache_lost", "values": ["tokens_at_most": 653_210]],
            ["code": "attachments_unreadable", "values": ["pictures": 3, "documents": 0]],
        ]
        var reply: [String: any Sendable] = [
            "run_id": "run-1", "current": ["provider": opus.provider, "model": opus.model, "variant": "xhigh"],
            "model": ["provider": gpt.provider, "model": gpt.model, "variant": "high"], "ask": ask,
            "next_step": ask ? nextStep ?? both + [["code": "turn_reasoning_lost", "values": [String: Int]()]] : [],
            "next_run": ask ? nextRun ?? both : [],
        ]
        reply["basis"] = basis
        return try JSONSerialization.data(withJSONObject: reply)
    }

    static func change(from: String = "next_run", failed: [String: any Sendable]? = nil) -> [String: Any] {
        var change: [String: Any] = ["running": ["provider": opus.provider, "model": opus.model, "variant": "xhigh"], "from": from,
                                     "sinceMs": 1_798_420_000_000]
        change["failed"] = failed
        return change
    }
}
