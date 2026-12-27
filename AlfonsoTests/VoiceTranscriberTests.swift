import CryptoKit
import Foundation
import SubcFed
import Synchronization
import Testing
import UIKit
@testable import Alfonso

/// A computer as the voice pipeline sees it: answers from the held samples,
/// and a record of every call.
final class FakeVoiceTransport: VoiceMediaTransport, @unchecked Sendable {
    struct Call {
        let method: String
        let params: [String: Any]
        let payloadCount: Int?
    }

    private let lock = NSLock()
    private var _calls: [Call] = []
    var calls: [Call] { lock.withLock { _calls } }
    func methods() -> [String] { calls.map(\.method) }
    func params(of method: String) -> [[String: Any]] { calls.filter { $0.method == method }.map(\.params) }

    var selectAvailable = true
    /// Successive answers to the catalog's append limit; the last repeats.
    var limits: [Int] = [2_097_152]
    private var limitReads = 0
    /// Answers to `route.select`, in order; the last repeats.
    var choices: [Result<Data, VoiceRefusal>] = []
    private var selects = 0
    var loseSelectionReply = false
    var selectionError: (any Error)?
    var settlementError: (any Error)?
    var callErrors: [String: any Error] = [:]
    var selectAfterAppend = false
    var settledSelection: Data?
    private var _settledEffects: [String] = []
    private var _settledMethods: [String] = []
    var settledEffects: [String] { lock.withLock { _settledEffects } }
    var settledMethods: [String] { lock.withLock { _settledMethods } }
    /// Answers to `media.submit`, in order; the last repeats.
    var submits: [Result<Data, VoiceRefusal>] = []
    private var submitCount = 0
    /// Answers to `media.status`, in order; the last repeats.
    var statuses: [Data] = []
    private var statusCount = 0
    /// Held while the upload begins, so a test can choose the phone before it.
    var beginDelay: Duration?
    var beforeTracked: (@Sendable (String) async throws -> Void)?
    /// Appends that fail with a transport error before any answer.
    var failingAppends: Set<Int> = []
    private var appendCount = 0
    private var received = 0
    var total = 0

    private func record(_ method: String, _ params: [String: any Sendable], payload: Int? = nil) {
        lock.withLock { _calls.append(Call(method: method, params: params, payloadCount: payload)) }
    }

    func voiceCall(_ method: String, params: [String: any Sendable]) async throws -> Data {
        record(method, params)
        if let error = callErrors[method] { throw error }
        switch method {
        case VoiceWire.Method.status:
            let index = lock.withLock { () -> Int in defer { statusCount += 1 }; return statusCount }
            return statuses[min(index, statuses.count - 1)]
        case VoiceWire.Method.result:
            return try VoiceSamples.mediaResult("result_done")
        case VoiceWire.Method.uploadStatus:
            return try VoiceSamples.json(["state": "open", "received": lock.withLock { received }])
        case VoiceWire.Method.contextForAgent:
            return try VoiceSamples.mediaResult(params["if_version"] == nil ? "context_full" : "context_unchanged")
        default:
            throw VoiceRefusal(code: "unexpected_\(method)")
        }
    }

    func voiceCallTracked(_ method: String, params: [String: any Sendable]) async throws -> ManagementTrackedReply {
        try await beforeTracked?(method)
        if method == VoiceWire.Method.uploadBegin, let beginDelay { try await Task.sleep(for: beginDelay) }
        record(method, params)
        if let error = callErrors[method] { throw error }
        func reply(_ data: Data) -> ManagementTrackedReply { ManagementTrackedReply(body: data, effect: nil) }
        switch method {
        case VoiceWire.Method.select:
            if selectAfterAppend {
                let deadline = ContinuousClock.now + .seconds(30)
                while !lock.withLock({ total > 0 && received == total }), ContinuousClock.now < deadline {
                    try await Task.sleep(for: .milliseconds(1))
                }
                #expect(lock.withLock { total > 0 && received == total })
                // Let the staged upload finish before routing returns its choice.
                try await Task.sleep(for: .milliseconds(50))
            }
            if let selectionError {
                throw ManagementTrackedCallError(effect: "selection-effect", underlying: selectionError)
            }
            if loseSelectionReply {
                throw ManagementTrackedCallError(
                    effect: "selection-effect", underlying: URLError(.networkConnectionLost))
            }
            let index = lock.withLock { () -> Int in defer { selects += 1 }; return selects }
            return reply(try choices[min(index, choices.count - 1)].get())
        case VoiceWire.Method.uploadBegin:
            lock.withLock { total = params["bytes"] as? Int ?? 0 }
            return reply(try VoiceSamples.json(["upload_id": "example-upload-voice"]))
        case VoiceWire.Method.uploadCommit:
            let begin = try #require(self.params(of: VoiceWire.Method.uploadBegin).last)
            return reply(try VoiceSamples.json([
                "state": "committed", "sha256": begin["sha256"]!, "mime": begin["mime"]!, "bytes": begin["bytes"]!,
            ]))
        case VoiceWire.Method.submit:
            let index = lock.withLock { () -> Int in defer { submitCount += 1 }; return submitCount }
            return reply(try submits[min(index, submits.count - 1)].get())
        case VoiceWire.Method.cancel:
            return reply(try VoiceSamples.json([String: Any]()))
        default:
            throw VoiceRefusal(code: "unexpected_\(method)")
        }
    }

    func voiceSettledOutcome(ofEffect effect: String, method: String, timeout: Duration) async throws -> Data {
        lock.withLock {
            _settledEffects.append(effect)
            _settledMethods.append(method)
        }
        if let settledSelection { return settledSelection }
        if let settlementError { throw settlementError }
        throw VoiceRefusal(code: "unexpected_settle")
    }

    func voiceAppendPayloadLimit() async throws -> Int {
        lock.withLock {
            defer { limitReads += 1 }
            return limits[min(limitReads, limits.count - 1)]
        }
    }

