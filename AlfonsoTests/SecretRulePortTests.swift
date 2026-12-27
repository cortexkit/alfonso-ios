import CryptoKit
import Foundation
import Testing
import UIKit
@testable import Alfonso

/// Recorded requests, replies and bytes for keys with a port or an IP address,
/// and the vault library's own list of accepted and refused rules.
private enum RulePorts {
    static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures")

    static func json(_ path: String) throws -> Any {
        try JSONSerialization.jsonObject(with: Data(contentsOf: fixtures.appendingPathComponent(path)))
    }

    static func cases(_ file: String) throws -> [[String: Any]] {
        let root = try json("secret-rule-port-vault-v1/\(file).json")
        return try #require((root as? [[String: Any]]) ?? (root as? [String: Any])?["cases"] as? [[String: Any]])
    }

    static func scopes(_ group: String) throws -> [[String: Any]] {
        let root = try #require(try json("secret-rules-scope-0.74.1/secret_rules_scope.json") as? [String: Any])
        return try #require((root["groups"] as? [String: Any])?[group] as? [[String: Any]])
    }

    /// The recorded `secret.list` reply of one case.
    static func list(_ name: String) throws -> Data {
        let sample = try #require(try cases("list").first { $0["case"] as? String == name })
        return try JSONSerialization.data(withJSONObject: #require(sample["reply"]))
    }

    /// What the list makes of `scope` in a row of its own.
    static func listed(_ scope: [String: Any], kind: String = "agent_api_key") throws -> SecretListEntry.Scope {
        var row = scope
        for (key, value) in ["name": "key", "kind": kind, "incarnation": String(repeating: "0", count: 32), "state": "active"] {
            row[key] = value
        }
        if kind == "agent_api_key" { row["location"] = "header:x-api-key" }
        row["grants"] = [Any]()
        let entries = try SecretReply.list(from: JSONSerialization.data(withJSONObject: ["secrets": [row]]))
        return try #require(entries.first).scope
    }

    /// A rule as a form would hand it over, where 443 may still be written out.
    static func rule(_ value: [String: Any]) throws -> SecretHostRule {
        let port = value["port"] as? Int == 443 ? nil : try SecretHostRule.emittedPort(value)
        return SecretHostRule(host: try #require(value["host"] as? String),
                              pathPrefix: value["path_prefix"] as? String ?? "", port: port)
    }

    /// The rules of a scope that the phone would seal and send, or an error.
    static func saved(_ scope: [String: Any]) throws -> [SecretHostRule] {
        let several = scope["rules"] as? [[String: Any]]
        let rules = try (several ?? [scope]).map(rule)
        for rule in rules {
            if several != nil, !rule.isExact { try SecretRules.validateWildcardHost(rule.host) }
            else { try SecretRules.validateHost(rule.host) }
        }
        try SecretScope.apiKey(rules: rules, location: .authorizationBearer).validate()
        return rules
    }

    static func bytes(_ value: Any?) throws -> Data {
        try #require((value as? String).flatMap(SecretVectors.hexBytes))
    }
}

struct SecretRulePortTests {
    // MARK: The rule

