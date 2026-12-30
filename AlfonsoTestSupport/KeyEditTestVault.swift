import CryptoKit
import Foundation
import Testing
@testable import Alfonso
import AlfonsoBase

/// A vault that returns the recorded operation bodies and opens only synthetic test deposits.
@MainActor
struct KeyEditTestVault {
    typealias Object = ServedSampleFolder.Object
    static let member = "fed-computer:9a2db2e23f1504cd056606553ac049c5"
    static let incarnation = "0123456789abcdef0123456789abcdef"
    static let value = "synthetic-replacement-value-1234"
    static let time: UInt64 = 1_469_922_850_259
    static let samples = ServedSampleFolder(name: "secret-edit-v1-pretag",
        manifest: "a9c5016d7b21ee08a38772b803baf88fff16ddb48a91bec01d1d27620b778042")

    let vault: SecretFakeVault
    let fixture = SecretSessionFixture()
    let recipient = Curve25519.KeyAgreement.PrivateKey()

    init(key: String = "studio", member: String = Self.member) {
        vault = SecretFakeVault(computerID: key, memberID: member)
    }

    static func sample(_ name: String, _ path: String...) throws -> Object {
        try samples.object(name, path)
    }

    static func row(_ name: String = "deploy-key", host: String = "x.test") -> Object {
        ["name": name, "incarnation": incarnation, "revision": 1, "kind": "agent_api_key", "host": host,
         "location": "authorization_bearer", "state": "active", "grants": [], "flow_grants": []]
    }

    static func login(_ name: String = "studio-login") -> Object {
        ["name": name, "incarnation": incarnation, "revision": 1, "kind": "site_login", "origin": "https://shop.example.com",
         "state": "active", "grants": [], "flow_grants": []]
    }

    func prepare(rows: [Object], offered: Bool = true, fleet: Bool = false, keyMember: String? = nil) async throws {
        await vault.provide(offered ? [SecretModule.editSavedKey] : [])
        await vault.advertise([.secretDeposit, .manageSecretEdit, .manageSecretSetThisComputerOnly])
        await vault.recordKeyEditBodies()
        try await list(rows, fleet: fleet)
        await vault.always(.secretHome, .body(fleet ? #"{"home":true,"mode":"fleet"}"# : #"{"home":true}"#))
        let publicKey = Hex.lowercase(recipient.publicKey.rawRepresentation)
        let member = try #require(keyMember ?? vault.vaultMemberID)
        await vault.always(.secretDepositKeys, .body(
            #"{"member_id":"\#(member)","keys":[{"state":"current","key_id":"0123456789abcdef","pub":"\#(publicKey)"}]}"#))
    }

    func list(_ rows: [Object], fleet: Bool = false) async throws {
        var body: Object = ["secrets": rows, "rule_ports": true]
        if fleet {
            body["mode"] = "fleet"
            body["catch_up"] = ["complete": true]
            body["secrets"] = rows.map { $0.merging(["fleet_grants": []]) { held, _ in held } }
        }
        await vault.always(.secretList, try Self.reply(body))
    }

    func model(name: String = "Studio") async throws -> SecretsViewModel {
        let home = SecretHome.Home(computerKey: try #require(vault.computerID), computerName: name, memberID: try #require(vault.vaultMemberID))
        let model = SecretsViewModel(home: .init(computers: [], session: fixture.session(over: vault), home: home))
        await model.refresh()
        return model
    }

    static func visit(_ model: SecretsViewModel, name: String = "deploy-key", lease: PairedLease? = nil,
                      entropy: UInt8 = 95) throws -> KeyEditVisit {
        let entry = try #require(model.entries.first(where: { $0.name == name }))
        var last = entropy
        return try #require(KeyEditVisit(entry: entry, model: model, lease: lease, languages: ["en"], mint: {
            defer { last &+= 1 }
            return (time, [214, 118, 76, 97, 239, 185, 147, 2, 189, last])
        }))
    }

    static func reply(_ object: Object) throws -> SecretFakeVault.Reply {
        .body(String(decoding: try ServedSampleFolder.bytes(object), as: UTF8.self))
    }

    func open(_ body: Object, aad: Data) async throws -> Data {
        let keys = try #require(await vault.calls(.secretPhoneKeysRegister).first)
        let publicKey = try #require(keys.params["deposit_pub"])
        let wrappedKey = try #require(body["enc_b64url"] as? String)
        let sealedText = try #require(body["ciphertext_b64url"] as? String)
        let sender = try #require(HexEncoding.decode(publicKey))
        let enc = try #require(Base64URL.decode(wrappedKey))
        let text = try #require(Base64URL.decode(sealedText))
        return try SecretSealedBox.open(text, aad: aad, encapsulatedKey: enc, recipient: recipient, sender: sender, info: SecretModule.depositInfo)
    }
}