    func voiceAppend(params: [String: any Sendable], payload: Data) async throws -> Data {
        record(VoiceWire.Method.uploadAppend, params, payload: payload.count)
        if let error = callErrors[VoiceWire.Method.uploadAppend] { throw error }
        let index = lock.withLock { () -> Int in defer { appendCount += 1 }; return appendCount }
        if failingAppends.contains(index) {
            // The piece arrived, but its answer was lost.
            lock.withLock { received = (params["offset"] as? Int ?? 0) + payload.count }
            throw URLError(.networkConnectionLost)
        }
        let now = lock.withLock { () -> Int in
            received = (params["offset"] as? Int ?? 0) + payload.count
            return received
        }
        return try VoiceSamples.json(["received": now])
    }

    func voiceOperationAvailable(_ method: String) async -> Bool {
        method == VoiceWire.Method.select ? selectAvailable : true
    }
}

final class FakePhoneRecognizer: VoicePhoneRecognizer, @unchecked Sendable {
    var supportsOnDevice = true
    var language = "en-US"
    var text = "Spoken on the phone."
    private let lock = NSLock()
    private var _heard: [[String]] = []
    var heard: [[String]] { lock.withLock { _heard } }

    func transcribe(_ url: URL, contextualStrings: [String]) async throws -> String {
        lock.withLock { _heard.append(contextualStrings) }
        return text
    }
}

@MainActor
struct VoiceTranscriberTests {
    static let wordList = VoiceWordList(
        version: "v1", terms: [.init(text: "Fusiform", weight: 1), .init(text: "Ada", weight: 0.4)],
        privacy: .remoteAllowed, biasRemote: true)

    private func job(bytes: Int = 52, privacy: VoicePrivacy = .remoteAllowed) throws -> VoiceTranscriber.Job {
        let store = VoiceRecordingStore(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent("voice-transcriber-\(UUID().uuidString)"))
        let recording = store.newRecording(fileExtension: "wav")
        var data = Data(count: bytes)
        for index in 0..<bytes { data[index] = UInt8(truncatingIfNeeded: index &* 31) }
        try data.write(to: recording.url)
        let list = VoiceWordList(version: "v1", terms: Self.wordList.terms, privacy: privacy, biasRemote: true)
        return .init(recording: recording, durationMs: 4200, clientJobID: "phone-voice-test", agentID: nil, wordList: list)
    }

    private func remoteTransport() throws -> FakeVoiceTransport {
        let transport = FakeVoiceTransport()
        transport.choices = [.success(try VoiceSamples.routingResult("voice-message-transcribe"))]
        transport.submits = [.success(try VoiceSamples.mediaResult("submit_accepted"))]
        transport.statuses = [
            try VoiceSamples.mediaResult("status_queued"), try VoiceSamples.mediaResult("status_running"),
            try VoiceSamples.mediaResult("status_done"),
        ]
        return transport
    }

    private func transcriber(
        _ transport: FakeVoiceTransport?, phone: FakePhoneRecognizer = FakePhoneRecognizer(),
        nowMs: Int64 = 1_750_000_000_000
    ) -> VoiceTranscriber {
        VoiceTranscriber(transport: transport, phone: phone, otherComputers: { [] }, nowMs: { nowMs }, sleep: { _ in })
    }

    // MARK: Engine choice

    @Test(arguments: ["en-US", "fr-FR"])
    func thePhoneOffersItsLanguageAndNamesNoneForTheRecording(_ language: String) async throws {
        let transport = try remoteTransport()
        let phone = FakePhoneRecognizer()
        phone.language = language
        _ = try await transcriber(transport, phone: phone).transcribe(job())
        let params = try #require(transport.params(of: VoiceWire.Method.select).first)
        let requirements = try #require(params["requirements"] as? [String: Any])
        let engine = try #require((params["caller_local"] as? [[String: Any]])?.first)
        #expect(requirements["language"] == nil)
        #expect(engine["languages"] as? [String] == [language])
    }

    @Test func aLostSelectionReplyReadsTheOriginalChoiceWithoutChoosingAgain() async throws {
        let transport = try remoteTransport()
        transport.loseSelectionReply = true
        transport.settledSelection = try VoiceSamples.routingReply("voice-message-caller-local")
        let subject = transcriber(transport)
        #expect(try await subject.transcribe(job(privacy: .localOnly)) == "Spoken on the phone.")
        #expect(subject.lastEngine == .phone)
        #expect(transport.methods() == ["route.select"])
        #expect(transport.settledEffects == ["selection-effect"])
        #expect(transport.settledMethods == ["route.select"])
    }

    /// Routing picks the phone's own engine after the speculative upload:
    /// nothing is committed or submitted, and the word list goes to
    /// the recognizer.
    @Test func thePhoneEngineRunsWhenRoutingPicksIt() async throws {
        let transport = try remoteTransport()
        transport.choices = [.success(try VoiceSamples.routingResult("voice-message-caller-local"))]
        transport.selectAfterAppend = true
        let phone = FakePhoneRecognizer()
        let subject = transcriber(transport, phone: phone)
        #expect(try await subject.transcribe(job()) == "Spoken on the phone.")
        #expect(subject.lastEngine == .phone)
        #expect(phone.heard == [["Fusiform", "Ada"]])
        let methods = transport.methods()
        #expect(methods.contains(VoiceWire.Method.uploadAppend))
        #expect(!methods.contains(VoiceWire.Method.uploadCommit) && !methods.contains(VoiceWire.Method.submit))
        let select = try #require(transport.params(of: VoiceWire.Method.select).first)
        #expect(select["consumer"] as? String == "colliculus.voice_message")
        #expect(select["kind"] as? String == "transcribe")
        #expect(select["privacy"] as? String == "remote_allowed")
        let offered = try #require((select["caller_local"] as? [[String: Any]])?.first)
        #expect(offered["provider"] as? String == "apple" && offered["local"] as? Bool == true)
    }

