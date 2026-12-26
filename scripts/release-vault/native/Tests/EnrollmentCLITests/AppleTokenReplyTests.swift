import CryptoKit
import Foundation
import Testing
@testable import EnrollmentCLI
@testable import UploaderEnrollment

/// Which replies to `credential.get_scoped` yield a token.
struct AppleTokenReplyTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func changed(_ change: (inout [String: Any]) -> Void) throws -> [String: Any] {
        var result = try servedResult(now: now)
        change(&result)
        return ["result": result]
    }

    private func expectRefusal(_ body: [String: Any], _ name: String) {
        #expect(throws: VaultWire.Failure.self, "\(name)") { try VaultWire.appleToken(body, now: now) }
    }

    @Test func samplesAreTheTaggedBytes() throws {
        let folder = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "Fixtures/token-key-v1")
        let digests = ["scoped-read.json": "5b77fad7688f8b8c8f0ab46fcfaed453cd1b259c3e83fe1a1ee43d2e91b4c7a8",
                       "scoped-refusals.json": "ff6b3882eb6544956681e6a1a6a1da4a5aaf3d9a5f4f1e29100159e2dba521c0"]
        for (name, digest) in digests {
            let hash = SHA256.hash(data: try Data(contentsOf: folder.appending(path: name)))
            #expect(hash.map { String(format: "%02x", $0) }.joined() == digest)
        }
    }

    @Test func asksForExactlyOneCredential() throws {
        let expected: NSDictionary = ["credential_id": "tokenkey:appstoreconnect:ckioskey",
                                      "enrollment_token": enrollmentToken.value, "min_ttl_ms": 300_000]
        #expect(expected.isEqual(to: VaultWire.tokenRead(enrollmentToken)))
        #expect(try sample("scoped-read")["method"] as? String == "credential.get_scoped")
    }

    @Test(arguments: ["unscoped", "cached_narrowed"])
    func acceptsTheRecordedReply(sampleCase: String) throws {
        let body = ["result": try servedResult(sampleCase, now: now)]
        #expect(try VaultWire.appleToken(body, now: now) == Array(syntheticToken.utf8))
    }

    @Test func refusesTheRecordedReplyForAnotherCredential() throws {
        var other = try #require(try sample("scoped-read")["unscoped"] as? [String: Any])
        other["params"] = nil
        expectRefusal(other, "unchanged sample")
        expectRefusal(try changed { $0["credential_id"] = "tokenkey:appstoreconnect" }, "another credential")
    }

    @Test func refusesEveryRecordedRefusal() throws {
        let cases = try #require(try sample("scoped-refusals")["cases"] as? [String: [String: Any]])
        #expect(cases.count == 6)
        for (name, refusal) in cases {
            expectRefusal(try #require(refusal["body"] as? [String: Any]), name)
        }
    }

    @Test func refusesEveryMissingOrChangedField() throws {
        for field in ["credential_id", "hosts", "auth", "expires_at_ms", "payload"] {
            expectRefusal(try changed { $0[field] = nil }, "missing \(field)")
            expectRefusal(try changed { $0[field] = NSNull() }, "null \(field)")
        }
        let changes: [(String, Any)] = [
            ("credential_id", 1), ("credential_id", UploaderEnrollmentIdentity.credential + ":other"),
            ("hosts", [String]()), ("hosts", "api.appstoreconnect.apple.com"), ("hosts", ["api.example.invalid"]),
            ("hosts", ["api.appstoreconnect.apple.com", "api.example.invalid"]),
            ("auth", ["header": "authorization", "scheme": "raw"]), ("auth", ["header": "x-api-key", "scheme": "bearer"]),
            ("auth", ["scheme": "bearer"]), ("auth", ["header": "authorization", "scheme": "bearer", "prefix": "x"]),
            ("expires_at_ms", 0), ("expires_at_ms", true), ("expires_at_ms", "1800000600000"),
            ("expires_at_ms", 1_800_000_600_000.5), ("expires_at_ms", milliseconds(now) - 1),
            ("expires_at_ms", milliseconds(now) + 119_999),
            ("error", ["class": "permanent", "code": "not_found"]),
        ]
        for (field, value) in changes {
            expectRefusal(try changed { $0[field] = value }, "\(field)")
        }
    }

    @Test func acceptsATokenThatIsValidForExactlyTwoMinutes() throws {
        let body = try changed { $0["expires_at_ms"] = milliseconds(now) + 120_000 }
        #expect(try VaultWire.appleToken(body, now: now) == Array(syntheticToken.utf8))
    }

    @Test func refusesAnExtraOrMissingResult() throws {
        let result = try servedResult(now: now)
        for (name, body) in [("empty", [:]), ("bare", result), ("null", ["result": NSNull()]), ("list", ["result": [result]]),
                             ("extra", ["result": result, "id": 1]),
                             ("error", ["result": result, "error": ["code": "not_found"]])] as [(String, [String: Any])] {
            expectRefusal(body, name)
        }
    }

    @Test func ignoresAnAddedDescriptiveField() throws {
        #expect(try VaultWire.appleToken(changed { $0["added_later"] = "x" }, now: now) == Array(syntheticToken.utf8))
    }

    @Test func refusesAMalformedToken() throws {
        func bytes(_ text: String) -> [Int] { Array(text.utf8).map(Int.init) }
        let longest = "a.b." + String(repeating: "c", count: 4092)
        #expect(try VaultWire.appleToken(changed { $0["payload"] = bytes(longest) }, now: now).count == 4096)
        let payloads: [(String, Any)] = [
            ("empty", [Int]()), ("text instead of bytes", syntheticToken), ("one byte too long", bytes(longest + "c")),
            ("one part", bytes("aaa")), ("two parts", bytes("aaa.bbb")), ("four parts", bytes("a.b.c.d")),
            ("empty part", bytes("a..c")), ("empty last part", bytes("a.b.")), ("line end", bytes("a.b.c\n")),
            ("space", bytes("a.b .c")), ("padding", bytes("a.b.c=")), ("not text", [97, 46, 98, 46, 200]),
            ("out of range", [97, 46, 98, 46, 355]), ("negative", [97, 46, 98, 46, -1]),
            ("fraction", [97, 46, 98, 46, 99.5]), ("boolean", [97, 46, 98, 46, 99, true] as [Any]),
        ]
        for (name, payload) in payloads {
            expectRefusal(try changed { $0["payload"] = payload }, name)
        }
    }
}
