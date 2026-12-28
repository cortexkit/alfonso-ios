import Foundation
import Testing
@testable import Alfonso

actor SummarizerHost: ManagementClient {
    nonisolated let summarizerWatch = ScriptedWatch()
    private let refuseWatch: Bool
    private var reply: Data
    private var hold = false
    private let other: [String: Data]
    private var preview: Data?
    private let scheduledPreview: Data?
    private(set) var readCount = 0
    private(set) var watchCount = 0
    private(set) var requestsMatchReference = true

    init(reply: Data, refuseWatch: Bool = false, other: [String: Data] = [:],
         preview: Data? = nil, scheduledPreview: Data? = nil) {
        self.reply = reply
        self.refuseWatch = refuseWatch
        self.other = other
        self.preview = preview
        self.scheduledPreview = scheduledPreview
    }

    func answerSummarizer(_ data: Data) { reply = data }
    func answerPreview(_ data: Data) { preview = data }
    func holdSummarizerReplies(_ hold: Bool) { self.hold = hold }

    func isOperationAvailable(_ method: String) async -> Bool {
        method != FedOperation.usageStepsContext.rawValue
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        if method == FedOperation.sessionDataRead.rawValue, params["section"] as? String == "summarizer" {
            let request = params["session"] as? [String: String]
            requestsMatchReference = requestsMatchReference && params.count == 2 && request == expectedReference
            readCount += 1
            while hold { try await Task.sleep(for: .milliseconds(5)) }
            return reply
        }
        if method == FedOperation.commandsPreview.rawValue, let preview { return preview }
        if method == FedOperation.commandsRun.rawValue, let scheduledPreview { preview = scheduledPreview }
        if let data = other[method] { return data }
        throw ManagementCallError(message: "Unexpected read \(method)")
    }

    func watch(method: String, params: [String: any Sendable]) async throws -> any ManagementWatch {
        guard method == FedOperation.contextWatch.rawValue else {
            throw ManagementWatchEnd(reason: ManagementWatchEnd.notExposed)
        }
        watchCount += 1
        let sessions = params["sessions"] as? [[String: String]]
        requestsMatchReference = requestsMatchReference && params.count == 1 && sessions == [expectedReference]
        if refuseWatch { throw ManagementWatchEnd(reason: ManagementWatchEnd.notExposed) }
        return summarizerWatch
    }

    private var expectedReference: [String: String] {
        ["runner": "thalamus-harness", "harness": "opencode2", "session": "s"]
    }
}
