import CryptoKit
import Foundation
import SubcFed

/// The calls a voice message makes to the computer, as one seam so the engine
/// choice, the upload and the polling can be tested with a stand-in.
///
/// `FedManagementClient` is the shipped implementation: the media calls go to
/// colliculus and the engine choice to the routing module
/// (`FedManagementClient.moduleOverrides`), and every body goes out exactly as
/// `VoiceWire` built it.
protocol VoiceMediaTransport: Sendable {
    /// One call; returns its result object as JSON.
    func voiceCall(_ method: String, params: [String: any Sendable]) async throws -> Data
    /// One mutation sent so a lost reply can be read back by its effect id
    /// (`ManagementClient.callTracked`).
    func voiceCallTracked(_ method: String, params: [String: any Sendable]) async throws -> ManagementTrackedReply
    /// The recorded outcome of a tracked call whose reply was lost.
    func voiceSettledOutcome(ofEffect effect: String, method: String, timeout: Duration) async throws -> Data
    /// The largest framed `media.upload_append` payload the computer's catalog
    /// accepts now. Read again before each piece, so a reconnect that brings a
    /// different limit is honoured.
    func voiceAppendPayloadLimit() async throws -> Int
    /// One framed `media.upload_append`: `params` is the head, `payload` the
    /// raw bytes, sent through the raw-payload path photo uploads use.
    func voiceAppend(params: [String: any Sendable], payload: Data) async throws -> Data
    /// False when this phone's grants or the computer's catalog don't expose
    /// `method` at all.
    func voiceOperationAvailable(_ method: String) async -> Bool
}

extension ManagementClient {
    /// The connection a voice message travels on: the computer's own
    /// connection, found under the wrappers a chat's client is built from.
    /// Home gives each chat a `SessionRouteClient`, sometimes around a
    /// `ModuleRoutedClient`. Voice operations go to colliculus on that same
    /// computer whatever the chat's route, so both wrappers are looked
    /// through. Nil for fixtures and stand-ins, and while the chat's route is
    /// still unknown.
    var voiceTransport: (any VoiceMediaTransport)? {
        if let direct = self as? any VoiceMediaTransport { return direct }
        if let routed = self as? ModuleRoutedClient { return routed.base.voiceTransport }
        if let gated = self as? SessionRouteClient { return gated.base?.voiceTransport }
        return nil
    }
}

/// The phone's own speech recognizer, on-device only, behind a seam for tests.
protocol VoicePhoneRecognizer: Sendable {
    /// Whether this phone can transcribe on the device for its language.
    var supportsOnDevice: Bool { get }
    /// The recognizer's locale as a BCP-47 language identifier.
    var language: String { get }
    func transcribe(_ url: URL, contextualStrings: [String]) async throws -> String
}

extension VoicePhoneRecognizer {
    /// Routing's candidate and requirement use the same recognizer locale.
    var languages: [String] { [language] }
}

/// Why a recording could not be turned into text: a code, never server text.
struct VoiceTranscriptionFailure: Error, Equatable {
    let code: String
    var reason: String? = nil
    var hasApprovalCard = false

    var serviceCause: VoiceServiceCause? {
        VoiceServiceCause.read(code: code, reason: reason, hasApprovalCard: hasApprovalCard)
    }

    static let noSpeech = Self(code: "no_speech")
    static let tooLarge = Self(code: "input_too_large")
    static let onDeviceUnavailable = Self(code: "on_device_unavailable")
    static let speechPermissionDenied = Self(code: "speech_permission_denied")
    static let timedOut = Self(code: "timed_out")
    static let unreadable = Self(code: "unreadable_reply")
}

/// What the message bar says when a recording could not become text. Chosen
/// from the failure's code and reason: a server's own message is never shown.
enum VoiceFailureWording {
    static let generic = "Couldn't turn the recording into text."
    static let speechPermission =
        "Speech recognition is off for Alfonso. You can turn it on in Settings."

    static func strip(for failure: VoiceTranscriptionFailure) -> VoiceStripState {
        let short: String
        switch failure.serviceCause {
        case .spendingLimit: short = "Spending limit reached."
        case .catalogWithdrawn: short = "AI model list no longer trusted."
        case .catalogUnchecked: short = "Couldn't check the AI model list."
        case .localOnly: short = "Your voice stays on your devices."
        case nil: return .failed(sentence: sentence(for: failure))
        }
        return .failed(sentence: short, accessibilitySentence: sentence(for: failure))
    }

