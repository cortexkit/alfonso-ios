import CryptoKit
import Foundation
import Testing
@testable import Alfonso

/// Claustrum's published bytes are the independent reference for the phone's readers and encoders.
enum SecretMultiHostVectors {
    static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/secret-multi-host-vectors-v1")

    static func cases(_ file: String) throws -> [[String: Any]] {
        let bytes = try Data(contentsOf: folder.appendingPathComponent(file + ".json"))
        let object = try #require(try JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        return try #require(object["cases"] as? [[String: Any]])
    }

    static func canonical(_ object: [String: Any]) throws -> Data {
        try #require(SecretCanonicalJSON.encode(object))
    }

    static func bytes(_ value: Any?) throws -> Data {
        try #require((value as? String).flatMap(SecretVectors.hexBytes))
    }

    static func assertScope(_ scope: SecretExtendedScope, equals object: [String: Any]) throws {
        switch scope {
        case let .apiKey(rules, location):
            let expected = try #require(object["rules"] as? [[String: String]])
            #expect(rules.map(\.host) == expected.compactMap { $0["host"] })
            #expect(rules.map(\.pathPrefix) == expected.compactMap { $0["path_prefix"] })
            #expect(location == object["location"] as? String)
        case let .siteLogin(origins):
            #expect(origins == object["origins"] as? [String])
        }
    }
}

