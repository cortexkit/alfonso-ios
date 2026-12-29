import CryptoKit
import Foundation
import SubcFed
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

struct CatalogKeyClientTests {
    private typealias Object = [String: Any]

    @Test(arguments: ["desktop_connected", "desktop_disconnected", "phone_connected"])
    func capturedDescriptionsDeclareTheCurrentForms(capture: String) throws {
        let sample = try Self.description(capture)
        let params = try #require(sample["params"] as? Object)
        let providers = try #require(params["providers"] as? [String])
        let report = try Self.receive(Self.result(sample), providers: providers)

        let disconnected = capture == "desktop_disconnected"
        #expect(report.providers == [
            "openai": .init(name: "OpenAI (API Key)", status: disconnected ? .needsKey : .connected,
                            keyForm: disconnected ? .apiKey : nil),
            "appstoreconnect": .init(name: "App Store Connect", status: .needsKey, keyForm: .appStoreConnect)
        ])
    }

    @Test func aFormRequiresTheExactRequestedKnownProviderAndTypedStatus() throws {
        let valid: Object = ["display_name": "Example", "mode": "key", "connected": false, "unknown": false]
        func changed(_ field: String, _ value: Any?) -> Object {
            var result = valid
            result[field] = value
            return result
        }
        let invalid: [Any] = [
            NSNull(), [], "key", changed("unknown", true), changed("unknown", "false"),
            changed("display_name", nil), changed("display_name", " \t\n"), changed("display_name", true),
            changed("mode", nil), changed("mode", "KEY"), changed("mode", "future"),
            changed("connected", nil), changed("connected", NSNull()), changed("connected", 0), changed("connected", "false")
        ]
        for item in invalid {
            let report = try Self.receive(["providers": ["candidate": item, "other": valid]], providers: ["candidate", "other"])
            #expect(report.providers["candidate"] == nil)
            #expect(report.providers["other"]?.keyForm == .apiKey)
        }

        let report = try Self.receive(["providers": ["Candidate": valid, "other": valid]], providers: ["candidate"])
        #expect(report.providers.isEmpty)
        let withoutUnknown = try Self.receive(["providers": ["candidate": changed("unknown", nil)]], providers: ["candidate"])
        #expect(withoutUnknown.providers["candidate"]?.keyForm == .apiKey)

        var refreshed = withoutUnknown
        try refreshed.receive(JSONSerialization.data(withJSONObject: ["providers": ["candidate": changed("unknown", true)]]),
                              for: .init(addresses: [], providers: ["candidate"]))
        #expect(refreshed.providers["candidate"] == nil)
    }

    @Test func formsAreUnavailableForAResourceBrowserDeviceOrActiveConnection() throws {
        let address = "https://example.test/team/mcp"
        let data: Object = ["providers": [
            "openai": ["display_name": "OpenAI (API Key)", "mode": "key", "connected": false],
            "browser": ["display_name": "Browser example", "mode": "browser", "connected": false],
            "device": ["display_name": "Device example", "mode": "device", "connected": false],
            "active": ["display_name": "Active example", "mode": "key", "connected": true],
            "mcp": ["mode": "browser"]
        ], "resources": [address: ["connected": false]]]
        let report = try Self.receive(data, providers: ["openai", "browser", "device", "active", "mcp"], addresses: [address])
        #expect(report.status(at: address) == .notSignedIn)
        #expect(report.providers["browser"]?.status == .notSignedIn)
        #expect(report.providers["device"]?.status == .notSignedIn)
        #expect(report.providers["active"]?.status == .connected)
        for id in ["browser", "device", "active", "mcp"] {
            #expect(report.keyForm(for: id, resource: nil, operationAvailable: true) == nil)
        }
        #expect(report.keyForm(for: "openai", resource: address, operationAvailable: true) == nil)
        #expect(report.keyForm(for: "openai", resource: nil, operationAvailable: false) == nil)
        #expect(report.keyForm(for: "openai", resource: nil, operationAvailable: true) == .apiKey)
    }

    @Test func presentFieldsNeverFallBackToASingleKeyOrHideOtherProviders() throws {
        let captured = try Self.capturedKit()
        let kit = try #require(captured["fields"] as? [Object])
        let valid: Object = ["display_name": "Example", "mode": "key", "connected": false]
        let unsupported: [Any] = [NSNull(), [], "key", true, ["name": "key"], [NSNull()], kit]
        for fields in unsupported {
            var changed = valid
            changed["fields"] = fields
            let report = try Self.receive(["providers": ["candidate": changed, "other": valid]], providers: ["candidate", "other"])
            #expect(report.providers["candidate"] == .init(name: "Example", status: .needsKey, keyForm: nil))
            #expect(report.providers["other"]?.keyForm == .apiKey)
        }
    }

    @Test func appStoreConnectRequiresAllThreeExactOrderedDescriptors() throws {
        let captured = try Self.capturedKit()
        let kit = try #require(captured["fields"] as? [Object])
        func changed(_ index: Int, _ field: String, _ value: Any?) -> [Object] {
            var fields = kit
            fields[index][field] = value
            return fields
        }
        let invalid: [Any?] = [nil, NSNull(), [], true, "kit", kit[0], Array(kit.dropLast()), Array(kit.reversed()),
            kit + [kit[2]], changed(0, "name", "issuer"), changed(0, "kind", "secret"), changed(0, "max_bytes", 35),
            changed(1, "label", "Key ID"), changed(1, "label", nil), changed(1, "max_bytes", true),
            changed(1, "max_bytes", "10"), changed(2, "label", "Private key (.pem)"), changed(2, "max_bytes", 4097),
            changed(2, "kind", "text"), changed(2, "extension", ".p8")]
        for fields in invalid {
            var item = captured
            item["fields"] = fields
            let ordinary: Object = ["display_name": "API key", "mode": "key", "connected": false]
            let report = try Self.receive(["providers": ["appstoreconnect": item, "openai": ordinary]],
                                          providers: ["appstoreconnect", "openai"])
            #expect(report.providers["appstoreconnect"] == .init(name: "App Store Connect", status: .needsKey, keyForm: nil))
            #expect(report.providers["openai"]?.keyForm == .apiKey)
        }
        var active = captured
        active["connected"] = true
        let report = try Self.receive(["providers": ["appstoreconnect": active]], providers: ["appstoreconnect"])
        #expect(report.providers["appstoreconnect"] == .init(name: "App Store Connect", status: .connected, keyForm: nil))
    }

    @Test func aKeysPageIsReadOnlyFromAPlainHTTPSAddress() throws {
        let page = "https://github.com/settings/personal-access-tokens/new?name=CortexKit&expires_in=365"
        func read(_ address: Any?, connected: Bool = false) throws -> CatalogSignIns.Provider? {
            var item: Object = ["display_name": "GitHub", "mode": "key", "connected": connected]
            item["key_url"] = address
            return try Self.receive(["providers": ["github": item]], providers: ["github"]).providers["github"]
        }
        #expect(try read(page) == .init(name: "GitHub", status: .needsKey, keyForm: .apiKey, keyPage: URL(string: page)))
        #expect(try read(page, connected: true)?.keyPage == nil)
        let refused: [Any?] = [nil, NSNull(), 7, "", "github.com/settings", "http://github.com/settings", "https://", "javascript:alert(1)",
                               "https://github.com@example.com/", "https://github.com/ new", "https://github.com/\n",
                               "https://github.com/" + String(repeating: "a", count: 2_048)]
        for address in refused {
            let provider = try read(address)
            #expect(provider?.keyPage == nil && provider?.keyForm == .apiKey, "\(String(describing: address))")
        }
    }

    @Test func aKeysNoteIsReadOnlyWhereAKeyIsAskedFor() throws {
        func read(_ note: Any?, mode: String = "key", connected: Bool = false) throws -> String? {
            var item: Object = ["display_name": "Google AI Studio (API Key)", "mode": mode, "connected": connected]
            item["note"] = note
            return try Self.receive(["providers": ["google": item]], providers: ["google"]).providers["google"]?.keyNote
        }
        let note = "Without billing, Google may use what you send."
        #expect(try read(note) == note)
        #expect(try read(note + "\n\u{202E}") == note)
        #expect(try read(note, mode: "browser") == nil && read(note, connected: true) == nil)
        for other in [nil, NSNull(), 7, "", " \n"] as [Any?] { #expect(try read(other) == nil) }
    }

    /// The vault's recorded reply to a phone: only Google's key has a note.
    @Test func theRecordedNoteBelongsToGooglesKeyOnly() throws {
        let file = TestFolders.fixtures
            .appendingPathComponent("connect-flow-v1.7/connect-describe.json")
        let sample = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? Object)
        let phone = try #require((sample["cases"] as? Object)?["phone"] as? Object)
        let names = try #require((phone["params"] as? Object)?["providers"] as? [String])
        let reply = try #require((phone["body"] as? Object)?["result"] as? Object)
        let notes = try Self.receive(reply, providers: names).providers.compactMapValues(\.keyNote)
        #expect(notes == ["google": "Without billing, Google may use what you send to improve its products, except in the EEA, Switzerland and the UK."])
    }

    /// The vault's recorded replies before and after new keys wait for the person: only ElevenLabs is for voice and media.
    @Test(arguments: [("ask", ["elevenlabs"]), ("automatic", [])])
    func onlyAKeyForVoiceAndMediaWaits(setting: String, waiting: [String]) throws {
        let file = TestFolders.fixtures.appendingPathComponent("connect-flow-v1.8/connect-describe.json")
        let sample = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? Object)
        let phone = try #require(((sample["cases"] as? Object)?[setting] as? Object)?["phone"] as? Object)
        let names = try #require((phone["params"] as? Object)?["providers"] as? [String])
        let read = try Self.receive(Self.result(phone), providers: names).providers
        #expect(read.count == 2 && read.filter(\.value.waitsForMediaChoice).map(\.key) == waiting)
    }

    private static func description(_ name: String) throws -> Object {
        let file = TestFolders.fixtures
            .appendingPathComponent("connect-flow-v1/connect-describe.json")
        let fixture = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? Object)
        let cases = try #require(fixture["cases"] as? [String: Object])
        return try #require(cases[name])
    }

    private static func result(_ sample: Object) throws -> Object {
        let body = try #require(sample["body"] as? Object)
        return try #require(body["result"] as? Object)
    }

    private static func capturedKit() throws -> Object {
        let providers = try #require(result(description("phone_connected"))["providers"] as? [String: Object])
        return try #require(providers["appstoreconnect"])
    }

    private static func receive(_ result: Object, providers: [String], addresses: [String] = []) throws -> CatalogSignIns {
        var report = CatalogSignIns()
        try report.receive(JSONSerialization.data(withJSONObject: result), for: .init(addresses: addresses, providers: providers))
        return report
    }
}

