import Foundation
import CryptoKit
import Testing
@testable import Alfonso

/// How a message's recorded time is decoded and rendered — including the values
/// that mean "not recorded" and must never render as a time.
@MainActor
struct TranscriptTimestampTests {
    /// A finished reply, as the chat list brings it.
    private func reply(at time: Int?) throws -> AgentTranscriptMessage {
        var sample = ChatListSample.passage("done", message: 42)
        sample.raw["atMs"] = time
        return try #require(ChatListSample.read([sample]).first).message
    }

    /// The time arrives through the decoder, which is the only path a real
    /// message takes. A test that set the property directly would keep passing
    /// if the decoder stopped reading the field.
    @Test func aMessageCarriesTheTimeTheHarnessRecorded() throws {
        #expect(try reply(at: 1_786_219_586_479).createdAtMs == 1_786_219_586_479)
    }

    /// A message with no recorded time keeps none, so the view can say nothing
    /// rather than invent a moment.
    @Test func anAbsentTimeStaysAbsent() throws {
        #expect(try reply(at: nil).createdAtMs == nil)
    }

    /// Zero is what an unset column serialises as, and it would render as 1970 —
    /// a precise, confident, wrong answer. It means "not recorded".
    @Test func aZeroTimeIsTreatedAsUnrecorded() throws {
        #expect(try reply(at: 0).createdAtMs == nil)
        #expect(TranscriptRowView.menuStamp(for: 0).isEmpty, "zero must not render as a time")
    }

    /// A message with no recorded time gets no header, rather than a guessed date.
    @Test func noTimeGivesNoStamp() {
        #expect(TranscriptRowView.menuStamp(for: nil).isEmpty)
        #expect(TranscriptRowView.menuStamp(for: -1).isEmpty)
    }

    /// A recorded time carries both the day and the clock time.
    ///
    /// The stamp is read on a press, which is where someone asks exactly when
    /// something happened — a bare clock time would leave the day unanswered.
    @Test func arecordedTimeCarriesDayAndClock() {
        let when = Date(timeIntervalSince1970: 1_786_000_000)
        let stamp = TranscriptRowView.menuStamp(
            for: Int64(when.timeIntervalSince1970 * 1000), now: when)

        #expect(!stamp.isEmpty)
        #expect(stamp.contains(":"), "a clock time is part of the stamp")
        #expect(stamp.rangeOfCharacter(from: .letters) != nil, "the month is named")
    }
}

/// Pinned producer bytes are read from source, not copied into the app's test bundle.
private enum OccipitalSamples {
    static let lastRun = "phone-reader-broca-lastrun-v1"
    static func folder(_ set: String) -> URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/\(set)")
    }
    static func data(_ set: String, _ file: String) throws -> Data {
        try Data(contentsOf: folder(set).appendingPathComponent(file))
    }
    static func body(_ set: String, _ file: String) throws -> Data {
        try FedManagementClient.decodeReply(body: data(set, file), method: "session.transcript_page")
    }
    static func object(_ set: String, _ file: String) throws -> [String: Any] {
        let raw = try JSONSerialization.jsonObject(with: body(set, file))
        return try #require(TranscriptJSONNormalizer.camelize(raw) as? [String: Any])
    }
    static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

/// How a run ended, in answers that the computer's transcript reader (the
/// Thalamus module) recorded. They're copied from its repository's tag
/// phone-reader-broca-lastrun-v1, commit 44f5eb900c19ddddec6bd9df61463968476136e5.
struct OccipitalReaderSampleTests {
    @Test func everyProducerFileMatchesThePinnedManifest() throws {
        let set = OccipitalSamples.lastRun
        let manifest = try OccipitalSamples.data(set, "SHA256SUMS")
        #expect(OccipitalSamples.digest(manifest) == "b1f6dbd7685083b3577de175c3bfc90d33561ba36fc7e31be0db8862362cbed8")
        #expect(OccipitalSamples.digest(try OccipitalSamples.data(set, "README.md"))
            == "1de79544208b87afa157e1e2da669cf1e4f60963fc7771fdafa31dc1d24763f6")
        let lines = String(decoding: manifest, as: UTF8.self).split(separator: "\n")
        #expect(lines.count == 6)
        for line in lines {
            let fields = line.split(separator: " ", omittingEmptySubsequences: true)
            try #require(fields.count == 2)
            #expect(OccipitalSamples.digest(try OccipitalSamples.data(set, String(fields[1]))) == String(fields[0]))
        }
        let files = try FileManager.default.contentsOfDirectory(atPath: OccipitalSamples.folder(set).path)
        #expect(Set(files) == Set(lines.map { String($0.split(separator: " ").last!) } + ["README.md", "SHA256SUMS"]))
    }

    @Test func lastRunSamplesDecodeRunIdAndCodeBasedPresentation() throws {
        func run(_ file: String) throws -> [String: Any] {
            try #require(OccipitalSamples.object(OccipitalSamples.lastRun, file)["lastRun"] as? [String: Any])
        }
        let stopped = try run("02-cancelled-newest-page.json")
        let cancelled = try #require(AgentTranscriptDecoder.lastRun(from: stopped))
        #expect(cancelled.runID?.isEmpty == false)
        #expect(cancelled.state == "cancelled")
        #expect(cancelled.reportingText == "The reply was stopped before it finished.")
        let completed = try #require(AgentTranscriptDecoder.lastRun(from: run("03-gap-newest-page.json")))
        #expect(completed.state == "completed")
        #expect(completed.reportingText == nil)
        let failed = try #require(AgentTranscriptDecoder.lastRun(from: stopped.merging([
            "state": "failed", "reason": "provider_failure",
            "error": ["class": "future_provider_code", "message": "Do not display provider text.",
                      "retryAfterSecs": 30, "resetsAtMs": 1000] as [String: Any],
        ]) { $1 }))
        #expect(failed.runID == cancelled.runID)
        #expect(failed.reportingText == "The reply stopped because of an error.")
        #expect(failed.error?.retryAfterSecs == 30)
        #expect(failed.error?.resetsAtMs == 1000)
        #expect(TranscriptLastRun(state: "future_state").reportingText == "The reply ended before it finished.")
        #expect(AgentTranscriptDecoder.lastRun(from: ["lastRunId": "core", "state": "completed"])?.runID == "core")
    }

    /// The computer takes the closing word out of a reply that already said
    /// everything ("Sent."). Nothing is left of such a passage, so it has no
    /// row; the word stays where it is part of the work.
    @Test func aPassageWithoutItsClosingWordHasNoRow() async throws {
        let raw = try OccipitalSamples.object("phone-reader-closing-word-v4", "01-page-with-word.json")
        let messages = try #require(raw["messages"] as? [[String: Any]]).compactMap { AgentTranscriptDecoder.message(from: $0) }
        #expect(messages.first { $0.messageID == "m4" }?.text == "")
        let passages = messages.enumerated().compactMap { index, message -> ChatListSample? in
            guard ["m4", "m6", "m7", "m11"].contains(message.messageID) else { return nil }
            return .passage(message.text, message: index + 1, final: false)
        }
        try #require(passages.count == 4)
        let words = await ChatListSample.drawing(passages).rows.compactMap { row -> String? in
            if case .turn(let turn) = row { turn.text } else { nil }
        }
        #expect(words == ["I sent it to the team.", "sent", "The notes are read."])
    }
}
