import CryptoKit
import Foundation
import SignedKit

struct OperatorPresenceSubscription: Sendable {
    static let parameters = ["any_device": true]

    /// The hello feature Connected Devices announces to a paired device when it
    /// accepts review watches. Its manifest capability isn't visible to a
    /// device, so this is the only signal a phone can read.
    static let reviewFeature = "presence-review-v1"

    // Ask for reviews only when this session's authenticated hello lists the
    // feature, and decide again on every new session. Older builds silently
    // open a plain targeted watch for any params other than exactly
    // {"any_device": true}, which would drop any-device prompts.
    static func parameters(peerAdvertisedFeatures: Set<String>) -> [String: Bool] {
        guard peerAdvertisedFeatures.contains(reviewFeature) else { return parameters }
        return parameters.merging(["reviews": true]) { _, new in new }
    }

    /// The hello feature of a computer that accepts `marks`: it then sends the
    /// time left with every request, and a mark after the requests that were
    /// already open.
    static let marksFeature = "presence-marks-v1"

    /// The hello feature of a computer that sends a question's phrase beside its English text, for a watch that asks for `words`.
    static let wordsFeature = "presence-words-v1"

    /// What the phone opens its watch with. The features must come from the
    /// hello of the session the watch opens on: a computer that doesn't know
    /// `marks`, `words` or `results` takes the whole request for a plain watch, and
    /// any-device prompts would be lost.
    static func openingParameters(peerAdvertisedFeatures: Set<String>) -> [String: Bool] {
        var asked = parameters
        if peerAdvertisedFeatures.contains(marksFeature) { asked["marks"] = true }
        if peerAdvertisedFeatures.contains(wordsFeature) { asked["words"] = true }
        if peerAdvertisedFeatures.contains(PresenceResults.feature) { asked["results"] = true }
        return asked
    }

    let watch: any ManagementWatch
    let session: UInt64
    let includesShared: Bool
}

/// An alert can identify a shared request, never authorize one. This is not
/// the request ID used to sign, answer or remember a closed prompt.
struct ConfirmationReference: Equatable, Sendable {
    private let value: String

    init?(_ text: String) {
        guard Hex.data(text, length: 32) != nil else { return nil }
        value = text
    }

    var parameters: [String: String] { ["request_ref": value] }

    enum Status: Equatable { case open, ended, unknown }

    func status(on client: any ManagementClient) async throws -> Status {
        let data = try await client.call(method: FedOperation.presenceRequestStatus.rawValue, params: parameters)
        struct Reply: Decodable { let state: String }
        switch try JSONDecoder().decode(Reply.self, from: data).state {
        case "open": return .open
        case "ended": return .ended
        default: return .unknown
        }
    }
}

struct OperatorPresenceRequest: Decodable, Equatable, Sendable {
    let id: String
    let askedBy: String
    let summary: String
    let summaryHash: String
    let expiresAtMs: UInt64
    let deadline: OperatorPresenceDeadline
    let facts: ConfigConsentComputerFacts
    private let expiryText: String
    let broadcastComputerName: String?
    /// The phrase beside `summary`, as served. It's only for showing: what is signed and compared is `summary`.
    fileprivate(set) var phrase: Data?
    /// Which question it is. CortexKit itself puts the part that asks into the phrase, and keeps the phrase only if the code gives exactly
    /// `summary`. `askedBy` is a name that the part chose for itself, so it proves nothing.
    fileprivate(set) var kind: Kind?
    struct Kind: Hashable, Sendable { let module: String, code: String }
    let confirmationReference: ConfirmationReference?
    var isShared: Bool { broadcastComputerName != nil }
    private var purpose: String {
        isShared ? "cortexkit-operator-presence-any-v1" : "cortexkit-operator-presence-v1"
    }

    enum CodingKeys: String, CodingKey {
        case id = "request_id", askedBy = "asked_by", summary, summaryHash = "summary_sha256"
        case expiry = "expires_at_ms", computer, phone = "device_fingerprint", pairing = "pairing_id"
        case anyDevice = "any_device", computerName = "computer_name", reference = "request_ref"
        case review, remainingMs = "remaining_ms"
    }

