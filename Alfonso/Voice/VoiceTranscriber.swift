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
    /// The code of the language that an engine has heard and doesn't know.
    var language: String? = nil
    /// The computer's own reason. The message bar and its card only say it.
    var told: RefusalReason? = nil

    /// The failure without the computer's reason, to compare it with a known one: whether another engine tries goes by the code.
    var untold: Self {
        var failure = self
        failure.told = nil
        return failure
    }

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
    static let generic = String(localized: .Voice.voiceGeneric)
    static let speechPermission = String(localized: .Voice.voiceSpeechOff)

    static func strip(for failure: VoiceTranscriptionFailure) -> VoiceStripState {
        let short: String
        switch failure.serviceCause {
        case .spendingLimit: short = String(localized: .Voice.voiceSpendingLimit)
        case .catalogWithdrawn: short = String(localized: .Voice.voiceModelListWithdrawn)
        case .catalogUnchecked: short = String(localized: .Voice.voiceModelListUnchecked)
        case .localOnly: short = String(localized: .Voice.voiceStaysOnDevices)
        case nil:
            guard failure.code == languageNotSupported else { return .failed(sentence: sentence(for: failure), told: failure.told) }
            short = String(localized: .Voice.voiceLanguageUnknown(language: languageName(failure)))
        }
        return .failed(sentence: short, accessibilitySentence: sentence(for: failure), told: failure.told)
    }

    static func sentence(for failure: VoiceTranscriptionFailure) -> String {
        switch failure.serviceCause {
        case let .spendingLimit(hasApprovalCard):
            return hasApprovalCard ? String(localized: .Voice.voiceSpokenSpendCard) : String(localized: .Voice.voiceSpokenSpend)
        case .catalogWithdrawn:
            return String(localized: .Voice.voiceSpokenWithdrawn)
        case .catalogUnchecked:
            return String(localized: .Voice.voiceSpokenUnchecked)
        case .localOnly:
            return String(localized: .Voice.voiceSpokenStaysOnDevices)
        case nil:
            break
        }
        if failure.code == "no_route", failure.reason == "missing_capability" {
            return String(localized: .Voice.voiceNoEngineForThis)
        }
        if failure.code == languageNotSupported {
            return String(localized: .Voice.voiceSpokenLanguageUnknown(language: languageName(failure)))
        }
        return failure.untold == .speechPermissionDenied ? speechPermission : generic
    }

    private static let languageNotSupported = "language_not_supported"

    /// Nil when the engine didn't say which language it heard, or iOS has no name for its code.
    private static func languageName(_ failure: VoiceTranscriptionFailure) -> String? {
        failure.language.flatMap { Locale.current.localizedString(forLanguageCode: $0) }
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
/// The Fonso's computer is asked first. If the person wants voice messages
/// turned into text on a computer and that one has no engine for it, the other
/// connected computers are asked (`otherComputers`), and only an engine that
/// runs on such a computer itself counts. When an engine on a computer fails,
/// the Fonso's computer chooses once more without it. After an online engine
/// nothing is tried again before the person says so: it can cost money.
///
/// Mutations are exactly-once on the computer, so every retry repeats the same
/// ids: an upload keeps its upload id and offsets, and a submit keeps its
/// `client_job_id`. A submit refused because its decision expired is not
/// stored, so it is sent again under the same job id with a fresh decision.
final class VoiceTranscriber: @unchecked Sendable {
    fileprivate enum Recovery {
        case ready(clientJobID: String? = nil)
        case awaitingSubmit(clientJobID: String, place: Place, effect: String?)
        case accepted(jobID: String, place: Place)
    }

    /// A computer and the engine that its routing chose. The choice counts only there.
    fileprivate struct Place: Sendable {
        let transport: any VoiceMediaTransport
        /// Whether it's the Fonso's own computer.
        let isOwn: Bool
        var choice: VoiceEngineChoice
    }

    /// An engine on a computer couldn't turn the recording into text, so another one may try.
    private struct EngineOnComputerFailed: Error {
        let engine: String
        let reason: VoiceTranscriptionFailure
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
        fileprivate let recovery = LockedValue<Recovery>(.ready())
    }

    /// How long a lost reply is waited for before the call is treated as unknown.
    static let settleTimeout: Duration = .seconds(20)
    /// The framed-append ceiling the contract states (2 MiB); the catalog's
    /// live limit may only lower it.
    static let appendCeiling = 2_097_152
    static let pollInterval: Duration = .seconds(1)
    static let pollLimit = 300
    /// How long the other computers are waited for. One that's away or slow to answer isn't worth the person's time.
    static let otherComputersLimit: Duration = .seconds(3)

    private let transport: (any VoiceMediaTransport)?
    private let otherComputers: @Sendable () async -> [any VoiceMediaTransport]
    private let phone: any VoicePhoneRecognizer
    private let nowMs: @Sendable () -> Int64
    private let sleep: @Sendable (Duration) async throws -> Void

    /// The engine the last successful transcription used; for tests.
    private(set) var lastEngine: VoiceEngineUsed?

    init(
        transport: (any VoiceMediaTransport)?,
        phone: any VoicePhoneRecognizer,
        otherComputers: (@Sendable () async -> [any VoiceMediaTransport])? = nil,
        nowMs: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) },
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.transport = transport
        self.otherComputers = otherComputers ?? { await VoiceComputers.connected(besides: transport) }
        self.phone = phone
        self.nowMs = nowMs
        self.sleep = sleep
    }

    static func newClientJobID() -> String { "phone-voice-\(UUID().uuidString.lowercased())" }

    /// Tells the Fonso's computer that a recording has begun, so that its engine is loaded by the time the recording ends. It names no
    /// engine, because routing chooses one only then. Whatever comes of it, the recording goes its usual way.
    func prepare() async {
        guard let transport, await transport.voiceOperationAvailable(VoiceWire.Method.prepare) else { return }
        _ = try? await transport.voiceCall(VoiceWire.Method.prepare, params: ["kind": VoiceWire.kind])
    }

    func transcribe(_ job: Job) async throws -> String {
        try Task.checkCancellation()
        do {
            return try await attempt(job)
        } catch let first as EngineOnComputerFailed {
            do {
                return try await attempt(job, excluding: first.engine)
            } catch {
                if error.isCancellation || Task.isCancelled { throw error }
                // The first reason is the one that the person can do something about, such as another language.
                throw first.reason
            }
        }
    }

    private func attempt(_ job: Job, excluding: String? = nil) async throws -> String {
        if let text = try await resumeRemoteJob(job) { return text }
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
        // The upload starts while routing chooses, when the agent's setting
        // lets the recording go to an online engine; it is abandoned (never
        // committed) if the phone's engine or another computer is chosen.
        let upload: Task<String, any Error>? = privacy == .remoteAllowed
            ? Task { try await Self.upload(data, facts: facts, over: transport) }
            : nil
        return try await withTaskCancellationHandler {
            defer { upload?.cancel() }
            return try await transcribe(job, data: data, facts: facts, privacy: privacy, excluding: excluding,
                                        upload: upload, over: transport)
        } onCancel: {
            upload?.cancel()
        }
    }

    private func transcribe(_ job: Job, data: Data, facts: VoiceAudioFacts, privacy: VoicePrivacy, excluding: String?,
                            upload: Task<String, any Error>?, over transport: any VoiceMediaTransport) async throws -> String {
        let clientJobID = job.recovery.withLock { recovery in
            if case let .ready(id) = recovery { return id ?? job.clientJobID }
            return job.clientJobID
        }
        var submitStarted = false
        var chosen: Place?
        do {
            chosen = try await choosePlace(job, privacy: privacy, excluding: excluding, over: transport)
            try Task.checkCancellation()
            guard var place = chosen, Self.takesRecording(place.choice, privacy: privacy) else {
                upload?.cancel()
                return try await onPhone(job)
            }
            let objectID: String
            if place.isOwn, let upload {
                objectID = try await upload.value
            } else {
                upload?.cancel()
                objectID = try await Self.upload(data, facts: facts, over: place.transport)
            }

            var committed = false
            var reselected = false
            while true {
                try Task.checkCancellation()
                if place.choice.hasExpired(atMs: nowMs()) {
                    guard let fresh = try await chooseAgain(job, at: place, privacy: privacy, excluding: excluding) else {
                        return try await onPhone(job)
                    }
                    place.choice = fresh
                }
                if !committed {
                    try Task.checkCancellation()
                    try await Self.commitUpload(objectID, facts: facts, over: place.transport)
                    committed = true
                }
                let params = VoiceWire.submitParams(
                    clientJobID: clientJobID, model: place.choice.model, decisionID: place.choice.decisionID,
                    objectID: objectID, audio: facts, wordList: job.wordList, agentID: job.agentID)
                let submittedTo = place
                let jobID: String
                do {
                    try Task.checkCancellation()
                    submitStarted = true
                    jobID = try VoiceWire.jobID(try await Self.trackedCall(VoiceWire.Method.submit, params,
                        over: place.transport, recordEffect: { effect in
                            job.recovery.withLock { $0 = .awaitingSubmit(clientJobID: clientJobID, place: submittedTo, effect: effect) }
                        }, recordUnsent: {
                            job.recovery.withLock { $0 = .ready(clientJobID: clientJobID) }
                        }))
                } catch let refusal as VoiceRefusal
                    where Self.refusedBeforeSubmit(refusal) {
                    job.recovery.withLock { $0 = .ready(clientJobID: clientJobID) }
                    // The setting became stricter meanwhile, and the
                    // recording may still be turned into text here.
                    if refusal.serviceCause == .localOnly {
                        do { return try await onPhone(job) } catch var failure as VoiceTranscriptionFailure
                            where failure == .onDeviceUnavailable {
                            failure.told = refusal.told
                            throw failure
                        }
                    }
                    if case .spendingLimit = refusal.serviceCause {
                        throw VoiceTranscriptionFailure(code: refusal.code, hasApprovalCard: refusal.cardID != nil, told: refusal.told)
                    }
                    if refusal.serviceCause != nil {
                        throw VoiceTranscriptionFailure(code: refusal.code, reason: refusal.reason, told: refusal.told)
                    }
                    guard refusal.routingCode == "unknown_decision", !reselected else {
                        throw VoiceTranscriptionFailure(code: refusal.code, told: refusal.told)
                    }
                    // Routing no longer knows the decision: it expired between the
                    // choice and the submit. Nothing was stored for this job id, so
                    // choose again and submit the same job.
                    reselected = true
                    guard let fresh = try await chooseAgain(job, at: place, privacy: privacy, excluding: excluding) else {
                        return try await onPhone(job)
                    }
                    place.choice = fresh
                    continue
                } catch let refusal as VoiceRefusal {
                    if place.choice.runsOnComputer {
                        // For example, the model was removed since the choice. Nothing was stored, so another engine may take it.
                        job.recovery.withLock { $0 = .ready(clientJobID: Self.newClientJobID()) }
                        throw EngineOnComputerFailed(engine: place.choice.name, reason: VoiceTranscriptionFailure(
                            code: refusal.code, language: refusal.language, told: refusal.told))
                    }
                    throw VoiceTranscriptionFailure(code: refusal.code, told: refusal.told)
                } catch {
                    if error.provedNotSent { job.recovery.withLock { $0 = .ready(clientJobID: clientJobID) } }
                    throw error
                }
                job.recovery.withLock { $0 = .accepted(jobID: jobID, place: submittedTo) }
                return try await readRemoteJob(job, jobID: jobID, at: submittedTo)
            }
        } catch {
            // Before submission, a lost connection cannot have started remote
            // transcription. After submission, even a lost answer may mean the
            // job is running, so the phone must not transcribe it again.
            guard !submitStarted, !error.isCancellation, !Task.isCancelled else { throw error }
            if chosen?.isOwn != false, Self.canUsePhoneBeforeSubmit(error) {
                upload?.cancel()
                return try await onPhone(job)
            }
            if let chosen, chosen.choice.runsOnComputer, !(error is EngineOnComputerFailed) {
                throw EngineOnComputerFailed(engine: chosen.choice.name,
                                             reason: error as? VoiceTranscriptionFailure ?? .init(code: "transport"))
            }
            throw error
        }
    }

    /// Whether the recording may go to the computer that made this choice: for an engine on that computer, or, where the Fonso's
    /// setting allows it, for an online one.
    private static func takesRecording(_ choice: VoiceEngineChoice, privacy: VoicePrivacy) -> Bool {
        !choice.callerLocal && (choice.local || privacy == .remoteAllowed)
    }

    /// Routing and service restrictions refuse submission before the job is stored.
    /// If the response is missing or unreadable, the job may already be stored.
    private static func refusedBeforeSubmit(_ refusal: VoiceRefusal) -> Bool {
        refusal.code == "routing_refused" || refusal.serviceCause != nil
    }

    private func resumeRemoteJob(_ job: Job) async throws -> String? {
        switch job.recovery.withLock({ $0 }) {
        case .ready:
            return nil
        case let .accepted(jobID, place):
            return try await readRemoteJob(job, jobID: jobID, at: place)
        case let .awaitingSubmit(clientJobID, place, effect):
            guard let effect else { throw VoiceTranscriptionFailure(code: "outcome_unknown") }
            let reply: Data
            do {
                reply = try await place.transport.voiceSettledOutcome(
                    ofEffect: effect, method: VoiceWire.Method.submit, timeout: Self.settleTimeout)
            } catch {
                if error.provedNotSent || Self.refusal(from: error).map(Self.refusedBeforeSubmit) == true {
                    job.recovery.withLock { $0 = .ready(clientJobID: clientJobID) }
                    return nil
                }
                throw error
            }
            let jobID = try VoiceWire.jobID(reply)
            job.recovery.withLock { $0 = .accepted(jobID: jobID, place: place) }
            return try await readRemoteJob(job, jobID: jobID, at: place)
        }
    }

    private func readRemoteJob(_ job: Job, jobID: String, at place: Place) async throws -> String {
        let didEnd = { job.recovery.withLock { $0 = .ready(clientJobID: Self.newClientJobID()) } }
        let text: String
        do {
            text = try await poll(jobID: jobID, over: place.transport, didEnd: didEnd)
        } catch let failure as VoiceTranscriptionFailure where place.choice.runsOnComputer && failure.untold != .noSpeech {
            if failure.untold == .timedOut {
                didEnd()
                Self.cancel(jobID, over: place.transport)
            }
            throw EngineOnComputerFailed(engine: place.choice.name, reason: failure)
        }
        lastEngine = .remote(model: place.choice.model)
        return text
    }

    // MARK: Engine choice

    /// Where the recording is turned into text, or nil when routing isn't
    /// exposed to this phone, which means the phone's engine.
    private func choosePlace(
        _ job: Job, privacy: VoicePrivacy, excluding: String?, over transport: any VoiceMediaTransport
    ) async throws -> Place? {
        // After a failed engine the Fonso's computer chooses alone: the same
        // engine on another computer would fail in the same way.
        let mayAskOthers = excluding == nil && job.wordList?.order == .localFirst
        let own: VoiceEngineChoice?
        do {
            own = try await chooseEngine(job, privacy: privacy, excluding: excluding, over: transport)
        } catch let failure as VoiceTranscriptionFailure where failure.code == "no_route" && mayAskOthers {
            if let place = await placeOnAnotherComputer(job, privacy: privacy) { return place }
            throw failure
        }
        guard let own else { return nil }
        if !own.runsOnComputer, mayAskOthers, let place = await placeOnAnotherComputer(job, privacy: privacy) { return place }
        return Place(transport: transport, isOwn: true, choice: own)
    }

    /// The first of the other connected computers that has an engine of its own for the recording. They get no offer of the phone's
    /// recognizer, or its choice would look like one of theirs. An online engine doesn't count: whose money that costs is for the
    /// Fonso's computer to say. A choice that isn't used costs nothing and lapses.
    private func placeOnAnotherComputer(_ job: Job, privacy: VoicePrivacy) async -> Place? {
        let computers = await otherComputers()
        guard !computers.isEmpty else { return nil }
        let (answers, answered) = AsyncStream<Place?>.makeStream()
        for computer in computers {
            // Runs to its end even once another computer is taken: a call that is cut off holds up that computer's next ones.
            Task {
                let choice = try? await self.chooseEngine(job, privacy: privacy, offersPhone: false, over: computer)
                let place = choice.flatMap { $0.runsOnComputer ? Place(transport: computer, isOwn: false, choice: $0) : nil }
                answered.yield(place)
            }
        }
        let limit = Task { [sleep] in
            try? await sleep(Self.otherComputersLimit)
            answered.finish()
        }
        defer {
            limit.cancel()
            answered.finish()
        }
        var open = computers.count
        for await place in answers {
            if let place { return place }
            open -= 1
            if open == 0 { return nil }
        }
        return nil
    }

    /// A new decision for the same place, once the first can't be used any more, or nil when the phone has to do it.
    private func chooseAgain(_ job: Job, at place: Place, privacy: VoicePrivacy, excluding: String?) async throws -> VoiceEngineChoice? {
        let fresh = try await chooseEngine(job, privacy: privacy, excluding: excluding, offersPhone: place.isOwn, over: place.transport)
        if place.isOwn { return fresh.flatMap { Self.takesRecording($0, privacy: privacy) ? $0 : nil } }
        guard let fresh, fresh.runsOnComputer else {
            throw EngineOnComputerFailed(engine: place.choice.name, reason: .init(code: "engine_unavailable"))
        }
        return fresh
    }

    /// Routing's choice, or nil when routing isn't exposed to this phone (the
    /// simulator, or a computer without routing), which means the phone's
    /// engine.
    private func chooseEngine(
        _ job: Job, privacy: VoicePrivacy, excluding: String? = nil, offersPhone: Bool = true,
        over transport: any VoiceMediaTransport
    ) async throws -> VoiceEngineChoice? {
        guard await transport.voiceOperationAvailable(VoiceWire.Method.select) else { return nil }
        let phoneEngine = offersPhone && phone.supportsOnDevice
            ? VoiceWire.PhoneEngine(languages: phone.languages, maxDurationMs: VoiceRecorder.maximumDurationMs)
            : nil
        let params = VoiceWire.selectParams(
            privacy: privacy, durationMs: job.durationMs, phoneEngine: phoneEngine, wordList: job.wordList, excluding: excluding)
        do {
            let choice = try VoiceWire.engineChoice(try await RoutingRetry.run(sleep: sleep) {
                try await tracked(VoiceWire.Method.select, params, over: transport)
            })
            // Only Voice and Media takes a recording. Its engines on the computer come from the Local AI Engine, but under its own name.
            guard choice.callerLocal || choice.module == nil || choice.module == VoiceWire.mediaModule else {
                throw VoiceTranscriptionFailure(code: "no_route", reason: "missing_capability")
            }
            return choice
        } catch let refusal as VoiceRefusal {
            if Self.notExposedCodes.contains(refusal.code) { return nil }
            throw VoiceTranscriptionFailure(code: refusal.code, reason: refusal.reason, told: refusal.told)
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
                if let refusal = refusal(from: error) { throw VoiceTranscriptionFailure(code: refusal.code, told: refusal.told) }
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
                case let .failed(code, reason, language, told):
                    didEnd()
                    let cause = VoiceServiceCause.read(code: code, reason: reason)
                    throw VoiceTranscriptionFailure(code: code, reason: cause == nil ? nil : reason, language: language, told: told)
                }
            }
            throw VoiceTranscriptionFailure.timedOut
        } catch {
            if error.isCancellation || Task.isCancelled {
                // The person cancelled or left the chat while the job ran:
                // stop it, so it doesn't keep spending on an answer nobody
                // will read. Try again then needs a new job, not this one.
                didEnd()
                Self.cancel(jobID, over: transport)
                throw CancellationError()
            }
            throw error
        }
    }

    private static func cancel(_ jobID: String, over transport: any VoiceMediaTransport) {
        Task.detached {
            _ = try? await transport.voiceCallTracked(VoiceWire.Method.cancel, params: VoiceWire.jobParams(jobID: jobID))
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
        var refusal = VoiceRefusal(code: code, told: RefusalReason(error, from: VoiceWire.mediaModule))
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
