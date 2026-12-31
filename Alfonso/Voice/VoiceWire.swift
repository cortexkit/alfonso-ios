import Foundation

/// The wire vocabulary of a voice message: the agent's word list and the media
/// calls colliculus serves, and the engine choice the routing module serves.
///
/// Request bodies are built here and nowhere else, so the tests can compare
/// them with the producers' samples key by key, and replies are decoded here
/// from the shapes those samples show.
enum VoiceWire {
    /// The consumer the phone names when it asks routing for an engine. One
    /// constant, because routing admits a consumer only from the module that
    /// declared it, and a misspelling reads as `unknown_consumer`.
    static let consumer = "colliculus.voice_message"
    static let kind = "transcribe"
    /// Recordings are 16 kHz, 16-bit mono PCM in a WAV container: the form the
    /// contract's samples carry, and one every remote transcription engine and
    /// colliculus's duration check read.
    static let mime = "audio/wav"
    /// The smallest per-engine input limit the transcription engines publish
    /// (25 MiB). A larger recording is refused by `media.submit` with
    /// `input_too_large`; the recorder stops well short of it.
    static let maximumBytes = 26_214_400

    /// The module that serves the word list and the media calls.
    static let mediaModule = "colliculus"
    /// The module that serves `route.select`.
    static let routingModule = "striatum"

    enum Method {
        static let contextForAgent = FedOperation.contextForAgent.rawValue
        static let uploadBegin = FedOperation.mediaUploadBegin.rawValue
        static let uploadAppend = FedOperation.mediaUploadAppend.rawValue
        static let uploadStatus = FedOperation.mediaUploadStatus.rawValue
        static let uploadCommit = FedOperation.mediaUploadCommit.rawValue
        static let prepare = FedOperation.mediaPrepare.rawValue
        static let submit = FedOperation.mediaSubmit.rawValue
        static let status = FedOperation.mediaStatus.rawValue
        static let result = FedOperation.mediaResult.rawValue
        static let cancel = FedOperation.mediaCancel.rawValue
        static let select = FedOperation.routeSelect.rawValue
    }

    // MARK: Requests

    static func contextParams(agentID: String, ifVersion: String?) -> [String: any Sendable] {
        var params: [String: any Sendable] = ["agent_id": agentID, "purpose": "bias"]
        if let ifVersion { params["if_version"] = ifVersion }
        return params
    }

    /// The phone's own engine, offered to routing as a caller-local candidate.
    /// Routing answers with `caller_local: true` when it picks it.
    struct PhoneEngine: Equatable, Sendable {
        var languages: [String]
        var maxDurationMs: Int

        static let provider = "apple"
        static let model = "phone-transcriber"

        var wire: [String: any Sendable] {
            [
                "bias_limit": ["unit": "phrases", "max": 100] as [String: any Sendable],
                "formats": [VoiceWire.mime],
                "kind": VoiceWire.kind,
                "languages": languages,
                "latency_class": "realtime",
                "local": true,
                "max_duration_ms": maxDurationMs,
                "model": Self.model,
                "provider": Self.provider,
            ]
        }
    }

    /// No request names a language: the phone knows the one it's set to, not the one that somebody speaks. `excluding` is an engine
    /// that has just failed with this recording, as `VoiceEngineChoice.name` gives it.
    static func selectParams(
        privacy: VoicePrivacy, durationMs: Int, phoneEngine: PhoneEngine?, wordList: VoiceWordList? = nil,
        excluding: String? = nil
    ) -> [String: any Sendable] {
        var requirements: [String: any Sendable] = ["duration_ms": durationMs, "format": mime]
        if let wordList, !wordList.terms.isEmpty { requirements["bias"] = true }
        var params: [String: any Sendable] = [
            "consumer": consumer,
            "kind": kind,
            "privacy": privacy.rawValue,
            "requirements": requirements,
        ]
        if let phoneEngine { params["caller_local"] = [phoneEngine.wire] }
        if let excluding { params["exclude"] = [excluding] }
        return params
    }

    static func uploadBeginParams(_ audio: VoiceAudioFacts) -> [String: any Sendable] {
        ["mime": audio.mime, "bytes": audio.bytes, "sha256": audio.sha256]
    }