    init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        guard !fields.contains(.review) else {
            throw DecodingError.dataCorruptedError(forKey: .review, in: fields, debugDescription: "Not a legacy confirmation")
        }
        // The two watch formats share a channel, but not a signing purpose.
        // A partial broadcast must never become a phone-only request.
        if fields.contains(.anyDevice) || fields.contains(.computerName) {
            let name = try fields.decode(String.self, forKey: .computerName).trimmingCharacters(in: .whitespacesAndNewlines)
            guard try fields.decode(Bool.self, forKey: .anyDevice), !name.isEmpty else {
                throw DecodingError.dataCorruptedError(forKey: .anyDevice, in: fields, debugDescription: "Invalid shared confirmation")
            }
            broadcastComputerName = name
            // A missing or malformed reference cannot match a notification,
            // but it shouldn't prevent an otherwise valid foreground confirmation.
            confirmationReference = (try? fields.decode(String.self, forKey: .reference)).flatMap(ConfirmationReference.init)
        } else {
            confirmationReference = nil
            broadcastComputerName = nil
        }
        id = try fields.decode(String.self, forKey: .id)
        askedBy = try fields.decode(String.self, forKey: .askedBy)
        summary = try fields.decode(String.self, forKey: .summary)
        summaryHash = try fields.decode(String.self, forKey: .summaryHash)
        if let text = try? fields.decode(String.self, forKey: .expiry) {
            guard text.utf8.allSatisfy({ (48...57).contains($0) }), let milliseconds = UInt64(text) else {
                throw DecodingError.dataCorruptedError(forKey: .expiry, in: fields, debugDescription: "Expected epoch milliseconds")
            }
            expiryText = text
            expiresAtMs = milliseconds
        } else {
            expiresAtMs = try fields.decode(UInt64.self, forKey: .expiry)
            expiryText = String(expiresAtMs)
        }
        // A time left that can't be read must not hide the request. The date
        // of the end then counts, as with a computer that sends no time left.
        let remainingMs = (try? fields.decode(Int64.self, forKey: .remainingMs)).flatMap {
            OperatorPresenceDeadline.isValid(remainingMs: $0) ? $0 : nil
        }
        deadline = .init(receivedAt: OperatorPresenceNotice.receipt(in: decoder), remainingMs: remainingMs,
                         expiresAtMs: expiresAtMs)
        facts = try ConfigConsentComputerFacts(computer: fields.decode(String.self, forKey: .computer),
                                               deviceFingerprint: fields.decode(String.self, forKey: .phone),
                                               pairingID: fields.decode(String.self, forKey: .pairing))
    }

    /// The question in the person's language, if the computer sent a phrase that says exactly `summary` in English.
    /// Otherwise it's `summary`, which is English.
    func question(on computer: String, languages: [String] = Bundle.main.preferredLocalizations) -> PermissionText {
        let words = phrase.flatMap { phrase -> PermissionWords? in
            guard let text = try? JSONEncoder().encode(summary) else { return nil }
            let record = Data(#"{"text":"#.utf8) + text + Data(#","words":"#.utf8) + phrase + Data("}".utf8)
            return PermissionWords.read(record, kind: .question, module: "callosum", computer: computer, languages: languages)
        }
        return words.flatMap { PermissionRecordText(words: $0).text(at: "text", filed: nil) } ?? PermissionText(summary, language: "en")
    }

    var summaryMatchesHash: Bool {
        summaryHash == "sha256:" + Hex.lowercase(Data(SHA256.hash(data: Data(summary.utf8))))
    }

    /// Like the settings approval statement, every value is a string and the
    /// exact canonical bytes are signed. The wire carries those bytes as text.
    var statement: Data? {
        SecretCanonicalJSON.encode([
            "answer": "approve", "computer": facts.computer, "device_fingerprint": facts.deviceFingerprint,
            "expires_at_ms": expiryText, "pairing_id": facts.pairingID, "request_id": id,
            "summary_sha256": summaryHash, "v": purpose,
        ] as [String: Any])
    }

    /// Only this digest and its expiry may outlive the sheet. Bind the exact
    /// request to the delivering computer, not just a reusable request ID.
    func dismissalID(from computerID: String) -> String {
        var digest = SHA256()
        // Keep existing phone-only dismissals valid across the update.
        if isShared { digest.update(data: Data(purpose.utf8)) }
        for field in [computerID, facts.computer, facts.deviceFingerprint, facts.pairingID,
                      id, expiryText, askedBy, summaryHash, summary] {
            digest.update(data: Data("\(field.utf8.count):".utf8))
            digest.update(data: Data(field.utf8))
        }
        return Hex.lowercase(Data(digest.finalize()))
    }
}