extension CatalogKeyClientTests {
    @Test func aSealedRequestHasOnlyTheClosedFieldsAndPreservesPastedBytes() throws {
        let vault = try LocalVault()
        let rawKey = " \t\\\"/\u{0001}e\u{0301}é\r\n "
        let prepared = try vault.prepare(label: "", connectRef: "Review.A_:42-z", material: .apiKey(rawKey))
        #expect(Set(prepared.request.keys) == ["deposit_id", "member_id", "provider", "connect_ref", "enc_b64url", "ciphertext_b64url"])
        let id = try #require(prepared.request["deposit_id"])
        #expect(id.range(of: #"^[0-7][0-9A-HJKMNP-TV-Z]{25}$"#, options: .regularExpression) != nil)
        let expectedAAD = Data(#"{"connect_ref":"Review.A_:42-z","deposit_id":"\#(id)","member_id":"fed-computer:00000000000000000000000000000011","provider":"openai"}"#.utf8)
        #expect(prepared.aad == expectedAAD)
        let expected = Data((#"{"key":" \t\\\"/\u0001"# + "e\u{0301}é" + #"\r\n "}"#).utf8)
        let opened = try vault.open(prepared, aad: expectedAAD)
        #expect(opened == expected)
        let withNilLabel = try vault.prepare()
        #expect(withNilLabel.request["label"] == nil)
        #expect(withNilLabel.depositID != id)
    }

    @Test func theFileFormPreservesLineEndingsAndTextWithoutNormalizing() throws {
        let vault = try LocalVault()
        let material = CatalogKeyDeposit.Material.appStoreConnect(
            issuerID: " issuer ", keyID: "KEY-0001", privateKey: "\r\n invented/.p8\r\nsecond line\n")
        #expect(material.form == .appStoreConnect)
        let prepared = try vault.prepare(provider: "appstoreconnect", label: "_Work-1.", material: material)
        let aad = Data(#"{"connect_ref":"review:1","deposit_id":"\#(prepared.depositID)","label":"_Work-1.","member_id":"fed-computer:00000000000000000000000000000011","provider":"appstoreconnect"}"#.utf8)
        #expect(prepared.aad == aad)
        let expected = Data(#"{"issuer_id":" issuer ","key_id":"KEY-0001","private_key":"\r\n invented/.p8\r\nsecond line\n"}"#.utf8)
        #expect(try vault.open(prepared, aad: aad) == expected)
    }

    @Test func depositIdentifiersUseTheWireGrammarsAndByteLimits() throws {
        let vault = try LocalVault()
        for value in ["a", "._-9", String(repeating: "a", count: 64)] {
            #expect(try vault.prepare(provider: value).request["provider"] == value)
        }
        for value in ["", "OPENAI", "a:b", "a/b", " a", "é", String(repeating: "a", count: 65)] {
            #expect(throws: CatalogKeyDeposit.Fault.invalidProvider) { try vault.prepare(provider: value) }
        }
        for value in [".", "A-z_0.9", String(repeating: "A", count: 64)] {
            #expect(try vault.prepare(label: value).request["label"] == value)
        }
        for value in [" ", "a:b", "é", "a/b", "a\n", String(repeating: "A", count: 65)] {
            #expect(throws: CatalogKeyDeposit.Fault.invalidLabel) { try vault.prepare(label: value) }
        }
        for value in [":", "R-z_0.9:abc", String(repeating: "R", count: 128)] {
            #expect(try vault.prepare(connectRef: value).request["connect_ref"] == value)
        }
        for value in ["", " ", "a/b", "é", "a\n", String(repeating: "R", count: 129)] {
            #expect(throws: CatalogKeyDeposit.Fault.invalidConnectRef) { try vault.prepare(connectRef: value) }
        }
        for value in ["", "fed-phone:00000000000000000000000000000011", "fed-computer:000000000000000000000000000000A1",
                      "fed-computer:0000000000000000000000000000001"] {
            #expect(throws: SecretFault.memberIDNotCanonical) { try LocalVault(memberID: value).prepare() }
        }
    }

    @Test func blanksAndMismatchedLayoutsAreNotSealed() throws {
        let vault = try LocalVault()
        for value in ["", " \t\r\n", "\u{00a0}"] {
            #expect(throws: CatalogKeyDeposit.Fault.blankField) { try vault.prepare(material: .apiKey(value)) }
        }
        for material: CatalogKeyDeposit.Material in [
            .appStoreConnect(issuerID: " ", keyID: "id", privateKey: "file"),
            .appStoreConnect(issuerID: "issuer", keyID: "\t", privateKey: "file"),
            .appStoreConnect(issuerID: "issuer", keyID: "id", privateKey: "\r\n")
        ] {
            #expect(throws: CatalogKeyDeposit.Fault.blankField) { try vault.prepare(provider: "appstoreconnect", material: material) }
        }
        #expect(throws: CatalogKeyDeposit.Fault.materialDoesNotMatchProvider) {
            try vault.prepare(provider: "appstoreconnect", material: .apiKey("example"))
        }
        #expect(throws: CatalogKeyDeposit.Fault.materialDoesNotMatchProvider) {
            try vault.prepare(material: .appStoreConnect(issuerID: "issuer", keyID: "id", privateKey: "file"))
        }
    }

    @Test func theEscapedPlaintextAndTheCiphertextRespectTheirExactCaps() throws {
        let vault = try LocalVault()
        // The raw value fits easily; each tab uses two bytes after JSON escaping.
        let key = String(repeating: "\t", count: 8_178) + "ab"
        let prepared = try vault.prepare(material: .apiKey(key))
        let (enc, ciphertext) = try LocalVault.wireParts(prepared)
        #expect(enc.count == 32)
        #expect(ciphertext.count == 16_384)
        #expect(try vault.open(prepared, aad: prepared.aad).count == 16_368)
        #expect(throws: CatalogKeyDeposit.Fault.plaintextTooLong) {
            try vault.prepare(material: .apiKey(key + "c"))
        }
    }

    @Test func theFileFormEnforcesEachUTF8ByteLimit() throws {
        let vault = try LocalVault()
        let issuerID = String(repeating: "é", count: 18)
        let keyID = String(repeating: "é", count: 5)
        let privateKey = String(repeating: "é", count: 2_048)
        let valid = CatalogKeyDeposit.Material.appStoreConnect(issuerID: issuerID, keyID: keyID, privateKey: privateKey)
        #expect(try vault.prepare(provider: "appstoreconnect", material: valid).request["provider"] == "appstoreconnect")
        for material: CatalogKeyDeposit.Material in [
            .appStoreConnect(issuerID: issuerID + "a", keyID: keyID, privateKey: privateKey),
            .appStoreConnect(issuerID: issuerID, keyID: keyID + "a", privateKey: privateKey),
            .appStoreConnect(issuerID: issuerID, keyID: keyID, privateKey: privateKey + "a")
        ] {
            #expect(throws: CatalogKeyDeposit.Fault.fieldTooLong) { try vault.prepare(provider: "appstoreconnect", material: material) }
        }
    }

    @Test func sealEncodingRejectsWrongLengthsAndUsesUnpaddedBase64URL() throws {
        let enc = Data(repeating: 0xff, count: 32)
        let ciphertext = Data(repeating: 0xfb, count: 16_384)
        let wire = try CatalogKeyDeposit.encodeSeal(.init(enc: enc, ciphertext: ciphertext))
        #expect(wire.enc.hasPrefix("____") && wire.ciphertext.hasPrefix("-_v7"))
        #expect(Base64URL.decode(wire.enc) == enc)
        #expect(Base64URL.decode(wire.ciphertext) == ciphertext)
        for count in [31, 33] {
            #expect(throws: CatalogKeyDeposit.Fault.invalidEncapsulation) {
                try CatalogKeyDeposit.encodeSeal(.init(enc: Data(repeating: 0xff, count: count), ciphertext: ciphertext))
            }
        }
        #expect(throws: CatalogKeyDeposit.Fault.ciphertextTooLong) {
            try CatalogKeyDeposit.encodeSeal(.init(enc: enc, ciphertext: ciphertext + Data([0])))
        }
    }