    /// The framed append's head; its bytes travel as the raw payload.
    static func uploadAppendParams(uploadID: String, offset: Int) -> [String: any Sendable] {
        ["upload_id": uploadID, "offset": offset]
    }

    static func uploadParams(uploadID: String) -> [String: any Sendable] {
        ["upload_id": uploadID]
    }

    static func submitParams(
        clientJobID: String, model: String, decisionID: String, objectID: String, audio: VoiceAudioFacts,
        wordList: VoiceWordList? = nil, agentID: String? = nil
    ) -> [String: any Sendable] {
        var input: [String: any Sendable] = [
            "audio": [
                "object_id": objectID,
                "mime": audio.mime,
                "bytes": audio.bytes,
                "sha256": audio.sha256,
            ] as [String: any Sendable],
        ]
        if let wordList, !wordList.terms.isEmpty {
            input["bias"] = ["terms": wordList.terms.map {
                ["text": $0.text, "weight": $0.weight] as [String: any Sendable]
            }]
        }
        var params: [String: any Sendable] = [
            "client_job_id": clientJobID,
            "kind": kind,
            "model": model,
            "decision_id": decisionID,
            "input": input,
        ]
        if let agentID { params["agent_id"] = agentID }
        return params
    }

    static func jobParams(jobID: String) -> [String: any Sendable] {
        ["job_id": jobID]
    }

    // MARK: Replies

    static func object(_ data: Data) throws -> [String: Any] {
        guard let object = try JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed) as? [String: Any]
        else { throw VoiceWireError.malformed }
        // Replies arrive unwrapped from the transport; a held sample carries
        // the `{result: ...}` envelope, which is read the same way.
        if let result = object["result"] as? [String: Any], object.count == 1 { return result }
        return object
    }

    static func contextReply(_ data: Data) throws -> VoiceContextReply {
        let object = try object(data)
        guard let version = object["version"] as? String, !version.isEmpty else { throw VoiceWireError.malformed }
        if object["unchanged"] as? Bool == true { return .unchanged(version: version) }
        guard let terms = object["terms"] as? [[String: Any]] else { throw VoiceWireError.malformed }
        let words = terms.compactMap { term -> VoiceWordList.Term? in
            guard let text = term["text"] as? String, !text.isEmpty else { return nil }
            return VoiceWordList.Term(text: text, weight: (term["weight"] as? NSNumber)?.doubleValue ?? 0)
        }
        let transcribe = ((object["privacy"] as? [String: Any])?["transcribe"] as? [String: Any]) ?? [:]
        let privacy = (transcribe["media"] as? String).flatMap(VoicePrivacy.init(rawValue:)) ?? .localOnly
        return .full(VoiceWordList(
            version: version, terms: words, privacy: privacy,
            biasRemote: transcribe["bias_remote"] as? Bool ?? false,
            order: (transcribe["order"] as? String).flatMap(VoiceMessageOrder.init(rawValue:))))
    }

    static func engineChoice(_ data: Data) throws -> VoiceEngineChoice {
        let object = try object(data)
        guard let decision = object["decision_id"] as? String, !decision.isEmpty,
              let engine = object["engine"] as? [String: Any],
              let model = engine["model"] as? String,
              let expires = (object["expires_at_ms"] as? NSNumber)?.int64Value
        else { throw VoiceWireError.malformed }
        let callerLocal = engine["caller_local"] as? Bool ?? false
        return VoiceEngineChoice(
            decisionID: decision, model: model, provider: engine["provider"] as? String,
            module: engine["module"] as? String, callerLocal: callerLocal,
            local: engine["local"] as? Bool ?? false, callerLocalIndex: (engine["index"] as? NSNumber)?.intValue, expiresAtMs: expires)
    }

    static func uploadID(_ data: Data) throws -> String {
        guard let id = try object(data)["upload_id"] as? String, !id.isEmpty else { throw VoiceWireError.malformed }
        return id
    }

    static func received(_ data: Data) throws -> Int {
        guard let received = (try object(data)["received"] as? NSNumber)?.intValue, received >= 0
        else { throw VoiceWireError.malformed }
        return received
    }

    static func committed(_ data: Data) throws -> VoiceAudioFacts {
        let object = try object(data)
        guard object["state"] as? String == "committed",
              let sha = object["sha256"] as? String, let mime = object["mime"] as? String,
              let bytes = (object["bytes"] as? NSNumber)?.intValue
        else { throw VoiceWireError.malformed }
        return VoiceAudioFacts(mime: mime, bytes: bytes, sha256: sha)
    }

    static func jobID(_ data: Data) throws -> String {
        guard let id = try object(data)["job_id"] as? String, !id.isEmpty else { throw VoiceWireError.malformed }
        return id
    }

    static func jobStatus(_ data: Data) throws -> VoiceJobStatus {
        let object = try object(data)
        switch object["status"] as? String {
        case "queued": return .queued
        case "running": return .running
        case "done": return .done
        case "failed":
            let failure = VoiceRefusal.terminalFailure(in: object)
            return .failed(code: failure?.code ?? "failed", reason: failure?.reason, language: failure?.language, told: failure?.told)
        case "cancelled", "canceled": return .failed(code: "cancelled")
        default: throw VoiceWireError.malformed
        }
    }

    static func transcript(_ data: Data) throws -> VoiceTranscript {
        let object = try object(data)
        guard let text = object["text"] as? String else { throw VoiceWireError.malformed }
        return VoiceTranscript(text: text, noSpeech: object["no_speech"] as? Bool ?? false)
    }
}

