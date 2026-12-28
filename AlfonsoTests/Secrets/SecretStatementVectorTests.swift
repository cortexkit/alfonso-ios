import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The re-pinned vault vectors and the contract's golden replies, read through
/// the decoders the app itself uses.
struct SecretStatementVectorTests {
    /// The approval statement names the asking agent by `agent_id`, never by a
    /// display name, and every field reads back as the vault wrote it.
    @Test func theApprovalStatementCarriesTheAgentID() throws {
        let approval = try SecretVectors.cases()[0]
        let statement = try SecretUseStatement(bytes: approval.statementBytes[0])
        #expect(statement.agentID == "agent-A")
        #expect(statement.requestID == "01HF7YAT000000000000000001")
        #expect(statement.memberID == SecretFakeVault.memberID)
        let historicalOwner = try "reserved:" + HistoricalPrefrontalSample.moduleID()
        #expect(statement.scope == .init(owner: historicalOwner, kind: "head", ref: "H", epoch: 7))
        #expect(statement.coverage == "scope")
        #expect(statement.secret == .init(
            name: "key", kind: "agent_api_key", incarnation: "00000000000000000000000000000149"))
        #expect(statement.use == .apiKey(host: "x.test", pathPrefix: "/repos/a", location: "header:X-Api-Key"))
        #expect(statement.durations == [.once, .hour, .session, .permanent])
        #expect(statement.requestExpiresAtMillis == 1_700_000_600_000)
        // The older pin's statements named a display name under `agent`.
        let text = String(decoding: approval.statementBytes[0], as: UTF8.self)
        #expect(!text.contains("\"agent\":"))
    }

    /// Every statement in the four cases decodes as its kind.
    @Test func everyVectorStatementDecodes() throws {
        for requestCase in try SecretVectors.cases() {
            for bytes in requestCase.statementBytes {
                if requestCase.name == "delete" {
                    _ = try SecretDeleteStatement(bytes: bytes)
                } else {
                    _ = try SecretUseStatement(bytes: bytes)
                }
            }
        }
    }

    @Test func theDeleteStatementNamesTheSecret() throws {
        let deleteCase = try SecretVectors.cases()[1]
        let statement = try SecretDeleteStatement(bytes: deleteCase.statementBytes[0])
        #expect(statement.secret.name == "key")
        #expect(statement.secret.incarnation == "00000000000000000000000000000149")
        #expect(statement.memberID == SecretFakeVault.memberID)
        #expect(statement.requestExpiresAtMillis == 1_700_000_600_000)
    }

    /// The contract's golden delete reply is the vector's delete statement.
    @Test func theGoldenDeleteReplyDecodesToTheVectorStatement() throws {
        let reply = try SecretReply.deleteRequest(from: Data(SecretGolden.deleteStatementResult.utf8))
        let deleteCase = try SecretVectors.cases()[1]
        #expect(reply.statement == deleteCase.statementBytes[0])
        #expect(reply.requestID == "01HF7YAT000000000000000001")
        #expect(reply.expiresAtMillis == 1_700_000_600_000)
    }

    /// A statement with a key it shouldn't have, or without one it should, is
    /// refused rather than half-read. Each edited statement is written back in
    /// canonical form, so the key set is what is refused, not the encoding.
    @Test func aStatementOutsideItsKeySetIsRefused() throws {
        let approval = try SecretVectors.cases()[0].statementBytes[0]
        var object = try #require(try JSONSerialization.jsonObject(with: approval) as? [String: Any])
        func canonical() throws -> Data { try #require(SecretCanonicalJSON.encode(object)) }
        object["agent"] = "Alice"
        #expect(throws: SecretReplyFault.self) {
            try SecretUseStatement(bytes: try canonical())
        }
        object["agent"] = nil
        object["agent_id"] = nil
        #expect(throws: SecretReplyFault.missing("agent_id")) {
            try SecretUseStatement(bytes: try canonical())
        }
        object["agent_id"] = NSNull()
        #expect(try SecretUseStatement(bytes: try canonical()).agentID == nil)
    }

    /// A delete statement must be canonical JCS bytes, as a use statement
    /// must: a space, or a key written twice at the top or inside `secret`, is
    /// refused, for both kinds. A repeated key with two values is the case
    /// that matters: one reader takes the first value and another the last.
    @Test func bothStatementKindsRefuseRepeatedKeysAndOtherNonCanonicalBytes() throws {
        let use = try SecretVectors.cases()[0].statementBytes[0]
        let delete = try SecretVectors.cases()[1].statementBytes[0]
        func edited(_ bytes: Data, _ old: String, _ new: String) throws -> Data {
            let text = String(decoding: bytes, as: UTF8.self)
            try #require(text.contains(old), "setup: \(old) isn't in the statement")
            return Data(text.replacingOccurrences(of: old, with: new).utf8)
        }
        let id = #""request_id":"01HF7YAT000000000000000001""#
        let name = #""name":"key""#
        for (kind, bytes) in [("use", use), ("delete", delete)] {
            let variants = [
                ("a repeated top-level key", try edited(bytes, id, id + "," + id)),
                ("a top-level key repeated with another value",
                 try edited(bytes, id, #""request_id":"01HF7YAT000000000000000002","# + id)),
                ("a repeated key inside secret", try edited(bytes, name, name + "," + name)),
                ("a key inside secret repeated with another value",
                 try edited(bytes, name, #""name":"other","# + name)),
                ("a space", try edited(bytes, "{", "{ ")),
            ]
            for (what, variant) in variants {
                if kind == "use" {
                    #expect(throws: (any Error).self, "a use statement with \(what) was read") {
                        try SecretUseStatement(bytes: variant)
                    }
                } else {
                    #expect(throws: (any Error).self, "a delete statement with \(what) was read") {
                        try SecretDeleteStatement(bytes: variant)
                    }
                }
            }
        }
        // The untouched bytes still read.
        _ = try SecretUseStatement(bytes: use)
        _ = try SecretDeleteStatement(bytes: delete)
    }

    /// The offered durations follow the contract: at least one, none twice,
    /// in the order once, hour, session, permanent, and only permanent for a
    /// coverage that includes the agent's workers. Anything else is
    /// unreadable.
    @Test func aStatementOfferingDurationsOutsideTheContractIsRefused() throws {
        func statement(coverage: String = "scope", _ durations: [String]) throws -> Data {
            try SecretUseSamples.statement {
                $0["coverage"] = coverage
                $0["durations"] = durations
            }
        }
        for durations in [[], ["hour", "once"], ["once", "once"], ["permanent", "session"], ["once", "none"], ["forever"]] {
            #expect(throws: SecretReplyFault.malformed("durations"), "\(durations) was read") {
                try SecretUseStatement(bytes: try statement(durations))
            }
        }
        for durations in [["once", "permanent"], ["hour"], ["session", "permanent"]] {
            #expect(throws: SecretReplyFault.malformed("durations"), "workers offered \(durations)") {
                try SecretUseStatement(bytes: try statement(coverage: "agent_and_workers", durations))
            }
        }
        #expect(try SecretUseStatement(bytes: try statement(coverage: "agent_and_workers", ["permanent"])).durations
            == [.permanent])
        #expect(try SecretUseStatement(bytes: try statement(["hour", "permanent"])).durations == [.hour, .permanent])
    }

    @Test func theGoldenRepliesDecode() throws {
        let entries = try SecretReply.list(from: Data(SecretGolden.listResult.utf8))
        #expect(entries.count == 2)
        #expect(entries[0].scope == .apiKey(host: "x.test", pathPrefix: "/repos/a", location: "header:X-Api-Key"))
        #expect(entries[0].grants[0].expiresAtMillis == nil)
        #expect(entries[0].grants[0].lastUsedMillis == 1_700_000_001_000)
        #expect(entries[1].scope == .siteLogin(origin: "https://x.test"))
        #expect(entries[1].grants[0].scope.kind == "worker")
        #expect(entries[1].grants[0].expiresAtMillis == 1_700_003_600_000)

        let keys = try SecretReply.depositKeys(from: Data(SecretGolden.depositKeysResult.utf8))
        #expect(keys.current?.publicKey == (try SecretVectors.deposit().recipientPublicKey))

        #expect(try SecretReply.registrationAnswer(from: Data(#"{"status":"stored"}"#.utf8)) == .stored)
        #expect(try SecretReply.registrationAnswer(from: Data(#"{"status":"already_stored"}"#.utf8)) == .alreadyStored)
        let stored = try SecretReply.depositStatus(
            from: Data(#"{"status":"stored","incarnation":"0123456789abcdef0123456789abcdef"}"#.utf8))
        #expect(stored.stored && stored.incarnation == "0123456789abcdef0123456789abcdef")
        #expect(try SecretReply.depositStatus(from: Data(#"{"status":"already_stored"}"#.utf8)).stored == false)

        let results = try SecretReply.results(from: Data(SecretGolden.approveResult.utf8))
        #expect(results.map(\.isGranted) == [true, false])
        #expect(try SecretReply.results(from: Data(SecretGolden.deleteResult.utf8)).map(\.isGranted) == [true])
        #expect(try SecretReply.revokeOutcome(from: Data(#"{"outcome":"revoked"}"#.utf8)) == true)

        let refusal = try #require(SecretRefusal(reply: Data(#"{"error":{"code":"approval_invalid","class":"permanent"}}"#.utf8)))
        #expect(refusal.known == .approvalInvalid)
    }
}

/// Where an API key goes, checked at each rule's edge, through the same
/// checks the entry screen uses.
struct SecretLocationEdgeTests {
    @Test func headerNames() {
        #expect((try? SecretLocation.header(String(repeating: "a", count: 64)).validate()) != nil)
        #expect(throws: SecretFault.headerNameTooLong) {
            try SecretLocation.header(String(repeating: "a", count: 65)).validate()
        }
        for refused in ["Host", "COOKIE", "content-length", "Authorization", "aUtHoRiZaTiOn"] {
            #expect(throws: SecretFault.headerNameRefused) { try SecretLocation.header(refused).validate() }
        }
        #expect((try? SecretLocation.header("X-Api-Key").validate()) != nil)
        #expect((try? SecretLocation.header("x!#$%&'*+-.^_`|~9").validate()) != nil, "every token character")
        for bad in ["X Api", "X:Key", "Ключ", "a\"b", "(x)"] {
            #expect(throws: SecretFault.headerNameNotAToken) { try SecretLocation.header(bad).validate() }
        }
        #expect(throws: SecretFault.locationMalformed) { try SecretLocation.header("").validate() }
        #expect(throws: SecretFault.headerNameTooLong, "64 characters but more than 64 bytes") {
            try SecretLocation.header(String(repeating: "é", count: 33)).validate()
        }
    }

    @Test func queryNames() {
        #expect((try? SecretLocation.query(String(repeating: "q", count: 64)).validate()) != nil)
        #expect(throws: SecretFault.queryNameTooLong) {
            try SecretLocation.query(String(repeating: "q", count: 65)).validate()
        }
        #expect((try? SecretLocation.query("api_key.v-2").validate()) != nil)
        for bad in ["", "api key", "a=b", "a&b", "k~"] {
            #expect(throws: SecretFault.queryNameMalformed) { try SecretLocation.query(bad).validate() }
        }
    }

    @Test func jsonPointers() {
        #expect((try? SecretLocation.jsonPointer("/" + String(repeating: "p", count: 255)).validate()) != nil)
        #expect(throws: SecretFault.jsonPointerTooLong) {
            try SecretLocation.jsonPointer("/" + String(repeating: "p", count: 256)).validate()
        }
        #expect((try? SecretLocation.jsonPointer("/auth/a~0b~1c").validate()) != nil)
        for bad in ["auth", "/a~2", "/a~", "/a b", ""] {
            #expect(throws: SecretFault.jsonPointerMalformed) { try SecretLocation.jsonPointer(bad).validate() }
        }
    }

    /// The wire spellings read back, and Bearer has no default: it is its own
    /// spelling, sent explicitly.
    @Test func wireSpellings() throws {
        #expect(SecretLocation.authorizationBearer.wire == "authorization_bearer")
        #expect(try SecretLocation(wire: "header:X-Api-Key") == .header("X-Api-Key"))
        #expect(try SecretLocation(wire: "query:key") == .query("key"))
        #expect(try SecretLocation(wire: "json_pointer:/a") == .jsonPointer("/a"))
        #expect(throws: SecretFault.locationNotUnderstood) { try SecretLocation(wire: "cookie:x") }
    }

    /// A TOTP period far past any integer is out of range, not a crash.
    @Test func aHugeTOTPPeriodIsOutOfRange() {
        #expect(throws: SecretFault.otpauthPeriodOutOfRange) {
            try SecretRules.validateOTPAuth("otpauth://totp/x:a?secret=JBSWY3DP&period=18446744073709551615")
        }
        #expect((try? SecretRules.validateOTPAuth("otpauth://totp/x:a?secret=JBSWY3DP&period=120")) != nil)
        #expect(throws: SecretFault.otpauthPeriodOutOfRange) {
            try SecretRules.validateOTPAuth("otpauth://totp/x:a?secret=JBSWY3DP&period=121")
        }
    }

    /// The entry screen puts each fault under its own field, and Bearer is
    /// chosen when the screen opens.
    @Test @MainActor func theEntryScreenNamesTheFieldThatFailed() {
        let model = SecretEntryModel(
            session: SecretSessionFixture().session(), computerName: "Studio", existingNames: ["github"])
        #expect(model.locationChoice == .bearer)
        model.name = "github"
        model.host = "api_example.com"
        model.pathPrefix = "/v1/"
        model.locationChoice = .header
        model.locationValue = "Cookie"
        #expect(model.validate() == nil)
        #expect(model.errors[.name] == "Studio already has a secret called github. Choose another name.")
        #expect(model.errors[.host] == SecretFault.hostNotUnderstood.sentence)
        #expect(model.errors[.pathPrefix] == SecretFault.pathPrefixNotUnderstood.sentence)
        #expect(model.errors[.location] == SecretFault.headerNameRefused.sentence)
        #expect(model.errors[.key] == SecretFault.apiKeyEmpty.sentence)

        model.name = "openai"
        model.host = "api.openai.com"
        model.pathPrefix = ""
        model.locationChoice = .bearer
        model.apiKey = "sk-0123456789-one"
        let draft = model.validate()
        #expect(model.errors.isEmpty)
        #expect(draft?.scope == .apiKey(host: "api.openai.com", pathPrefix: nil, location: .authorizationBearer))
    }
}

