import CryptoKit
import Foundation
import SignedKit
import SubcFed
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Chat Views' `phone-reader-catalog-withdrawn-v1`: what a chat receives while
/// the computer's list of AI models can't be trusted. A message that never ran
/// may be sent again. A reply that stopped between two steps already did some
/// work, so its message must not be.
struct CatalogWithdrawnSampleTests {
    private static let folder = TestFolders.fixtures
        .appendingPathComponent("phone-reader-catalog-withdrawn-v1")

    private static func data(_ name: String) throws -> Data {
        try Data(contentsOf: folder.appendingPathComponent(name))
    }

    private static func digest(_ name: String) throws -> String {
        SHA256.hash(data: try data(name)).map { String(format: "%02x", $0) }.joined()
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

    @Test(arguments: [("01-send-refused-withdrawn", true), ("02-send-refused-unreadable", false), ("03-send-refused-refresh-failed", false)])
    @MainActor func aRefusedMessageSaysWhatIsWrongWithTheModelList(_ name: String, withdrawn: Bool) async throws {
        let rig = SendingRig()
        rig.driver.hands.around = { _ in .init(languages: ["en"], computers: ["studio": "Studio"]) }
        rig.studio.answers("session.enqueue_user_message", try RecordedSendAnswer.decode(Self.data("\(name).json")))
        rig.studio.comes()
        let letter = SendingRig.letter("Summarize the report.")
        try #require(await rig.driver.send(letter, from: .init()) == .done(id: letter.id))
        try await rig.showsWaits(after: "session.enqueue_user_message")
        try #require(await rig.eventually {
            if case .waiting(what: .refusal, _, _)? = rig.driver.message(letter.id)?.state { true } else { false }
        })
        let waiting = try #require(rig.driver.message(letter.id)?.trouble())
        #expect(waiting.line.lowercased().contains("model list") || waiting.line.lowercased().contains("list of ai models"))
        #expect(waiting.text.lowercased().contains("trust") == withdrawn)
        if !withdrawn { #expect(waiting.text.contains("Studio")) }

        rig.clock.turn(by: 600_001)
        rig.driver.tell(.tick)
        try #require(await rig.eventually { rig.driver.message(letter.id)?.hasStopped == true })
        let stopped = try #require(rig.driver.message(letter.id)?.trouble())
        #expect(stopped.text.lowercased().contains("trust") == withdrawn)
        if !withdrawn { #expect(stopped.text.contains("Studio")) }
    }

    /// Only a missing cause means that the list was withdrawn. A cause this
    /// phone doesn't know, or the one of a list that has only changed, says
    /// nothing about trust.
    @Test(arguments: [#""a_future_cause""#, #""model_list_replaced""#, "7"])
    @MainActor func anUnknownCauseNeverSaysTheListIsNoLongerTrusted(_ cause: String) async throws {
        let rig = SendingRig()
        rig.driver.hands.around = { _ in .init(languages: ["en"]) }
        let detail = #"{"class":"transient","runnerCode":"catalog_withdrawn","cause":\#(cause)}"#
        rig.studio.answers("session.enqueue_user_message", .refused("runner_refused", detail: detail))
        rig.studio.comes()
        let letter = SendingRig.letter("Summarize the report.")
        try #require(await rig.driver.send(letter, from: .init()) == .done(id: letter.id))
        try await rig.showsWaits(after: "session.enqueue_user_message")
        try #require(await rig.eventually {
            if case .waiting(what: .refusal, _, _)? = rig.driver.message(letter.id)?.state { true } else { false }
        })
        let waiting = try #require(rig.driver.message(letter.id)?.trouble())
        #expect(!waiting.line.lowercased().contains("trust"))
        rig.clock.turn(by: 600_001)
        rig.driver.tell(.tick)
        try #require(await rig.eventually { rig.driver.message(letter.id)?.hasStopped == true })
        let stopped = try #require(rig.driver.message(letter.id)?.trouble())
        #expect(!stopped.line.lowercased().contains("trust"))
    }

    @Test(arguments: ["04-page-unsent-withdrawn", "05-page-unsent-refresh-failed"])
    @MainActor func aListedCatalogRefusalSaysWhy(_ name: String) async throws {
        let entries = try ChatTranscriptFixture.waitingSamples(from: Self.page(name), text: "Summarize the report.")
        let rows = try await ChatScreenSupport.drawnRows(entries, sent: [], outbox: .scratch(), until: { chat in
            chat.drawnRows.contains { if case .heldSend = $0 { true } else { false } }
        })
        let shown = try #require(rows.compactMap { row -> HeldSendPresentation? in
            guard case .heldSend(let message, let presentation) = row, message.id == name else { return nil }
            return presentation
        }.first)
        #expect(shown.isStopped)
        #expect(shown.text.lowercased().contains("trust") == (name == "04-page-unsent-withdrawn"))
    }

    @Test(arguments: [
        ("06-page-run-stopped-withdrawn", "The reply stopped: CortexKit no longer trusts its list of AI models."),
        ("07-page-run-stopped-replaced", "The reply stopped because the list of AI models changed. Send a message to continue."),
        ("08-page-run-stopped-unreadable", "The reply stopped: Studio couldn't check the list of AI models."),
    ])
    @MainActor func aStoppedReplyNeverOffersItsMessageAgain(_ name: String, _ sentence: String) throws {
        let page = try Self.page(name)
        #expect(page["queuedSends"] == nil || (page["queuedSends"] as? [[String: Any]])?.isEmpty == true)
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
