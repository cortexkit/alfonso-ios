import CryptoKit
import Foundation
import SubcFed
import Testing
import UIKit
@testable import Alfonso

/// Chat Views' `phone-reader-catalog-withdrawn-v1`: what a chat receives while
/// the computer's list of AI models can't be trusted. A message that never ran
/// may be sent again. A reply that stopped between two steps already did some
/// work, so its message must not be.
struct CatalogWithdrawnSampleTests {
    private static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/phone-reader-catalog-withdrawn-v1")

    private static func data(_ name: String) throws -> Data {
        try Data(contentsOf: folder.appendingPathComponent(name))
    }

    private static func digest(_ name: String) throws -> String {
        SHA256.hash(data: try data(name)).map { String(format: "%02x", $0) }.joined()
    }

    private static func refusal(_ name: String) throws -> FedFailure {
        struct Refusal: Decodable {
            let code: String
            let message: String
            let detail: FedJSONValue?
        }
        let refusal = try JSONDecoder().decode(Refusal.self, from: data("\(name).json"))
        return .moduleError(code: refusal.code, message: refusal.message, detail: refusal.detail)
    }

    /// What the computer said of the chat.
    private static func page(_ name: String) throws -> [String: Any] {
        let body = try FedManagementClient.decodeReply(body: data("\(name).json"),
                                                       method: FedOperation.sessionTranscriptPage.rawValue)
        return try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
    }

    @Test func theSamplesAreTheTaggedOnes() throws {
        #expect(try Self.digest("SHA256SUMS") == "cd8dcb140a012f7a2a7d3afe509752d37f174a0d416942445b115ca4e8ad7e34")
        #expect(try Self.digest("README.md") == "e4f61159e0a43c7ea6f7ce4d52eebf62124bdc29c71bb0590cbf578697b9c2cb")
        let sums = try String(contentsOf: Self.folder.appendingPathComponent("SHA256SUMS"), encoding: .utf8)
        let lines = sums.split(separator: "\n").map { $0.split(separator: " ", omittingEmptySubsequences: true) }
        #expect(lines.count == 16)
        for line in lines {
            try #require(line.count == 2)
            #expect(try Self.digest(String(line[1])) == String(line[0]), "\(line[1])")
        }
    }

    @Test(arguments: ["01-send-refused-withdrawn", "02-send-refused-unreadable", "03-send-refused-refresh-failed"])
    func aRefusedMessageStaysOnThePhoneAndIsSentAgain(_ name: String) throws {
        let refusal = try Self.refusal(name)
        #expect(refusal.transientRunnerRefusal(on: .occipital)?.retryDelay == .seconds(30))
        #expect(SendProblem.forError(refusal, phoneIsOnline: true, at: Date(), route: .occipital).kind == .waiting)
    }

    @Test(arguments: [("01-send-refused-withdrawn", true), ("02-send-refused-unreadable", false), ("03-send-refused-refresh-failed", false)])
    func aRefusedMessageSaysWhatIsWrongWithTheModelList(_ name: String, withdrawn: Bool) throws {
        let now = try #require(Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: Date()))
        let format = DateFormatter()
        format.timeStyle = .short
        let until = format.string(from: now.addingTimeInterval(600))
        let error = try Self.refusal(name)
        let refusal = try #require(error.transientRunnerRefusal(on: .occipital))
        let wait = RunnerRefusalWait(refusal, at: now)
        for (computer, shown) in [("Studio", "Studio"), (nil, "The computer")] as [(String?, String)] {
            let waiting = SendProblem.forError(error, phoneIsOnline: true, at: now, computerName: computer, triesEnd: wait.end)
            #expect(waiting.kind == .waiting)
            #expect(waiting.title == "Waiting for the AI model list")
            #expect(waiting.explanation == (withdrawn ? "CortexKit no longer trusts its list of AI models."
                : "\(shown) can't check the list of AI models right now.")
                + " The app keeps trying to send this message until \(until).")
            #expect(waiting.waitsForNamedTime != true)