/// What the Secrets page says about each secret and grant.
struct SecretPresentationTests {
    private static let now = Date(timeIntervalSince1970: 1_700_000_061)

    @Test func theGoldenListReadsAsAPersonWouldSeeIt() throws {
        let entries = try SecretReply.list(from: Data(SecretGolden.listResult.utf8))
        #expect(SecretPresentation.kindLabel(entries[0].kind) == "API key")
        #expect(SecretPresentation.useLines(entries[0]) == [
            "Used on x.test, under /repos/a", "Key goes in the X-Api-Key header",
        ])
        #expect(SecretPresentation.kindLabel(entries[1].kind) == "Site login")
        #expect(SecretPresentation.useLines(entries[1]) == ["Signs in at https://x.test"])

        let permanent = entries[0].grants[0]
        #expect(SecretPresentation.holder(permanent) == "A Fonso", "the scope ref is not shown")
        #expect(SecretPresentation.grantDetails(permanent, now: Self.now) == "Until revoked · Last used 1 min ago")

        let hour = entries[1].grants[0]
        #expect(SecretPresentation.holder(hour) == "A worker")
        #expect(SecretPresentation.grantDetails(hour, now: Self.now) == "For an hour · Ends in 58 min · Last used just now")
    }

    @Test func locationsAndEdgeCases() {
        #expect(SecretPresentation.locationLine("authorization_bearer")
            == "Key goes in the Authorization header, as a bearer token")
        #expect(SecretPresentation.locationLine("query:api_key") == "Key goes in the api_key query parameter")
        #expect(SecretPresentation.locationLine("json_pointer:/auth/token") == "Key goes in the JSON body at /auth/token")
        let everyPath = SecretListEntry(
            name: "k", kind: "agent_api_key", incarnation: "", state: "active",
            scope: .apiKey(host: "x.test", pathPrefix: nil, location: "authorization_bearer"), grants: [])
        #expect(SecretPresentation.useLines(everyPath).first == "Used on x.test, every path")
        let grant = SecretGrantSummary(
            grantID: "g", scope: .init(owner: "reserved:prefrontal", kind: "head", ref: "H"),
            coverage: "agent_and_workers", duration: "once", expiresAtMillis: 1_700_000_000_000, lastUsedMillis: nil)
        #expect(SecretPresentation.holder(grant) == "A Fonso and its workers")
        #expect(SecretPresentation.grantDetails(grant, now: Self.now) == "Once · Ended · Not used yet")
        #expect(SecretPresentation.span(3 * 86_400) == "3 days")
        #expect(SecretPresentation.span(3_600) == "1 hour")
    }

    @Test @MainActor func theEmptyListAndTheReadFailureHaveTheirOwnWords() async {
        let fixture = SecretSessionFixture()
        let model = SecretsViewModel(home: .fixed(
            session: fixture.session(), memberID: fixture.vault.vaultMemberID ?? "", computerName: nil))
        #expect(model.phase == .loading)
        await model.reload()
        #expect(model.phase == .loaded([]))

        let offline = SecretSessionFixture()
        await offline.vault.always(.secretList, .lost)
        let failing = SecretsViewModel(home: .fixed(
            session: offline.session(), memberID: offline.vault.vaultMemberID ?? "", computerName: "Studio"))
        await failing.reload()
        #expect(failing.phase == .failed(TroubleNote("Couldn't reach Studio. Pull down to try again.")))
    }
}

