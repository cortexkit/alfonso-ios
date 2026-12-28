import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Voice messages that a computer of the person turns into text: the Fonso's own computer first, then the other connected ones,
/// and once more another engine when one fails.
@MainActor
struct VoiceOtherComputerTests {
    // MARK: Which computer

    /// The Fonso's computer has no speech model, so its routing takes the phone's recognizer. Another computer has one.
    @Test func anotherComputersSpeechModelComesBeforeThePhone() async throws {
        let own = try computer(choosing: phone)
        let other = try computer(choosing: engine("qwen3-asr", local: true))
        let recognizer = FakePhoneRecognizer()
        let subject = transcriber(own, others: [other], phone: recognizer)
        #expect(try await subject.transcribe(job()) == "Please open the example project.")
        #expect(subject.lastEngine == .remote(model: "qwen3-asr"))
        #expect(recognizer.heard.isEmpty)
        #expect(!own.methods().contains(VoiceWire.Method.submit))
        let submit = try #require(other.params(of: VoiceWire.Method.submit).first)
        #expect(submit["decision_id"] as? String == "decision-qwen3-asr", "a decision counts only on the computer that made it")
        let asked = try #require(other.params(of: VoiceWire.Method.select).first)
        #expect(asked["caller_local"] == nil, "the phone's recognizer isn't offered to another computer")
        #expect(own.params(of: VoiceWire.Method.select).first?["caller_local"] != nil)
    }

    /// The setting keeps the recording off online engines. A computer of the person isn't one.
    @Test func aRecordingThatStaysOnThePersonsDevicesMayGoToTheirOtherComputer() async throws {
        let own = try computer(choosing: phone)
        let other = try computer(choosing: engine("qwen3-asr", local: true))
        let subject = transcriber(own, others: [other])
        #expect(try await subject.transcribe(job(privacy: .localOnly)) == "Please open the example project.")
        #expect(!own.methods().contains(VoiceWire.Method.uploadBegin))
        #expect(other.params(of: VoiceWire.Method.select).first?["privacy"] as? String == "local_only")
    }

    @Test func aSpeechModelOnTheFonsosComputerIsTakenWithoutAskingOthers() async throws {
        let own = try computer(choosing: engine("parakeet-tdt-0.6b-v3", local: true))
        let other = try computer(choosing: engine("qwen3-asr", local: true))
        let subject = transcriber(own, others: [other])
        #expect(try await subject.transcribe(job(privacy: .localOnly)) == "Please open the example project.")
        #expect(subject.lastEngine == .remote(model: "parakeet-tdt-0.6b-v3"))
        #expect(other.calls.isEmpty)
    }

    /// "Online first", or a computer that doesn't say yet: nothing changes for the person.
    @Test(arguments: [VoiceMessageOrder.onlineFirst, nil])
    func otherComputersAreLeftAloneUnlessComputersComeFirst(_ order: VoiceMessageOrder?) async throws {
        let own = try computer(choosing: phone)
        let other = try computer(choosing: engine("qwen3-asr", local: true))
        let subject = transcriber(own, others: [other])
        #expect(try await subject.transcribe(job(order: order)) == "Spoken on the phone.")
        #expect(other.calls.isEmpty)
    }

    /// Whose money an online engine costs is for the Fonso's computer to say.
    @Test func anOnlineEngineOfAnotherComputerDoesNotCount() async throws {
        let own = try computer(choosing: phone)
        let other = try computer(choosing: engine("vendor-transcribe", local: false))
        #expect(try await transcriber(own, others: [other]).transcribe(job()) == "Spoken on the phone.")
        #expect(other.methods() == [VoiceWire.Method.select])
    }

    @Test func aComputerThatDoesNotAnswerInTimeIsNotWaitedFor() async throws {
        let own = try computer(choosing: phone)
        let other = try computer(choosing: engine("qwen3-asr", local: true))
        let answer = SecretTestGate()
        other.beforeTracked = { _ in await answer.wait() }
        #expect(try await transcriber(own, others: [other]).transcribe(job()) == "Spoken on the phone.")
        await answer.release()
    }