    private struct LocalVault {
        let recipient = Curve25519.KeyAgreement.PrivateKey()
        let target: SecretDepositTarget
        let sender: SecretDepositKey

        init(memberID: String = "fed-computer:00000000000000000000000000000011") throws {
            let key = SecretReply.DepositKey(state: "current", keyID: "fixture", publicKey: recipient.publicKey.rawRepresentation)
            target = try SecretDepositTarget(.init(memberID: memberID, keys: [key]))
            sender = try SecretDepositKey(privateKeyRawRepresentation: Data(repeating: 0x13, count: 32))
        }

        func prepare(provider: String = "openai", label: String? = nil, connectRef: String = "review:1",
                     material: CatalogKeyDeposit.Material = .apiKey("invented")) throws -> CatalogKeyDeposit.Prepared {
            try CatalogKeyDeposit.prepare(target: target, provider: provider, label: label, connectRef: connectRef,
                                          material: material, sender: sender)
        }

        func open(_ prepared: CatalogKeyDeposit.Prepared, aad: Data) throws -> Data {
            let (enc, ciphertext) = try Self.wireParts(prepared)
            return try SecretSealedBox.open(ciphertext, aad: aad, encapsulatedKey: enc, recipient: recipient,
                sender: sender.publicKeyRawRepresentation, info: Data("ck-key-deposit/v1".utf8))
        }