/// The phone's fingerprint, which a signed delete names as
/// `device_fingerprint`, is callosum's device fingerprint: the lowercase hex of
/// the first 16 bytes of SHA-256 over the 32-byte raw X25519 static public key
/// (callosum `crates/fed-core/src/identity.rs`). A different rule would get
/// every signed delete refused as `approval_invalid`.
struct SecretPhoneFingerprintTests {
    @Test(arguments: [
        // Callosum's own vector key.
        ("8520f0098930a754748b7ddcb43ef75a0dbf3a0d26381af4eba4a98eaa9b4e6a", "300c9c9603b92a4b39ed3958bf924011"),
        // A simulator pool device's key, as callosum names that device.
        ("d4a27798662af25f4ae912636332813d4fc49c789988f33267a2785723c24dd9", "016c5d40d67e1d3259f1771192c8e969"),
    ])
    func theFingerprintIsCallosums(publicKeyHex: String, fingerprint: String) throws {
        let key = try SecretVectors.bytes(publicKeyHex)
        #expect(key.count == 32)
        #expect(ComputerFingerprint.of(key) == fingerprint)
    }
}

/// The vault's forwarded (`v2`) statements, pinned byte for byte, read
/// through the app's own statement readers; and the ways a v2 statement is
/// refused before any computer is looked at.
struct SecretForwardedStatementTests {
    /// Both files are the vault's, unchanged: the SHA-256 and size the vault
    /// published for them. Each Cingulate folder's `SHA256SUMS` covering them
    /// is checked by `SecretUseV2SampleTests` and `FlowSecretsV2SampleTests`.
    @Test func theVectorsArePinnedByteForByte() throws {
        for file in [SecretForwardedVectors.use, SecretForwardedVectors.flow] {
            let data = try SecretForwardedVectors.data(file)
            #expect(data.count == file.byteCount, "\(file.name) changed size")
            #expect(SecretUseSamples.sha256(data) == file.sha256, "\(file.name) changed")
        }
    }

