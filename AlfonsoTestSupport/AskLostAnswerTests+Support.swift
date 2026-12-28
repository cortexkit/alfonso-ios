import Foundation
import SubcChatAskSupport
import SubcFed
import Testing
@testable import Alfonso

/// Plays prefrontal and the phone's transport for one ask whose answer, form or
/// dismissal can lose its reply.
///
/// Every mutation goes through `callTracked`, which gives it an effect id as
/// SubcFed does (`fedeffect1:1:test` for the first, and so on) unless the
/// client is made with `tracksEffects: false`. A reply scripted `.lost`
/// throws with that effect id, and `settledOutcome` then answers with what
/// the test recorded for the id, so a test controls what the transport
/// knows about the lost call apart from what `ask.get` reads.
actor LostAnswerClient: ManagementClient {
    enum Reply: Sendable {
        /// The unwrapped result body.
        case json(Data)
        /// The connection closed before the reply came back.
        case lost
    }

    private var record: Data?
    private var replies: [String: [Reply]] = [:]
    private var settledOutcomes: [String: SecretFakeVault.Settled] = [:]
    private var effectCount = 0
    private let tracksEffects: Bool
    /// Every mutation sent, by method, in order.
    private(set) var sent: [String] = []
    /// The parameters of every mutation sent, in order.
    private(set) var sentParams: [[String: any Sendable]] = []
    /// Every effect id whose outcome was asked for, in order.
    private(set) var settledLookups: [String] = []
    private(set) var getCalls = 0
    private var uploads = 0

    /// `record` is the body `ask.get` serves; nil makes that read fail.
    init(record: Data?, tracksEffects: Bool = true) {
        self.record = record
        self.tracksEffects = tracksEffects
    }

    static func effect(_ number: Int) -> String { "fedeffect1:\(number):test" }

    func script(_ method: FedOperation, _ replies: Reply...) {
        self.replies[method.rawValue, default: []].append(contentsOf: replies)
    }

    func settle(_ effect: String, _ outcome: SecretFakeVault.Settled) { settledOutcomes[effect] = outcome }
    func setRecord(_ record: Data?) { self.record = record }
    func sentCount(_ method: FedOperation) -> Int { sent.filter { $0 == method.rawValue }.count }

    func callTracked(method: String, params: [String: any Sendable]) async throws -> ManagementTrackedReply {
        var effect: String?
        if tracksEffects {
            effectCount += 1
            effect = Self.effect(effectCount)
        }
        do {
            return ManagementTrackedReply(body: try await call(method: method, params: params), effect: effect)
        } catch {
            throw ManagementTrackedCallError(effect: effect, underlying: error)
        }
    }

    func settledOutcome(ofEffect effect: String, method: String, timeout: Duration) async throws -> Data {
        settledLookups.append(effect)
        switch settledOutcomes[effect] ?? .lookupFailed(.unknownEffect) {
        case let .body(text): return Data(text.utf8)
        case let .moduleError(code):
            throw FedManagementClient.moduleSource(for: method).attributing(FedFailure.moduleError(code: code))
        case .notSent: throw FedFailure.mutationNotSent(code: "session_lost_before_write")
        case .indeterminate: throw FedFailure.indeterminateMutation
        case let .lookupFailed(error): throw error
        }
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        switch method {
        case FedOperation.askGet.rawValue:
            getCalls += 1
            guard let record else { throw ManagementCallError(message: "record read failed") }
            return record
        case FedOperation.askListPendingForUser.rawValue:
            return try JSONSerialization.data(withJSONObject: ["asks": []])
        case FedOperation.askPersistAnswer.rawValue, FedOperation.askResolveUserAskChecked.rawValue:
            sent.append(method)
            sentParams.append(params)
            guard var queue = replies[method], !queue.isEmpty else {
                throw ManagementCallError(message: "\(method): no reply scripted")
            }
            let reply = queue.removeFirst()
            replies[method] = queue
            switch reply {
            case let .json(data): return data
            case .lost: throw ManagementCallError(message: "\(method): the connection closed")
            }
        case FedOperation.attachmentBegin.rawValue:
            uploads += 1
            return try JSONSerialization.data(withJSONObject: [
                "attachmentId": "upload-\(uploads)", "chunkBytes": 1_024, "maxBytes": 1_000_000, "expiresAt": 4_000_000_000_000,
            ])
        case FedOperation.attachmentAppend.rawValue:
            return try JSONSerialization.data(withJSONObject: ["landedOffset": params["offset"] as? Int ?? 0])
        case FedOperation.attachmentStatus.rawValue:
            return try JSONSerialization.data(withJSONObject: ["landedOffsets": [0]])
        case FedOperation.attachmentCommit.rawValue:
            return try JSONSerialization.data(withJSONObject: ["committed": true])
        default:
            throw ManagementCallError(message: "\(method): not served by LostAnswerClient")
        }
    }
}

/// One-question ask records and replies, spelled as prefrontal serves them.
enum LostAnswerFixture {
    static let requestID = "ask_lost"
    static let asker = "ses_asker"

    static func object(answer: String? = nil, dismissed: Bool = false) -> [String: Any] {
        var request: [String: Any] = [
            "requestID": requestID,
            "askerSessionID": asker,
            "question": "Ship the fix now?",
            "askedAt": Int64(1_700_000_000_000),
            "options": [["label": "Ship now"], ["label": "Hold"]],
        ]
        if let answer {
            request["answer"] = answer
            request["state"] = "answered"
            request["answeredAt"] = Int64(1_700_000_060_000)
        }
        if dismissed {
            request["state"] = "canceled"
            request["canceledAt"] = Int64(1_700_000_060_000)
        }
        return request
    }

    static func record(answer: String? = nil, dismissed: Bool = false) -> Data {
        try! JSONSerialization.data(withJSONObject: object(answer: answer, dismissed: dismissed))
    }

    static let photo = MessageAttachment(mime: "image/jpeg", filename: "photo.jpg", data: Data([1, 2, 3, 4]))

    /// A photo as a closed ask lists it (`Fixtures/ask-attachments-v1`): by an
    /// id the computer gave it, never by the id of its upload.
    static func recordedPhoto(title: String = "photo.jpg", mime: String = "image/jpeg", bytes: Int = 4) -> [String: Any] {
        ["artifactId": "art_answer", "title": title, "mime": mime, "byteCount": bytes, "kind": "file", "sealed": true]
    }

    static func answered(_ answer: String, photos: [[String: Any]]) -> Data {
        var record = object(answer: answer)
        if !photos.isEmpty { record["answerAttachments"] = photos }
        return try! JSONSerialization.data(withJSONObject: record)
    }

    static func pending() throws -> AskRequest {
        try JSONDecoder().decode(AskRequest.self, from: record())
    }

    /// Prefrontal's reply to an answer it recorded.
    static func answeredReply(_ answer: String) -> String {
        let reply: [String: Any] = ["ok": true, "request": object(answer: answer)]
        return String(decoding: try! JSONSerialization.data(withJSONObject: reply), as: UTF8.self)
    }
}