enum OperatorPresenceNotice: Decodable, Equatable {
    case request(OperatorPresenceRequest)
    case review(OperatorPresenceReviewRequest)
    case reviewUnavailable(id: String?, reason: OperatorPresenceReviewReadFailure,
                           fallback: OperatorPresenceReviewRequest.Unavailable?)
    case ended(id: String, reason: String)
    /// Every request that was open when the watch opened has been sent.
    case replayed

    private static let receiptKey = CodingUserInfoKey(rawValue: "operatorPresenceReceipt")!

    fileprivate static func receipt(in decoder: any Decoder) -> OperatorPresenceMoment {
        decoder.userInfo[receiptKey] as? OperatorPresenceMoment ?? .now
    }

    static func decode(_ bytes: Data, receivedAt: OperatorPresenceMoment = .now) throws -> Self {
        let decoder = JSONDecoder()
        decoder.userInfo[receiptKey] = receivedAt
        let notice = try decoder.decode(Self.self, from: bytes)
        guard case .request(var request) = notice, let fields = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any],
              let words = fields["words"] as? [String: Any] else { return notice }
        request.phrase = try? JSONSerialization.data(withJSONObject: words)
        if let module = words["module"] as? String, let code = words["code"] as? String { request.kind = .init(module: module, code: code) }
        return .request(request)
    }

    /// Only for a notice that failed decoding. An unrelated, malformed
    /// broadcast need not interrupt a phone-only check on the same watch.
    /// Never skip a possible end or a change to an open request.
    static func malformedBroadcastID(_ bytes: Data) -> String? {
        guard let fields = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any],
              fields["ended"] == nil, fields["any_device"] != nil || fields["computer_name"] != nil,
              let id = fields["request_id"] as? String, !id.isEmpty else { return nil }
        return id
    }

    private enum CodingKeys: String, CodingKey { case id = "request_id", ended, review, replayed }

    init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        if fields.contains(.review) {
            let receipt = Self.receipt(in: decoder)
            let id = (try? fields.decode(String.self, forKey: .id)).flatMap {
                OperatorPresenceReviewRequest.isRequestID($0) ? $0 : nil
            }
            do {
                self = try .review(OperatorPresenceReviewRequest(from: decoder, receivedAt: receipt))
            } catch {
                self = .reviewUnavailable(id: id, reason: (error as? OperatorPresenceReviewReadFailure) ?? .invalidNotice,
                                          fallback: id.flatMap { OperatorPresenceReviewRequest.unavailable(
                                            from: decoder, id: $0, receivedAt: receipt) })
            }
        } else if fields.contains(.ended) {
            self = try .ended(id: fields.decode(String.self, forKey: .id), reason: fields.decode(String.self, forKey: .ended))
        } else if !fields.contains(.id), (try? fields.decode(Bool.self, forKey: .replayed)) == true {
            self = .replayed
        } else {
            self = try .request(OperatorPresenceRequest(from: decoder))
        }
    }
}

enum OperatorPresenceRefusal: Equatable {
    case unknown, expired, alreadyAnswered, badStatement, other(String)
    case notVerified, notSent, verificationIncomplete

    init?(error: any Error) {
        let cause = (error as? ManagementTrackedCallError)?.underlying ?? error
        guard let code = cause.managementCode else { return nil }
        switch code {
        case "fed_presence_unknown": self = .unknown
        case "fed_presence_expired": self = .expired
        case "fed_presence_already_answered": self = .alreadyAnswered
        case "fed_presence_bad_statement": self = .badStatement
        default: self = .other(code)
        }
    }

    var code: String? {
        switch self {
        case .notVerified, .notSent, .verificationIncomplete: nil
        case .unknown: "fed_presence_unknown"
        case .expired: "fed_presence_expired"
        case .alreadyAnswered: "fed_presence_already_answered"
        case .badStatement: "fed_presence_bad_statement"
        case .other(let code): code
        }
    }

    func sentence(computer: String) -> String {
        switch self {
        case .notVerified: String(localized: .Presence.verifyNotVerified)
        case .notSent: String(localized: .Presence.verifyNoAnswerSent)
        case .verificationIncomplete: "\(String(localized: .Presence.verifyNothingApproved)) \(VerificationWords.incomplete)"
        case .unknown: String(localized: .Presence.verifyAlreadyOver)
        case .expired: String(localized: .Presence.verifyExpiredFirst)
        case .alreadyAnswered: String(localized: .Presence.verifyAnsweredElsewhere)
        case .badStatement: String(localized: .Presence.verifyBadStatement(computer: computer))
        case .other: String(localized: .Presence.verifyRefused)
        }
    }
}