struct SecretMultiHostTests {
    @Test func emittedLoginOriginsRequireHTTPSAndAHost() throws {
        for origin in ["http://a.test", "a.test", "https://"] {
            #expect(throws: SecretReplyFault.malformed("origins"), "\(origin) was read") {
                try SecretExtendedScope(emitted: ["origins": [origin, "https://z.test"]], kind: "site_login")
            }
        }
    }

    @Test func emittedLoginOriginsRejectDuplicateDefaultHTTPSPort() throws {
        #expect(throws: SecretReplyFault.malformed("origins")) {
            try SecretExtendedScope(emitted: ["origins": ["https://a.test", "https://a.test:443"]], kind: "site_login")
        }
    }

    @Test func emittedLoginOriginsRejectNonadjacentDefaultPortDuplicate() throws {
        let origins = ["https://a.test", "https://a.test-other", "https://a.test:443"]
        #expect(throws: SecretReplyFault.malformed("origins")) {
            try SecretExtendedScope(emitted: ["origins": origins], kind: "site_login")
        }
    }

    @Test func emittedLoginOriginsRejectNonDefaultPort() {
        let origins = ["https://a.test", "https://a.test:8443"]
        #expect(throws: SecretReplyFault.malformed("origins")) {
            try SecretExtendedScope(emitted: ["origins": origins], kind: "site_login")
        }
    }

    @Test(arguments: [
        "A.test", "-a.test", "a-.test", "a.test.", "2001:DB8::1", "[::1]", "é.test",
        String(repeating: "a", count: 254),
    ]) func statementsRejectMalformedExactHost(_ host: String) throws {
        try expectStoredScopeRefused(kind: "agent_api_key", legacy: ["host": host, "path_prefix": ""], extended: [
            "rules": [["host": "*.example.test", "path_prefix": ""], ["host": host, "path_prefix": ""]],
        ], extendedFault: "rules")
    }

    @Test(arguments: ["*.A.test", "*.192.0.2.1", "*." + String(repeating: "a", count: 252)])
    func statementsRejectMalformedWildcardHost(_ host: String) throws {
        try expectStoredScopeRefused(kind: "agent_api_key", legacy: nil, extended: [
            "rules": [["host": host, "path_prefix": ""]],
        ], extendedFault: "rules")
    }

    @Test(arguments: [
        "/a//b", "/a/", "/a/%g0", "/a/%2e", "/a/%2E", "/a/..;parameters", "/a/%20", "/a/%2f",
        "/" + String(repeating: "a", count: 1_024),
    ]) func statementsRejectMalformedPathPrefix(_ prefix: String) throws {
        try expectStoredScopeRefused(kind: "agent_api_key", legacy: ["host": "a.test", "path_prefix": prefix], extended: [
            "rules": [["host": "*.example.test", "path_prefix": prefix]],
        ], extendedFault: "rules")
    }

    @Test(arguments: ["https://a.test/path", "https://a.test:8443", "https://a@b.test", "https://A.test"])
    func statementsRejectMalformedOrigin(_ origin: String) throws {
        try expectStoredScopeRefused(kind: "site_login", legacy: ["origin": origin], extended: [
            "origins": [origin, "https://z.test"],
        ], extendedFault: "origins")
    }

    @Test func storedScopesKeepLiteralSpellingAndDoNotCheckPublicSuffixes() throws {
        let prefix = "/;./%7e/" + String(repeating: "a", count: 1_016)
        let rules = [SecretHostRule(host: "*.github.io", pathPrefix: prefix),
                     SecretHostRule(host: "xn--bcher-kva." + String(repeating: "a", count: 239))]
        let scope = try SecretExtendedScope(emitted: [
            "rules": rules.map { ["host": $0.host, "path_prefix": $0.pathPrefix] },
            "location": "authorization_bearer",
        ], kind: "agent_api_key")
        #expect(scope == .apiKey(rules: rules, location: "authorization_bearer"))

        let origins = ["https://a.test:443", "https://b.test"]
        let login = try SecretExtendedScope(emitted: ["origins": origins], kind: "site_login")
        #expect(login == .siteLogin(origins: origins))
    }

    private func expectStoredScopeRefused(
        kind: String, legacy: [String: Any]?, extended: [String: Any], extendedFault: String
    ) throws {
        for (name, file) in [("use", SecretForwardedVectors.use), ("flow", SecretForwardedVectors.flow)] {
            let sample = try #require(try SecretForwardedVectors.cases(file).first { vector in
                (vector.object["secret"] as? [String: Any])?["kind"] as? String == kind
            })
            let originalUse = try #require(sample.object["use"] as? [String: Any])
            for version in [1, 2, 3] {
                guard var use = version == 3 ? extended : legacy else { continue }
                use["location"] = originalUse["location"]
                use["methods"] = originalUse["methods"]
                var object = sample.object
                if version == 1 { object["asking_member_id"] = nil }
                let tag = "ck-secret-\(name)-statement/v\(version)"
                object["v"] = tag
                object["use"] = use
                let bytes = try SecretMultiHostVectors.canonical(object)
                let fault = SecretReplyFault.malformed(version == 3 ? extendedFault : "use")
                if name == "use" {
                    #expect(throws: fault, "\(tag)") { try SecretUseStatement(bytes: bytes) }
                } else {
                    #expect(throws: fault, "\(tag)") { try SecretFlowStatement(bytes: bytes) }
                }
            }
        }
    }

    @Test func everyAgentStatementSampleReadsExactly() throws {
        var count = 0
        for sample in try SecretMultiHostVectors.cases("secret-approval-v3") {
            guard let object = sample["statement"] as? [String: Any] else { continue }
            count += 1
            let bytes = try SecretMultiHostVectors.bytes(sample["statement_jcs_hex"])
            #expect(SecretCanonicalJSON.encode(object) == bytes)
            #expect(HexEncoding.encode(Data(SHA256.hash(data: bytes))) == sample["statement_sha256"] as? String)
            let statement = try SecretUseStatement(bytes: bytes)
            let use = try #require(object["use"] as? [String: Any])
            guard case let .extended(scope) = statement.use else { Issue.record("Expected extended scope"); continue }
            try SecretMultiHostVectors.assertScope(scope, equals: use)
            #expect(statement.askingMemberID == object["asking_member_id"] as? String)
            #expect(SecretUseCard.useLines(statement) == scope.useLines)
            #expect(SecretUseCard.useDetails(statement) == SecretPresentation.useDetails(.extended(scope)))
        }
        #expect(count == 11)
    }

    @Test func everyFlowStatementSampleReadsExactly() throws {
        var count = 0
        for sample in try SecretMultiHostVectors.cases("secret-flow-approval-v3") {
            guard let object = sample["statement"] as? [String: Any] else { continue }
            count += 1
            let bytes = try SecretMultiHostVectors.bytes(sample["statement_jcs_hex"])
            #expect(SecretCanonicalJSON.encode(object) == bytes)
            #expect(HexEncoding.encode(Data(SHA256.hash(data: bytes))) == sample["statement_sha256"] as? String)
            let statement = try SecretFlowStatement(bytes: bytes)
            let use = try #require(object["use"] as? [String: Any])
            guard case let .extended(scope, methods) = statement.use else { Issue.record("Expected extended scope"); continue }
            try SecretMultiHostVectors.assertScope(scope, equals: use)
            #expect(methods == (use["methods"] as? [String] ?? []))
            #expect(statement.askingMemberID == object["asking_member_id"] as? String)
            for line in scope.useLines { #expect(FlowSecretsCard.useLines(statement).contains(line)) }
            #expect(FlowSecretsCard.useDetails(statement) == SecretPresentation.useDetails(.extended(scope))
                + (methods.isEmpty ? [] : [.methods(FlowSecretsCard.methodsLine(methods))]))
        }
        #expect(count == 11)
    }

    @Test func malformedScopesFailClosedInBothReaders() throws {
        for file in ["secret-approval-v3", "secret-flow-approval-v3"] {
            for sample in try SecretMultiHostVectors.cases(file) {
                guard let original = sample["statement"] as? [String: Any],
                      let use = original["use"] as? [String: Any] else { continue }
                var badUses: [[String: Any]] = []
                if let rules = use["rules"] as? [[String: Any]] {
                    var edited = use
                    edited["rules"] = Array(rules.reversed())
                    if rules.count > 1 { badUses.append(edited) }
                    edited["rules"] = [rules[0], rules[0]]
                    badUses.append(edited)
                    edited["rules"] = [["host": "a.x.test", "path_prefix": ""]]
                    badUses.append(edited)
                    edited["rules"] = (0..<9).map { ["host": "api\($0).x.test", "path_prefix": ""] }
                    badUses.append(edited)
                    edited["rules"] = [["host": "*.x.test"]]
                    badUses.append(edited)
                    edited["rules"] = [["host": "*.x.test", "path_prefix": "", "extra": ""]]
                    badUses.append(edited)
                    edited["rules"] = []
                    badUses.append(edited)
                    for host in ["*", "*.", "a.*.test", "*a.test", "*.*.test"] {
                        edited["rules"] = [["host": host, "path_prefix": ""]]
                        badUses.append(edited)
                    }
                    edited = use
                    edited["rules"] = nil
                    edited["host"] = "a.x.test"
                    edited["path_prefix"] = ""
                    badUses.append(edited)
                } else {
                    let origins = try #require(use["origins"] as? [String])
                    badUses += [["origins": Array(origins.reversed())], ["origins": [origins[0], origins[0]]],
                                ["origins": [origins[0]]], ["origins": []],
                                ["origins": (0..<5).map { "https://api\($0).x.test" }],
                                ["origins": ["https://*.x.test", "https://a.x.test"]],
                                ["origin": origins[0]], ["origins": origins, "extra": ""]]
                }
                var extra = use
                extra["extra"] = ""
                badUses.append(extra)
                for bad in badUses {
                    var object = original
                    object["use"] = bad
                    try expectUnreadable(object, file: file)
                }
                for version in ["v1", "v2", "v4"] {
                    var object = original
                    object["v"] = "ck-secret-\(file == "secret-approval-v3" ? "use" : "flow")-statement/\(version)"
                    if version == "v1" { object["asking_member_id"] = nil }
                    if version == "v2" { object["asking_member_id"] = "fed-computer:11111111111111111111111111111111" }
                    try expectUnreadable(object, file: file)
                }
                for asker in [NSNull(), "bad", try #require(original["member_id"])] as [Any] {
                    var object = original
                    object["asking_member_id"] = asker
                    try expectUnreadable(object, file: file)
                }
                var object = original
                object["unexpected"] = true
                try expectUnreadable(object, file: file)
                let bytes = try SecretMultiHostVectors.canonical(original)
                try expectUnreadableBytes(Data(" ".utf8) + bytes, file: file)
            }
        }
    }

    @Test func legacyShapesUnderV3KeepFieldSpecificRefusals() throws {
        for file in ["secret-approval-v3", "secret-flow-approval-v3"] {
            for sample in try SecretMultiHostVectors.cases(file) {
                guard var object = sample["statement"] as? [String: Any],
                      let use = object["use"] as? [String: Any] else { continue }
                if let rules = use["rules"] as? [[String: String]] {
                    var legacy: [String: Any] = [
                        "host": try #require(rules.first?["host"]),
                        "path_prefix": try #require(rules.first?["path_prefix"]),
                        "location": try #require(use["location"]),
                    ]
                    if let methods = use["methods"] { legacy["methods"] = methods }
                    object["use"] = legacy
                } else {
                    let origins = try #require(use["origins"] as? [String])
                    object["use"] = ["origin": try #require(origins.first)]
                }
                let bytes = try SecretMultiHostVectors.canonical(object)
                let fault = SecretReplyFault.malformed(use["rules"] == nil ? "origins" : "use")
                if file == "secret-approval-v3" {
                    #expect(throws: fault) { try SecretUseStatement(bytes: bytes) }
                } else {
                    #expect(throws: fault) { try SecretFlowStatement(bytes: bytes) }
                }
            }
        }
    }

    private func expectUnreadable(_ object: [String: Any], file: String) throws {
        try expectUnreadableBytes(SecretMultiHostVectors.canonical(object), file: file)
    }

    private func expectUnreadableBytes(_ bytes: Data, file: String) throws {
        if file == "secret-approval-v3" {
            #expect(throws: SecretReplyFault.self) { try SecretUseStatement(bytes: bytes) }
        } else {
            #expect(throws: SecretReplyFault.self) { try SecretFlowStatement(bytes: bytes) }
        }
    }

    @Test func scopeDetailsDistinguishDestinationsExplanationsAndKeyHandling() throws {
        let rules = [SecretHostRule(host: "*.openai.azure.com", pathPrefix: "/v1"),
                     SecretHostRule(host: "api.openai.com", pathPrefix: "")]
        let scope = SecretExtendedScope.apiKey(rules: rules, location: "authorization_bearer")
        let expected: [SecretScopeDetail] = [
            .destination("*.openai.azure.com/v1", explanation: "Covers any one name directly under openai.azure.com."),
            .destination("api.openai.com", explanation: nil),
            .location("Key goes in the Authorization header, as a bearer token"),
        ]
        #expect(SecretPresentation.useDetails(.extended(scope)) == expected)
        #expect(expected.map(\.systemImage) == ["network", "network", nil])

        let origins = ["https://a.test", "https://b.test", "https://c.test", "https://d.test"]
        #expect(SecretPresentation.useDetails(.extended(.siteLogin(origins: origins))) == [
            .destination("https://a.test", explanation: nil), .destination("https://b.test", explanation: nil),
            .destination("https://c.test", explanation: nil), .destination("https://d.test", explanation: nil),
        ])

        let legacyUse = try SecretUseStatement(bytes: SecretUseSamples.statement())
        let legacyDetails = SecretUseCard.useDetails(legacyUse)
        #expect(legacyDetails.map(\.systemImage) == ["network", nil])
        let legacyFlow = try SecretFlowStatement(bytes: FlowSecretsSamples.statement { object in
            object["use"] = ["host": "api.openai.com", "path_prefix": "",
                             "location": "authorization_bearer", "methods": ["GET", "POST"]]
        })
        #expect(FlowSecretsCard.useDetails(legacyFlow).last == .methods("Only GET and POST requests"))
        #expect(FlowSecretsCard.useDetails(legacyFlow).last?.systemImage == "network")
    }

    @Test func scopeOrderIsBytewiseAndWildcardsAreExplainedWithoutMatching() throws {
        let scope = try SecretExtendedScope(emitted: [
            "rules": [["host": "*.openai.azure.com", "path_prefix": "/v1"],
                      ["host": "api.openai.com", "path_prefix": ""],
                      ["host": "api.openai.com", "path_prefix": "/v1"]],
            "location": "authorization_bearer",
        ], kind: "agent_api_key")
        #expect(Array(scope.useLines.prefix(4)) == ["*.openai.azure.com/v1",
            "Covers any one name directly under openai.azure.com.", "api.openai.com", "api.openai.com/v1"])
        #expect(throws: SecretReplyFault.self) {
            try SecretExtendedScope(emitted: ["origins": ["https://z.test", "https://a.test"]], kind: "site_login")
        }
    }
}