    /// Every forwarded use case reads through the production reader as the
    /// vault wrote it, and its `statement_sha256` is the digest of its bytes.
    @Test func everyForwardedUseCaseReads() throws {
        let cases = try SecretForwardedVectors.cases(SecretForwardedVectors.use)
        #expect(cases.map(\.name) == ["forwarded-use-api-key", "forwarded-use-site-login"])
        for vector in cases {
            #expect(SecretUseSamples.sha256(vector.bytes) == vector.statementSHA256, "\(vector.name)")
            #expect(SecretCanonicalJSON.encode(vector.object) == vector.bytes, "\(vector.name): bytes aren't its object")
            let statement = try SecretUseStatement(bytes: vector.bytes)
            #expect(statement.requestID == vector.requestID)
            #expect(statement.memberID == vector.memberID)
            #expect(statement.askingMemberID == vector.askingMemberID)
            #expect(statement.memberID == SecretForwardedVectors.homeMemberID)
            #expect(statement.askingMemberID == SecretForwardedVectors.askingMemberID)
            #expect(statement.agentID == "agent-A")
        }
        let login = try SecretUseStatement(bytes: cases[1].bytes)
        #expect(login.secret.kind == "site_login")
    }

    /// Every forwarded flow case reads through the production reader too.
    @Test func everyForwardedFlowCaseReads() throws {
        let cases = try SecretForwardedVectors.cases(SecretForwardedVectors.flow)
        #expect(cases.map(\.name) == ["forwarded-flow-api-key", "forwarded-flow-site-login"])
        for vector in cases {
            #expect(SecretUseSamples.sha256(vector.bytes) == vector.statementSHA256, "\(vector.name)")
            #expect(SecretCanonicalJSON.encode(vector.object) == vector.bytes, "\(vector.name): bytes aren't its object")
            let statement = try SecretFlowStatement(bytes: vector.bytes)
            #expect(statement.requestID == vector.requestID)
            #expect(statement.memberID == vector.memberID)
            #expect(statement.askingMemberID == vector.askingMemberID)
        }
    }

