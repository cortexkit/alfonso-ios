import CoreFoundation
import CryptoKit
import Foundation

enum OperatorPresenceReviewReadFailure: Error, Equatable {
    case invalidNotice, invalidEncoding, digestMismatch, invalidDocument, headerMismatch
}

struct OperatorPresenceReview: Equatable, Sendable {
    struct Section: Equatable, Sendable {
        let heading: String
        let entries: [Entry]
    }

    struct Entry: Equatable, Sendable {
        let label: String
        let detail: String?
    }

    let title: String
    let sections: [Section]

    fileprivate init(_ value: Any) throws(OperatorPresenceReviewReadFailure) {
        let object = try Self.object(value, with: ["format", "title", "sections"])
        guard object["format"] as? String == "operator-review/v1",
              let sections = object["sections"] as? [Any], (1...64).contains(sections.count) else {
            throw .invalidDocument
        }
        title = try Self.displayText(object["title"], scalarLimit: 200)
        var entryCount = 0
        var parsed: [Section] = []
        for value in sections {
            let section = try Self.object(value, with: ["heading", "entries"])
            guard let entries = section["entries"] as? [Any], entries.count <= 1_000 else { throw .invalidDocument }
            entryCount += entries.count
            guard entryCount <= 4_096 else { throw .invalidDocument }
            let heading = try Self.displayText(section["heading"], scalarLimit: 200)
            var items: [Entry] = []
            for value in entries {
                let entry = try Self.object(value, with: ["label"], optional: ["detail"])
                let label = try Self.displayText(entry["label"], byteLimit: 1_024)
                let detail = entry["detail"] != nil ? try Self.displayText(entry["detail"], byteLimit: 1_024) : nil
                items.append(Entry(label: label, detail: detail))
            }
            parsed.append(Section(heading: heading, entries: items))
        }
        self.sections = parsed
    }

    fileprivate static func object(_ value: Any, with required: Set<String>, optional: Set<String> = [])
        throws(OperatorPresenceReviewReadFailure) -> [String: Any] {
        guard let fields = value as? [String: Any], required.isSubset(of: fields.keys),
              Set(fields.keys).isSubset(of: required.union(optional)) else { throw .invalidDocument }
        return fields
    }

    fileprivate static func displayText(_ value: Any?, scalarLimit: Int? = nil, byteLimit: Int? = nil)
        throws(OperatorPresenceReviewReadFailure) -> String {
        guard let text = value as? String, let first = text.unicodeScalars.first, let last = text.unicodeScalars.last,
              !first.properties.isWhitespace, !last.properties.isWhitespace,
              text.unicodeScalars.allSatisfy({ !VisibleCodes.isShownAsCode($0) }),
              scalarLimit.map({ text.unicodeScalars.count <= $0 }) ?? true,
              byteLimit.map({ text.utf8.count <= $0 }) ?? true else { throw .invalidDocument }
        return text
    }
}

struct OperatorPresenceReviewRequest: Equatable, Sendable {
    enum Scope: String, Decodable, Sendable { case any, device }
    enum Decision: String, Sendable { case approve, decline }

    let id: String
    let askedBy: String
    let openedBy: String
    let computerName: String
    let remainingMs: Int64
    let expiresAtMs: UInt64
    let summary: String
    let scope: Scope
    let digest: String
    let facts: ConfigConsentComputerFacts
    let review: OperatorPresenceReview
    let deadline: OperatorPresenceDeadline
    let confirmationReference: ConfirmationReference?

    var checkCode: String { digest.prefix(3).uppercased() + "-" + digest.dropFirst(3).prefix(3).uppercased() }

    static func isRequestID(_ text: String) -> Bool { isLowerHex(text, count: 32) }