    @Test func aRuleIsWrittenForPeopleWithItsPortAndBrackets() throws {
        let card = try #require(try RulePorts.json("secret-rule-port-v1/install-card.json") as? [String: Any])
        #expect([SecretHostRule(host: "api.example.com", pathPrefix: "/v1").display,
                 SecretHostRule(host: "nas.home.example", port: 8443).display] == card["rule_texts"] as? [String])
        let permission = try String(contentsOf: RulePorts.fixtures
            .appendingPathComponent("secret-rule-port-v1/permission-card.json"), encoding: .utf8)
        let line = "Sent only to " + [
            SecretHostRule(host: "192.0.2.10"), SecretHostRule(host: "2001:db8::1", pathPrefix: "/v1", port: 8443),
            SecretHostRule(host: "api.example.com", pathPrefix: "/v1"), SecretHostRule(host: "nas.home.example", port: 8443),
        ].map(\.display).joined(separator: ", ")
        #expect(permission.contains(#""destination_line": "\#(line)""#))
        #expect(SecretHostRule(host: "2001:db8::1").display == "[2001:db8::1]")
    }

    @Test func theUsualPortIsNoPort() {
        #expect(SecretHostRule(host: "a.test", port: 443) == SecretHostRule(host: "a.test"))
        #expect(SecretHostRule(host: "a.test", port: 443).input["port"] == nil)
        #expect(SecretHostRule(host: "a.test", port: 8443) != SecretHostRule(host: "a.test"))
        let sorted = [80, nil, 8443].map { SecretHostRule(host: "a.test", port: $0) }
        #expect([sorted[2], sorted[1], sorted[0]].sorted(by: SecretHostRule.precedes) == sorted)
        #expect(!SecretHostRule.precedes(sorted[1], sorted[1]))
    }

    // MARK: The vault library's list

    @Test func everyAcceptedScopeIsSavedAndReadInItsStoredForm() throws {
        let samples = try RulePorts.scopes("SC1")
        #expect(samples.count == 37)
        for sample in samples {
            let name = try #require(sample["name"] as? String)
            let canonical = try #require((sample["expect"] as? [String: Any])?["canonical"] as? [String: Any])
            let expected = try (canonical["rules"] as? [[String: Any]] ?? [canonical]).map(RulePorts.rule)
            let scope = try #require(sample["scope"] as? [String: Any])
            #expect(try RulePorts.saved(scope).sorted(by: SecretHostRule.precedes) == expected, "\(name)")
            switch try RulePorts.listed(canonical) {
            case let .apiKey(host, pathPrefix, _):
                #expect([SecretHostRule(host: host, pathPrefix: pathPrefix ?? "")] == expected, "\(name)")
            case let .extended(.apiKey(rules, _)): #expect(rules == expected, "\(name)")
            default: Issue.record("\(name) wasn't read")
            }
        }
    }

    @Test func everyRefusedScopeIsRefused() throws {
        let samples = try RulePorts.scopes("SC2")
        #expect(samples.count == 92)
        for sample in samples {
            let name = try #require(sample["name"] as? String)
            let scope = try #require(sample["scope"] as? [String: Any])
            let kind = try #require(sample["scope_kind"] as? String)
            switch name {
            case "a list of ports has no field", "one exact rule with a port belongs in the single form":
                // The first is a member that the phone never writes. The second
                // is how the vault wants a deposit, and `deposit.json` has it.
                continue
            case "stored loopback", "stored short IPv4":
                // The vault goes on listing such a row and says itself that it
                // can't be used, so the person must be able to see it.
                #expect(try RulePorts.listed(scope) != .unreadable, "\(name)")
            case "a port beside rules", "a port beside origin", "a port beside origins":
                #expect(try RulePorts.listed(scope, kind: kind) == .unreadable, "\(name)")
            case "an address as a login origin":
                #expect(throws: SecretFault.self) { try SecretRules.validateOrigin(#require(scope["origin"] as? String)) }
            default:
                if sample["form"] as? String == "stored" {
                    #expect(try RulePorts.listed(scope) == .unreadable, "\(name)")
                } else {
                    #expect(throws: (any Error).self, "\(name)") { try RulePorts.saved(scope) }
                }
            }
        }
    }

    /// Of the spellings the vault refuses, those that can only mean one address
    /// are rewritten. The others stay as they were typed.
    @Test func onlyAnUnmistakableSpellingIsRewritten() throws {
        let rewritten = [
            "192.0.2.10:8443": "192.0.2.10:8443", " 192.0.2.10": "192.0.2.10", "api.example.com:8443": "api.example.com:8443",
            "2001:DB8::1": "[2001:db8::1]", "2001:db8:0:0:0:0:0:1": "[2001:db8::1]", "2001:0db8::1": "[2001:db8::1]",
            "2001:db8:0:0:1::1": "[2001:db8::1:0:0:1]", "2001:db8::1:1:1:1:1": "[2001:db8:0:1:1:1:1:1]",
            "2001:db8::192.0.2.10": "[2001:db8::c000:20a]", "[2001:db8::1]": "[2001:db8::1]",
            "[2001:db8::1]:8443": "[2001:db8::1]:8443",
        ]
        var seen: Set<String> = []
        for sample in try RulePorts.scopes("SC2") where sample["form"] as? String == "input" {
            guard let scope = sample["scope"] as? [String: Any], let host = scope["host"] as? String,
                  scope["port"] == nil, scope["ports"] == nil else { continue }
            let address = SecretTypedAddress(host).map { SecretHostRule(host: $0.host, pathPrefix: $0.path, port: $0.port).display }
            #expect(address == rewritten[host], "\(host)")
            seen.insert(host)
        }
        #expect(seen.isSuperset(of: rewritten.keys))
    }

    // MARK: Typing

    @Test(arguments: [
        ("nas.home.example:8443", "nas.home.example", 8443, ""), ("https://NAS.home.example:8443/v1/", "nas.home.example", 8443, "/v1"),
        ("[2001:db8::1]:8443/v1", "2001:db8::1", 8443, "/v1"), ("https://[2001:DB8::1]/v1", "2001:db8::1", nil, "/v1"),
        ("2001:db8::1", "2001:db8::1", nil, ""), ("2001:db8::1/v1", "2001:db8::1", nil, "/v1"),
        ("192.0.2.10/v1", "192.0.2.10", nil, "/v1"), ("https://192.0.2.10/8", "192.0.2.10", nil, "/8"),
        ("api.example.com:443/v1", "api.example.com", nil, "/v1"), ("[2001:db8::1]:443", "2001:db8::1", nil, ""),
        // The last group belongs to the address: only brackets set a port apart.
        ("2001:db8::1:443", "2001:db8::1:443", nil, ""), ("*.example.com:8443", "*.example.com", 8443, ""),
        ("localhost:3000", "localhost", 3000, ""),
    ] as [(String, String, Int?, String)])
    func aPortAndAnIPAddressAreTakenApart(_ typed: String, host: String, port: Int?, path: String) throws {
        let address = try SecretTypedAddress(reading: typed)
        #expect(address.host == host && address.port == port && address.path == path)
    }

    @Test(arguments: [
        ("nas.home.example:0", SecretFault.portNotUnderstood), ("nas.home.example:65536", .portNotUnderstood),
        ("nas.home.example:08443", .portNotUnderstood), ("[2001:db8::1]:99999", .portNotUnderstood),
        ("nas.home.example:", .hostNotUnderstood), ("nas.home.example:web", .hostNotUnderstood),
        ("[2001:db8::1", .hostNotUnderstood), ("[2001:db8::1]8443", .hostNotUnderstood), ("[nas.home.example]:8443", .hostNotUnderstood),
        ("192.0.2.010", .hostAddressUnclear), ("127.1", .hostAddressUnclear), ("0X7F.1", .hostAddressUnclear),
        ("10.0.0.0/8", .hostAddressUnclear), ("fd00::/8", .hostAddressUnclear),
        ("127.0.0.1:8443", .hostAddressRefused), ("[::1]:8443", .hostAddressRefused), ("*.192.0.2.10", .hostEntriesInvalid),
        ("*.127.1", .hostEntriesInvalid),
    ])
    func whatCouldMeanAnotherPlaceIsRefused(_ typed: String, fault: SecretFault) {
        #expect(throws: fault) { try SecretTypedAddress(reading: typed) }
    }

    @Test func aLoginTakesNeitherAPortNorAnAddress() {
        for origin in ["https://example.com:8443", "https://192.0.2.10", "https://[2001:db8::1]", "https://127.1"] {
            #expect(throws: SecretFault.self, "\(origin)") { try SecretRules.validateOrigin(origin) }
        }
    }

    // MARK: Bytes

    /// CryptoKit can't seal with a recorded ephemeral key, so instead of
    /// comparing ciphertexts this opens the recorded ones with the phone's bytes.
    @Test func recordedDepositsHaveThePhonesBytes() throws {
        let root = try #require(try RulePorts.json("secret-rule-port-vault-v1/deposit.json") as? [String: Any])
        let keys = try #require(root["keys"] as? [String: String])
        let recipient = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: RulePorts.bytes(keys["vault_deposit_private_hex"]))
        var stored = 0
        for sample in try RulePorts.cases("deposit") {
            let name = try #require(sample["case"] as? String)
            let params = try #require((sample["request"] as? [String: Any])?["params"] as? [String: Any])
            // The vault refuses a port beside `host`, and the phone never sends one there.
            guard sample["aad_hex"] != nil else { #expect(name == "a-port-beside-host"); continue }
            let rules = try (params["rules"] as? [[String: Any]] ?? [params]).map(RulePorts.rule)
            let scope = SecretScope.apiKey(rules: rules, location: try SecretLocation(wire: #require(params["location"] as? String)))
            try scope.validate()
            let aad = SecretFraming.depositAAD(
                depositID: try #require(params["deposit_id"] as? String), memberID: try #require(params["member_id"] as? String),
                name: try #require(params["name"] as? String), scope: scope)
            #expect(try aad == RulePorts.bytes(sample["aad_hex"]), "\(name)")
            let opened = try SecretSealedBox.open(
                #require((params["ciphertext_b64url"] as? String).flatMap(Base64URL.decode)), aad: aad,
                encapsulatedKey: #require((params["enc_b64url"] as? String).flatMap(Base64URL.decode)),
                recipient: recipient, sender: RulePorts.bytes(keys["phone_deposit_public_hex"]), info: SecretModule.depositInfo)
            #expect(opened == SecretFraming.depositPlaintext(.apiKey("example-service-key-0001")), "\(name)")

            // The vault keeps the key with its sorted rules, in the same fields.
            let sorted = SecretScope.apiKey(rules: rules.sorted(by: SecretHostRule.precedes), location: .header("x-api-key"))
            let sealed = SecretFraming.fields(
                [Data("ck-secret-sealed-body/\(sorted.isExtended ? "v2" : "v1")".utf8), Data("agent_api_key".utf8)]
                    + sorted.aadFields + [Data("example-service-key-0001".utf8)])
            #expect(try sealed == RulePorts.bytes(sample["sealed_body_hex"]), "\(name)")

            // The request itself, member for member.
            var fields = params.compactMapValues { $0 as? String }
            for key in scope.requestKeys.keys { fields[key] = nil }
            let sent: [String: any Sendable] = if let extended = scope.extended {
                SecretExtendedDepositRequest(fields: fields, scope: extended).params
            } else { fields.merging(scope.requestKeys) { _, new in new } }
            #expect(NSDictionary(dictionary: sent) == NSDictionary(dictionary: params), "\(name)")
            stored += 1
        }
        #expect(stored == 4)
    }

    // MARK: The list

    @Test func theListShowsEveryPortAndAddress() throws {
        let inventory = try SecretReply.inventory(from: RulePorts.list("every-form"))
        #expect(inventory.takesRulePorts)
        let lines = Dictionary(uniqueKeysWithValues: inventory.secrets.map { ($0.name, SecretPresentation.useLines($0).dropLast()) })
        #expect(lines["ipv4"] == ["Used on 192.0.2.10, every path"])
        #expect(lines["ipv6-and-port"] == ["[2001:db8::1]:8443/v1"])
        #expect(lines["name-and-port"] == ["nas.home.example:8443"])
        #expect(lines["mixed"] == ["192.0.2.10", "[2001:db8::1]:8443/v1", "api.example/v1", "nas.home.example:80",
                                   "nas.home.example", "nas.home.example:8443"])
        #expect(SecretPresentation.filter(inventory.secrets, query: "example:8443").map(\.name) == ["mixed", "name-and-port"])
        #expect(try SecretReply.inventory(from: RulePorts.list("not-on-another-computer-yet")).secrets.first?.scope
            == inventory.secrets.first { $0.name == "name-and-port" }?.scope)
        #expect(try !SecretReply.inventory(from: RulePorts.list("a-port-would-be-refused-now")).takesRulePorts)
    }

    @Test func anAddressWithoutAPortKeepsItsBracketsEverywhere() {
        let scope = SecretListEntry.Scope.apiKey(host: "2001:db8::1", pathPrefix: "/v1", location: "authorization_bearer")
        #expect(SecretPresentation.useLines(scope).first == "Used on [2001:db8::1], under /v1")
        let signIn = SecretListEntry.Scope.apiKey(host: "2001:db8::1", pathPrefix: "/v1", location: "authorization_basic:git")
        #expect(SecretPresentation.useLines(signIn) == ["Sign in as git on [2001:db8::1]/v1"])
        let port = SecretListEntry.Scope.extended(.apiKey(rules: [.init(host: "a.example.com", port: 8443)],
                                                          location: "authorization_basic:git"))
        #expect(SecretPresentation.useDetails(port) == [.destination("Sign in as git on a.example.com:8443", explanation: nil)])
        // An icon is fetched from 443, which this key isn't for.
        #expect(SecretPresentation.siteHosts(port) == [nil])
    }

    @Test func aRefusedAddressSaysWhatToDo() throws {
        let entry = try #require(try SecretReply.list(from: RulePorts.list("an-address-refused-now")).first)
        #expect(SecretPresentation.useLines(entry).first == "Used on 127.1, every path")
        #expect(SecretPresentation.unusableLine(entry)
            == "This key can't be used: its address isn't allowed any more. Delete it, or save it again with another address.")
    }

    @Test func aPortThatCantBeReadHidesTheWholeScope() throws {
        for port: Any in [443, 0, 65_536, -1, "8443", true, 8443.5, NSNull()] {
            #expect(try RulePorts.listed(["host": "a.test", "port": port]) == .unreadable, "\(port)")
            #expect(try RulePorts.listed(["rules": [
                ["host": "a.test", "path_prefix": "", "port": port], ["host": "b.test", "path_prefix": ""],
            ]]) == .unreadable, "\(port)")
        }
    }
}