    /// A local (`v1`) statement reads with no asker, as before.
    @Test func aLocalStatementHasNoAsker() throws {
        #expect(try SecretUseStatement(bytes: SecretUseSamples.statement()).askingMemberID == nil)
        #expect(try SecretFlowStatement(bytes: FlowSecretsSamples.statement()).askingMemberID == nil)
    }

    /// A v2 statement's key set is exactly v1's plus `asking_member_id`: one
    /// without the asker, or with any other key added, is refused; and so is
    /// a v1 statement carrying an asker.
    @Test func aForwardedStatementOutsideItsKeySetIsRefused() throws {
        #expect(throws: SecretReplyFault.missing("asking_member_id")) {
            try SecretUseStatement(bytes: SecretForwardedVectors.useStatement { $0["asking_member_id"] = nil })
        }
        #expect(throws: SecretReplyFault.malformed("statement")) {
            try SecretUseStatement(bytes: SecretForwardedVectors.useStatement { $0["home_member_id"] = "x" })
        }
        #expect(throws: SecretReplyFault.missing("agent_id")) {
            try SecretUseStatement(bytes: SecretForwardedVectors.useStatement { $0["agent_id"] = nil })
        }
        #expect(throws: SecretReplyFault.malformed("statement")) {
            try SecretUseStatement(bytes: SecretUseSamples.statement {
                $0["asking_member_id"] = SecretForwardedVectors.askingMemberID
            })
        }
        #expect(throws: SecretReplyFault.missing("asking_member_id")) {
            try SecretFlowStatement(bytes: SecretForwardedVectors.flowStatement { $0["asking_member_id"] = nil })
        }
        #expect(throws: SecretReplyFault.malformed("statement")) {
            try SecretFlowStatement(bytes: SecretForwardedVectors.flowStatement { $0["agent_id"] = "agent-A" })
        }
        #expect(throws: SecretReplyFault.malformed("statement")) {
            try SecretFlowStatement(bytes: FlowSecretsSamples.statement {
                $0["asking_member_id"] = SecretForwardedVectors.askingMemberID
            })
        }
    }

    /// The home vault never forwards a request to itself, so an asker that is
    /// the serving vault is refused; so is an asker that isn't a member id.
    @Test func anAskerThatIsTheVaultOrNotAMemberIDIsRefused() throws {
        for asker in [SecretForwardedVectors.homeMemberID, "fed-computer:1111", "computer-a", "FED-COMPUTER:11111111111111111111111111111111"] {
            #expect(throws: SecretReplyFault.malformed("asking_member_id"), "\(asker) was read") {
                try SecretUseStatement(bytes: SecretForwardedVectors.useStatement { $0["asking_member_id"] = asker })
            }
            #expect(throws: SecretReplyFault.malformed("asking_member_id"), "\(asker) was read") {
                try SecretFlowStatement(bytes: SecretForwardedVectors.flowStatement { $0["asking_member_id"] = asker })
            }
        }
    }

    /// A version this build doesn't know is refused, whatever its keys; so
    /// is a statement of the other kind's version. The fleet version (`v4`)
    /// is known, but only with its own `mode` member.
    @Test func anUnknownVersionIsRefused() throws {
        for version in ["ck-secret-use-statement/v5", "ck-secret-flow-statement/v2", "ck-secret-use-statement/V2"] {
            #expect(throws: SecretReplyFault.malformed("v"), "\(version) was read") {
                try SecretUseStatement(bytes: SecretForwardedVectors.useStatement { $0["v"] = version })
            }
        }
        #expect(throws: SecretReplyFault.self, "a v4 without mode was read") {
            try SecretUseStatement(bytes: SecretForwardedVectors.useStatement { $0["v"] = SecretUseStatement.fleetTag })
        }
        for version in ["ck-secret-flow-statement/v4", "ck-secret-use-statement/v2"] {
            #expect(throws: SecretReplyFault.malformed("v"), "\(version) was read") {
                try SecretFlowStatement(bytes: SecretForwardedVectors.flowStatement { $0["v"] = version })
            }
        }
        #expect(throws: SecretReplyFault.missing("v")) {
            try SecretUseStatement(bytes: SecretForwardedVectors.useStatement { $0["v"] = nil })
        }
    }
}