        static func wireParts(_ prepared: CatalogKeyDeposit.Prepared) throws -> (Data, Data) {
            let enc = try #require(prepared.request["enc_b64url"])
            let ciphertext = try #require(prepared.request["ciphertext_b64url"])
            return (try #require(Base64URL.decode(enc)), try #require(Base64URL.decode(ciphertext)))
        }
    }
}

extension CatalogKeyClientTests {
    @Test func depositTargetComesFromTheBoundComputersSeparateKeysRead() async throws {
        let current: Object = ["state": "current", "key_id": "0123456789abcdef", "pub": String(repeating: "03", count: 32)]
        let retired: Object = ["state": "retired", "key_id": "0000000000000000", "pub": String(repeating: "04", count: 32)]
        let computerID = String(repeating: "07", count: 32)
        let member = try #require(ComputerFingerprint.vaultMember(computerID: computerID))
        let read = try JSONSerialization.data(withJSONObject: ["member_id": member, "keys": [retired, current]])
        let transport = KeyDepositScript(computerID: computerID, read: read)
        let client = CatalogKeyClient(management: transport)

        let target = try await client.depositTarget(computerID: computerID)
        #expect(target.memberID == member)
        #expect(target.publicKey == Data(repeating: 3, count: 32))
        #expect(target.keyID == "0123456789abcdef")
        await #expect(throws: CatalogKeyClient.SetupRequired.self) {
            try await client.depositTarget(computerID: String(repeating: "08", count: 32))
        }
        #expect(await transport.calls == [.read(method: "secret.deposit_keys", keys: [])])
    }