    @Test func aFonsosComputerWithoutAnyEngineLeavesItToAnother() async throws {
        let own = try computer(choosing: phone)
        own.choices = [.failure(VoiceRefusal(code: "no_route", reason: "no_available_model"))]
        let other = try computer(choosing: engine("qwen3-asr", local: true))
        #expect(try await transcriber(own, others: [other]).transcribe(job()) == "Please open the example project.")

        let alone = try computer(choosing: phone)
        alone.choices = own.choices
        await #expect(throws: VoiceTranscriptionFailure(code: "no_route", reason: "no_available_model")) {
            try await transcriber(alone, others: []).transcribe(job())
        }
    }

    // MARK: After a failure

    /// The model heard a language that it doesn't know. The Fonso's computer chooses once more without it.
    @Test(arguments: ["status_language_not_supported", "status_model_not_installed"])
    func afterAFailedModelTheFonsosComputerChoosesWithoutIt(_ failure: String) async throws {
        let own = try computer(choosing: engine("qwen3-asr", local: true), phone)
        own.statuses = [try LocalSpeech.result(failure)]
        let recognizer = FakePhoneRecognizer()
        #expect(try await transcriber(own, others: [], phone: recognizer).transcribe(job()) == "Spoken on the phone.")
        let asked = own.params(of: VoiceWire.Method.select)
        #expect(asked.count == 2)
        #expect(asked.first?["exclude"] == nil && asked.last?["exclude"] as? [String] == ["local/qwen3-asr"])
    }

    /// When nothing else can do it either, the person reads the reason that they can do something about.
    @Test func theFirstReasonStaysWhenNoOtherEngineHelps() async throws {
        let own = try computer(choosing: engine("qwen3-asr", local: true))
        own.choices.append(.failure(VoiceRefusal(code: "no_route", reason: "no_available_model")))
        own.statuses = [try LocalSpeech.result("status_language_not_supported")]
        let failure = try #require(await #expect(throws: VoiceTranscriptionFailure.self) {
            try await transcriber(own, others: []).transcribe(job())
        })
        #expect(failure.untold == VoiceTranscriptionFailure(code: "language_not_supported", language: "tr"))
        #expect(VoiceFailureWording.sentence(for: failure) == "Not turned into text: the speech model doesn't know Turkish.")
    }

    /// An online engine can cost money, so only the person tries again.
    @Test func anOnlineEngineThatFailedIsNotTriedAgain() async throws {
        let own = try computer(choosing: engine("vendor-transcribe", local: false), phone)
        own.statuses = [try VoiceSamples.mediaResult("status_failed")]
        await #expect(throws: VoiceTranscriptionFailure.self) { try await transcriber(own, others: []).transcribe(job()) }
        #expect(own.params(of: VoiceWire.Method.select).count == 1)
    }

    // MARK: The wire

    @Test func theOrderIsReadFromTheContext() throws {
        for (name, order) in [("context_for_agent_local_first", VoiceMessageOrder.localFirst),
                              ("context_for_agent_online_first", .onlineFirst)] {
            guard case let .full(list) = try VoiceWire.contextReply(LocalSpeech.result(name)) else {
                Issue.record("\(name) isn't a whole context")
                continue
            }
            #expect(list.order == order)
        }
        guard case let .full(older) = try VoiceWire.contextReply(VoiceSamples.mediaResult("context_full")) else {
            Issue.record("the older context isn't whole")
            return
        }
        #expect(older.order == nil)
    }

    @Test func aTranscriptOfASpeechModelReadsLikeAnyOther() throws {
        #expect(try VoiceWire.transcript(LocalSpeech.result("result_done")) == .init(text: "Please open the example project.", noSpeech: false))
        #expect(try VoiceWire.transcript(LocalSpeech.result("result_no_speech")).noSpeech)
    }

    /// Voice messages reach other computers only if the app names them.
    @Test func theAppNamesItsPairedComputers() throws {
        let app = VoiceSamples.fixtures.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Alfonso/AppEnvironment.swift")
        #expect(try String(contentsOf: app, encoding: .utf8).contains("VoiceComputers.paired = { [weak environment] in"))
    }

    // MARK: Stand-ins

    private let phone = Data(#"{"decision_id":"decision-phone","expires_at_ms":4000000000000,"engine":{"provider":"apple","model":"phone","local":true,"caller_local":true,"index":0}}"#.utf8)

    private func engine(_ model: String, local: Bool) -> Data {
        Data(#"""
        {"decision_id":"decision-\#(model)","expires_at_ms":4000000000000,
         "engine":{"module":"colliculus","provider":"\#(local ? "local" : "vendor")","model":"\#(model)","local":\#(local)}}
        """#.utf8)
    }

    private func computer(choosing choices: Data...) throws -> FakeVoiceTransport {
        let computer = FakeVoiceTransport()
        computer.choices = choices.map { .success($0) }
        computer.submits = [.success(try VoiceSamples.mediaResult("submit_accepted"))]
        computer.statuses = [try VoiceSamples.mediaResult("status_done")]
        return computer
    }

    private func transcriber(
        _ own: FakeVoiceTransport, others: [FakeVoiceTransport], phone: FakePhoneRecognizer = FakePhoneRecognizer()
    ) -> VoiceTranscriber {
        // Only the wait for other computers sleeps here. It ends after the answers of those that answer at once.
        VoiceTranscriber(transport: own, phone: phone, otherComputers: { others }, nowMs: { 1_750_000_000_000 },
                         sleep: { _ in try await Task.sleep(for: .milliseconds(200)) })
    }

    private func job(
        privacy: VoicePrivacy = .remoteAllowed, order: VoiceMessageOrder? = .localFirst
    ) throws -> VoiceTranscriber.Job {
        let store = VoiceRecordingStore(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent("voice-other-\(UUID().uuidString)"))
        let recording = store.newRecording(fileExtension: "wav")
        try Data(repeating: 7, count: 52).write(to: recording.url)
        return .init(recording: recording, durationMs: 4200, clientJobID: "phone-voice-test", agentID: nil,
                     wordList: VoiceWordList(version: "v1", terms: [], privacy: privacy, biasRemote: true, order: order))
    }
}

/// Voice and Media's recordings of jobs that a speech model on the computer did.
private enum LocalSpeech {
    static func result(_ name: String) throws -> Data {
        let file = VoiceSamples.fixtures.appendingPathComponent("local-speech-v1/\(name).json")
        let answer = try #require(try VoiceSamples.object(Data(contentsOf: file))["answer"] as? [String: Any])
        return try VoiceSamples.json(try #require(answer["result"]))
    }
}