/// Matching a statement's `member_id` and `asking_member_id` to the paired
/// computers, by the fingerprint of each computer's static public key.
struct SecretVaultMemberTests {
    private static let asker = SecretForwardedVectors.askingMemberID
    private static let home = SecretForwardedVectors.homeMemberID
    /// Computer 0 is the asker, 1 the home, 2 a third paired computer.
    private let members = SecretVaultMembers(memberIDs: [
        SecretVaultMemberTests.asker, SecretVaultMemberTests.home, "fed-computer:33333333333333333333333333333333",
    ])

    /// A computer's member id is `fed-computer:` and callosum's fingerprint of
    /// its 32-byte static key, as `ComputerFingerprint.of`
    /// names this phone; and a client's default member id is derived from its
    /// pinned key that way. A computer without a whole key has none.
    @Test func aMemberIDIsTheFingerprintOfTheComputersKey() {
        let key = "8520f0098930a754748b7ddcb43ef75a0dbf3a0d26381af4eba4a98eaa9b4e6a"
        #expect(ComputerFingerprint.vaultMember(computerID: key) == "fed-computer:300c9c9603b92a4b39ed3958bf924011")
        #expect(ComputerFingerprint.vaultMember(computerID: "computer-a") == nil)
        #expect(ComputerFingerprint.vaultMember(computerID: String(key.dropLast(2))) == nil)
        #expect(ComputerFingerprint.vaultMember(computerID: nil) == nil)
        #expect(KeyedClient(computerID: key).vaultMemberID == "fed-computer:300c9c9603b92a4b39ed3958bf924011")
        #expect(KeyedClient(computerID: nil).vaultMemberID == nil)
    }