    static func sentence(for failure: VoiceTranscriptionFailure) -> String {
        switch failure.serviceCause {
        case let .spendingLimit(hasApprovalCard):
            let sentence = "Not turned into text: a spending limit was reached."
            return hasApprovalCard ? sentence + " Approve the card, then try again." : sentence
        case .catalogWithdrawn:
            return "Not turned into text: CortexKit no longer trusts its list of AI models."
        case .catalogUnchecked:
            return "Not turned into text: CortexKit can't check its list of AI models right now. Try again in a moment."
        case .localOnly:
            return "Not turned into text: a setting keeps your voice on your devices."
        case nil:
            break
        }
        if failure.code == "no_route", failure.reason == "missing_capability" {
            return "No transcription engine can handle this recording."
        }
        return failure == .speechPermissionDenied ? speechPermission : generic
    }
}

/// Which engine turned a recording into text.
enum VoiceEngineUsed: Equatable {
    case phone
    case remote(model: String)
}

/// Turns one recording into text: asks routing which engine to use, then runs
/// the phone's recognizer or uploads the recording to colliculus and waits for
/// its job.
///
/// Mutations are exactly-once on the computer, so every retry repeats the same
/// ids: an upload keeps its upload id and offsets, and a submit keeps its
/// `client_job_id`. A submit refused because its decision expired is not
/// stored, so it is sent again under the same job id with a fresh decision.
final class VoiceTranscriber: @unchecked Sendable {
    fileprivate enum Recovery {
        case ready(clientJobID: String? = nil)
        case awaitingSubmit(clientJobID: String, model: String, effect: String?)
        case accepted(jobID: String, model: String)
    }

    struct Job: Sendable {
        let recording: VoiceRecording
        let durationMs: Int
        /// Minted once per attempt and reused by every retry within it.
        let clientJobID: String
        /// Colliculus binds the agent to the client job ID on submit, so a
        /// retry must use the recording's agent, not the chat open now.
        let agentID: String?
        let wordList: VoiceWordList?
        /// Read the chat's current policy before starting a new upload. A job
        /// without a live policy provider uses its recording-time policy.
        var livePrivacy: (@MainActor @Sendable () -> VoicePrivacy)? = nil
        /// Observed remote progress belongs to the recording, not to one press
        /// of Try again. A failed read does not authorize another submission.
        fileprivate let recovery = Mutex<Recovery>(.ready())
    }

    /// How long a lost reply is waited for before the call is treated as unknown.
    static let settleTimeout: Duration = .seconds(20)
    /// The framed-append ceiling the contract states (2 MiB); the catalog's
    /// live limit may only lower it.
    static let appendCeiling = 2_097_152
    static let pollInterval: Duration = .seconds(1)
    static let pollLimit = 300

    private let transport: (any VoiceMediaTransport)?
    private let phone: any VoicePhoneRecognizer
    private let nowMs: @Sendable () -> Int64
    private let sleep: @Sendable (Duration) async throws -> Void

    /// The engine the last successful transcription used; for tests.
    private(set) var lastEngine: VoiceEngineUsed?

