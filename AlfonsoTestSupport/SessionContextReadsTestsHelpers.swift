import Foundation
import SubcFed
import Testing
@testable import Alfonso

@MainActor
enum SessionContextReadsTestsHelpers {
    static func step(_ ref: String, at ms: Int64, verdict: String = "stable") -> CacheStepRow {
        CacheStepRow(harness: "opencode", session: "ses", stepRef: ref, occurredAtMs: ms,
                     prompt: 1_000, verdict: verdict, promptDropped: false)
    }

    static func breakdownReply(_ path: String = "session_data.read/token-breakdown-provider.json")
        throws -> MagicContextFakeClient.Answer {
        .reply(try MagicContextSamples.reply(path, method: .sessionDataRead))
    }

    static func changedStep(_ view: UInt64, verdict: String = "bust") -> CacheStepRow {
        CacheStepRow(cause: "view_changed", viewVersion: view,
                     harness: "opencode", session: "ses", stepRef: "view-\(view)", occurredAtMs: Int64(view),
                     prompt: 1_000, verdict: verdict, promptDropped: false)
    }
}