            let ended = SendProblem.triesEnded(wait, since: now, computerName: computer).namingAgent("Cedar")
            #expect(ended.title == "Didn't reach Cedar")
            #expect(ended.explanation == (withdrawn ? "CortexKit no longer trusts its list of AI models."
                : "\(shown) couldn't check the list of AI models."))
        }
    }

    /// Only a missing cause means that the list was withdrawn. A cause this
    /// phone doesn't know, or the one of a list that has only changed, says
    /// nothing about trust.
    @Test(arguments: [FedJSONValue.string("a_future_cause"), .string("model_list_replaced"), .integer(7)])
    func anUnknownCauseNeverSaysTheListIsNoLongerTrusted(_ cause: FedJSONValue) throws {
        let error = FedFailure.moduleError(code: "runner_refused", message: "The model list was withdrawn.", detail: .object([
            "class": .string("transient"), "runnerCode": .string("catalog_withdrawn"), "cause": cause,
        ]))
        let now = Date()
        let refusal = try #require(error.transientRunnerRefusal(on: .occipital))
        let wait = RunnerRefusalWait(refusal, at: now)
        let waiting = SendProblem.forError(error, phoneIsOnline: true, at: now, computerName: "Studio", triesEnd: wait.end)
        #expect(waiting.title == "Studio isn't ready")
        #expect(waiting.explanation.hasPrefix("A service on Studio is starting or busy. The app keeps trying to send this message until "))
        #expect(SendProblem.triesEnded(wait, since: now, computerName: "Studio").explanation
                == (cause == .string("model_list_replaced") ? "The list of AI models changed before this message was sent."
                    : "A service on Studio was starting or busy."))
    }

    @Test(arguments: [("04-page-unsent-withdrawn", nil, "CortexKit no longer trusts its list of AI models."),
                      ("05-page-unsent-refresh-failed", "model_list_refresh_failed",
                       "Studio couldn't check the list of AI models.")] as [(String, String?, String)])
    func aWaitingMessageThatNeverRanCanBeSentAgain(_ name: String, _ cause: String?, _ reason: String) throws {
        let raw = try #require(Self.page(name)["queuedSends"] as? [[String: Any]])
        try #require(raw.count == 1)
        // The chat list says of the message what the page said.
        let listed = ChatListSample.waiting("Summarize the report.", id: name, state: "refused", raw[0])
        let entry = try #require(ChatListSample.read([listed]).first?.queued)
        #expect([entry] == TranscriptQueuedSends.decode(["queuedSends": raw]).entries)
        let sends = TranscriptQueuedSends(entries: [entry])
        #expect(entry.clientMessageId == name)
        #expect(entry.cause == cause)
        let shown = try #require(sends.presentation(for: name, agentName: "Cedar", computerName: "Studio",
                                                                 storedIDs: [], retried: []))
        #expect(shown.isUnsent && shown.canSendAgain && !shown.stillGoes)
        #expect(shown.text == "Didn't reach Cedar\n" + reason)

        var unknown = entry
        unknown.cause = "a_future_cause"
        #expect(TranscriptQueuedSends(entries: [unknown])
            .presentation(for: name, agentName: "Cedar", storedIDs: [], retried: [])?.text == "Didn't reach Cedar")
        unknown.cause = "model_list_replaced"
        #expect(TranscriptQueuedSends(entries: [unknown])
            .presentation(for: name, agentName: "Cedar", storedIDs: [], retried: [])?.text
            == "Didn't reach Cedar\nThe list of AI models changed before this message was sent.")
        if cause != nil {
            #expect(sends.presentation(for: name, agentName: "Cedar", storedIDs: [], retried: [])?.text
                    == "Didn't reach Cedar\nThe computer couldn't check the list of AI models.")
        }
    }

    @Test(arguments: [
        ("06-page-run-stopped-withdrawn", "The reply stopped: CortexKit no longer trusts its list of AI models."),
        ("07-page-run-stopped-replaced", "The reply stopped because the list of AI models changed. Send a message to continue."),
        ("08-page-run-stopped-unreadable", "The reply stopped: Studio couldn't check the list of AI models."),
    ])
    @MainActor func aStoppedReplyNeverOffersItsMessageAgain(_ name: String, _ sentence: String) throws {
        let page = try Self.page(name)
        #expect(TranscriptQueuedSends.decode(page).entries.isEmpty)
        let run = try #require(AgentTranscriptDecoder.lastRun(from: page["lastRun"]))
        #expect(run.state == "error")
        #expect(run.error?.providerCode == "catalog_withdrawn")
        #expect(run.reportingText(computerName: "Studio") == sentence)
        // The chat's rows get the name through the scope they are drawn with.
        let scope = ChatLinkScope(client: SilentClient())
        scope.computerName = "Studio"
        #expect(TranscriptRunOutcomeView(outcome: run, context: scope.runOutcomeContext).accessibilityLabel == sentence)
        #expect(run.reportingText == sentence.replacingOccurrences(of: "Studio", with: "the computer"))
    }

    @Test func aStoppedReplyWithAnUnknownCauseGetsTheGeneralSentence() throws {
        for cause in ["a_future_cause", 7] as [Any] {
            let run = try #require(AgentTranscriptDecoder.lastRun(from: [
                "state": "error", "error": ["class": "transient", "providerCode": "catalog_withdrawn", "cause": cause] as [String: Any],
            ] as [String: Any]))
            #expect(run.reportingText(computerName: "Studio") == "A temporary error stopped the reply.")
        }
    }
}

private struct SilentClient: ManagementClient {
    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        throw ManagementCallError(message: "Nothing is read here")
    }
}
