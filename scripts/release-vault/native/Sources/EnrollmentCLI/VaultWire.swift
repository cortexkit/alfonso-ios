import Foundation
import UploaderEnrollment

/// The requests sent to the vault and the replies accepted from it.
///
/// Only a recognized pending reply permits another poll. Refusals, mixed
/// outcomes and incomplete replies all leave the one-time result uncertain.
enum VaultWire {
    enum Failure: Error { case invalidReply }
    typealias Object = [String: Any]

    static func proposal(_ input: EnrollmentProposal) -> Object {
        ["proposed_name": input.name, "display_name": input.displayName,
         "request_secret_hash": input.requestSecretHash,
         "requested_grants": input.requestedGrants.map { grant -> Object in
            ["selector": ["exact": grant.exactSelector], "operation": grant.operation.rawValue]
         }]
    }

    static func collection(_ input: EnrollmentPoll) -> Object {
        ["request_id": input.requestID, "request_secret": input.requestSecret]
    }

    private static func result(_ body: Object) throws -> Object {
        guard body.count == 1, let result = body["result"] as? Object,
              result["error"] == nil else { throw Failure.invalidReply }
        return result
    }

    static func requestID(_ body: Object) throws -> String {
        let reply = try result(body)
        guard reply.count == 1, let id = reply["request_id"] as? String else { throw Failure.invalidReply }
        return id
    }

    static func tokenRead(_ enrollment: EnrollmentToken) -> Object {
        ["credential_id": UploaderEnrollmentIdentity.credential, "enrollment_token": enrollment.value,
         "min_ttl_ms": 300_000]
    }

    static let appleHost = "api.appstoreconnect.apple.com"
    static let maximumAppleTokenLength = 4096

    /// The bytes of the served Apple token, only if the vault served the one
    /// credential this program may read, for Apple's API and as a bearer
    /// header, and if the token stays valid for at least two more minutes.
    /// Fields that describe something else, such as `record_version`, are
    /// ignored, so a vault that adds one doesn't stop releases.
    static func appleToken(_ body: Object, now: Date) throws -> [UInt8] {
        let reply = try result(body)
        guard reply["credential_id"] as? String == UploaderEnrollmentIdentity.credential,
              reply["hosts"] as? [String] == [appleHost],
              reply["auth"] as? [String: String] == ["header": "authorization", "scheme": "bearer"],
              let expiry = integer(reply["expires_at_ms"]),
              Double(expiry) >= now.timeIntervalSince1970 * 1000 + 120_000,
              let payload = reply["payload"] as? [Any], (1...maximumAppleTokenLength).contains(payload.count)
        else { throw Failure.invalidReply }
        let token = try payload.map { value -> UInt8 in
            guard let number = integer(value), let byte = UInt8(exactly: number) else { throw Failure.invalidReply }
            return byte
        }
        let parts = token.split(separator: UInt8(ascii: "."), omittingEmptySubsequences: false)
        guard parts.count == 3, parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy(isBase64URL) }) else {
            throw Failure.invalidReply
        }
        return token
    }

    private static func isBase64URL(_ byte: UInt8) -> Bool {
        switch byte {
        case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"),
             UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "-"), UInt8(ascii: "_"): true
        default: false
        }
    }

    /// A JSON integer. JSON booleans also arrive as numbers and are refused.
    private static func integer(_ value: Any?) -> Int64? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        return Int64(number.stringValue)
    }

    static func outcome(_ body: Object) throws -> EnrollmentPollReply {
        let reply = try result(body)
        switch reply["status"] as? String {
        case "pending" where reply.count == 1: return .pending
        case "denied" where reply.count == 1: return .denied
        case "approved" where reply.count == 4:
            guard let name = reply["name"] as? String, let token = reply["token"] as? String,
                  let generation = integer(reply["token_generation"]), generation > 0 else { throw Failure.invalidReply }
            return .approved(name: name, token: token, tokenGeneration: generation)
        default: throw Failure.invalidReply
        }
    }
}