    private static func isLowerHex(_ text: String, count: Int) -> Bool {
        text.utf8.count == count && text.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    private enum Keys: String, CodingKey {
        case requestID = "request_id", askedBy = "asked_by", openedBy = "opened_by", computerName = "computer_name"
        case expiresAtMs = "expires_at_ms", remainingMs = "remaining_ms", digest = "review_digest", review, summary, scope
        case computer, deviceFingerprint = "device_fingerprint", pairingID = "pairing_id", reference = "request_ref"
        case anyDevice = "any_device", ended
    }

    /// Only outer routing fields survive a review failure. They can support an
    /// unsigned decline on the same live pairing, never a signed answer.
    struct Unavailable: Equatable, Sendable {
        let id: String
        let askedBy: String?
        let scope: Scope?
        let facts: ConfigConsentComputerFacts?
        let deadline: OperatorPresenceDeadline
    }

    static func unavailable(from decoder: any Decoder, id: String,
                            receivedAt: OperatorPresenceMoment) -> Unavailable? {
        guard let fields = try? decoder.container(keyedBy: Keys.self), !fields.contains(.ended),
              let remaining = try? fields.decode(Int64.self, forKey: .remainingMs),
              OperatorPresenceDeadline.isValid(remainingMs: remaining),
              let expires = try? fields.decode(UInt64.self, forKey: .expiresAtMs),
              expires <= 9_007_199_254_740_991 else { return nil }
        let scope = try? fields.decode(Scope.self, forKey: .scope)
        let consistentScope = if let scope, fields.contains(.anyDevice) {
            (try? fields.decode(Bool.self, forKey: .anyDevice)) == (scope == .any)
        } else { scope != nil }
        let facts = consistentScope ? (try? ConfigConsentComputerFacts(
            computer: fields.decode(String.self, forKey: .computer),
            deviceFingerprint: fields.decode(String.self, forKey: .deviceFingerprint),
            pairingID: fields.decode(String.self, forKey: .pairingID))) : nil
        var askedBy = try? OperatorPresenceReview.displayText(try? fields.decode(String.self, forKey: .askedBy))
        if let outer = askedBy, let encoded = try? fields.decode(String.self, forKey: .review),
           let digest = try? fields.decode(String.self, forKey: .digest),
           let bytes = try? canonicalBytes(encoded, digest: digest), let header = try? header(bytes),
           (header["asked_by"] as? String)?.utf8.elementsEqual(outer.utf8) != true {
            askedBy = nil
        }
        return Unavailable(id: id, askedBy: askedBy, scope: consistentScope ? scope : nil, facts: facts,
                           deadline: .init(receivedAt: receivedAt, remainingMs: remaining, expiresAtMs: expires))
    }

    init(from decoder: any Decoder, receivedAt: OperatorPresenceMoment) throws {
        let fields = try decoder.container(keyedBy: Keys.self)
        guard !fields.contains(.ended) else { throw OperatorPresenceReviewReadFailure.invalidNotice }
        let digest = try fields.decode(String.self, forKey: .digest)
        let canonical = try Self.canonicalBytes(fields.decode(String.self, forKey: .review), digest: digest)
        let header = try Self.header(canonical)
        guard let document = header["review"] else { throw OperatorPresenceReviewReadFailure.invalidDocument }
        let review = try OperatorPresenceReview(document)
        let id = try fields.decode(String.self, forKey: .requestID)
        let expiresAtMs = try fields.decode(UInt64.self, forKey: .expiresAtMs)
        let remainingMs = try fields.decode(Int64.self, forKey: .remainingMs)
        let summary = try fields.decode(String.self, forKey: .summary)
        let openedBy = try fields.decode(String.self, forKey: .openedBy)
        let computerName = try fields.decode(String.self, forKey: .computerName)
        let scope = try fields.decode(Scope.self, forKey: .scope)
        let askedBy = try OperatorPresenceReview.displayText(header["asked_by"])
        guard Self.isRequestID(id), OperatorPresenceDeadline.isValid(remainingMs: remainingMs) else {
            throw OperatorPresenceReviewReadFailure.invalidNotice
        }
        if fields.contains(.anyDevice), try fields.decode(Bool.self, forKey: .anyDevice) != (scope == .any) {
            throw OperatorPresenceReviewReadFailure.invalidNotice
        }
        // Compare the UTF-8 bytes: Swift String equality accepts differently composed text.
        func matches(_ key: String, _ text: String) -> Bool {
            (header[key] as? String)?.utf8.elementsEqual(text.utf8) == true
        }
        guard matches("request_id", id), matches("summary", summary), summary.utf8.elementsEqual(review.title.utf8),
              matches("computer_name", computerName), matches("opened_by", openedBy),
              (header["expires_at_ms"] as? NSNumber)?.stringValue == String(expiresAtMs) else {
            throw OperatorPresenceReviewReadFailure.headerMismatch
        }
        if fields.contains(.askedBy), try !matches("asked_by", fields.decode(String.self, forKey: .askedBy)) {
            throw OperatorPresenceReviewReadFailure.headerMismatch
        }
        self.id = id
        self.digest = digest
        self.review = review
        self.expiresAtMs = expiresAtMs
        self.remainingMs = remainingMs
        self.summary = summary
        self.openedBy = openedBy
        self.computerName = computerName
        self.askedBy = askedBy
        self.scope = scope
        facts = try .init(computer: fields.decode(String.self, forKey: .computer),
                          deviceFingerprint: fields.decode(String.self, forKey: .deviceFingerprint),
                          pairingID: fields.decode(String.self, forKey: .pairingID))
        deadline = .init(receivedAt: receivedAt, remainingMs: remainingMs, expiresAtMs: expiresAtMs)
        confirmationReference = (try? fields.decode(String.self, forKey: .reference)).flatMap(ConfirmationReference.init)
    }

    private static func canonicalBytes(_ encoded: String, digest: String) throws(OperatorPresenceReviewReadFailure) -> Data {
        guard isLowerHex(digest, count: 64) else { throw .invalidEncoding }
        guard (1...87_382).contains(encoded.utf8.count), encoded.utf8.allSatisfy({
            (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95
        }) else { throw .invalidEncoding }
        let base64 = encoded.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        let padding = String(repeating: "=", count: (4 - base64.utf8.count % 4) % 4)
        guard let data = Data(base64Encoded: base64 + padding), data.count <= 65_536,
              data.base64EncodedString() == base64 + padding else { throw .invalidEncoding }
        guard Hex.lowercase(Data(SHA256.hash(data: data))) == digest else { throw .digestMismatch }
        return data
    }

    private static func header(_ bytes: Data) throws(OperatorPresenceReviewReadFailure) -> [String: Any] {
        guard let value = try? JSONSerialization.jsonObject(with: bytes) else { throw .invalidDocument }
        let fields = try OperatorPresenceReview.object(value, with: ["format", "computer_name", "asked_by", "opened_by",
                                                                    "request_id", "expires_at_ms", "summary", "review"])
        guard fields["format"] as? String == "operator-review-canonical/v1",
              let expiry = fields["expires_at_ms"] as? NSNumber, CFGetTypeID(expiry) != CFBooleanGetTypeID(),
              let milliseconds = UInt64(expiry.stringValue), milliseconds <= 9_007_199_254_740_991,
              SecretCanonicalJSON.encode(fields) == bytes else { throw .invalidDocument }
        // Re-encoding also refuses duplicate keys and non-canonical JSON, which Foundation can parse.
        _ = try OperatorPresenceReview.displayText(fields["computer_name"])
        _ = try OperatorPresenceReview.displayText(fields["opened_by"])
        return fields
    }
}