/// The form with a computer that can keep such a key, and with one that can't.
@MainActor
struct SecretRulePortFormTests {
    private func model(_ fixture: SecretSessionFixture = SecretSessionFixture(), takesRulePorts: Bool = true) -> SecretEntryModel {
        let model = SecretEntryModel(session: fixture.session(), computerName: "Studio", takesRulePorts: takesRulePorts)
        (model.name, model.apiKey) = ("nas", "0123456789abcdef")
        return model
    }

    @Test func theFormShowsWhatItWillSave() throws {
        let model = model()
        model.host = "https://[2001:0DB8::1]:8443/v1/"
        model.tidyAddress()
        #expect(model.host == "[2001:db8::1]:8443" && model.pathPrefix == "/v1")
        model.tidyAddress()
        #expect(model.host == "[2001:db8::1]:8443")
        #expect(try #require(model.validate()).scope == .extended(.apiKey(
            rules: [.init(host: "2001:db8::1", pathPrefix: "/v1", port: 8443)], location: "authorization_bearer")))
        (model.host, model.pathPrefix) = ("nas.home.example:443", "")
        #expect(try #require(model.validate()).scope
            == .apiKey(host: "nas.home.example", pathPrefix: nil, location: .authorizationBearer))
        #expect(model.host == "nas.home.example")
        model.additionalHosts = [.init(host: "192.0.2.10:8443")]
        #expect(try #require(model.validate()).scope == .extended(.apiKey(
            rules: [.init(host: "nas.home.example"), .init(host: "192.0.2.10", port: 8443)], location: "authorization_bearer")))
    }

    @Test func aBadPortOrAddressIsRefusedBeforeTheKeyIsSealed() {
        for others in [[], [SecretEntryModel.HostEntry(host: "a.test")]] {
            let model = model()
            model.additionalHosts = others
            for (typed, fault) in [("nas.home.example:99999", SecretFault.portNotUnderstood), ("192.0.2.010", .hostAddressUnclear),
                                   ("127.0.0.1:8443", .hostAddressRefused), ("*.192.0.2.10", .hostEntriesInvalid)] {
                model.host = typed
                #expect(model.validate() == nil && model.host == typed)
                #expect(model.errors[.host] == fault.sentence, "\(typed)")
            }
        }
        let path = model()
        (path.host, path.pathPrefix) = ("nas.home.example:8443", "v1")
        #expect(path.validate() == nil)
        #expect(path.errors[.pathPrefix] == SecretFault.pathPrefixNotUnderstood.sentence && path.errors[.host] == nil)
    }

    @Test func aComputerThatCantKeepItSaysSoWhileTyping() async throws {
        let fixture = SecretSessionFixture()
        let model = model(fixture, takesRulePorts: false)
        for (typed, line) in [
            ("nas.home.example", nil), ("nas.home.example:443", nil),
            ("nas.home.example:8443", "Studio can't keep a key for a port yet."),
            ("192.0.2.10", "Studio can't keep a key for an IP address yet."),
            ("[2001:db8::1]:8443", "Studio can't keep a key for a port yet."),
        ] as [(String, String?)] {
            (model.host, model.additionalHosts) = (typed, [])
            #expect(model.unsupportedAddress == line && model.error(for: .host) == line, "\(typed)")
            (model.host, model.additionalHosts) = ("a.test", [.init(host: typed)])
            #expect(model.unsupportedAddress == line, "\(typed)")
        }
        #expect(await !model.store())
        #expect(await fixture.vault.calls(.secretDeposit).isEmpty)
        #expect(model.apiKey == "0123456789abcdef")
        model.kind = .siteLogin
        #expect(model.unsupportedAddress == nil)
    }

    @Test func storeIsOffWhileTheComputerCantKeepIt() async throws {
        let model = model(takesRulePorts: false)
        model.host = "nas.home.example:8443"
        let screen = SecretEntryScreen(model: model, shield: .never)
        screen.loadViewIfNeeded()
        screen.view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        func canStore() async throws -> Bool {
            try await Task.sleep(for: .milliseconds(45))
            screen.view.setNeedsLayout()
            screen.view.layoutIfNeeded()
            func buttons(_ view: UIView) -> [SecretActionButton] {
                view.subviews.flatMap { ($0 as? SecretActionButton).map { [$0] } ?? buttons($0) }
            }
            return try #require(buttons(screen.view).first { $0.accessibilityLabel == "Store" }).isEnabled
        }
        #expect(try await !canStore())
        model.host = "nas.home.example"
        #expect(try await canStore())
    }

    @Test func anOldApprovalsKeepsEverythingThatWasTyped() async throws {
        let refused = try #require(try RulePorts.cases("put").first { $0["case"] as? String == "old-approvals" })
        let reply = try JSONSerialization.data(withJSONObject: #require(refused["reply"]))
        let fixture = SecretSessionFixture()
        await fixture.vault.script(.secretDeposit, .body(String(decoding: reply, as: UTF8.self)))
        let model = model(fixture)
        (model.host, model.pathPrefix) = ("nas.home.example:8443", "/v1")
        #expect(await !model.store())
        #expect(model.phase == .failed(TroubleNote("Update Alfonso on Studio to save a key for this address."), canRetry: false))
        #expect(model.pending == nil && !model.areFieldsFrozen)
        #expect(model.name == "nas" && model.host == "nas.home.example:8443" && model.pathPrefix == "/v1")
        #expect(model.apiKey == "0123456789abcdef")
        // Once the computer is updated, the same form stores the key and forgets it.
        #expect(await model.store())
        #expect(model.apiKey.isEmpty)
    }

    /// Any other refusal clears the key as before.
    @Test func anotherRefusalStillClearsTheKey() async {
        let fixture = SecretSessionFixture()
        await fixture.vault.script(.secretDeposit, .refusal("limit_exceeded", "context_overflow"))
        let model = model(fixture)
        model.host = "nas.home.example:8443"
        #expect(await !model.store())
        #expect(model.apiKey.isEmpty)
    }

    @Test func thePageOffersPortsOnlyWhereTheVaultTakesThem() async throws {
        for (name, takes) in [("every-form", true), ("a-port-would-be-refused-now", false)] {
            let fixture = SecretSessionFixture()
            await fixture.vault.always(.secretList, .body(String(decoding: try RulePorts.list(name), as: UTF8.self)))
            let model = SecretsViewModel(home: .fixed(
                session: fixture.session(), memberID: SecretFakeVault.memberID, computerName: "Studio"))
            await model.reload()
            #expect(model.takesRulePorts == takes, "\(name)")
        }
    }
}
