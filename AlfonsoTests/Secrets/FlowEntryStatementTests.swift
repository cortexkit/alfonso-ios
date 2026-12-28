import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor
struct FlowEntryStatementTests {
    private enum Kind: String, CaseIterable {
        case credential, connect
    }

    private static let memberID = "fed-computer:22222222222222222222222222222222"
    private static let otherMemberID = "fed-computer:33333333333333333333333333333333"
    private static let expiry: Int64 = 1_700_000_123_456

    // Build entry statements in the existing flow-install card to exercise
    // the reader independently of how the computer produced the card.
    private func statement(
        _ kind: Kind, credentialID: String = "tokenkey:example:team", edit: (inout [String: Any]) -> Void = { _ in }
    ) throws -> Data {
        try FlowSecretsSamples.statement { object in
            object["secret"] = nil
            object["request_expires_at_ms"] = Self.expiry
            switch kind {
            case .credential:
                object["v"] = "ck-secret-flow-credential-statement/v1"
                object["credential"] = ["id": credentialID, "incarnation": "fedcba9876543210fedcba9876543210",
                                        "name": "review_key.one"]
            case .connect:
                object["v"] = "ck-secret-flow-connect-statement/v1"
                object["connect"] = ["connect_ref": "flow:connect_2", "name": "review_key.two", "provider": "example-key"]
            }
            edit(&object)
        }
    }

    private func record(
        _ bytes: Data, requestID: String = FlowSecretsSamples.firstID,
        edit: (inout [String: Any]) throws -> Void = { _ in }
    ) throws -> ElicitationRecord {
        try FlowSecretsSamples.record { body in
            body["secrets"] = FlowSecretsSamples.entries([(requestID, bytes)])
            try edit(&body)
        }
    }