    init(
        transport: (any VoiceMediaTransport)?,
        phone: any VoicePhoneRecognizer,
        nowMs: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) },
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.transport = transport
        self.phone = phone
        self.nowMs = nowMs
        self.sleep = sleep
    }

    static func newClientJobID() -> String { "phone-voice-\(UUID().uuidString.lowercased())" }

    func transcribe(_ job: Job) async throws -> String {
        try Task.checkCancellation()
        if let transport, let text = try await resumeRemoteJob(job, over: transport) { return text }
        let data: Data
        do { data = try Data(contentsOf: job.recording.url) } catch {
            throw VoiceTranscriptionFailure(code: "recording_missing")
        }
        guard data.count <= VoiceWire.maximumBytes else { throw VoiceTranscriptionFailure.tooLarge }
        let facts = VoiceAudioFacts(
            mime: VoiceWire.mime, bytes: data.count,
            sha256: SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined())

        guard let transport else { return try await onPhone(job) }
        let recordingPrivacy = job.wordList?.privacy ?? .localOnly
        let livePrivacy = await job.livePrivacy?() ?? recordingPrivacy
        let privacy: VoicePrivacy = recordingPrivacy == .remoteAllowed && livePrivacy == .remoteAllowed
            ? .remoteAllowed : .localOnly
        let clientJobID = job.recovery.withLock { recovery in
            if case let .ready(id) = recovery { return id ?? job.clientJobID }
            return job.clientJobID
        }
        // The upload starts while routing chooses, when the agent's setting
        // lets the recording leave the phone; it is abandoned (never
        // committed) if the phone's engine is chosen.
        let upload: Task<String, any Error>? = privacy == .remoteAllowed
            ? Task { try await Self.upload(data, facts: facts, over: transport) }
            : nil
        return try await withTaskCancellationHandler {
            defer { upload?.cancel() }
            return try await transcribe(job, clientJobID: clientJobID, privacy: privacy, facts: facts,
                                        upload: upload, over: transport)
        } onCancel: {
            upload?.cancel()
        }
    }

    private func transcribe(_ job: Job, clientJobID: String, privacy: VoicePrivacy, facts: VoiceAudioFacts,
                            upload: Task<String, any Error>?, over transport: any VoiceMediaTransport) async throws -> String {
        var submitStarted = false
        do {
            guard var choice = try await chooseEngine(job, privacy: privacy, over: transport) else {
                upload?.cancel()
                try Task.checkCancellation()
                return try await onPhone(job)
            }
            try Task.checkCancellation()
            guard !choice.callerLocal, let upload else {
                upload?.cancel()
                return try await onPhone(job)
            }
            let objectID = try await upload.value

            var committed = false
            var reselected = false
            while true {
                try Task.checkCancellation()
                if choice.hasExpired(atMs: nowMs()) {
                    guard let fresh = try await chooseEngine(job, privacy: privacy, over: transport) else {
                        return try await onPhone(job)
                    }
                    if fresh.callerLocal { return try await onPhone(job) }
                    choice = fresh
                }
                if !committed {
                    try Task.checkCancellation()
                    try await Self.commitUpload(objectID, facts: facts, over: transport)
                    committed = true
                }
                let params = VoiceWire.submitParams(
                    clientJobID: clientJobID, model: choice.model, decisionID: choice.decisionID,
                    objectID: objectID, audio: facts, wordList: job.wordList, agentID: job.agentID)
                let model = choice.model
                let jobID: String
                do {
                    try Task.checkCancellation()
                    submitStarted = true
                    jobID = try VoiceWire.jobID(try await Self.trackedCall(VoiceWire.Method.submit, params,
                        over: transport, recordEffect: { effect in
                            job.recovery.withLock { $0 = .awaitingSubmit(clientJobID: clientJobID, model: model, effect: effect) }
                        }, recordUnsent: {
                            job.recovery.withLock { $0 = .ready(clientJobID: clientJobID) }
                        }))
                } catch let refusal as VoiceRefusal
                    where Self.refusedBeforeSubmit(refusal) {
                    job.recovery.withLock { $0 = .ready(clientJobID: clientJobID) }
                    // The setting became stricter meanwhile, and the
                    // recording may still be turned into text here.
                    if refusal.serviceCause == .localOnly { return try await onPhone(job) }
                    if case .spendingLimit = refusal.serviceCause {
                        throw VoiceTranscriptionFailure(code: refusal.code, hasApprovalCard: refusal.cardID != nil)
                    }
                    if refusal.serviceCause != nil {
                        throw VoiceTranscriptionFailure(code: refusal.code, reason: refusal.reason)
                    }
                    guard refusal.routingCode == "unknown_decision", !reselected else {
                        throw VoiceTranscriptionFailure(code: refusal.code)
                    }
                    // Routing no longer knows the decision: it expired between the
                    // choice and the submit. Nothing was stored for this job id, so
                    // choose again and submit the same job.
                    reselected = true
                    guard let fresh = try await chooseEngine(job, privacy: privacy, over: transport) else {
                        return try await onPhone(job)
                    }
                    if fresh.callerLocal { return try await onPhone(job) }
                    choice = fresh
                    continue
                } catch let refusal as VoiceRefusal {
                    throw VoiceTranscriptionFailure(code: refusal.code)
                } catch {
                    if error.provedNotSent { job.recovery.withLock { $0 = .ready(clientJobID: clientJobID) } }
                    throw error
                }
                job.recovery.withLock { $0 = .accepted(jobID: jobID, model: model) }
                return try await readRemoteJob(job, jobID: jobID, model: model, over: transport)
            }
        } catch {
            // Before submission, a lost connection cannot have started remote
            // transcription. After submission, even a lost answer may mean the
            // job is running, so the phone must not transcribe it again.
            if !submitStarted, Self.canUsePhoneBeforeSubmit(error) {
                upload?.cancel()
                return try await onPhone(job)
            }
            throw error
        }
    }

    /// Routing and service restrictions refuse submission before the job is stored.
    /// If the response is missing or unreadable, the job may already be stored.
    private static func refusedBeforeSubmit(_ refusal: VoiceRefusal) -> Bool {
        refusal.code == "routing_refused" || refusal.serviceCause != nil
    }

    private func resumeRemoteJob(_ job: Job, over transport: any VoiceMediaTransport) async throws -> String? {
        switch job.recovery.withLock({ $0 }) {
        case .ready:
            return nil
        case let .accepted(jobID, model):
            return try await readRemoteJob(job, jobID: jobID, model: model, over: transport)
        case let .awaitingSubmit(clientJobID, model, effect):
            guard let effect else { throw VoiceTranscriptionFailure(code: "outcome_unknown") }
            let reply: Data
            do {
                reply = try await transport.voiceSettledOutcome(ofEffect: effect, method: VoiceWire.Method.submit,
                                                                 timeout: Self.settleTimeout)
            } catch {
                if error.provedNotSent || Self.refusal(from: error).map(Self.refusedBeforeSubmit) == true {
                    job.recovery.withLock { $0 = .ready(clientJobID: clientJobID) }
                    return nil
                }
                throw error
            }
            let jobID = try VoiceWire.jobID(reply)
            job.recovery.withLock { $0 = .accepted(jobID: jobID, model: model) }
            return try await readRemoteJob(job, jobID: jobID, model: model, over: transport)
        }
    }

    private func readRemoteJob(_ job: Job, jobID: String, model: String,
                               over transport: any VoiceMediaTransport) async throws -> String {
        let text = try await poll(jobID: jobID, over: transport) {
            job.recovery.withLock { $0 = .ready(clientJobID: Self.newClientJobID()) }
        }
        lastEngine = .remote(model: model)
        return text
    }

    // MARK: Engine choice

    /// Routing's choice, or nil when routing isn't exposed to this phone (the
    /// simulator, or a computer without routing), which means the phone's
    /// engine.
    private func chooseEngine(
        _ job: Job, privacy: VoicePrivacy, over transport: any VoiceMediaTransport
    ) async throws -> VoiceEngineChoice? {
        guard await transport.voiceOperationAvailable(VoiceWire.Method.select) else { return nil }
        let phoneEngine = phone.supportsOnDevice
            ? VoiceWire.PhoneEngine(languages: phone.languages, maxDurationMs: VoiceRecorder.maximumDurationMs)
            : nil
        let params = VoiceWire.selectParams(
            privacy: privacy, durationMs: job.durationMs, language: phone.language, phoneEngine: phoneEngine,
            wordList: job.wordList)
        do {
            return try VoiceWire.engineChoice(try await RoutingRetry.run(sleep: sleep) {
                try await tracked(VoiceWire.Method.select, params, over: transport)
            })
        } catch let refusal as VoiceRefusal {
            if Self.notExposedCodes.contains(refusal.code) { return nil }
            throw VoiceTranscriptionFailure(code: refusal.code, reason: refusal.reason)
        } catch let error where Self.isNotExposed(error) {
            return nil
        }
    }

    /// Refusals that mean the call isn't offered to this phone at all.
    static let notExposedCodes: Set<String> = ["unknown_module", "target_unavailable", "unauthorized", "forbidden"]

    static func isNotExposed(_ error: any Error) -> Bool {
        if case .catalogTargetUnavailable? = error.unwrappingUndispatched as? FedFailure { return true }
        if let tracked = error as? ManagementTrackedCallError { return isNotExposed(tracked.underlying) }
        return false
    }

    // MARK: Phone engine

    private func onPhone(_ job: Job) async throws -> String {
        guard phone.supportsOnDevice else { throw VoiceTranscriptionFailure.onDeviceUnavailable }
        let text = try await phone.transcribe(
            job.recording.url, contextualStrings: job.wordList?.contextualStrings() ?? [])
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw VoiceTranscriptionFailure.noSpeech
        }
        lastEngine = .phone
        return text
    }

    // MARK: Remote engine

    /// Stages the recording while routing chooses; only a remote choice commits it.
    static func upload(_ data: Data, facts: VoiceAudioFacts, over transport: any VoiceMediaTransport) async throws -> String {
        try Task.checkCancellation()
        let uploadID = try VoiceWire.uploadID(
            try await trackedCall(VoiceWire.Method.uploadBegin, VoiceWire.uploadBeginParams(facts), over: transport))
        var offset = 0
        var uncertain = 0
        while offset < data.count {
            try Task.checkCancellation()
            let limit = try await transport.voiceAppendPayloadLimit()
            let piece = min(limit, appendCeiling)
            guard piece > 0 else { throw VoiceTranscriptionFailure(code: "upload_unavailable") }
            let end = min(offset + piece, data.count)
            do {
                try Task.checkCancellation()
                let reply = try await transport.voiceAppend(
                    params: VoiceWire.uploadAppendParams(uploadID: uploadID, offset: offset),
                    payload: data.subdata(in: offset..<end))
                // `received` is how much of the upload the computer holds, so
                // the next piece starts there.
                let received = min(try VoiceWire.received(reply), data.count)
                guard received > offset else { throw VoiceTranscriptionFailure(code: "upload_stalled") }
                offset = received
            } catch {
                if error.isCancellation { throw CancellationError() }
                if let refusal = refusal(from: error) { throw VoiceTranscriptionFailure(code: refusal.code) }
                // The piece's fate is unknown: ask how much arrived and carry
                // on from there under the same upload id.
                uncertain += 1
                guard uncertain <= 3 else { throw VoiceTranscriptionFailure(code: "upload_failed") }
                let status = try await transport.voiceCall(
                    VoiceWire.Method.uploadStatus, params: VoiceWire.uploadParams(uploadID: uploadID))
                offset = min(try VoiceWire.received(status), data.count)
            }
        }
        return uploadID
    }

    private static func commitUpload(
        _ uploadID: String, facts: VoiceAudioFacts, over transport: any VoiceMediaTransport
    ) async throws {
        let committed = try VoiceWire.committed(
            try await trackedCall(VoiceWire.Method.uploadCommit, VoiceWire.uploadParams(uploadID: uploadID), over: transport))
        guard committed == facts else { throw VoiceTranscriptionFailure(code: "upload_mismatch") }
    }

    private static func canUsePhoneBeforeSubmit(_ error: any Error) -> Bool {
        guard !error.isCancellation, !Task.isCancelled else { return false }
        if let tracked = error as? ManagementTrackedCallError { return canUsePhoneBeforeSubmit(tracked.underlying) }
        guard refusal(from: error) == nil else { return false }
        if error.provedNotSent { return true }
        switch error.unwrappingUndispatched as? FedFailure {
        case .noEligibleCandidates?, .allCandidatesFailed?, .candidateRejected?,
             .candidateTimedOut?, .disconnected?, .suspended?:
            return true
        default:
            break
        }
        guard let connection = error.unwrappingUndispatched as? URLError else { return false }
        switch connection.code {
        case .notConnectedToInternet, .cannotFindHost, .cannotConnectToHost,
             .networkConnectionLost, .timedOut, .dnsLookupFailed:
            return true
        default:
            return false
        }
    }

    private func poll(jobID: String, over transport: any VoiceMediaTransport, didEnd: () -> Void) async throws -> String {
        do {
            for _ in 0..<Self.pollLimit {
                let status = try VoiceWire.jobStatus(try await Self.plainCall(
                    VoiceWire.Method.status, VoiceWire.jobParams(jobID: jobID), over: transport))
                switch status {
                case .queued, .running:
                    try await sleep(Self.pollInterval)
                case .done:
                    let transcript = try VoiceWire.transcript(try await Self.plainCall(
                        VoiceWire.Method.result, VoiceWire.jobParams(jobID: jobID), over: transport))
                    guard !transcript.noSpeech,
                          !transcript.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    else { didEnd(); throw VoiceTranscriptionFailure.noSpeech }
                    return transcript.text
                case let .failed(code, reason):
                    didEnd()
                    let cause = VoiceServiceCause.read(code: code, reason: reason)
                    throw VoiceTranscriptionFailure(code: code, reason: cause == nil ? nil : reason)
                }
            }
            throw VoiceTranscriptionFailure.timedOut
        } catch {
            if error.isCancellation || Task.isCancelled {
                // The person cancelled or left the chat while the job ran:
                // stop it, so it doesn't keep spending on an answer nobody
                // will read. Try again then needs a new job, not this one.
                didEnd()
                Task.detached {
                    _ = try? await transport.voiceCallTracked(
                        VoiceWire.Method.cancel, params: VoiceWire.jobParams(jobID: jobID))
                }
                throw CancellationError()
            }
            throw error
        }
    }

    // MARK: Calls

    private func tracked(_ method: String, _ params: [String: any Sendable], over transport: any VoiceMediaTransport) async throws -> Data {
        try await Self.trackedCall(method, params, over: transport)
    }

    /// One tracked call. A lost reply is read back by its effect id, never
    /// sent under new ids; a call proved never sent is repeated once as built.
    static func trackedCall(
        _ method: String, _ params: [String: any Sendable], over transport: any VoiceMediaTransport,
        recordEffect: (@Sendable (String?) -> Void)? = nil,
        recordUnsent: (@Sendable () -> Void)? = nil
    ) async throws -> Data {
        func provedNotSent(_ error: any Error) -> Bool {
            // Classify before reducing a transport refusal to the code shown
            // by the voice UI. That reduction drops evidence about delivery.
            guard error.provedNotSent else { return false }
            recordUnsent?()
            return true
        }
        var repeated = false
        while true {
            recordEffect?(nil)
            do {
                let reply = try await transport.voiceCallTracked(method, params: params)
                recordEffect?(reply.effect)
                return reply.body
            } catch let tracked as ManagementTrackedCallError {
                if let refusal = refusal(from: tracked.underlying) {
                    _ = provedNotSent(tracked.underlying)
                    throw refusal
                }
                if let effect = tracked.lostReplyEffect {
                    recordEffect?(effect)
                    do {
                        return try await transport.voiceSettledOutcome(
                            ofEffect: effect, method: method, timeout: settleTimeout)
                    } catch {
                        let unsent = provedNotSent(error)
                        if let refusal = refusal(from: error) { throw refusal }
                        if unsent, !repeated { repeated = true; continue }
                        throw error
                    }
                }
                if provedNotSent(tracked.underlying), !repeated { repeated = true; continue }
                throw tracked.underlying
            } catch {
                _ = provedNotSent(error)
                if let refusal = refusal(from: error) { throw refusal }
                throw error
            }
        }
    }

    static func plainCall(
        _ method: String, _ params: [String: any Sendable], over transport: any VoiceMediaTransport
    ) async throws -> Data {
        do {
            return try await transport.voiceCall(method, params: params)
        } catch {
            if let refusal = refusal(from: error) { throw refusal }
            throw error
        }
    }

    /// The computer's coded refusal inside a transport error, when there is one.
    static func refusal(from error: any Error) -> VoiceRefusal? {
        if let refusal = error as? VoiceRefusal { return refusal }
        if let tracked = error as? ManagementTrackedCallError { return refusal(from: tracked.underlying) }
        guard let code = error.managementCode else { return nil }
        var refusal = VoiceRefusal(code: code)
        if case let .object(detail)? = error.managementDetail {
            if case let .string(routing)? = detail["routing_code"] { refusal.routingCode = routing }
            if case let .string(reason)? = detail["reason"] { refusal.reason = reason }
            if case let .integer(milliseconds)? = detail["retry_after_ms"] { refusal.retryAfterMs = Int(clamping: milliseconds) }
            if code == VoiceRefusal.spendingLimitCode, case let .string(cardID)? = detail["card_id"] {
                refusal.cardID = cardID
            }
        }
        return refusal
    }
}