struct SecretMultiHostDepositTests {
    @Test func everyDepositByteSampleKeepsSentOrder() throws {
        var count = 0
        for sample in try SecretMultiHostVectors.cases("secret-deposit-v2") {
            guard sample["aad_hex"] != nil else { continue }
            count += 1
            let params = try #require(sample["params"] as? [String: Any])
            let scope = try inputScope(params)
            let material = try material(sample)
            let aad = SecretFraming.depositAAD(
                depositID: try #require(params["deposit_id"] as? String),
                memberID: try #require(params["member_id"] as? String),
                name: try #require(params["name"] as? String), scope: scope)
            #expect(aad == (try SecretMultiHostVectors.bytes(sample["aad_hex"])))
            #expect(SecretFraming.depositPlaintext(material) == (try SecretMultiHostVectors.bytes(sample["plaintext_hex"])))
            let fields = params.compactMapValues { $0 as? String }.filter { !["host", "origin", "path_prefix"].contains($0.key) }
            if let extended = scope.extended {
                let request = SecretExtendedDepositRequest(fields: fields, scope: extended)
                let encoded = try #require(try JSONSerialization.jsonObject(with: JSONSerialization.data(withJSONObject: request.params)) as? NSDictionary)
                #expect(encoded == params as NSDictionary)
            }
        }
        #expect(count == 13)
    }

    @Test func aSingleExactEntryKeepsThePublishedLegacyBytesAndRequest() throws {
        let sample = try SecretVectors.deposit()
        let scope = SecretScope.apiKey(
            rules: [.init(host: sample.host, pathPrefix: sample.pathPrefix)],
            location: try SecretLocation(wire: sample.location))
        #expect(!scope.isExtended)
        #expect(SecretFraming.depositAAD(depositID: sample.depositID, memberID: sample.memberID,
                                        name: sample.name, scope: scope) == sample.aad)
        #expect(SecretFraming.depositPlaintext(.apiKey(sample.apiKey)) == sample.plaintext)
        let sealed = SealedDeposit(enc: sample.enc, ciphertext: sample.ciphertext)
        let request = try SecretRequest.depositAPIKey(depositID: sample.depositID, memberID: sample.memberID,
                                                 name: sample.name, scope: scope, sealed: sealed)
        #expect(request == ["deposit_id": sample.depositID, "member_id": sample.memberID, "name": sample.name,
                            "kind": "agent_api_key", "host": sample.host, "path_prefix": sample.pathPrefix,
                            "location": sample.location, "enc_b64url": Base64URL.encode(sample.enc),
                            "ciphertext_b64url": Base64URL.encode(sample.ciphertext)])
        let login = SecretScope.siteLogin(origins: ["https://a.test"])
        #expect(login == .siteLogin(origin: "https://a.test"))
    }

    @Test func inputChecksCountsEmptinessDuplicatesAndWildcardPlacementOnly() throws {
        let location = "authorization_bearer"
        for rules: [SecretHostRule] in [[], [.init(host: "a.test")],
            [.init(host: "")], [.init(host: "*.*.test")],
            [.init(host: "a.test"), .init(host: "a.test")],
            (0..<9).map { .init(host: "a\($0).test") }] {
            #expect(throws: SecretFault.self) { try SecretExtendedScope.apiKey(rules: rules, location: location).validateInput() }
        }
        for origins in [[], ["https://a.test"], ["", "https://a.test"],
                        ["https://a.test", "https://a.test"], ["https://*.x.test", "https://a.test"],
                        (0..<5).map { "https://a\($0).test" }] {
            #expect(throws: SecretFault.self) { try SecretExtendedScope.siteLogin(origins: origins).validateInput() }
        }
        // Grammar and public suffixes are deliberately not decided here.
        try SecretExtendedScope.apiKey(rules: [.init(host: "*.github.io")], location: location).validateInput()
        try SecretExtendedScope.apiKey(rules: [.init(host: "UPPER"), .init(host: "a.test", pathPrefix: "not a path")],
                                       location: location).validateInput()
        try SecretExtendedScope.siteLogin(origins: ["not an origin", "https://a.test:443"]).validateInput()
        try SecretExtendedScope.apiKey(rules: (0..<8).map { .init(host: "a\($0).test") }, location: location).validateInput()
        try SecretExtendedScope.siteLogin(origins: (0..<4).map { "https://a\($0).test" }).validateInput()
    }

    @Test @MainActor func refusalCopyUsesCodesAndDisabledIsPermanent() {
        let disabled = SecretRefusal(code: "secret_multi_host_disabled", sentClass: "transient")
        #expect(disabled.known == .secretMultiHostDisabled)
        #expect(disabled.codeClass == .permanent)
        #expect(!disabled.isRetryable)
        #expect(SecretEntryModel.depositRefusalLine(disabled, kind: .apiKey) == "The vault can't save a key for several hosts yet.")
        #expect(SecretEntryModel.depositRefusalLine(disabled, kind: .siteLogin) == "The vault can't save a login for several sites yet.")
        #expect(SecretEntryModel.depositRefusalLine(.init(code: "invalid_params"), kind: .apiKey) ==
                "The vault didn't accept one of these hosts or fields. A wildcard can't cover a public domain such as *.github.io.")
        #expect(SecretEntryModel.depositRefusalLine(.init(code: "limit_exceeded"), kind: .apiKey) ==
                "Too many hosts or sites, or a field is too long.")
    }

    private func inputScope(_ params: [String: Any]) throws -> SecretScope {
        if let rules = params["rules"] as? [[String: String]] {
            return .apiKey(rules: try rules.map { .init(host: try #require($0["host"]), pathPrefix: $0["path_prefix"] ?? "") },
                           location: try SecretLocation(wire: #require(params["location"] as? String)))
        }
        if let origins = params["origins"] as? [String] { return .siteLogin(origins: origins) }
        if let host = params["host"] as? String {
            return .apiKey(host: host, pathPrefix: params["path_prefix"] as? String,
                           location: try SecretLocation(wire: #require(params["location"] as? String)))
        }
        return .siteLogin(origin: try #require(params["origin"] as? String))
    }

    private func material(_ sample: [String: Any]) throws -> SecretMaterial {
        let object = try #require(sample["material"] as? [String: Any])
        if let hex = object["api_key_hex"] {
            return .apiKey(String(decoding: try SecretMultiHostVectors.bytes(hex), as: UTF8.self))
        }
        return .siteLogin(username: try #require(object["username"] as? String),
                          password: try #require(object["password"] as? String), otpauth: nil)
    }
}

struct SecretMultiHostListTests {
    @Test func everyListReplySampleShowsEveryEntry() throws {
        var count = 0
        for sample in try SecretMultiHostVectors.cases("secret-list-v2") {
            guard sample["operation"] as? String == "secret.list",
                  let expected = sample["expect"] as? [String: Any], expected["secrets"] != nil else { continue }
            count += 1
            let entries = try SecretReply.list(from: SecretMultiHostVectors.canonical(expected))
            let rows = try #require(expected["secrets"] as? [[String: Any]])
            #expect(entries.count == rows.count)
            for (entry, row) in zip(entries, rows) {
                guard case let .extended(scope) = entry.scope else { Issue.record("Expected extended list scope"); continue }
                try SecretMultiHostVectors.assertScope(scope, equals: row)
                #expect(SecretPresentation.useLines(entry) == scope.useLines)
                switch scope {
                case let .apiKey(rules, _):
                    for rule in rules {
                        #expect(SecretPresentation.useLines(entry).contains(rule.display))
                        #expect(SecretPresentation.filter(entries, query: rule.host).contains(entry))
                    }
                case let .siteLogin(origins):
                    for origin in origins {
                        #expect(SecretPresentation.useLines(entry).contains(origin))
                        #expect(SecretPresentation.filter(entries, query: origin).contains(entry))
                    }
                }
            }
        }
        #expect(count == 2)
    }

    @Test func mixedOrUnorderedExtendedListScopesRemainVisibleButUnreadable() throws {
        let sample = try #require(SecretMultiHostVectors.cases("secret-list-v2").first)
        let expected = try #require(sample["expect"] as? [String: Any])
        let row = try #require((expected["secrets"] as? [[String: Any]])?.first)
        for change in ["host", "path_prefix", "origin", "origins"] {
            var mixed = row
            mixed[change] = "unexpected"
            let entries = try SecretReply.list(from: SecretMultiHostVectors.canonical(["secrets": [mixed]]))
            #expect(entries.count == 1)
            #expect(entries[0].scope == .unreadable)
        }
        var unordered = row
        unordered["rules"] = Array(try #require(row["rules"] as? [[String: Any]]).reversed())
        let entries = try SecretReply.list(from: SecretMultiHostVectors.canonical(["secrets": [unordered]]))
        #expect(entries[0].scope == .unreadable)
    }
}

extension SecretMultiHostDepositTests {
    @Test @MainActor func theFormSealsAndSendsEveryEntryWithoutSorting() async throws {
        for kind in [SecretEntryModel.Kind.apiKey, .siteLogin] {
            let fixture = SecretSessionFixture()
            let session = fixture.session()
            _ = await session.prepare()
            let model = SecretEntryModel(session: session, computerName: "Studio")
            model.kind = kind
            model.name = "provider"
            model.host = "z.x.test"
            model.pathPrefix = "/v1"
            model.additionalHosts = [.init(host: "*.x.test"), .init(host: "a.x.test")]
            model.apiKey = "test-key-with-16"
            model.origin = "https://z.x.test:443"
            model.additionalSites = [.init(origin: "https://a.x.test")]
            model.username = "person"
            model.password = "test-password"
            let draft = try #require(model.validate())
            #expect(draft.scope.isExtended)
            let pending = try await session.seal(draft)
            #expect(pending.extendedScope == draft.scope.extended)
            await fixture.vault.script(.secretDeposit, .lost, .body(#"{"status":"already_stored"}"#))
            #expect(await session.send(pending) == .stored(alreadyStored: true))
            let calls = await fixture.vault.calls(.secretDeposit)
            #expect(calls.count == 2)
            #expect(calls[0] == calls[1])
            let sent = try #require(calls.first)
            let baseKeys: Set<String> = ["deposit_id", "member_id", "name", "kind", "enc_b64url", "ciphertext_b64url"]
            switch kind {
            case .sudoPassword:
                Issue.record("This fixture covers API-key and site-login deposits only")
            case .apiKey:
                #expect(Set(sent.params.keys) == baseKeys.union(["location"]))
                #expect(sent.rules == [["host": "z.x.test", "path_prefix": "/v1"],
                                       ["host": "*.x.test"], ["host": "a.x.test"]])
                #expect(sent.origins == nil)
            case .siteLogin:
                #expect(Set(sent.params.keys) == baseKeys)
                #expect(sent.origins == ["https://z.x.test:443", "https://a.x.test"])
                #expect(sent.rules == nil)
            }
            let golden = try SecretVectors.deposit()
            let recipient = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: golden.recipientScalar)
            let phone = try #require(try SecretDepositKey.load(from: fixture.keychain))
            let aad = SecretFraming.depositAAD(depositID: pending.depositID, memberID: SecretFakeVault.memberID,
                                               name: draft.name, scope: draft.scope)
            let opened = try SecretSealedBox.open(
                #require(sent.params["ciphertext_b64url"].flatMap(Base64URL.decode)), aad: aad,
                encapsulatedKey: #require(sent.params["enc_b64url"].flatMap(Base64URL.decode)),
                recipient: recipient, sender: phone.publicKeyRawRepresentation, info: SecretModule.depositInfo)
            #expect(SecretFraming.decodeDepositPlaintext(kind: draft.scope.kind.rawValue, bytes: opened) == draft.material)
        }
    }
}

extension SecretMultiHostTests {
    @Test func cardRoutingRefusesTheSamplesWithAnAddedMissingOrDifferentAsker() throws {
        for file in ["secret-approval-v3", "secret-flow-approval-v3"] {
            for sample in try SecretMultiHostVectors.cases(file) {
                guard let object = sample["statement"] as? [String: Any] else { continue }
                let setup = try #require(sample["setup"] as? [String: Any])
                let pendingAsker = try #require(setup["pending_asking_member_id"] as? String)
                let home = try #require(object["member_id"] as? String)
                let members = SecretVaultMembers(memberIDs: pendingAsker.isEmpty ?
                    [home, "fed-computer:11111111111111111111111111111111"] : [pendingAsker, home])
                let expected = try #require(sample["expect"] as? [String: Any])
                let readable = expected["status"] as? String == "approval_required"
                let bytes = try SecretMultiHostVectors.bytes(sample["statement_jcs_hex"])
                let requestID = try #require(object["request_id"] as? String)
                if file == "secret-approval-v3" {
                    let record = try ElicitationRecord(wire: SecretUseSamples.recordObject(items: [(requestID, bytes)]))
                    let item = try #require(SecretUseCard.items(record, members: members).first)
                    #expect((item.readable != nil) == readable)
                } else {
                    let record = try FlowSecretsSamples.record { body in
                        body["flow_identity"] = object["flow"]
                        body["secrets"] = FlowSecretsSamples.entries([(requestID, bytes)])
                    }
                    #expect((FlowSecretsCard.body(record, members: members) != nil) == readable)
                }
            }
        }
    }
}

extension SecretMultiHostTests {
    @Test @MainActor func unknownLocationsMakeEveryStatementVersionUnreadableToApprovalCards() throws {
        for flow in [false, true] {
            for version in 1...3 {
                var object = try flow ? FlowSecretsSamples.statementObject() : SecretUseSamples.statementObject()
                object["v"] = "ck-secret-\(flow ? "flow" : "use")-statement/v\(version)"
                let member = try #require(object["member_id"] as? String)
                let asker = "fed-computer:11111111111111111111111111111111"
                if version == 2 { object["asking_member_id"] = asker }
                let members = SecretVaultMembers(memberIDs: version == 2 ? [asker, member] : [member])
                let requestID = try #require(object["request_id"] as? String)
                for location in ["authorization_bearer", "future:target", "header:", "query:bad!", "json_pointer:bad"] {
                    var use: [String: Any] = version == 3
                        ? ["rules": [["host": "*.x.test", "path_prefix": ""]], "location": location]
                        : ["host": "x.test", "path_prefix": "", "location": location]
                    if flow { use["methods"] = ["GET"] }
                    object["use"] = use
                    let bytes = try SecretMultiHostVectors.canonical(object)
                    let readable = location == "authorization_bearer"
                    if flow {
                        let record = try FlowSecretsSamples.record { body in
                            body["flow_identity"] = object["flow"]
                            body["secrets"] = FlowSecretsSamples.entries([(requestID, bytes)])
                        }
                        #expect((FlowSecretsCard.body(record, members: members) != nil) == readable)
                        #expect((FlowSecretsCardModel().allowBlocker(record, members: members, nowMillis: 0) == nil) == readable)
                    } else {
                        let record = try SecretUseSamples.record(items: [(requestID, bytes)])
                        let items = SecretUseCard.items(record, members: members)
                        #expect((items.first?.readable != nil) == readable)
                        #expect((SecretUseCardModel().allowBlocker(record, items: items, nowMillis: 0) == nil) == readable)
                    }
                }
            }
        }
        let entries = try SecretReply.list(from: SecretMultiHostVectors.canonical(["secrets": [[
            "name": "key", "kind": "agent_api_key", "incarnation": "inc", "state": "active", "grants": [],
            "host": "x.test", "location": "future:target",
        ]]]))
        #expect(SecretPresentation.useLines(try #require(entries.first)).last == "Key goes in a place this app doesn't know.")
    }

    @Test func legacyStatementsAndListRowsRefuseEveryWildcardByte() throws {
        for flow in [false, true] {
            for version in 1...2 {
                for login in [false, true] {
                    var object = try flow ? FlowSecretsSamples.statementObject() : SecretUseSamples.statementObject()
                    object["v"] = "ck-secret-\(flow ? "flow" : "use")-statement/v\(version)"
                    if version == 2 { object["asking_member_id"] = "fed-computer:11111111111111111111111111111111" }
                    var secret = try #require(object["secret"] as? [String: Any])
                    secret["kind"] = login ? "site_login" : "agent_api_key"
                    object["secret"] = secret
                    for host in ["*.x.test", "a*.x.test", "*\u{0301}.x.test", "a*\u{0301}.x.test"] {
                        var use: [String: Any] = login ? ["origin": "https://\(host)"]
                            : ["host": host, "path_prefix": "", "location": "authorization_bearer"]
                        if flow && !login { use["methods"] = ["GET"] }
                        object["use"] = use
                        let bytes = try SecretMultiHostVectors.canonical(object)
                        if flow {
                            #expect(throws: SecretReplyFault.self) { try SecretFlowStatement(bytes: bytes) }
                        } else {
                            #expect(throws: SecretReplyFault.self) { try SecretUseStatement(bytes: bytes) }
                        }
                        var row = use
                        row["methods"] = nil
                        row.merge(["name": "secret", "kind": secret["kind"]!, "incarnation": "inc", "state": "active", "grants": []]) { _, new in new }
                        let entries = try SecretReply.list(from: SecretMultiHostVectors.canonical(["secrets": [row]]))
                        #expect(entries.first?.scope == .unreadable)
                    }
                }
            }
        }
    }

    @Test func emittedScopesRefuseEmptyFieldsAndRelativeOrRootPathPrefixes() throws {
        let location = "authorization_bearer"
        let invalid: [[String: Any]] = [
            ["rules": [["host": "", "path_prefix": ""], ["host": "b.test", "path_prefix": ""]], "location": location],
            ["rules": [["host": "*.x.test", "path_prefix": ""]], "location": ""],
            ["rules": [["host": "*.x.test", "path_prefix": "relative"]], "location": location],
            ["rules": [["host": "*.x.test", "path_prefix": "/"]], "location": location],
            ["origins": ["", "https://b.test"]],
        ]
        for object in invalid {
            let kind = object["origins"] == nil ? "agent_api_key" : "site_login"
            #expect(throws: SecretReplyFault.self) { try SecretExtendedScope(emitted: object, kind: kind) }
        }
        for prefix in ["", "/v1"] {
            _ = try SecretExtendedScope(emitted: [
                "rules": [["host": "*.x.test", "path_prefix": prefix]], "location": location,
            ], kind: "agent_api_key")
        }
    }

    @Test func wildcardShapeChecksUseBytesEvenBesideCombiningMarks() throws {
        for host in ["*\u{0301}.x.test", "a*\u{0301}.x.test", "*.a*\u{0301}.test"] {
            #expect(!SecretHostRule.hasValidWildcard(host))
            let scope = SecretScope.apiKey(rules: [.init(host: host)], location: .authorizationBearer)
            #expect(scope.isExtended)
            #expect(throws: SecretFault.self) { try scope.validate() }
            #expect(throws: SecretReplyFault.self) {
                try SecretExtendedScope(emitted: [
                    "rules": [["host": host, "path_prefix": ""], ["host": "z.test", "path_prefix": ""]],
                    "location": "authorization_bearer",
                ], kind: "agent_api_key")
            }
            let origins = ["https://\(host)", "https://z.test"]
            #expect(throws: SecretFault.self) { try SecretExtendedScope.siteLogin(origins: origins).validateInput() }
            #expect(throws: SecretReplyFault.self) {
                try SecretExtendedScope(emitted: ["origins": origins], kind: "site_login")
            }
        }
        #expect(SecretHostRule.hasValidWildcard("*.x.test"))
        #expect(SecretHostRule.hasValidWildcard("a.x.test"))
        #expect(!SecretScope.apiKey(rules: [.init(host: "a.x.test")], location: .authorizationBearer).isExtended)
    }
}

extension SecretMultiHostListTests {
    @Test func legacyRowsRefuseWrongTypesAndOtherKindScopeKeys() throws {
        let apiKey: [String: Any] = ["name": "key", "kind": "agent_api_key", "incarnation": "inc", "state": "active", "grants": [],
                                     "host": "x.test", "location": "authorization_bearer"]
        let login: [String: Any] = ["name": "login", "kind": "site_login", "incarnation": "inc", "state": "active", "grants": [],
                                    "origin": "https://x.test"]
        for badPrefix: Any in [false, 1, ["/"], ["path": "/"]] {
            var row = apiKey
            row["path_prefix"] = badPrefix
            let entries = try SecretReply.list(from: SecretMultiHostVectors.canonical(["secrets": [row]]))
            #expect(entries.first?.scope == .unreadable)
        }
        for (base, key) in [(apiKey, "origin"), (login, "host"), (login, "location"), (login, "path_prefix")] {
            for value: Any in ["unexpected", false, 1, ["value"]] {
                var row = base
                row[key] = value
                let entries = try SecretReply.list(from: SecretMultiHostVectors.canonical(["secrets": [row]]))
                #expect(entries.first?.scope == .unreadable)
            }
            var row = base
            row[key] = NSNull()
            let entries = try SecretReply.list(from: SecretMultiHostVectors.canonical(["secrets": [row]]))
            let expected: SecretListEntry.Scope = key == "origin"
                ? .apiKey(host: "x.test", pathPrefix: nil, location: "authorization_bearer")
                : .siteLogin(origin: "https://x.test")
            #expect(entries.first?.scope == expected)
        }
        for prefix: Any? in [nil, NSNull(), "", "/v1"] {
            var row = apiKey
            row["path_prefix"] = prefix
            let entries = try SecretReply.list(from: SecretMultiHostVectors.canonical(["secrets": [row]]))
            #expect(entries.first?.scope == .apiKey(host: "x.test", pathPrefix: prefix as? String,
                                                  location: "authorization_bearer"))
        }
    }
}

extension SecretMultiHostDepositTests {
    @Test func legacyAPIKeyDepositRefusesExtendedScopesInsteadOfDroppingRules() throws {
        let scopes: [SecretScope] = [
            .extended(.apiKey(rules: [.init(host: "*.x.test")], location: "authorization_bearer")),
            .extended(.apiKey(rules: [.init(host: "a.test"), .init(host: "b.test")], location: "authorization_bearer")),
            .extended(.siteLogin(origins: ["https://a.test", "https://b.test"])),
        ]
        for scope in scopes {
            #expect(throws: SecretFault.self) {
                try SecretRequest.depositAPIKey(depositID: "01HF7YAT000000000000000001", memberID: SecretFakeVault.memberID,
                                                name: "key", scope: scope, sealed: SealedDeposit(enc: Data(), ciphertext: Data()))
            }
        }
    }
}
