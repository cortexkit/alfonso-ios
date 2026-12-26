import Foundation

extension MagicContextReads {
    struct SessionReference: Decodable, Equatable, Sendable {
        let runner: String
        let harness: String
        let session: String

        var params: [String: any Sendable] {
            MagicContextReads.sessionParams(runner: runner, harness: harness, session: session)
        }
    }

    static func summarizer(_ data: Data) throws -> SummarizerState? {
        try JSONDecoder().decode(SummarizerReply.self, from: data).row?.summarizer
    }

    static func summarizerChanges(_ data: Data) throws -> [SessionReference] {
        try JSONDecoder().decode(SummarizerNotice.self, from: data).sessions
    }

    private struct SummarizerReply: Decodable {
        struct Row: Decodable { let summarizer: SummarizerState? }
        let row: Row?
    }

    private struct SummarizerNotice: Decodable {
        let sessions: [SessionReference]
    }
}

extension ManagementClient {
    func magicContextSummarizer(_ session: MagicContextReads.SessionReference) async throws -> SummarizerState? {
        let data = try await call(method: FedOperation.sessionDataRead.rawValue,
                                  params: ["section": "summarizer", "session": session.params])
        return try MagicContextReads.summarizer(data)
    }
}

struct SummarizerState: Decodable, Equatable, Sendable {
    struct Wrapup: Decodable, Equatable, Sendable {
        let startedMS: Int64?
        let totalMessages: Int?
        let doneMessages: Int?
        let runsDone: Int?
        let ended: String?
        let endedMS: Int64?
        let reason: String?

        enum CodingKeys: String, CodingKey {
            case startedMS = "started_ms", totalMessages = "total_messages", doneMessages = "done_messages"
            case runsDone = "runs_done", ended, endedMS = "ended_ms", reason
        }
    }

    let state: String
    let on: String?
    let untilMS: Int64?
    let unsummarizedMessages: Int?
    let unsummarizedTokens: Int?
    let wrapup: Wrapup?

    enum CodingKeys: String, CodingKey {
        case state, on, untilMS = "until_ms", unsummarizedMessages = "unsummarized_messages"
        case unsummarizedTokens = "unsummarized_tokens", wrapup
    }
}