    @Test func aDifferentMemberOrNoncurrentKeyCannotBecomeTheTarget() async throws {
        let computerID = String(repeating: "07", count: 32)
        let member = try #require(ComputerFingerprint.vaultMember(computerID: computerID))
        let otherMember = try #require(ComputerFingerprint.vaultMember(computerID: String(repeating: "08", count: 32)))
        for (offeredMember, state) in [(otherMember, "current"), (member, "next")] {
            let key: Object = ["state": state, "key_id": "0123456789abcdef", "pub": String(repeating: "03", count: 32)]
            let read = try JSONSerialization.data(withJSONObject: ["member_id": offeredMember, "keys": [key]])
            let transport = KeyDepositScript(computerID: computerID, read: read)
            await #expect(throws: CatalogKeyClient.SetupRequired.self) {
                try await CatalogKeyClient(management: transport).depositTarget(computerID: computerID)
            }
            #expect(await transport.calls == [.read(method: "secret.deposit_keys", keys: [])])
        }
    }

    @Test func aSuccessfulReplyHasAnOpaqueIDAndLowercaseHexIncarnation() async throws {
        let prepared = try LocalVault().prepare()
        let id = " \tNot/A Provider ☃️\n "
        let incarnation = "abcdef0123456789abcdef0123456789"
        let valid: Object = ["id": id, "incarnation": incarnation]
        let body = try JSONSerialization.data(withJSONObject: valid)
        let transport = KeyDepositScript(write: .success(body))
        let result = await CatalogKeyClient(management: transport).deposit(prepared, dispatchAllowed: { true })
        guard case let .saved(opaqueID) = result else { Issue.record("Expected a confirmed save"); return }
        #expect(opaqueID.utf8.elementsEqual(id.utf8))
        #expect(await transport.calls == [.write(method: "key.deposit", keys: Self.depositKeys)])

        // A later vault adds what it has to say about the saved key.
        let more = try JSONSerialization.data(withJSONObject: valid.merging(["media_dropped": true]) { _, added in added })
        #expect(await CatalogKeyClient(management: KeyDepositScript(write: .success(more))).deposit(prepared, dispatchAllowed: { true })
            == .saved(id: id))

        let invalidIncarnations: [Any] = [
            "<incarnation>", String(repeating: "0", count: 31), String(repeating: "0", count: 33),
            String(repeating: "é", count: 16), String(repeating: "A", count: 32), String(repeating: "g", count: 32), NSNull(), 1,
        ]
        let invalid: [Any] = [
            [], ["result": valid], ["id": id], ["incarnation": incarnation],
            ["id": "", "incarnation": incarnation], ["id": 1, "incarnation": incarnation],
            valid.merging(["error": ["code": "exists"]]) { _, added in added },
        ] + invalidIncarnations.map { ["id": id, "incarnation": $0] as Object }
        for value in invalid {
            let body = try JSONSerialization.data(withJSONObject: value)
            let transport = KeyDepositScript(write: .success(body), lookup: .success(body))
            let client = CatalogKeyClient(management: transport)
            #expect(await client.deposit(prepared, dispatchAllowed: { true }) == .unconfirmed)
            #expect(await client.checkStatus(effect: "original") == .unconfirmed)
        }
    }

    @Test func typedRefusalsNeitherRetryNorShowServerText() async throws {
        let prepared = try LocalVault().prepare()
        let codes: [(String, CatalogKeyClient.Refusal)] = [
            ("exists", .exists), ("connect_ref_bound", .connectionHasKey), ("deposit_conflict", .conflict),
            ("account_id_required", .setupOnComputer), ("wrong_provider_mode", .setupOnComputer),
            ("unknown_provider", .setupOnComputer), ("phone_not_registered", .notReady),
            ("secret_home_elsewhere", .notReady), ("secret_setup_incomplete", .notReady),
            ("invalid_fields", .invalid), ("invalid_field", .invalid), ("invalid_params", .invalid),
            ("limit_exceeded", .invalid), ("store_error", .other), ("future_error", .other),
        ]
        for (code, expected) in codes {
            let error = ManagementCallError(message: "Server text must not be shown", code: code)
            let reply = try JSONSerialization.data(withJSONObject: ["error": ["code": code, "message": error.message]])
            let transport = KeyDepositScript(write: .success(reply), lookup: .failure(error))
            let client = CatalogKeyClient(management: transport)
            #expect(await client.deposit(prepared, dispatchAllowed: { true }) == .refused(expected))
            #expect(await client.checkStatus(effect: "original") == .refused(expected))
            #expect(await transport.calls == [
                .write(method: "key.deposit", keys: Self.depositKeys), .check(method: "key.deposit", effect: "original"),
            ])
        }
        #expect(CatalogKeyClient.Refusal.exists.sentence(computerName: "Studio") ==
                "Nothing was replaced. To change the existing key, use Studio.")
        #expect(CatalogKeyClient.Refusal.connectionHasKey.sentence(computerName: "Studio") ==
                "This connection already has its key. Nothing was saved.")
        #expect(CatalogKeyClient.Refusal.conflict.sentence(computerName: "Studio") ==
                "The computer didn’t save this key. Nothing was replaced.")
        for refusal in [CatalogKeyClient.Refusal.setupOnComputer, .notReady] {
            #expect(refusal.sentence(computerName: "Studio") == "Finish setting up this key on Studio.")
        }
        for refusal in [CatalogKeyClient.Refusal.invalid, .other] {
            #expect(refusal.sentence(computerName: "Studio") == "The computer didn’t accept the key.")
        }

        let refusal = KeyDepositScript(write: .failure(ManagementCallError(message: "Not the copy", code: "exists")))
        #expect(await CatalogKeyClient(management: refusal).deposit(prepared, dispatchAllowed: { true }) == .refused(.exists))
    }

    private static let depositKeys: Set<String> = [
        "deposit_id", "member_id", "provider", "connect_ref", "enc_b64url", "ciphertext_b64url",
    ]
}

