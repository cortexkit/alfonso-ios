import CryptoKit
import Foundation
import Testing
@testable import Alfonso

/// "For an hour" on the card of a saved secret, counted from the person's yes: Approvals' recorded card of a worker, which the phone
/// reads from the vault's statement.
struct SecretHourTests {
    @Test func theWorkersCardOffersAnHour() throws {
        let statement = try SecretUseStatement(bytes: Self.statement())
        #expect(statement.isFleet)
        #expect(statement.durations == [.once, .hour, .session])
        #expect(SecretModule.Duration.shortest(of: statement.durations) == .once)
    }

    /// Byte for byte what a paired phone answered in the recording.
    @Test func theYesForAnHourIsTheRecordedOne() throws {
        let recorded = try Self.decoded(Self.answer()["envelope_b64url"])
        let yes = try Self.yes(to: Self.statement(), for: .hour, like: recorded)
        #expect(try yes.canonicalBytes() == recorded)
        #expect(yes.grantExpiresAtMillis == yes.issuedAtMillis + 3_600_000)
    }

    /// The vault's recorded cards that wait for a day. A yes hours later, or just before the end, counts from the moment of the yes.
    @Test(arguments: [("once_after_five_hours", SecretModule.Duration.once), ("for_a_day_after_five_hours", .session),
                      ("once_in_the_last_millisecond", .once)])
    func aLateYesIsTheRecordedOne(_ name: String, _ duration: SecretModule.Duration) throws {
        let file = Self.fixtures.appendingPathComponent("secret-card-day-v1-pretag/cases.json")
        let cases = try #require((JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])?["cases"] as? [[String: Any]])
        let day = try #require(cases.first { $0["case"] as? String == name })
        let filed = try #require((day["filing"] as? [String: Any])?["params"] as? [String: Any])
        let items = try #require((filed["secret_use"] as? [String: Any])?["items"] as? [[String: Any]])
        let statement = try Self.decoded(items.first?["statement_b64url"])
        let recorded = try Self.decoded((day["answer"] as? [String: Any])?["envelope_b64url"])
        let yes = try Self.yes(to: statement, for: duration, like: recorded)
        #expect(try yes.canonicalBytes() == recorded)
        #expect(yes.grantExpiresAtMillis == (day["permission_expires_at_ms"] as? NSNumber)?.int64Value)
        #expect(try SecretUseStatement(bytes: statement).requestExpiresAtMillis > yes.issuedAtMillis)
    }

    /// The yes that this app makes at the recorded time with the recorded key.
    private static func yes(to bytes: Data, for duration: SecretModule.Duration, like recorded: Data) throws -> SecretEnvelope {
        let fields = try #require(JSONSerialization.jsonObject(with: recorded) as? [String: Any])
        let issued = try #require((fields["issued_at_ms"] as? NSNumber)?.int64Value)
        let statement = try SecretUseStatement(bytes: bytes)
        return SecretEnvelope(
            decision: .allow, duration: duration,
            grantExpiresAtMillis: SecretEnvelopeTimes.grantExpiry(
                for: duration, issuedAtMillis: issued, requestExpiresAtMillis: statement.requestExpiresAtMillis),
            issuedAtMillis: issued, deviceFingerprint: try #require(fields["device_fingerprint"] as? String),
            items: [.init(requestID: statement.requestID,
                          statementSHA256: SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined())])
    }

    private static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures")

    private static func decoded(_ base64: Any?) throws -> Data {
        try #require((base64 as? String).flatMap(Base64URL.decode))
    }

    private static func onThePhone() throws -> [String: Any] {
        let file = fixtures.appendingPathComponent("secret-hour-v1/worker-card.json")
        let routes = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        return try #require(routes["paired-phone"] as? [String: Any])
    }

    private static func answer() throws -> [String: Any] {
        try #require((onThePhone()["answer"] as? [String: Any])?["params"] as? [String: Any])
    }

    private static func statement() throws -> Data {
        let get = try #require(onThePhone()["get"] as? [String: Any])
        let card = try #require((get["reply"] as? [String: Any])?["result"] as? [String: Any])
        let items = try #require((card["secretUse"] as? [String: Any])?["items"] as? [[String: Any]])
        return try decoded(items.first?["statement_b64url"])
    }
}
