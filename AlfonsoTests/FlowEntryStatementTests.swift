import Foundation
import Testing
import UIKit
@testable import Alfonso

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
            let body = try #require(FlowSecretsCard.body(card, members: .oneFakeVault), "\(kind)")
            let item = try #require(body.items.first)
            #expect(body.items.count == 1)
            #expect(body.flow == (try SecretFlowIdentity.sample))
            #expect(body.memberID == Self.memberID)
            #expect(body.askingMemberID == nil)
            #expect(body.vaultComputer == 0)
            #expect(item.request.requestID == FlowSecretsSamples.firstID)
            #expect(item.request.statement == bytes)
            #expect(item.request.expiresAtMillis == Self.expiry)
            #expect(FlowSecretsCard.earliestExpiry(body) == Self.expiry)
            #expect(item.statement.use == .apiKey(host: "x.test", pathPrefix: "/repos/a", location: "header:X-Api-Key", methods: ["GET"]))
            let line = FlowSecretsCard.secretLine(item.statement)
            switch kind {
            case .credential:
                #expect(item.statement.entry == .credential(id: "tokenkey:example:team",
                    incarnation: "fedcba9876543210fedcba9876543210", name: "review_key.one"))
                #expect(line.name == "review_key.one")
                #expect(line.kind == "Saved key")
                #expect(line.savedKeyID == "tokenkey:example:team")
                #expect(line.provider == nil)
            case .connect:
                #expect(item.statement.entry == .connect(connectRef: "flow:connect_2", name: "review_key.two", provider: "example-key"))
                #expect(line.name == "review_key.two")
                #expect(line.kind == "Connection")
                #expect(line.savedKeyID == nil)
                #expect(line.provider == "example-key")
            }
            #expect(FlowSecretsCard.useDetails(item.statement) == [
                .destination("Used on x.test, under /repos/a", explanation: nil),
                .location("Key goes in the X-Api-Key header"), .methods("Only GET requests"),
            ])
        }
    }

    @Test func theCardNamesTheSavedKeyWithoutItsRevision() throws {
        let pins = [
            ("Team:Équipe Ops / Key #2:west", "fedcba9876543210fedcba9876543210"),
            ("tokenkey:example:team", "rev-β:New/3"),
            ("Team:Équipe Ops / Key #2:west", "rev-β:New/3"),
        ]
        for (id, incarnation) in pins {
            let bytes = try statement(.credential) { root in
                root["credential"] = ["id": id, "incarnation": incarnation, "name": "review_key.one"]
            }
            let body = try #require(FlowSecretsCard.body(try record(bytes), members: .oneFakeVault))
            let item = try #require(body.items.first)
            #expect(item.statement.entry == .credential(id: id, incarnation: incarnation, name: "review_key.one"))
            #expect(item.request.statement == bytes)
            let line = FlowSecretsCard.secretLine(item.statement)
            #expect(line.name == "review_key.one")
            #expect(line.kind == "Saved key")
            #expect(line.savedKeyID?.utf8.elementsEqual(id.utf8) == true)
            #expect(line.provider == nil)
        }
    }

    @Test func fullSavedKeyIDsWrapAndDistinguishTwoEntriesWithTheSameName() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let prefix = "apikey:example:" + String(repeating: "a", count: 132)
        let id = prefix + "\n\u{202e}\u{200B}⟦U+000A⟧work"
        let first = try statement(.credential, credentialID: id)
        let second = try statement(.credential, credentialID: prefix + "home") { entry in
            entry["request_id"] = FlowSecretsSamples.secondID
        }
        let wire = try FlowSecretsSamples.record { body in
            body["secrets"] = FlowSecretsSamples.entries([
                (FlowSecretsSamples.firstID, first), (FlowSecretsSamples.secondID, second),
            ])
        }
        let expected = ["Saved key: " + prefix + "⟦U+000A⟧⟦U+202E⟧⟦U+200B⟧⟦U+27E6⟧U+000A⟦U+27E7⟧work",
                        "Saved key: " + prefix + "home"]
        let fixture = SecretSessionFixture()
        let store = ElicitationStore(clients: [fixture.vault], makeSecretSession: { _ in fixture.session() })
        let body = try #require(FlowSecretsCard.body(wire, members: store.secretVaultMembers))
        #expect(body.items.map(\.request.statement) == [first, second])
        for category in [UIContentSizeCategory.large, .accessibilityExtraExtraExtraLarge] {
            let card = FlowSecretsCardView(store: store, record: wire, computerName: "Studio")
            try await AppearanceProbe.withWindow(in: scene, style: .light, category: category, make: { ApprovalCardTestHost(card) }) { _, _ in
                card.refreshContent()
                card.frame.size.width = 320
                card.setNeedsLayout()
                card.layoutIfNeeded()
                @MainActor func views(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap { views($0) } }
                let all = views(card)
                let names = all.compactMap { $0 as? ApprovalLiteralText }.filter { $0.text == "review_key.one" }
                let details = all.compactMap { $0 as? VaultAccessLiteralLine }
                try #require(names.count == 2 && details.count == 2)
                #expect(details.map(\.accessibilityLabel) == expected)
                #expect(!all.contains { $0.accessibilityLabel?.contains("fedcba9876543210") == true })
                for index in details.indices {
                    let detail = details[index]
                    let name = names[index]
                    let frame = detail.convert(detail.bounds, to: card)
                    #expect(frame.minY >= name.convert(name.bounds, to: card).maxY - 0.5)
                    #expect(frame.width > 0 && frame.maxX <= card.bounds.width)
                    let lines = detail.lines(for: frame.width)
                    #expect(lines.count > 2)
                    let joined = lines.map(\.string).joined()
                        .replacingOccurrences(of: VaultAccessLiteral.isolate, with: "")
                        .replacingOccurrences(of: VaultAccessLiteral.endIsolate, with: "")
                    #expect(joined == expected[index])
                    let label = try #require(detail.subviews.compactMap { $0 as? UILabel }.first)
                    #expect(label.sizeThatFits(CGSize(width: frame.width, height: .greatestFiniteMagnitude)).height <= frame.height + 1)
                    if let folder = try TestRenders.folder("flow-keys") {
                        let format = UIGraphicsImageRendererFormat()
                        format.scale = 2
                        let image = UIGraphicsImageRenderer(bounds: detail.bounds, format: format).pngData { context in
                            PaperPalette.card.setFill()
                            context.fill(detail.bounds)
                            detail.layer.render(in: context.cgContext)
                        }
                        try image.write(to: folder.appendingPathComponent("\(index)-\(category.rawValue).png"))
                    }
                }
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
            #expect(FlowSecretsCard.useLines(entry).first == "Used on x.test, every path")
            #expect(FlowSecretsCard.useDetails(entry).first == .destination("Used on x.test, every path", explanation: nil))
        }
    }

    @Test func aNewEntryMustBeLocalAndBoundToTheCardsFlowAndRequest() throws {
        let members = SecretVaultMembers(memberIDs: [Self.memberID, Self.otherMemberID])
        for kind in Kind.allCases {
            let bytes = try statement(kind)
            let card = try record(bytes)
            #expect(FlowSecretsCard.body(card, members: members) != nil, "\(kind)")
            var otherComputer = card
            otherComputer.computer = 1
            #expect(FlowSecretsCard.body(otherComputer, members: members) == nil)
            #expect(FlowSecretsCard.body(try record(bytes, requestID: FlowSecretsSamples.secondID), members: members) == nil)
            let wrongVersion = try record(bytes) { body in
                var identity = try #require(body["flow_identity"] as? [String: Any])
                identity["version"] = 8
                body["flow_identity"] = identity
            }
            #expect(FlowSecretsCard.body(wrongVersion, members: members) == nil)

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

    @Test func oneUnreadableEntryLeavesTheWholeCardUnchangedAndSendsNothing() async throws {
        let first = try statement(.credential)
        let unreadable = try statement(.connect) {
            $0["request_id"] = FlowSecretsSamples.secondID
            $0["asking_member_id"] = Self.otherMemberID
        }
        let card = try FlowSecretsSamples.record { body in
            body["secrets"] = FlowSecretsSamples.entries([
                (FlowSecretsSamples.firstID, first), (FlowSecretsSamples.secondID, unreadable),
            ])
        }
        let fixture = SecretSessionFixture()
        let store = ElicitationStore(clients: [fixture.vault], now: { SecretSessionFixture.issuedAt },
                                     makeSecretSession: { _ in fixture.session() })
        store.apply(page: ElicitationListPage(records: [card], unreadable: []))
        let model = store.flowSecretsModel(for: card)
        #expect(store.canAnswer(card))
        #expect(FlowSecretsCard.body(card, members: .oneFakeVault) == nil)
        #expect(model.allowBlocker(card, members: .oneFakeVault, nowMillis: 1_700_000_000_000) == FlowSecretsCard.unreadableLine)
        await model.allow(card, store: store, computer: "Studio", now: SecretSessionFixture.issuedAt)
        #expect(model.stage == .choosing)
        #expect(model.results.isEmpty)
        #expect(model.heldEnvelope == nil)
        #expect(model.offersDecline)
        #expect(fixture.maker.keysMade == 0)
        #expect(fixture.maker.signatures == 0)
        #expect(await fixture.vault.calls.isEmpty)
    }

    private static func changeUse(_ root: inout [String: Any], _ field: String, _ value: Any) {
        var use = root["use"] as? [String: Any] ?? [:]
        use[field] = value
        root["use"] = use
    }
}