extension CatalogKeyClientTests {
    @Test func aLostReplyOnlyChecksItsOriginalEffectAndNeverResends() async throws {
        let prepared = try LocalVault().prepare()
        let settled = Data(#"{"id":"opaque/receipt","incarnation":"abcdef0123456789abcdef0123456789"}"#.utf8)
        let transport = KeyDepositScript(write: .failure(FedFailure.disconnected), effect: "original", lookup: .success(settled))
        let client = CatalogKeyClient(management: transport)
        #expect(await client.deposit(prepared, dispatchAllowed: { true }) == .checkable(effect: "original"))
        let write = KeyDepositScript.Call.write(method: "key.deposit", keys: Self.depositKeys)
        #expect(await transport.calls == [write])
        #expect(await client.checkStatus(effect: "original") == .saved(id: "opaque/receipt"))
        #expect(await transport.calls == [write, .check(method: "key.deposit", effect: "original")])

        let noEffect = KeyDepositScript(write: .failure(FedFailure.disconnected), effect: nil)
        #expect(await CatalogKeyClient(management: noEffect).deposit(prepared, dispatchAllowed: { true }) == .unconfirmed)
        #expect(await noEffect.calls == [write])
    }

    @Test func statusDistinguishesUnsettledFinalUnconfirmedAndDefinitelyNotSent() async {
        let checks: [(any Error, CatalogKeyClient.Outcome)] = [
            (FedSettledOutcomeError.timedOut, .checkable(effect: "original")),
            (FedSettledOutcomeError.storeClosed, .checkable(effect: "original")),
            (FedSettledOutcomeError.unknownEffect, .unconfirmed),
            (FedSettledOutcomeError.resultNotRetained, .unconfirmed),
            (FedFailure.indeterminateMutation, .unconfirmed),
            (FedFailure.mutationNotSent(code: "not_sent"), .notSent),
        ]
        for (error, expected) in checks {
            let transport = KeyDepositScript(lookup: .failure(error))
            #expect(await CatalogKeyClient(management: transport).checkStatus(effect: "original") == expected)
            #expect(await transport.calls == [.check(method: "key.deposit", effect: "original")])
        }
    }

    @Test func missingOrCorruptDepositKeysAreNeverCreatedOrRepaired() throws {
        let keychain = InMemorySecretKeychain()
        let maker = SoftwareApprovalKeyMaker()
        let store = SecretPhoneKeyStore(keychain: keychain, maker: maker, derivePublicKey: { _ in nil })
        #expect(try store.existingDeposit() == nil)
        let invented = Data(repeating: 0x13, count: 32)
        _ = keychain.addIfAbsent(invented, service: SecretDepositKey.service, account: SecretDepositKey.account)
        let expected = try SecretDepositKey(privateKeyRawRepresentation: invented).publicKeyRawRepresentation
        #expect(try store.existingDeposit()?.publicKeyRawRepresentation == expected)
        keychain.remove(service: SecretDepositKey.service, account: SecretDepositKey.account)
        let corrupt = Data([0])
        _ = keychain.addIfAbsent(corrupt, service: SecretDepositKey.service, account: SecretDepositKey.account)
        #expect(throws: SecretFault.noDepositKey) { try store.existingDeposit() }
        let unchanged = try keychain.read(service: SecretDepositKey.service, account: SecretDepositKey.account) == corrupt
        #expect(unchanged)
        #expect(maker.keysMade == 0)
        #expect(maker.signatures == 0)
    }
}

extension CatalogKeyClientTests {
    @Test func recordedBoundConnectionDepositsDistinguishResendsFromNewSaves() async throws {
        let steps = try Self.recordedSteps("connect-ref-bound-v1/phone.json")
        // The vault removes keys through its operator route. Automations, not the phone,
        // calls the vault directly for flow install status and approval requests.
        #expect(steps.compactMap { $0["method"] as? String } == [
            "key.deposit", "key.deposit", "key.deposit", "key.deposit", "operator.op",
            "secret.flow_install_status", "secret.request_flow_approval", "secret.flow_install_status",
            "key.deposit", "secret.flow_install_status", "secret.flow_install_status",
        ])
        try await Self.replayDeposits(steps, expecting: [
            .saved(id: "apikey:openai:work"), .saved(id: "apikey:openai:work"),
            .refused(.connectionHasKey), .refused(.connectionHasKey), .saved(id: "apikey:openai:extra"),
        ])
    }

    @Test func recordedLabelledDepositsDistinguishATakenNameFromABoundConnection() async throws {
        let steps = try Self.recordedSteps("login-connect-label-v1/key-deposit-connect-label.json")
        try Self.expectConnectedDescription(steps)
        try await Self.replayDeposits(steps, expecting: [
            .refused(.exists), .saved(id: "apikey:openai:work"), .saved(id: "apikey:openai:work"),
            .refused(.connectionHasKey),
        ])
    }

    @Test func recordedLoginListingShowsBothTheDefaultAndLabelledKey() throws {
        let steps = try Self.recordedSteps("login-connect-label-v1/login-connect-label.json")
        try Self.expectConnectedDescription(steps)
        let listings = steps.filter { $0["method"] as? String == "connectors.list" }
        try #require(listings.count == 1)
        let list = try SignInList.decode(Self.recordedReply(listings[0]))
        #expect(list.computer == "fed-computer:00000000000000000000000000000011")
        #expect(list.unreadable == 0)
        #expect(list.rows.map(\.id) == ["apikey:openai", "apikey:openai:work"])
        #expect(list.rows.map(\.label) == [nil, "work"])
    }

    private static func recordedSteps(_ file: String) throws -> [Object] {
        let url = TestFolders.fixtures.appendingPathComponent("\(file)")
        let recording = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? Object)
        return try #require(recording["steps"] as? [Object])
    }

    private static func recordedReply(_ step: Object) throws -> Data {
        let method = try #require(step["method"] as? String)
        let reply = try #require(step["reply"] as? Object)
        try #require(reply["frame"] as? String == "Response")
        let body = try #require(reply["body"] as? Object)
        return try FedManagementClient.decodeReply(body: JSONSerialization.data(withJSONObject: body), method: method)
    }

    private static func expectConnectedDescription(_ steps: [Object]) throws {
        let descriptions = steps.filter { $0["method"] as? String == "connect.describe" }
        try #require(descriptions.count == 1)
        let description = descriptions[0]
        let params = try #require(description["params"] as? Object)
        let providers = try #require(params["providers"] as? [String])
        var report = CatalogSignIns()
        try report.receive(recordedReply(description), for: .init(addresses: [], providers: providers))
        #expect(report.providers == ["openai": .init(name: "OpenAI (API Key)", status: .connected, keyForm: nil)])
    }

    private static func replayDeposits(_ steps: [Object], expecting outcomes: [CatalogKeyClient.Outcome]) async throws {
        let deposits = steps.filter { $0["method"] as? String == "key.deposit" }
        try #require(deposits.count == outcomes.count)
        var preparedByID: [String: (recorded: [String: String], prepared: CatalogKeyDeposit.Prepared)] = [:]
        for (index, (step, expected)) in zip(deposits, outcomes).enumerated() {
            let params = try #require(step["params"] as? [String: String])
            let id = try #require(params["deposit_id"])
            let prepared: CatalogKeyDeposit.Prepared
            if let previous = preparedByID[id] {
                try #require(params == previous.recorded, "A recorded resend must reuse the whole request")
                prepared = previous.prepared
            } else {
                let member = try #require(params["member_id"])
                let provider = try #require(params["provider"])
                let connectRef = try #require(params["connect_ref"])
                prepared = try LocalVault(memberID: member).prepare(provider: provider, label: params["label"], connectRef: connectRef)
                preparedByID[id] = (params, prepared)
            }

            // The phone generates its own deposit ID and sealed bytes. The field set
            // and the remaining metadata should match the recorded request exactly.
            let generated: Set<String> = ["deposit_id", "enc_b64url", "ciphertext_b64url"]
            let transport = KeyDepositScript(write: .success(try recordedReply(step)))
            let actual = await CatalogKeyClient(management: transport).deposit(prepared, dispatchAllowed: { true })
            #expect(actual == expected, "Recorded deposit \(index + 1)")
            #expect(await transport.calls == [.write(method: "key.deposit", keys: Set(params.keys))])
            let requests = await transport.writeRequests
            let sent = try #require(requests.first)
            #expect(sent == prepared.request)
            #expect(sent.filter { !generated.contains($0.key) } == params.filter { !generated.contains($0.key) })
        }
    }
}