    /// A forwarded statement from the card's own computer goes to the home it
    /// names.
    @Test func aForwardedStatementGoesToTheHome() {
        #expect(members.vaultComputer(memberID: Self.home, askingMemberID: Self.asker, cardComputer: 0) == 1)
    }

    /// A local statement goes to the card's own computer, and must name it.
    @Test func aLocalStatementGoesToTheCardsComputer() {
        #expect(members.vaultComputer(memberID: Self.home, askingMemberID: nil, cardComputer: 1) == 1)
        #expect(members.vaultComputer(memberID: Self.home, askingMemberID: nil, cardComputer: 0) == nil,
                "a local statement naming another computer's vault was routed there")
    }

    /// An asker that isn't the card's computer is refused, even when it is
    /// another paired computer.
    @Test func anAskerThatIsNotTheCardsComputerIsRefused() {
        #expect(members.vaultComputer(memberID: Self.home, askingMemberID: Self.asker, cardComputer: 2) == nil)
        #expect(members.vaultComputer(
            memberID: Self.home, askingMemberID: "fed-computer:44444444444444444444444444444444", cardComputer: 0) == nil)
    }

    /// A vault that is no paired computer is refused, for either version.
    @Test func aVaultThatIsNoPairedComputerIsRefused() {
        let stranger = "fed-computer:55555555555555555555555555555555"
        #expect(members.vaultComputer(memberID: stranger, askingMemberID: Self.asker, cardComputer: 0) == nil)
        #expect(members.vaultComputer(memberID: stranger, askingMemberID: nil, cardComputer: 0) == nil)
    }

    /// A forwarded statement whose vault is the card's own computer is
    /// refused: a request is forwarded only to another computer.
    @Test func aForwardedStatementServedByTheCardsComputerIsRefused() {
        #expect(members.vaultComputer(memberID: Self.asker, askingMemberID: Self.asker, cardComputer: 0) == nil)
    }

    /// Two paired entries with one key can't say which computer is meant, so
    /// neither is matched; nor is a computer whose key isn't known.
    @Test func anAmbiguousOrUnknownComputerIsRefused() {
        let twice = SecretVaultMembers(memberIDs: [Self.asker, Self.home, Self.home])
        #expect(twice.vaultComputer(memberID: Self.home, askingMemberID: Self.asker, cardComputer: 0) == nil)
        let unknownAsker = SecretVaultMembers(memberIDs: [nil, Self.home])
        #expect(unknownAsker.vaultComputer(memberID: Self.home, askingMemberID: Self.asker, cardComputer: 0) == nil)
    }
}

/// A client with nothing but a pinned key, so its member id is the default
/// one derived from that key.
private struct KeyedClient: ManagementClient {
    let computerID: String?

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        throw ManagementCallError(message: "\(method): not served")
    }
}