    @Test func signedIdentityRequestAndScopeReadWithoutRewritingTheBytes() throws {
        for kind in Kind.allCases {
            let bytes = try statement(kind)
            let card = try record(bytes)
            let body = try #require(FlowSecretsCard.summary(card, members: .oneFakeVault), "\(kind)")
            let entries = try #require(card.flowSecrets?.entries)
            let item = try #require(entries.first)
            let carried = try #require(item.statementB64URL.flatMap(Base64URL.decode))
            let parsed = try SecretFlowStatement(bytes: carried)
            #expect(entries.count == 1)
            #expect(body.flow == (try SecretFlowIdentity.sample))
            #expect(parsed.memberID == Self.memberID)
            #expect(parsed.askingMemberID == nil)
            #expect(item.requestID == FlowSecretsSamples.firstID)
            #expect(carried == bytes)
            #expect(parsed.requestExpiresAtMillis == Self.expiry)
            #expect(body.expiresAtMs == Self.expiry)
            #expect(parsed.use == .apiKey(host: "x.test", pathPrefix: "/repos/a", location: "header:X-Api-Key", methods: ["GET"]))
            switch kind {
            case .credential:
                #expect(parsed.entry == .credential(id: "tokenkey:example:team",
                    incarnation: "fedcba9876543210fedcba9876543210", name: "review_key.one"))
            case .connect:
                #expect(parsed.entry == .connect(connectRef: "flow:connect_2", name: "review_key.two", provider: "example-key"))
            }
        }
    }

    @Test func credentialPinsRequireANonemptyStringIdAndAStringIncarnation() throws {
        let invalid: [(field: String, value: Any?, fault: SecretReplyFault)] = [
            ("id", nil, .missing("id")), ("id", "", .malformed("credential")),
            ("id", 7, .malformed("credential")), ("incarnation", true, .malformed("credential")),
        ]
        for (field, value, fault) in invalid {
            let bytes = try statement(.credential) { root in
                var entry = root["credential"] as? [String: Any] ?? [:]
                entry[field] = value
                root["credential"] = entry
            }
            #expect(throws: fault) { try SecretFlowStatement(bytes: bytes) }
        }
    }

    @Test func slashCoversEveryPathOnlyOnTheSignedHost() throws {
        for kind in Kind.allCases {
            let bytes = try statement(kind) { Self.changeUse(&$0, "path_prefix", "/") }
            let entry = try SecretFlowStatement(bytes: bytes)
            #expect(entry.use == .apiKey(host: "x.test", pathPrefix: "/", location: "header:X-Api-Key", methods: ["GET"]))
        }
    }

    @Test func aNewEntryMustBeLocalAndBoundToTheCardsFlowAndRequest() throws {
        let members = SecretVaultMembers(memberIDs: [Self.memberID, Self.otherMemberID])
        for kind in Kind.allCases {
            let bytes = try statement(kind)
            let card = try record(bytes)
            #expect(FlowSecretsCard.summary(card, members: members) != nil, "\(kind)")
            var otherComputer = card
            otherComputer.computer = 1
            #expect(FlowSecretsCard.summary(otherComputer, members: members) == nil)
            #expect(FlowSecretsCard.summary(try record(bytes, requestID: FlowSecretsSamples.secondID), members: members) == nil)
            let wrongVersion = try record(bytes) { body in
                var identity = try #require(body["flow_identity"] as? [String: Any])
                identity["version"] = 8
                body["flow_identity"] = identity
            }
            #expect(FlowSecretsCard.summary(wrongVersion, members: members) == nil)

            let forwarded = try statement(kind) { $0["asking_member_id"] = Self.otherMemberID }
            #expect(throws: SecretReplyFault.self) { try SecretFlowStatement(bytes: forwarded) }
            let wrongForwardedTag = try statement(kind) {
                $0["v"] = "ck-secret-flow-statement/v2"
                $0["asking_member_id"] = Self.otherMemberID
            }
            #expect(throws: SecretReplyFault.self) { try SecretFlowStatement(bytes: wrongForwardedTag) }
        }
    }

    @Test func aStatementRejectsMixedPartialAndNoncanonicalForms() throws {
        for kind in Kind.allCases {
            let edits: [(inout [String: Any]) -> Void] = [
                { $0[kind.rawValue] = nil },
                { $0[kind.rawValue] = ["name": "partial"] },
                { $0["secret"] = ["name": "extra"] },
                { $0[kind == .connect ? "credential" : "connect"] = ["name": "other_entry"] },
                { $0["durations"] = ["permanent"] },
                { $0["request_expires_at_ms"] = true },
                { $0["request_id"] = "not-a-ulid" },
                { $0["member_id"] = "not-a-member" },
                {
                    var identity = $0["flow"] as? [String: Any] ?? [:]
                    identity["flow_id"] = "ck-secret-flow-connect-statement/v1"
                    $0["flow"] = identity
                },
            ]
            for edit in edits {
                let bytes = try statement(kind, edit: edit)
                #expect(throws: SecretReplyFault.self) { try SecretFlowStatement(bytes: bytes) }
            }
            let object = try SecretStatementReader.object(statement(kind))
            let pretty = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted])
            #expect(throws: SecretReplyFault.malformed("statement")) { try SecretFlowStatement(bytes: pretty) }
        }
    }

    @Test func unsafeEntryValuesAreUnreadable() throws {
        for kind in Kind.allCases {
            let invalid: [(String, String)] = [
                ("name", "line\nbreak"), ("name", "review\u{202e}key"), ("name", ""),
            ] + (kind == .connect ? [
                ("connect_ref", "bad/reference"), ("connect_ref", String(repeating: "a", count: 129)),
                ("provider", ""), ("provider", "example\u{200b}key"), ("provider", "Example"),
                ("provider", String(repeating: "a", count: 65)),
            ] : [])
            for (field, value) in invalid {
                let bytes = try statement(kind) { root in
                    var entry = root[kind.rawValue] as? [String: String] ?? [:]
                    entry[field] = value
                    root[kind.rawValue] = entry
                }
                #expect(throws: SecretReplyFault.malformed(kind.rawValue), "\(kind) \(field)") {
                    try SecretFlowStatement(bytes: bytes)
                }
            }
        }
    }

    @Test func entryUseRefusesInvalidHttpPlacementsPathsAndMethods() throws {
        let invalid: [(String, Any)] = [
            ("location", "future:target"), ("location", "query:key"), ("location", "json_pointer:/key"),
            ("location", "authorization_basic:user"), ("location", "header:"), ("location", "header:AuThOrIzAtIoN"),
            ("location", "header:Bad Header"), ("location", "header:" + String(repeating: "a", count: 65)),
            ("host", "*.x.test"), ("path_prefix", ""), ("path_prefix", "/repos/a/"), ("path_prefix", "/repos?x=1"),
            ("methods", [String]()), ("methods", ["get"]), ("methods", ["GET", "GET"]), ("methods", ["POST", "GET"]),
            ("methods", ["AAAA", "BBBB", "CCCC", "DDDD", "EEEE", "FFFF"]),
            ("methods", [String(repeating: "A", count: 17)]),
        ]
        for kind in Kind.allCases {
            for (field, value) in invalid {
                let bytes = try statement(kind) { root in Self.changeUse(&root, field, value) }
                #expect(throws: SecretReplyFault.malformed("use"), "\(kind) \(field): \(value)") {
                    try SecretFlowStatement(bytes: bytes)
                }
            }
        }
    }

    @Test func allCredentialIdsReadTheSameSignedHttpShape() throws {
        let longPath = "/" + String(repeating: "a", count: 520)
        for id in ["tokenkey:example", "apikey:example", "Team:Équipe Ops / Key #2:west"] {
            for location in ["authorization_bearer", "header:X-Api-Key"] {
                let bytes = try statement(.credential, credentialID: id) { root in
                    Self.changeUse(&root, "location", location)
                    Self.changeUse(&root, "path_prefix", longPath)
                    Self.changeUse(&root, "methods", ["GET", "HEAD", "REPORT"])
                }
                #expect(try SecretFlowStatement(bytes: bytes).use == .apiKey(host: "x.test", pathPrefix: longPath,
                    location: location, methods: ["GET", "HEAD", "REPORT"]), "\(id) \(location)")
            }
            for (field, value) in [("methods", ["HEAD", "HEAD"]), ("location", "query:key"),
                                   ("location", "header:AuThOrIzAtIoN")] as [(String, Any)] {
                let bytes = try statement(.credential, credentialID: id) { Self.changeUse(&$0, field, value) }
                #expect(throws: SecretReplyFault.malformed("use"), "\(id) \(field)") {
                    try SecretFlowStatement(bytes: bytes)
                }
            }
        }
    }

    private static func changeUse(_ root: inout [String: Any], _ field: String, _ value: Any) {
        var use = root["use"] as? [String: Any] ?? [:]
        use[field] = value
        root["use"] = use
    }
}