private actor KeyDepositScript: ManagementClient {
    enum Call: Equatable, Sendable {
        case read(method: String, keys: Set<String>)
        case write(method: String, keys: Set<String>)
        case check(method: String, effect: String)
    }

    nonisolated let computerID: String?
    private let read: Data
    private let write: Result<Data, any Error>
    private let effect: String?
    private let lookup: Result<Data, any Error>
    private(set) var calls: [Call] = []
    private(set) var writeRequests: [[String: String]] = []

    init(computerID: String? = nil, read: Data = Data(), write: Result<Data, any Error> = .success(Data()),
         effect: String? = "original", lookup: Result<Data, any Error> = .success(Data())) {
        self.computerID = computerID
        self.read = read
        self.write = write
        self.effect = effect
        self.lookup = lookup
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        calls.append(.read(method: method, keys: Set(params.keys)))
        return read
    }

    func callTracked(method: String, params: [String: any Sendable],
                     dispatchAllowed: (@Sendable () -> Bool)?) async throws -> ManagementTrackedReply {
        guard dispatchAllowed?() == true else { throw UndispatchedCallError(ManagementDispatchVeto()) }
        calls.append(.write(method: method, keys: Set(params.keys)))
        writeRequests.append(params.compactMapValues { $0 as? String })
        do { return ManagementTrackedReply(body: try write.get(), effect: effect) }
        catch { throw ManagementTrackedCallError(effect: effect, underlying: error) }
    }

    func settledOutcome(ofEffect effect: String, method: String, timeout: Duration) async throws -> Data {
        calls.append(.check(method: method, effect: effect))
        return try lookup.get()
    }
}
