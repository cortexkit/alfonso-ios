import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The data the vault sends back: deposit keys, its own member id, the list with
/// its grants, the delete request and the per-item results.
struct SecretReplyTests {
    fileprivate static let member = "fed-computer:22222222222222222222222222222222"

    @Test func depositKeysKeepOnlyACurrentKeyForSealing() throws {
        let body = Data(
            """
            {"member_id":"\(Self.member)","keys":[
              {"state":"next","key_id":"0123456789abcdef","pub":"\(String(repeating: "2", count: 64))"},
              {"state":"current","key_id":"fedcba9876543210","pub":"\(String(repeating: "1", count: 64))"}
            ]}
            """.utf8)
        let reply = try SecretReply.depositKeys(from: body)
        #expect(reply.memberID == Self.member)
        #expect(reply.keys.count == 2)
        let current = try #require(reply.current)
        #expect(current.keyID == "fedcba9876543210")
        // The target seals only to the current key, never to a next or unknown one.
        let target = try SecretDepositTarget(reply)
        #expect(target.publicKey == Data(repeating: 0x11, count: 32))
        #expect(target.memberID == Self.member)
        #expect(target.keyID == "fedcba9876543210")
    }

    @Test func depositKeysWithoutACurrentKeyOfferNothingToSealTo() throws {
        let body = Data(
            #"{"member_id":"\#(Self.member)","keys":[{"state":"next","key_id":"0123456789abcdef","pub":"\#(String(repeating: "1", count: 64))"}]}"#
                .utf8)
        let reply = try SecretReply.depositKeys(from: body)
        #expect(reply.current == nil)
        #expect(throws: SecretFault.noRecipientKey) { try SecretDepositTarget(reply) }
    }