    /// Routing isn't exposed to this phone (the simulator, or a computer
    /// without routing): the phone's engine runs without asking.
    @Test func aRefusedNotExposedChoiceFallsBackToThePhone() async throws {
        let transport = try remoteTransport()
        transport.selectAvailable = false
        let subject = transcriber(transport)
        #expect(try await subject.transcribe(job(privacy: .localOnly)) == "Spoken on the phone.")
        #expect(subject.lastEngine == .phone)
        #expect(transport.methods().isEmpty)

        let refusing = try remoteTransport()
        refusing.choices = [.failure(VoiceRefusal(code: "unknown_module"))]
        let second = transcriber(refusing)
        #expect(try await second.transcribe(job(privacy: .localOnly)) == "Spoken on the phone.")
        #expect(refusing.methods() == [VoiceWire.Method.select])
    }

    @Test(arguments: [false, true])
    func nonRemotePolicyUsesThePhoneEvenWhenRoutingSelectsRemote(_ hasWordList: Bool) async throws {
        let transport = try remoteTransport()
        // The stand-in rejects the upload before it can stage any audio bytes.
        transport.callErrors[VoiceWire.Method.uploadBegin] = VoiceRefusal(code: "upload_not_available")
        let local = try job(privacy: .localOnly)
        defer { try? FileManager.default.removeItem(at: local.recording.url.deletingLastPathComponent()) }
        let recording = VoiceTranscriber.Job(recording: local.recording, durationMs: local.durationMs,
            clientJobID: local.clientJobID, agentID: local.agentID, wordList: hasWordList ? local.wordList : nil)
        let subject = transcriber(transport)

        let text = try? await subject.transcribe(recording)
        #expect(text == "Spoken on the phone.")
        #expect(transport.methods() == [VoiceWire.Method.select])
    }