enum VoiceWireError: Error, Equatable {
    case malformed
}

/// Whether the agent's privacy setting lets a recording leave the phone.
enum VoicePrivacy: String, Equatable, Sendable {
    case remoteAllowed = "remote_allowed"
    case localOnly = "local_only"
}

/// What the person wants first for voice messages on the Fonso's computer. Older versions of Voice and Media don't say.
enum VoiceMessageOrder: String, Equatable, Sendable {
    case localFirst = "local_first"
    case onlineFirst = "online_first"
}

/// The names the agent's world uses (projects, modules, people), so either
/// engine spells "fusiform" as Fusiform.
struct VoiceWordList: Equatable, Sendable {
    struct Term: Equatable, Sendable {
        let text: String
        let weight: Double
    }

    let version: String
    let terms: [Term]
    let privacy: VoicePrivacy
    let biasRemote: Bool
    var order: VoiceMessageOrder? = nil
    /// The most likely words stand first, whatever their weight (`spelled(from:)`).
    var isInOrder = false

    /// The words for the phone's recognizer, the most likely first. The recognizer
    /// works best with a short list, so it gets at most `limit`.
    func contextualStrings(limit: Int = 100) -> [String] {
        Array((isInOrder ? terms : terms.sorted { $0.weight > $1.weight }).map(\.text).prefix(limit))
    }
}

enum VoiceContextReply: Equatable {
    case full(VoiceWordList)
    case unchanged(version: String)
}

/// Routing's answer to `route.select`.
struct VoiceEngineChoice: Equatable, Sendable {
    let decisionID: String
    let model: String
    let provider: String?
    /// The media module that runs a remote engine; absent for the phone's own.
    let module: String?
    /// True when routing picked the engine the phone offered.
    let callerLocal: Bool
    /// True when the engine runs on a device of the person: the phone, or the computer that answered.
    var local = false
    let callerLocalIndex: Int?
    let expiresAtMs: Int64

    /// Whether the recording stays on the computer that answered.
    var runsOnComputer: Bool { local && !callerLocal }
    /// How routing names the engine where a request leaves it out.
    var name: String { [provider, model].compactMap(\.self).joined(separator: "/") }

    func hasExpired(atMs now: Int64) -> Bool { now >= expiresAtMs }
}

/// The facts about a recording that the upload and the submit both name.
struct VoiceAudioFacts: Equatable, Sendable {
    let mime: String
    let bytes: Int
    let sha256: String
}

enum VoiceJobStatus: Equatable {
    case queued, running, done
    case failed(code: String, reason: String? = nil, language: String? = nil, told: RefusalReason? = nil)
}