    @Test func aMalformedDepositKeyRefusesTheWholeReply() {
        for body in [
            #"{"keys":[]}"#,
            #"{"member_id":"fed-computer:zz","keys":[]}"#,
            #"{"member_id":"\#(Self.member)"}"#,
            #"{"member_id":"\#(Self.member)","keys":[{"state":"current","key_id":"0123456789ABCDEF","pub":"\#(String(repeating: "1", count: 64))"}]}"#,
            #"{"member_id":"\#(Self.member)","keys":[{"state":"current","key_id":"0123456789abcdef","pub":"\#(String(repeating: "1", count: 62))"}]}"#,
        ] {
            #expect(throws: (any Error).self, "\(body.prefix(24))… should have been refused") {
                try SecretReply.depositKeys(from: Data(body.utf8))
            }
        }
    }

    @Test func depositStatusNamesTheIncarnation() throws {
        let stored = try SecretReply.depositStatus(
            from: Data(#"{"status":"stored","incarnation":"\#(String(repeating: "ab", count: 16))"}"#.utf8))
        #expect(stored.stored)
        #expect(stored.incarnation == String(repeating: "ab", count: 16))
        let already = try SecretReply.depositStatus(from: Data(#"{"status":"already_stored"}"#.utf8))
        #expect(!already.stored)
        #expect(already.incarnation == nil)
        #expect(throws: (any Error).self) {
            try SecretReply.depositStatus(from: Data(#"{"status":"stored"}"#.utf8))
        }
        #expect(throws: (any Error).self) {
            try SecretReply.depositStatus(from: Data(#"{"status":"mystery"}"#.utf8))
        }
    }

    @Test func theListCarriesMetadataAndGrantsButNoMaterial() throws {
        let body = Data(
            """
            {"secrets":[
              {"name":"github","kind":"agent_api_key","incarnation":"0123456789abcdef0123456789abcdef",
               "state":"active","host":"api.github.com","path_prefix":"/repos/a","location":"authorization_bearer",
               "grants":[
                 {"grant_id":"01ARZ3NDEKTSV4RRFFQ69G5FAV","scope":{"owner":"prefrontal","kind":"head","ref":"agent-a"},
                  "coverage":"scope","duration":"permanent"},
                 {"grant_id":"01ARZ3NDEKTSV4RRFFQ69G5FAW","scope":{"owner":"prefrontal","kind":"worker","ref":"H"},
                  "coverage":"scope","duration":"hour","expires_at_ms":1700003600000,"last_use_ms":1700000100000}
               ]},
              {"name":"example","kind":"site_login","incarnation":"0123456789abcdef0123456789abcdee",
               "state":"corrupt","origin":"https://example.com","grants":[]}
            ]}
            """.utf8)
        let entries = try SecretReply.list(from: body)
        #expect(entries.map(\.name) == ["github", "example"])
        let github = entries[0]
        #expect(github.isActive)
        #expect(github.scope == .apiKey(host: "api.github.com", pathPrefix: "/repos/a", location: "authorization_bearer"))
        #expect(github.grants.count == 2)
        #expect(github.grants[0].duration == "permanent")
        #expect(github.grants[0].expiresAtMillis == nil, "a permanent grant has no expiry")
        #expect(github.grants[0].lastUsedMillis == nil)
        #expect(github.grants[1].expiresAtMillis == 1_700_003_600_000)
        #expect(github.grants[1].lastUsedMillis == 1_700_000_100_000)
        #expect(github.grants[1].scope == .init(owner: "prefrontal", kind: "worker", ref: "H"))
        let example = entries[1]
        #expect(!example.isActive)
        #expect(example.scope == .siteLogin(origin: "https://example.com"))
        // Nothing secret-shaped reaches the decoder: the list has no field for
        // material, so there is nothing to redact.
        #expect(String(decoding: body, as: UTF8.self).contains("ciphertext") == false)
    }

    /// A row whose fields don't fit its kind is still listed, marked unreadable,
    /// rather than dropped: the person must be able to see what the vault holds.
    @Test func anUnreadableRowIsStillListed() throws {
        let body = Data(
            #"{"secrets":[{"name":"k","kind":"agent_api_key","incarnation":"\#(String(repeating: "0", count: 32))","state":"active","origin":"https://x.test","grants":[]},{"name":"n","kind":"something_new","incarnation":"\#(String(repeating: "0", count: 32))","state":"active","grants":[]}]}"#
                .utf8)
        let entries = try SecretReply.list(from: body)
        #expect(entries.count == 2)
        #expect(entries[0].scope == .unreadable)
        #expect(entries[1].scope == .unreadable)
    }

    /// A secret whose `grants` is missing, null or not a list makes the whole
    /// reply unreadable. Reading it as no grants would tell the person no
    /// agent may use the secret and offer nothing to revoke.
    @Test func aMissingOrMalformedGrantsFieldRefusesTheReply() throws {
        let row = #""name":"k","kind":"agent_api_key","incarnation":"\#(String(repeating: "0", count: 32))","state":"active","host":"x.test","location":"authorization_bearer""#
        for grants in ["", #","grants":null"#, #","grants":"none""#, #","grants":{}"#] {
            #expect(throws: SecretReplyFault.malformed("secrets[0].grants"), "grants\(grants) was read") {
                try SecretReply.list(from: Data(#"{"secrets":[{\#(row)\#(grants)}]}"#.utf8))
            }
        }
        #expect(try SecretReply.list(from: Data(#"{"secrets":[{\#(row),"grants":[]}]}"#.utf8))[0].grants.isEmpty)
    }

    /// The Secrets page keeps the last good list on screen, marked as not
    /// current, when a later list has an unreadable grants field.
    @Test @MainActor func thePageKeepsTheLastListWhenGrantsCanNotBeRead() async {
        let fixture = SecretSessionFixture()
        await fixture.vault.script(.secretList, .body(SecretGolden.listResult))
        await fixture.vault.always(.secretList, .body(
            #"{"secrets":[{"name":"key","kind":"agent_api_key","incarnation":"0123456789abcdef0123456789abcdef","state":"active","host":"x.test","path_prefix":"/repos/a","location":"header:X-Api-Key"}]}"#))
        let model = SecretsViewModel(home: .fixed(
            session: fixture.session(), memberID: fixture.vault.vaultMemberID ?? "", computerName: "Studio"))
        await model.reload()
        let first = model.entries
        #expect(first.flatMap(\.grants).count == 2)
        await model.reload()
        #expect(model.entries == first, "a reply without grants replaced the list")
        #expect(model.isShowingStale)
    }

    /// A status the app doesn't know is never shown as the computer wrote it.
    @Test func anUnexpectedStatusIsNotEchoed() {
        let fault = SecretReplyFault.unexpectedStatus("<script>pwned</script>")
        #expect(!fault.sentence.contains("pwned"))
        #expect(fault.sentence == "The computer answered in a way this app didn't expect.")
    }

    @Test func aDeleteRequestNamesItsStatementBytes() throws {
        let statement = Data(#"{"v":"ck-secret-delete-statement/v1"}"#.utf8)
        let body = Data(
            """
            {"status":"approval_required","request_id":"01HF7YAT000000000000000001",
             "statement_b64url":"\(Base64URL.encode(statement))","expires_at_ms":1700000600000}
            """.utf8)
        let request = try SecretReply.deleteRequest(from: body)
        #expect(request.requestID == "01HF7YAT000000000000000001")
        #expect(request.statement == statement, "the statement bytes are kept exactly")
        #expect(request.expiresAtMillis == 1_700_000_600_000)
    }

    @Test func aRevokeAnswersWhetherTheGrantIsGone() throws {
        #expect(try SecretReply.revokeOutcome(from: Data(#"{"outcome":"revoked"}"#.utf8)))
        #expect(try !SecretReply.revokeOutcome(from: Data(#"{"outcome":"not_found"}"#.utf8)))
        #expect(throws: (any Error).self) {
            try SecretReply.revokeOutcome(from: Data(#"{"outcome":"maybe"}"#.utf8))
        }
    }
}