    /// A remote engine: upload, commit, submit with the decision, poll to
    /// done, read the result.
    @Test func theRemoteEngineUploadsSubmitsAndPollsToTheResult() async throws {
        let transport = try remoteTransport()
        let subject = transcriber(transport)
        let job = try job()
        #expect(try await subject.transcribe(job) == "Please open the example project.")
        #expect(subject.lastEngine == .remote(model: "fixture-transcribe"))
        // The upload runs while routing chooses, so those two may come in
        // either order; everything after them is in sequence.
        #expect(Set(transport.methods().prefix(4)) == [
            VoiceWire.Method.select, VoiceWire.Method.uploadBegin, VoiceWire.Method.uploadAppend,
            VoiceWire.Method.uploadCommit,
        ])
        #expect(transport.methods().filter { $0 == VoiceWire.Method.status }.count == 3)
        #expect(transport.methods().suffix(5) == [
            VoiceWire.Method.submit, VoiceWire.Method.status, VoiceWire.Method.status,
            VoiceWire.Method.status, VoiceWire.Method.result,
        ])
        let submit = try #require(transport.params(of: VoiceWire.Method.submit).first)
        let data = try Data(contentsOf: job.recording.url)
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        #expect(try VoiceSamples.sameJSON(submit, [
            "client_job_id": "phone-voice-test", "kind": "transcribe", "model": "fixture-transcribe",
            "decision_id": "dec_000000000000",
            "input": [
                "audio": [
                    "object_id": "example-upload-voice", "mime": "audio/wav", "bytes": 52, "sha256": digest,
                ],
                "bias": ["terms": [["text": "Fusiform", "weight": 1], ["text": "Ada", "weight": 0.4]]],
            ],
        ]))
        let selection = try #require(transport.params(of: VoiceWire.Method.select).first)
        let requirements = try #require(selection["requirements"] as? [String: Any])
        #expect(requirements["bias"] as? Bool == true)
    }

    @Test func aTightenedLivePolicyStopsFreshAudioOnVoiceRetry() async throws {
        let transport = try remoteTransport()
        transport.callErrors[VoiceWire.Method.uploadCommit] = FedFailure.moduleError(code: "store_busy")
        let subject = transcriber(transport)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        var time: TimeInterval = 100
        var live: VoiceWordList? = Self.wordList
        var transcript: String?
        let session = VoiceMessageSession(store: VoiceRecordingStore(directory: folder), recorder: FakeVoiceRecorder(),
            transcribe: { try await subject.transcribe($0) }, now: { time }, microphone: { .granted }, haptic: { _ in })
        session.wordList = { live }
        session.onText = { transcript = $0 }
        session.handle(.began)
        time += 1
        session.handle(.ended(CGPoint(x: 20, y: 20), CGRect(x: 0, y: 0, width: 44, height: 44)))
        for _ in 0..<200 where session.phase == .transcribing { try await Task.sleep(for: .milliseconds(5)) }
        guard case .failed = session.phase else { Issue.record("Expected a pre-submit refusal"); return }
        try #require(transport.params(of: VoiceWire.Method.submit).isEmpty)
        let uploads = transport.params(of: VoiceWire.Method.uploadBegin).count
        try #require(uploads == 1)
        live = VoiceWordList(version: "tightened", terms: [], privacy: .localOnly, biasRemote: false)
        transport.callErrors[VoiceWire.Method.uploadCommit] = nil
        session.retry()
        for _ in 0..<200 where session.phase == .transcribing { try await Task.sleep(for: .milliseconds(5)) }
        #expect(transcript == "Spoken on the phone.")
        #expect(transport.params(of: VoiceWire.Method.uploadBegin).count == uploads)
        #expect(transport.params(of: VoiceWire.Method.submit).isEmpty)
    }

    /// The setting became stricter after the phone had read it.
    @Test func aRecordingTheComputerMayNotTakeIsTurnedIntoTextHere() async throws {
        let transport = try remoteTransport()
        transport.callErrors[VoiceWire.Method.submit] = CatalogTrustSamples.refusal(
            "", method: VoiceWire.Method.submit, code: "privacy_local_only")
        let recording = try job()
        defer { try? FileManager.default.removeItem(at: recording.recording.url.deletingLastPathComponent()) }
        #expect(try await transcriber(transport).transcribe(recording) == "Spoken on the phone.")
        #expect(transport.params(of: VoiceWire.Method.submit).count == 1)
    }

    @Test func aProvedUnsentVoiceSubmitCanRetryWithItsOriginalIdentity() async throws {
        let transport = try remoteTransport()
        let recording = try job()
        defer { try? FileManager.default.removeItem(at: recording.recording.url.deletingLastPathComponent()) }
        let subject = transcriber(transport)
        transport.callErrors[VoiceWire.Method.submit] = ManagementTrackedCallError(effect: nil,
            underlying: FedFailure.mutationNotSent(code: "session_lost_before_write"))
        await #expect(throws: FedFailure.mutationNotSent(code: "session_lost_before_write")) {
            try await subject.transcribe(recording)
        }
        let first = try #require(transport.params(of: VoiceWire.Method.submit).first?["client_job_id"] as? String)
        transport.callErrors[VoiceWire.Method.submit] = nil
        let text = try? await subject.transcribe(recording)
        #expect(text == "Please open the example project.")
        #expect(transport.params(of: VoiceWire.Method.submit).map { $0["client_job_id"] as? String } == [first, first, first])
    }

    @Test(arguments: [false, true])
    func spendingLimitRefusalKeepsTheRecordingAndShowsTheReason(_ hasCard: Bool) async throws {
        let transport = try remoteTransport()
        let refusal = try MediaSpendingSamples.refusal(hasCard ? "voice-message-card" : "voice-message-refused")
        transport.callErrors[VoiceWire.Method.submit] = ManagementTrackedCallError(effect: nil, underlying: refusal)
        let subject = transcriber(transport)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        var time: TimeInterval = 100
        var transcript: String?
        let session = VoiceMessageSession(store: VoiceRecordingStore(directory: folder), recorder: FakeVoiceRecorder(),
            transcribe: { try await subject.transcribe($0) }, now: { time }, microphone: { .granted }, haptic: { _ in })
        let bar = ScreenComposerContainer(field: ComposerTextField())
        bar.frame = CGRect(x: 0, y: 0, width: 402, height: 80)
        session.wordList = { Self.wordList }
        session.onStrip = { bar.setVoiceStrip($0) }
        session.onText = { transcript = $0 }
        defer { session.close() }

        session.handle(.began)
        time += 1
        session.handle(.ended(CGPoint(x: 20, y: 20), CGRect(x: 0, y: 0, width: 44, height: 44)))
        for _ in 0..<200 where session.phase == .transcribing { try await Task.sleep(for: .milliseconds(5)) }
        guard case .failed = session.phase else { Issue.record("Expected the spending limit to refuse the recording"); return }
        bar.layoutIfNeeded()
        #expect(bar.voiceStrip.shownText == "Spending limit reached.")
        #expect(bar.voiceStrip.shownAccessibilityText == (hasCard
            ? "Not turned into text: a spending limit was reached. Approve the card, then try again."
            : "Not turned into text: a spending limit was reached."))
        #expect(bar.voiceStrip.bounds.width > 0 && bar.voiceStrip.sentenceIsWhole)
        #expect(bar.voiceStrip.buttonTitles == ["Discard", "Try again"])

        transport.callErrors[VoiceWire.Method.submit] = nil
        session.retry()
        for _ in 0..<200 where session.phase == .transcribing { try await Task.sleep(for: .milliseconds(5)) }
        #expect(transcript == "Please open the example project.")
        let submits = transport.params(of: VoiceWire.Method.submit)
        let originalID = try #require(submits.first?["client_job_id"] as? String)
        #expect(submits.map { $0["client_job_id"] as? String } == [originalID, originalID])
    }

    @Test(arguments: ["catalog_withdrawn", "catalog_unchecked", "catalog_unavailable", "future_reason"], [false, true])
    func catalogFailuresKeepTheVoiceMessageAndItsTryAgain(_ reason: String, fromStatus: Bool) async throws {
        let transport = try remoteTransport()
        if fromStatus {
            transport.statuses = [try VoiceSamples.json(["status": "failed", "failure": CatalogTrustSamples.failure(reason)])]
        } else {
            transport.callErrors[VoiceWire.Method.submit] = CatalogTrustSamples.refusal(reason, method: VoiceWire.Method.submit)
        }
        let subject = transcriber(transport)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        var time: TimeInterval = 100
        var transcript: String?
        let session = VoiceMessageSession(store: VoiceRecordingStore(directory: folder), recorder: FakeVoiceRecorder(),
            transcribe: { try await subject.transcribe($0) }, now: { time }, microphone: { .granted }, haptic: { _ in })
        let bar = ScreenComposerContainer(field: ComposerTextField())
        bar.frame = CGRect(x: 0, y: 0, width: 402, height: 80)
        session.wordList = { Self.wordList }
        session.onStrip = { bar.setVoiceStrip($0) }
        session.onText = { transcript = $0 }
        defer { session.close() }

        session.handle(.began)
        time += 1
        session.handle(.ended(CGPoint(x: 20, y: 20), CGRect(x: 0, y: 0, width: 44, height: 44)))
        try #require(await realtimeEventually { if case .failed = session.phase { true } else { false } })
        let copy: (visible: String, spoken: String?) = switch reason {
        case "catalog_withdrawn": ("AI model list no longer trusted.",
                                  "Not turned into text: CortexKit no longer trusts its list of AI models.")
        case "catalog_unchecked": ("Couldn't check the AI model list.",
                                  "Not turned into text: CortexKit can't check its list of AI models right now. Try again in a moment.")
        default: ("Couldn't turn the recording into text.", nil)
        }
        bar.layoutIfNeeded()
        // Without a sentence of its own, VoiceOver reads the one that is shown.
        #expect(bar.voiceStrip.shownText == copy.visible && bar.voiceStrip.shownAccessibilityText == copy.spoken ?? copy.visible)
        #expect(bar.voiceStrip.bounds.width > 0 && bar.voiceStrip.sentenceIsWhole)
        #expect(bar.voiceStrip.buttonTitles == ["Discard", "Try again"])
        #expect(transport.params(of: VoiceWire.Method.submit).count == 1 && transcript == nil)

        // A known refusal can be submitted again when the person asks; a
        // terminal job instead gets a fresh id for the same recording.
        if copy.spoken != nil {
            transport.callErrors[VoiceWire.Method.submit] = nil
            transport.statuses = [try VoiceSamples.mediaResult("status_done")]
            session.retry()
            try #require(await realtimeEventually { transcript != nil })
            #expect(transcript == "Please open the example project.")
            let submits = transport.params(of: VoiceWire.Method.submit)
            try #require(submits.count == 2)
            let ids = submits.compactMap { $0["client_job_id"] as? String }
            try #require(ids.count == 2)
            #expect((ids[0] != ids[1]) == fromStatus)
        }
    }

    @Test func aVoiceSubmitAndRetryKeepTheAgentFromTheStartOfTheHold() async throws {
        let transport = try remoteTransport()
        transport.submits = [.success(try VoiceSamples.mediaResult("submit_ok_agent"))]
        transport.callErrors[VoiceWire.Method.submit] = ManagementTrackedCallError(effect: nil,
            underlying: FedFailure.mutationNotSent(code: "session_lost_before_write"))
        let subject = transcriber(transport)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        var time: TimeInterval = 100
        var transcript: String?
        let session = VoiceMessageSession(store: VoiceRecordingStore(directory: folder), recorder: FakeVoiceRecorder(),
            transcribe: { try await subject.transcribe($0) }, now: { time }, microphone: { .granted }, haptic: { _ in })
        let chat = AlfonChatViewController(agentLabel: "First", session: UUID().uuidString,
            sender: ChatScreenSupport.SilentSender(), client: ChatListComputer(), harness: "broca", levelWiring: .fixture(), sessionRoute: nil)
        chat.voiceSession = session
        chat.voiceWordList = Self.wordList
        chat.linkScope.reviewTarget = ReviewTarget(agentID: "example-agent", agentName: "First")
        chat.wireVoiceMessages()
        session.onStrip = nil
        session.onText = { transcript = $0 }
        defer { session.close() }

        let onHold = try #require(chat.composerContainer.onVoiceHold)
        onHold(.began)
        try #require(session.phase == .recording)
        // Change what the chat reports before releasing the hold and again before retrying.
        chat.linkScope.reviewTarget = ReviewTarget(agentID: "other-agent", agentName: "Second")
        time += 1
        onHold(.ended(CGPoint(x: 20, y: 20), CGRect(x: 0, y: 0, width: 44, height: 44)))
        for _ in 0..<200 where session.phase == .transcribing { try await Task.sleep(for: .milliseconds(5)) }
        guard case .failed = session.phase else { Issue.record("Expected the unsent submit to fail"); return }
        let first = try #require(transport.params(of: VoiceWire.Method.submit).first)
        let clientJobID = try #require(first["client_job_id"] as? String)

        chat.linkScope.reviewTarget = ReviewTarget(agentID: "third-agent", agentName: "Third")
        transport.callErrors[VoiceWire.Method.submit] = nil
        chat.composerContainer.voiceStrip.onTryAgain?()
        for _ in 0..<200 where session.phase == .transcribing { try await Task.sleep(for: .milliseconds(5)) }
        #expect(transcript == "Please open the example project.")
        let submits = transport.params(of: VoiceWire.Method.submit)
        try #require(submits.count == 3)
        #expect(submits.allSatisfy { $0["client_job_id"] as? String == clientJobID })
        #expect(submits.allSatisfy { $0["agent_id"] as? String == "example-agent" })
        #expect(transport.params(of: VoiceWire.Method.result).first?["job_id"] as? String == "example-job-voice-agent")
    }

    @Test func retryReadsTheAcceptedRemoteJobInsteadOfSubmittingAgain() async throws {
        let transport = try remoteTransport()
        let recording = try job()
        defer { try? FileManager.default.removeItem(at: recording.recording.url.deletingLastPathComponent()) }
        let subject = transcriber(transport)
        transport.callErrors[VoiceWire.Method.result] = URLError(.networkConnectionLost)
        await #expect(throws: URLError(.networkConnectionLost)) { try await subject.transcribe(recording) }
        try #require(transport.params(of: VoiceWire.Method.submit).count == 1)

        transport.callErrors[VoiceWire.Method.result] = nil
        #expect(try await subject.transcribe(recording) == "Please open the example project.")
        #expect(transport.params(of: VoiceWire.Method.submit).count == 1)
        #expect(transport.params(of: VoiceWire.Method.uploadBegin).count == 1)
        #expect(transport.params(of: VoiceWire.Method.result).count == 2)
    }

    @Test func cancellingWhileRoutingIsPendingCancelsTheSpeculativeUpload() async throws {
        let transport = try remoteTransport()
        let selection = SecretTestGate()
        let upload = SecretTestGate()
        let uploadCancelled = Mutex(false)
        transport.beforeTracked = { method in
            if method == VoiceWire.Method.select { await selection.wait() }
            if method == VoiceWire.Method.uploadBegin {
                try await withTaskCancellationHandler {
                    await upload.wait()
                    try Task.checkCancellation()
                } onCancel: {
                    uploadCancelled.withLock { $0 = true }
                }
            }
        }
        let recording = try job()
        defer { try? FileManager.default.removeItem(at: recording.recording.url.deletingLastPathComponent()) }
        let subject = transcriber(transport)
        let attempt = Task { try await subject.transcribe(recording) }
        await selection.waitUntilEntered()
        await upload.waitUntilEntered()
        attempt.cancel()
        let deadline = ContinuousClock.now + .milliseconds(250)
        while !uploadCancelled.withLock({ $0 }), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(uploadCancelled.withLock { $0 }, "upload cancellation must not wait for the route reply")
        await upload.release()
        await selection.release()
        _ = await attempt.result
        #expect(transport.params(of: VoiceWire.Method.uploadCommit).isEmpty)
        #expect(transport.params(of: VoiceWire.Method.submit).isEmpty)
    }

    /// The decision expired between the choice and the submit: routing
    /// refuses it as unknown, the phone chooses again and submits the same
    /// job id with the new decision.
    @Test func anExpiredDecisionIsChosenAgainAndResubmittedUnderTheSameJobID() async throws {
        let transport = try remoteTransport()
        transport.choices = [
            .success(try VoiceSamples.routingResult("voice-message-transcribe")),
            .success(try VoiceSamples.routingResult("ladder")),
        ]
        transport.submits = [
            .failure(try VoiceSamples.mediaRefusal("submit_routing_refused")),
            .success(try VoiceSamples.mediaResult("submit_accepted")),
        ]
        #expect(try await transcriber(transport).transcribe(job()) == "Please open the example project.")
        let submits = transport.params(of: VoiceWire.Method.submit)
        #expect(submits.count == 2)
        #expect(submits.map { $0["client_job_id"] as? String } == ["phone-voice-test", "phone-voice-test"])
        #expect(submits.map { $0["decision_id"] as? String } == ["dec_000000000000", "dec_000000000003"])
        #expect(transport.params(of: VoiceWire.Method.uploadBegin).count == 1, "the upload was repeated")
    }

    /// A decision the phone can see has expired is chosen again before the
    /// submit, without spending a refused call.
    @Test func aDecisionPastItsExpiryIsChosenAgainBeforeSubmitting() async throws {
        let transport = try remoteTransport()
        transport.choices = [
            .success(try VoiceSamples.routingResult("voice-message-transcribe")),
            .success(try VoiceSamples.routingResult("ladder")),
        ]
        let fresh = VoiceTranscriber(
            transport: transport, phone: FakePhoneRecognizer(),
            nowMs: {
                // Expired for the first decision only.
                transport.params(of: VoiceWire.Method.select).count < 2 ? 1_750_000_600_001 : 1_750_000_000_000
            }, sleep: { _ in })
        #expect(try await fresh.transcribe(job()) == "Please open the example project.")
        let submits = transport.params(of: VoiceWire.Method.submit)
        #expect(submits.map { $0["decision_id"] as? String } == ["dec_000000000003"])
    }

    // MARK: Upload

    /// Pieces are sized by the catalog's live limit, re-read before every
    /// piece and never above the contract's 2 MiB, and the commit follows the
    /// last one.
    @Test func theUploadIsChunkedByTheLiveLimitAndCommitted() async throws {
        let transport = try remoteTransport()
        // A larger catalog limit is held to 2 MiB; then a reconnect lowers it.
        transport.limits = [4_194_304, 1_000_000]
        let job = try job(bytes: 5_000_000)
        _ = try await transcriber(transport).transcribe(job)
        let appends = transport.calls.filter { $0.method == VoiceWire.Method.uploadAppend }
        #expect(appends.map { $0.params["offset"] as? Int } == [0, 2_097_152, 3_097_152, 4_097_152])
        #expect(appends.map(\.payloadCount) == [2_097_152, 1_000_000, 1_000_000, 902_848])
        #expect(appends.allSatisfy { $0.params["upload_id"] as? String == "example-upload-voice" && $0.params.count == 2 })
        let methods = transport.methods()
        let commit = try #require(methods.firstIndex(of: VoiceWire.Method.uploadCommit))
        let lastAppend = try #require(methods.lastIndex(of: VoiceWire.Method.uploadAppend))
        #expect(commit > lastAppend)
        #expect(transport.params(of: VoiceWire.Method.uploadBegin).first?["bytes"] as? Int == 5_000_000)
    }

    /// A piece whose answer was lost is not re-sent blindly: the phone asks
    /// how much arrived and carries on from there under the same upload id.
    @Test func aLostAppendAnswerResumesFromTheReceivedCount() async throws {
        let transport = try remoteTransport()
        transport.limits = [1_000_000]
        transport.failingAppends = [1]
        _ = try await transcriber(transport).transcribe(job(bytes: 2_500_000))
        let appends = transport.calls.filter { $0.method == VoiceWire.Method.uploadAppend }
        #expect(appends.map { $0.params["offset"] as? Int } == [0, 1_000_000, 2_000_000])
        #expect(transport.methods().contains(VoiceWire.Method.uploadStatus))
    }

    // MARK: Failures

    @Test(arguments: 0..<4)
    func anUnreachableSelectionFallsBackBeforeSubmit(_ kind: Int) async throws {
        let failures: [any Error] = [
            UndispatchedCallError(URLError(.cannotConnectToHost)),
            FedFailure.mutationNotSent(code: "session_lost_before_write"),
            FedFailure.disconnected,
            URLError(.notConnectedToInternet),
        ]
        let transport = try remoteTransport()
        transport.selectionError = failures[kind]
        transport.settlementError = failures[kind]
        transport.beginDelay = .seconds(5)
        let phone = FakePhoneRecognizer()
        let subject = transcriber(transport, phone: phone)
        #expect(try await subject.transcribe(job()) == "Spoken on the phone.")
        #expect(subject.lastEngine == .phone)
        #expect(phone.heard == [["Fusiform", "Ada"]])
        #expect(!transport.methods().contains(VoiceWire.Method.uploadCommit))
        #expect(!transport.methods().contains(VoiceWire.Method.submit))
    }

    @Test(arguments: [VoiceWire.Method.uploadBegin, VoiceWire.Method.uploadAppend, VoiceWire.Method.uploadCommit])
    func anUnreachableUploadFallsBackBeforeSubmit(_ method: String) async throws {
        let transport = try remoteTransport()
        transport.callErrors[method] = UndispatchedCallError(FedFailure.disconnected)
        transport.callErrors[VoiceWire.Method.uploadStatus] = FedFailure.disconnected
        let phone = FakePhoneRecognizer()
        let subject = transcriber(transport, phone: phone)
        #expect(try await subject.transcribe(job()) == "Spoken on the phone.")
        #expect(subject.lastEngine == .phone)
        #expect(phone.heard.count == 1)
        #expect(!transport.methods().contains(VoiceWire.Method.submit))
    }

    @Test(arguments: [VoiceWire.Method.submit, VoiceWire.Method.status])
    func aConnectionFailureAfterSubmitNeverRunsThePhoneEngine(_ method: String) async throws {
        let transport = try remoteTransport()
        transport.callErrors[method] = URLError(.networkConnectionLost)
        let phone = FakePhoneRecognizer()
        let subject = transcriber(transport, phone: phone)
        await #expect(throws: URLError(.networkConnectionLost)) {
            try await subject.transcribe(job())
        }
        #expect(phone.heard.isEmpty)
        #expect(subject.lastEngine == nil)
        #expect(transport.params(of: VoiceWire.Method.submit).count == 1)
    }

    @Test func aRoutingRefusalDoesNotUseTheOfflineFallback() async throws {
        let transport = try remoteTransport()
        transport.choices = [.failure(VoiceRefusal(code: "no_route", reason: "no_available_model"))]
        transport.beginDelay = .seconds(5)
        let phone = FakePhoneRecognizer()
        await #expect(throws: VoiceTranscriptionFailure(code: "no_route", reason: "no_available_model")) {
            try await transcriber(transport, phone: phone).transcribe(job())
        }
        #expect(phone.heard.isEmpty)
        #expect(!transport.methods().contains(VoiceWire.Method.submit))
    }

    @Test func anUnreadableSelectionIsNotAnOfflineFailure() async throws {
        let transport = try remoteTransport()
        transport.selectionError = URLError(.badServerResponse)
        transport.settlementError = URLError(.badServerResponse)
        let phone = FakePhoneRecognizer()
        await #expect(throws: URLError(.badServerResponse)) {
            try await transcriber(transport, phone: phone).transcribe(job())
        }
        #expect(phone.heard.isEmpty)
    }

    @Test func aTrackedSelectionRefusalKeepsItsReasonWithoutSettling() async throws {
        let transport = try remoteTransport()
        transport.selectionError = FedFailure.moduleError(
            code: "no_route", message: "Do not show this diagnostic.",
            detail: .object(["reason": .string("missing_capability")]))
        do {
            _ = try await transcriber(transport).transcribe(job(privacy: .localOnly))
            Issue.record("The tracked selection did not refuse")
        } catch let failure as VoiceTranscriptionFailure {
            #expect(failure == VoiceTranscriptionFailure(code: "no_route", reason: "missing_capability"))
            #expect(VoiceFailureWording.sentence(for: failure) == "No transcription engine can handle this recording.")
        }
        #expect(transport.methods() == ["route.select"])
        #expect(transport.settledEffects.isEmpty)
    }

    /// Every selection refusal uses the phone's wording, not the producer's
    /// diagnostic message, after going through the actual choice path.
    @Test(arguments: VoiceSamples.selectionRefusals)
    func eachSelectionRefusalReachesItsSentence(_ name: String, _ code: String, _ reason: String?) async throws {
        let refusal = try VoiceSamples.routingRefusal(name)
        #expect(refusal.code == code && refusal.reason == reason)
        let transport = try remoteTransport()
        transport.choices = [.failure(refusal)]
        do {
            _ = try await transcriber(transport).transcribe(job(privacy: .localOnly))
            Issue.record("\(name) did not refuse the selection")
        } catch let failure as VoiceTranscriptionFailure {
            #expect(failure == VoiceTranscriptionFailure(code: code, reason: reason))
            let expected = name == "missing-capability"
                ? "No transcription engine can handle this recording."
                : "Couldn't turn the recording into text."
            #expect(VoiceFailureWording.sentence(for: failure) == expected)
        }
        #expect(transport.methods() == [VoiceWire.Method.select])
    }

    /// Routing doesn't know the AI keys right after the computer woke up. It says
    /// when to ask again, and the person needn't hear of it.
    @Test func routingThatIsNotReadyIsAskedAgainAfterItsOwnTime() async throws {
        func notReady(_ milliseconds: Int) throws -> Result<Data, VoiceRefusal> {
            .failure(try #require(VoiceRefusal.decode([
                "code": "routing_not_ready", "detail": ["retryable": true, "retry_after_ms": milliseconds],
            ])))
        }
        let waits = Mutex<[Duration]>([])
        let transport = try remoteTransport()
        let choice = transport.choices[0]
        transport.choices = [try notReady(1_000), try notReady(5_000), choice]
        let transcriber = VoiceTranscriber(transport: transport, phone: FakePhoneRecognizer(), nowMs: { 1_750_000_000_000 },
                                           sleep: { wait in waits.withLock { $0.append(wait) } })
        _ = try await transcriber.transcribe(job())
        #expect(transport.params(of: VoiceWire.Method.select).count == 3)
        #expect(waits.withLock { Array($0.prefix(2)) } == [.seconds(1), .seconds(5)])

        // It doesn't ask for ever, and nothing was submitted.
        let away = try remoteTransport()
        away.choices = [try notReady(60_000)]
        await #expect(throws: VoiceTranscriptionFailure(code: "routing_not_ready")) {
            _ = try await VoiceTranscriber(transport: away, phone: FakePhoneRecognizer(), nowMs: { 1_750_000_000_000 },
                                           sleep: { wait in #expect(wait == .seconds(5)) }).transcribe(job())
        }
        #expect(away.params(of: VoiceWire.Method.select).count == 4)
        #expect(!away.methods().contains(VoiceWire.Method.submit))
    }

    /// Without a hosted engine, routing can choose one of the Local AI Engine. Voice and Media doesn't know its models.
    @Test func anEngineOfAnotherModuleIsNoEngineForThisPhone() async throws {
        let transport = try remoteTransport()
        transport.choices = [.success(Data(#"{"decision_id":"d","expires_at_ms":4000000000000,"engine":{"module":"synapse","provider":"local","model":"parakeet-tdt-0.6b-v3"}}"#.utf8))]
        await #expect(throws: VoiceTranscriptionFailure(code: "no_route", reason: "missing_capability")) {
            _ = try await transcriber(transport).transcribe(job())
        }
        #expect(!transport.methods().contains(VoiceWire.Method.submit))
    }

    @Test func anUnknownSelectionReasonUsesTheGenericSentence() async throws {
        let refusal = try #require(VoiceRefusal.decode([
            "code": "no_route", "message": "Do not show this diagnostic.",
            "detail": ["reason": "future_route_reason"],
        ]))
        let transport = try remoteTransport()
        transport.choices = [.failure(refusal)]
        do {
            _ = try await transcriber(transport).transcribe(job(privacy: .localOnly))
            Issue.record("The unknown reason did not refuse the selection")
        } catch let failure as VoiceTranscriptionFailure {
            #expect(failure.code == "no_route" && failure.reason == "future_route_reason")
            #expect(VoiceFailureWording.sentence(for: failure) == "Couldn't turn the recording into text.")
        }
    }

    /// A failed job, a refusal and an empty result each fail by code, and the
    /// person reads the same plain sentence, never the server's text.
    @Test func failuresAreCodesAndTheWordingNeverShowsServerText() async throws {
        let failed = try remoteTransport()
        failed.statuses = [try VoiceSamples.mediaResult("status_failed")]
        await #expect(throws: VoiceTranscriptionFailure(code: "engine_empty_result")) {
            try await transcriber(failed).transcribe(job())
        }
        let tooLarge = try remoteTransport()
        tooLarge.submits = [.failure(try VoiceSamples.mediaRefusal("submit_input_too_large"))]
        await #expect(throws: VoiceTranscriptionFailure(code: "input_too_large")) {
            try await transcriber(tooLarge).transcribe(job())
        }
        let silent = FakePhoneRecognizer()
        silent.text = "  "
        await #expect(throws: VoiceTranscriptionFailure.noSpeech) {
            try await transcriber(nil, phone: silent).transcribe(job())
        }

        for code in ["vendor_unavailable", "input_too_large", "no_speech", "routing_refused", "transport"] {
            let sentence = VoiceFailureWording.sentence(for: VoiceTranscriptionFailure(code: code))
            #expect(sentence == "Couldn't turn the recording into text.")
        }
        #expect(VoiceFailureWording.sentence(for: .speechPermissionDenied).contains("Settings"))
        let serverText = try #require(
            ((try VoiceSamples.mediaExchange("status_failed")["answer"] as? [String: Any])?["result"]
                as? [String: Any]).flatMap { ($0["failure"] as? [String: Any])?["message"] as? String })
        #expect(!VoiceFailureWording.generic.contains(serverText))
        #expect(VoiceMessageSession.failure(from: URLError(.timedOut)) == VoiceTranscriptionFailure(code: "transport"))
    }

    /// Cancelling while the job runs stops the job on the computer.
    @Test func cancellingWhileTheJobRunsCancelsIt() async throws {
        let transport = try remoteTransport()
        transport.statuses = [try VoiceSamples.mediaResult("status_running")]
        let subject = VoiceTranscriber(
            transport: transport, phone: FakePhoneRecognizer(), nowMs: { 1_750_000_000_000 },
            sleep: { _ in try await Task.sleep(for: .milliseconds(20)) })
        let job = try job()
        let task = Task { try await subject.transcribe(job) }
        for _ in 0..<200 where !transport.methods().contains(VoiceWire.Method.status) {
            try await Task.sleep(for: .milliseconds(10))
        }
        task.cancel()
        _ = await task.result
        for _ in 0..<200 where !transport.methods().contains(VoiceWire.Method.cancel) {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(transport.params(of: VoiceWire.Method.cancel).first?["job_id"] as? String == "example-job-voice")
    }

    /// The job stopped by leaving the chat has no words to read, so the first
    /// Try again submits the recording as a new job.
    @Test func tryAgainAfterACancelledJobSubmitsANewOne() async throws {
        let transport = try remoteTransport()
        transport.statuses = [try VoiceSamples.mediaResult("status_running")]
        let subject = VoiceTranscriber(
            transport: transport, phone: FakePhoneRecognizer(), nowMs: { 1_750_000_000_000 },
            sleep: { _ in try await Task.sleep(for: .milliseconds(20)) })
        let job = try job()
        defer { try? FileManager.default.removeItem(at: job.recording.url.deletingLastPathComponent()) }
        let task = Task { try await subject.transcribe(job) }
        for _ in 0..<200 where !transport.methods().contains(VoiceWire.Method.status) {
            try await Task.sleep(for: .milliseconds(10))
        }
        task.cancel()
        _ = await task.result

        transport.statuses = [try VoiceSamples.mediaResult("status_done")]
        #expect(try await subject.transcribe(job) == "Please open the example project.")
        let ids = transport.params(of: VoiceWire.Method.submit).compactMap { $0["client_job_id"] as? String }
        try #require(ids.count == 2)
        #expect(ids[0] == "phone-voice-test" && ids[1] != ids[0])
    }

    /// The word list is fetched by agent and kept by version: the second
    /// fetch names the version held and keeps the list on `unchanged`.
    @Test func theWordListIsKeptByItsVersion() async throws {
        let transport = FakeVoiceTransport()
        let cache = VoiceWordListCache()
        let first = await cache.refresh(agentID: "example-agent", over: transport)
        let second = await cache.refresh(agentID: "example-agent", over: transport)
        #expect(first != nil && first == second)
        let sent = transport.params(of: VoiceWire.Method.contextForAgent)
        #expect(sent.count == 2)
        #expect(sent[0]["if_version"] == nil)
        #expect(sent[1]["if_version"] as? String == first?.version)
        #expect(sent.allSatisfy { $0["agent_id"] as? String == "example-agent" && $0["purpose"] as? String == "bias" })
    }
}