struct VoiceTranscript: Equatable, Sendable {
    let text: String
    let noSpeech: Bool
}

/// Service restrictions the phone can explain without showing server text.
enum VoiceServiceCause: Equatable, Sendable {
    case spendingLimit(hasApprovalCard: Bool = false)
    case catalogWithdrawn
    case catalogUnchecked
    /// The person's setting keeps the Fonso's voice on their own devices.
    case localOnly

    static let catalogCode = "engine_unavailable"

    static func read(code: String, reason: String?, hasApprovalCard: Bool = false) -> Self? {
        switch (code, reason) {
        case (VoiceRefusal.spendingLimitCode, _): .spendingLimit(hasApprovalCard: hasApprovalCard)
        case (catalogCode, "catalog_withdrawn"): .catalogWithdrawn
        case (catalogCode, "catalog_unchecked"): .catalogUnchecked
        case (VoiceRefusal.localOnlyCode, _): .localOnly
        default: nil
        }
    }

    var code: String {
        switch self {
        case .spendingLimit: VoiceRefusal.spendingLimitCode
        case .catalogWithdrawn, .catalogUnchecked: Self.catalogCode
        case .localOnly: VoiceRefusal.localOnlyCode
        }
    }
}

/// A refusal from colliculus or routing: its code and the detail members the
/// voice pipeline reads. Server message text is never kept, so it can never
/// reach the screen.
struct VoiceRefusal: Error, Equatable {
    static let spendingLimitCode = "spend_limit_reached"
    static let localOnlyCode = "privacy_local_only"

    let code: String
    /// `detail.routing_code` of a `routing_refused`.
    var routingCode: String? = nil
    /// `detail.reason`, used for routing and catalog refusals.
    var reason: String? = nil
    var cardID: String? = nil
    /// `detail.language` of a `language_not_supported`: the code of the language that the engine has heard.
    var language: String? = nil
    /// `detail.retry_after_ms`, when the same call can work again after it.
    var retryAfterMs: Int? = nil
    /// The computer's own reason, only to be said. What the app does goes by the code.
    var told: RefusalReason? = nil

    var serviceCause: VoiceServiceCause? {
        VoiceServiceCause.read(code: code, reason: reason, hasApprovalCard: cardID != nil)
    }

    /// Why the computer ended a call. Only a withdrawn model
    /// catalog ends what already runs; one that can't be checked doesn't.
    var endingCause: VoiceServiceCause? { serviceCause == .catalogUnchecked ? nil : serviceCause }

    static func terminalFailure(in object: [String: Any]) -> Self? {
        guard let failure = object["failure"] as? [String: Any], let code = failure["code"] as? String else { return nil }
        let detail = failure["detail"] as? [String: Any]
        // What failed later has its reason beside the failure, and a refusal has it in its detail.
        let beside = Trouble.Causes(in: object, message: failure["message"] as? String).map { RefusalReason(causes: $0, module: VoiceWire.mediaModule) }
        return VoiceRefusal(code: code, reason: detail?["reason"] as? String, language: detail?["language"] as? String,
                            told: beside ?? told(in: failure))
    }

    /// Decodes a refusal from a sample's or a transport's `{code, detail}` body.
    static func decode(_ object: [String: Any]) -> VoiceRefusal? {
        guard let code = object["code"] as? String else { return nil }
        let detail = object["detail"] as? [String: Any]
        return VoiceRefusal(
            code: code, routingCode: detail?["routing_code"] as? String, reason: detail?["reason"] as? String,
            cardID: code == spendingLimitCode ? detail?["card_id"] as? String : nil,
            retryAfterMs: (detail?["retry_after_ms"] as? NSNumber)?.intValue, told: told(in: object))
    }

    /// The reason in a refusal's or a failed job's `{code, message, detail}`.
    static func told(in object: [String: Any]) -> RefusalReason? {
        Trouble.Causes(in: object["detail"] as? [String: Any], message: object["message"] as? String)
            .map { RefusalReason(causes: $0, module: VoiceWire.mediaModule) }
    }
}
