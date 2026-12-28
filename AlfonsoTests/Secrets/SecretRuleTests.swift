import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Every limit and grammar rule the vault applies to a deposit request, refused
/// locally with a typed fault, so a request the computer would refuse is never
/// sent and the person is told which rule failed instead of seeing the vault's
/// content-free `invalid_params`.
struct SecretRuleTests {
    // MARK: Names

    @Test func namesFollowTheVaultsGrammar() {
        // Accepted: a letter or digit first, then letters, digits, `.`, `_`, `-`.
        for name in ["a", "0", "github", "my-key", "my_key.v2", String(repeating: "a", count: 64)] {
            #expect(throws: Never.self) { try SecretRules.validateName(name) }
        }
        // Refused: an empty name, a leading punctuation mark, and anything else.
        for name in ["", "-key", ".key", "_key", "key name", "key/name", "ké", "key\n"] {
            #expect(throws: SecretFault.nameNotUnderstood) {
                try SecretRules.validateName(name)
            }
        }
        // 65 bytes is a size refusal, not a grammar one.
        #expect(throws: SecretFault.nameTooLong) {
            try SecretRules.validateName(String(repeating: "a", count: 65))
        }
    }

    @Test func memberIDsAreCanonicalComputerIDs() {
        #expect(throws: Never.self) {
            try SecretRules.validateMemberID("fed-computer:22222222222222222222222222222222")
        }
        for member in [
            "fed-phone:22222222222222222222222222222222",
            "fed-computer:2222",
            "fed-computer:2222222222222222222222222222222G",
            "fed-computer:2222222222222222222222222222222",
            "fed-computer:222222222222222222222222222222222",
        ] {
            #expect(throws: SecretFault.memberIDNotCanonical) {
                try SecretRules.validateMemberID(member)
            }
        }
    }

    // MARK: Host and origin

    @Test func hostsArePlainLowercaseNames() {
        for host in ["api.github.com", "x.test", "a", "a-b.c-d.e"] {
            #expect(throws: Never.self) { try SecretRules.validateHost(host) }
        }
        for host in [
            "", "API.GITHUB.COM", "api.github.com.", ".github.com", "api..github.com",
            "-api.github.com", "api-.github.com", "api github.com",
        ] {
            #expect(throws: SecretFault.hostNotUnderstood) {
                try SecretRules.validateHost(host)
            }
        }
        #expect(throws: SecretFault.hostTooLong) {
            try SecretRules.validateHost(String(repeating: "a", count: 254))
        }
    }

    @Test func originsAreHTTPSHostsOnly() throws {
        #expect(try SecretRules.canonicalOrigin("https://example.com") == "https://example.com")
        #expect(try SecretRules.canonicalOrigin("https://example.com:443") == "https://example.com")
        // A scheme that isn't https is an origin fault. Everything else that is
        // wrong inside the authority is refused by the host's rule, which the
        // vault applies first: this app reports the same rule so a person sees
        // the same reason from both sides.
        for origin in ["http://example.com", "example.com"] {
            #expect(throws: SecretFault.originNotUnderstood, "\(origin) should have been refused") {
                try SecretRules.validateOrigin(origin)
            }
        }
        for origin in [
            "https://example.com/path", "https://example.com?a=b", "https://example.com#f",
            "https://example.com:8443", "https://user@example.com", "https://Example.com",
            // An empty authority is a host fault, the rule the vault reaches
            // first for an origin it cannot read as one.
            "https://",
        ] {
            #expect(throws: SecretFault.hostNotUnderstood, "\(origin) should be refused by the host rule") {
                try SecretRules.validateOrigin(origin)
            }
        }
    }

    // MARK: Path prefix

    @Test func pathPrefixesArePathShaped() {
        // `%20` and `%2E` are refused on purpose: a percent escape that decodes
        // to a space or a dot would let one path prefix be written two ways.
        for prefix in ["/repos/a", "/a/b-c_d.e", "/a~b", "/a;b", "/a/b;c", "/a%41"] {
            #expect(throws: Never.self) { try SecretRules.validatePathPrefix(prefix) }
        }
        for prefix in [
            "repos/a", "/repos/a/", "/repos//a", "/repos/./a", "/repos/../a", "/a b",
            "/a%2f", "/a%2e", "/a%25", "/a%zz", "/a%2", "/a%", "/a\"b", "/a%20b",
        ] {
            #expect(throws: SecretFault.pathPrefixNotUnderstood) {
                try SecretRules.validatePathPrefix(prefix)
            }
        }
        #expect(throws: SecretFault.pathPrefixTooLong) {
            try SecretRules.validatePathPrefix("/" + String(repeating: "a", count: 1_024))
        }
    }

    // MARK: Location

    @Test func locationsNameWhereTheKeyGoes() throws {
        #expect(throws: Never.self) { try SecretLocation(wire: "authorization_bearer") }
        #expect(try SecretLocation(wire: "header:X-Api-Key") == .header("X-Api-Key"))
        #expect(try SecretLocation(wire: "query:api_key") == .query("api_key"))
        #expect(try SecretLocation(wire: "json_pointer:/api/key") == .jsonPointer("/api/key"))
    }

    @Test func refusedHeaderNamesAreRefusedInEveryCase() {
        for name in ["Host", "host", "HOST", "Cookie", "cookie", "Content-Length", "content-length", "Authorization", "AUTHORIZATION"] {
            #expect(throws: SecretFault.headerNameRefused, "\(name) must be refused") {
                try SecretLocation.header(name).validate()
            }
        }
        #expect(throws: Never.self) { try SecretLocation.header("X-Api-Key").validate() }
        // A header name is an RFC 9110 token: no spaces, no colons, not empty.
        for name in ["", "X Api-Key", "X:Api", "X(Api)"] {
            let expected: SecretFault = name.isEmpty ? .locationMalformed : .headerNameNotAToken
            if name == "X(Api)" {
                // Parentheses are not token characters in RFC 9110.
                #expect(throws: SecretFault.headerNameNotAToken) {
                    try SecretLocation.header(name).validate()
                }
            } else {
                #expect(throws: expected) { try SecretLocation.header(name).validate() }
            }
        }
        #expect(throws: SecretFault.headerNameTooLong) {
            try SecretLocation.header(String(repeating: "a", count: 65)).validate()
        }
    }

    @Test func queryNamesAndJSONPointersFollowTheirOwnRules() {
        #expect(throws: Never.self) { try SecretLocation.query("api_key-1.x").validate() }
        #expect(throws: SecretFault.queryNameMalformed) { try SecretLocation.query("api key").validate() }
        #expect(throws: SecretFault.queryNameMalformed) { try SecretLocation.query("").validate() }
        #expect(throws: SecretFault.queryNameTooLong) {
            try SecretLocation.query(String(repeating: "a", count: 65)).validate()
        }
        #expect(throws: Never.self) { try SecretLocation.jsonPointer("/a/b~0c~1d").validate() }
        for pointer in ["a", "/a~", "/a~2", "/a b", "/a\u{00e9}"] {
            #expect(throws: SecretFault.jsonPointerMalformed) {
                try SecretLocation.jsonPointer(pointer).validate()
            }
        }
        #expect(throws: SecretFault.jsonPointerTooLong) {
            try SecretLocation.jsonPointer("/" + String(repeating: "a", count: 256)).validate()
        }
    }

    // MARK: Material

    @Test func materialSizesAreTheVaults() {
        #expect(throws: Never.self) { try SecretMaterial.apiKey("k").validate() }
        #expect(throws: SecretFault.apiKeyEmpty) { try SecretMaterial.apiKey("").validate() }
        #expect(throws: SecretFault.apiKeyTooLong) {
            try SecretMaterial.apiKey(String(repeating: "k", count: 8_193)).validate()
        }
        #expect(throws: Never.self) {
            try SecretMaterial.apiKey(String(repeating: "k", count: 8_192)).validate()
        }
        #expect(throws: SecretFault.usernameTooLong) {
            try SecretMaterial.siteLogin(
                username: String(repeating: "u", count: 257), password: "p", otpauth: nil
            ).validate()
        }
        #expect(throws: SecretFault.passwordTooLong) {
            try SecretMaterial.siteLogin(
                username: "u", password: String(repeating: "p", count: 1_025), otpauth: nil
            ).validate()
        }
    }

    // MARK: One-time passwords

    @Test func TOTPURIsAreCheckedParameterByParameter() {
        let good = [
            "otpauth://totp/acme:me?secret=JBSWY3DPEHPK3PXP",
            "otpauth://totp/acme?secret=JBSWY3DPEHPK3PXP&algorithm=SHA256&digits=8&period=15",
            "otpauth://totp/acme?secret=JBSWY3DP&algorithm=SHA512&digits=6&period=120&issuer=Acme",
        ]
        for uri in good {
            #expect(throws: Never.self) { try SecretRules.validateOTPAuth(uri) }
        }
        let cases: [(String, SecretFault)] = [
            ("not a url", .otpauthNotUnderstood),
            ("https://totp/acme?secret=JBSWY3DP", .otpauthNotUnderstood),
            ("otpauth://hotp/acme?secret=JBSWY3DP&counter=1", .otpauthNotTOTP),
            // A TOTP URI names a label; `otpauth://totp/` has none.
            ("otpauth://totp/?secret=JBSWY3DP", .otpauthNotUnderstood),
            ("otpauth://totp/acme?secret=", .otpauthSecretMalformed),
            ("otpauth://totp/acme?secret=JBSWY3DP&secret=JBSWY3DP", .otpauthParameterRepeated),
            ("otpauth://totp/acme?secret=JBSWY3DP&counter=1", .otpauthParameterUnknown),
            ("otpauth://totp/acme?secret=jbswy3dp", .otpauthSecretMalformed),
            // Two characters is a full byte once padded, which base32 cannot
            // spell: AE is one byte, but E alone leaves five bits that are not
            // padding, so a lone character is what must be refused.
            ("otpauth://totp/acme?secret=E", .otpauthSecretMalformed),
            ("otpauth://totp/acme", .otpauthSecretMalformed),
            ("otpauth://totp/acme?secret=JBSWY3DP&algorithm=MD5", .otpauthAlgorithmUnsupported),
            ("otpauth://totp/acme?secret=JBSWY3DP&digits=7", .otpauthDigitsUnsupported),
            ("otpauth://totp/acme?secret=JBSWY3DP&period=14", .otpauthPeriodOutOfRange),
            ("otpauth://totp/acme?secret=JBSWY3DP&period=121", .otpauthPeriodOutOfRange),
            ("otpauth://totp/acme?secret=JBSWY3DP&period=abc", .otpauthPeriodOutOfRange),
        ]
        for (uri, fault) in cases {
            #expect(throws: fault, "\(uri) should have been refused") {
                try SecretRules.validateOTPAuth(uri)
            }
        }
    }

    // MARK: Card reference

    @Test func cardRefsArePrintableAndBounded() {
        #expect(throws: Never.self) { try SecretRules.validateCardRef("card-7") }
        #expect(throws: SecretFault.cardRefNotUnderstood) { try SecretRules.validateCardRef("") }
        #expect(throws: SecretFault.cardRefNotUnderstood) { try SecretRules.validateCardRef("card 7") }
        #expect(throws: SecretFault.cardRefTooLong) {
            try SecretRules.validateCardRef(String(repeating: "c", count: 65))
        }
    }

    // MARK: Envelope shape

    @Test func envelopesHoldOneToSixteenUniqueItems() {
        func envelope(_ items: [SecretEnvelope.Item]) -> SecretEnvelope {
            SecretEnvelope(
                decision: .allow, duration: .hour, grantExpiresAtMillis: 1_700_003_600_000,
                issuedAtMillis: 1_700_000_000_000, deviceFingerprint: "1", items: items)
        }
        let item = SecretEnvelope.Item(
            requestID: "01HF7YAT000000000000000001",
            statementSHA256: String(repeating: "a", count: 64))
        #expect(throws: SecretFault.envelopeNotUnderstood) { try envelope([]).validated() }
        #expect(throws: SecretFault.envelopeTooLarge(17)) {
            try envelope(Array(repeating: item, count: 17).enumerated().map { index, item in
                SecretEnvelope.Item(
                    requestID: CrockfordULID.make(date: Date(), entropy: [UInt8(index)] + Array(repeating: 0, count: 9)),
                    statementSHA256: item.statementSHA256)
            }).validated()
        }
        #expect(throws: Never.self) { try envelope([item]).validated() }
        // Duplicate ids, a non-ULID id and a non-hex hash are all refused.
        #expect(throws: SecretFault.envelopeNotUnderstood) { try envelope([item, item]).validated() }
        for bad in [
            SecretEnvelope.Item(requestID: "01HF7YAT00000000000000000", statementSHA256: item.statementSHA256),
            SecretEnvelope.Item(requestID: "81HF7YAT000000000000000001", statementSHA256: item.statementSHA256),
            SecretEnvelope.Item(requestID: "01HF7YAT00000000000000000I", statementSHA256: item.statementSHA256),
            SecretEnvelope.Item(requestID: item.requestID, statementSHA256: String(repeating: "A", count: 64)),
            SecretEnvelope.Item(requestID: item.requestID, statementSHA256: String(repeating: "a", count: 63)),
        ] {
            #expect(throws: SecretFault.envelopeNotUnderstood) { try envelope([bad]).validated() }
        }
    }

    /// A delete's expiry is the request's own, and a fresh `hour` grant expires
    /// an hour after it was issued.
    @Test func grantExpiryFollowsTheDuration() {
        #expect(
            SecretEnvelopeTimes.grantExpiry(for: .hour, issuedAtMillis: 1_000, requestExpiresAtMillis: 9)
                == 3_601_000)
        #expect(
            SecretEnvelopeTimes.grantExpiry(for: .once, issuedAtMillis: 1_000, requestExpiresAtMillis: 9)
                == 601_000)
        #expect(
            SecretEnvelopeTimes.grantExpiry(for: .session, issuedAtMillis: 1_000, requestExpiresAtMillis: 9)
                == 86_401_000)
        #expect(
            SecretEnvelopeTimes.grantExpiry(for: .permanent, issuedAtMillis: 1_000, requestExpiresAtMillis: 9)
                == 0)
        #expect(
            SecretEnvelopeTimes.grantExpiry(for: .none, issuedAtMillis: 1_000, requestExpiresAtMillis: 9)
                == 9)
    }

    // MARK: Sealed size and deposit ids

    @Test func aCiphertextOverTheCapIsRefusedBeforeSending() throws {
        let target = try SecretDepositTarget(
            SecretReply.DepositKeys(
                memberID: "fed-computer:22222222222222222222222222222222",
                keys: [.init(
                    state: "current", keyID: String(repeating: "0", count: 16),
                    publicKey: Data(repeating: 0x57, count: 32))]))
        let sender = try SecretDepositKey(privateKeyRawRepresentation: Data(repeating: 0x03, count: 32))
        // Every material field is inside its own limit here, yet the sealed
        // plaintext is over 16,384 bytes: the ciphertext cap is what refuses it,
        // and it is checked before anything is sent.
        #expect(throws: SecretFault.ciphertextTooLong) {
            try SecretDeposit.prepare(
                depositID: "01HF7YAT000000000000000001", target: target, name: "key",
                origin: "https://example.com",
                username: String(repeating: "u", count: 256),
                password: String(repeating: "p", count: 1_024),
                otpauth: "otpauth://totp/acme?secret=" + String(repeating: "A", count: 15_000),
                sender: sender)
        }
    }

    @Test func aRecipientKeyOfTheWrongSizeIsRefused() throws {
        let sender = try SecretDepositKey(privateKeyRawRepresentation: Data(repeating: 0x03, count: 32))
        #expect(throws: SecretFault.noRecipientKey) {
            try sender.seal(plaintext: Data([1]), aad: Data(), recipientPublicKey: Data(repeating: 1, count: 31))
        }
        #expect(throws: SecretFault.noRecipientKey) {
            try sender.seal(plaintext: Data([1]), aad: Data(), recipientPublicKey: Data(repeating: 0, count: 32))
        }
    }

    @Test func depositIDsAreCanonicalULIDs() {
        #expect(CrockfordULID.isCanonical("01ARZ3NDEKTSV4RRFFQ69G5FAV"))
        for text in [
            "01ARZ3NDEKTSV4RRFFQ69G5FA", "01ARZ3NDEKTSV4RRFFQ69G5FAV0",
            "81ARZ3NDEKTSV4RRFFQ69G5FAV", "01ARZ3NDEKTSV4RRFFQ69G5FAI",
            "01arz3ndektsv4rrffq69g5fav",
        ] {
            #expect(!CrockfordULID.isCanonical(text), "\(text) is not a canonical ULID")
        }
        #expect(throws: SecretFault.depositIDNotCanonicalULID(.depositID)) {
            try CrockfordULID.requireCanonical("not-a-ulid", as: .depositID)
        }
    }

    /// A minted ULID is canonical, sorts by its timestamp, and carries its
    /// entropy in the low bits.
    @Test func mintedULIDsAreCanonicalAndTimeOrdered() {
        let earlier = Date(timeIntervalSince1970: 1_700_000_000)
        let later = Date(timeIntervalSince1970: 1_700_000_001)
        let first = CrockfordULID.make(date: earlier, entropy: Data(repeating: 0, count: 10))
        let second = CrockfordULID.make(date: later, entropy: Data(repeating: 0, count: 10))
        #expect(CrockfordULID.isCanonical(first))
        #expect(CrockfordULID.isCanonical(second))
        #expect(first < second, "a ULID does not sort by its timestamp")
        #expect(first.prefix(10) == "01HF7YAT00", "the timestamp half differs from the vectors'")
        #expect(CrockfordULID.isCanonical(CrockfordULID.makeNow()))
    }

    // MARK: Content-free faults

    @Test func faultsNeverQuoteTheRefusedValue() {
        let fault = SecretFault.nameNotUnderstood
        #expect(!fault.sentence.contains("key"))
        #expect(!SecretFault.headerNameRefused.sentence.contains("X-Secret"))
    }
}
