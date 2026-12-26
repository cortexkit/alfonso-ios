import CryptoKit
import Foundation
import Testing
import UserNotifications
@testable import Alfonso

/// Alerts that are sealed with a secret, too, which only this phone and the
/// computer hold (envelope version 3).
@Suite(.serialized)
struct SecretPushTests {
    /// Envelopes made by `cortexkit-push-seal`, the library that the computers
    /// seal alerts with. The file is the one at the Git tag `push-seal-v3` of its
    /// repository, github.com/cortexkit/commons.
    fileprivate struct Samples: Decodable {
        struct KeyPair: Decodable {
            let pkHex: String
            let skHex: String
        }
        struct Keys: Decodable {
            let computerSender: KeyPair
            let phoneRecipient: KeyPair
        }
        struct Envelope: Decodable {
            let name: String
            let envelopeHex: String
            let expectedSenderPubkeyHex: String
            let pskHex: String?
            let pskIdHex: String?
            let textUtf8: String?
            let openAs: String?
            let error: String?
        }
        let keys: Keys
        let opens: [Envelope]
        let mustNotOpen: [Envelope]

        static let sha256 = "5735871f8a86595b26d8a1c7e9f30db6c0d59e7a91f4ee2b76cbb4ad9d277744"

        static func load() throws -> Samples {
            let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
                .appendingPathComponent("Fixtures/push-sealed-payload-v3.json")
            let data = try Data(contentsOf: file)
            try #require(SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() == sha256)
            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            return try decoder.decode(Samples.self, from: data)
        }

        func phone() throws -> Curve25519.KeyAgreement.PrivateKey {
            try .init(rawRepresentation: Data(validatingHex: keys.phoneRecipient.skHex))
        }

        /// The key of the computer that sealed the envelopes that open.
        func senderKey(secret: PushSecret?) throws -> PushSenderKey {
            let key = try Data(validatingHex: keys.computerSender.pkHex)
            return PushSenderKey(keyID: SealedPushPayload.keyID(for: try .init(rawRepresentation: key)), publicKey: key,
                                 state: .current, secret: secret)
        }

        func short() throws -> (blob: Data, secret: PushSecret, text: String) {
            let short = try #require(opens.first { $0.name == "short" })
            return (try Data(validatingHex: short.envelopeHex), try short.secret(), try #require(short.textUtf8))
        }
    }

    private static let computer = "ab".repeated(32)

    @Test func everyRecordedEnvelopeOpensOrIsRefusedAsItsProducerSays() throws {
        let samples = try Samples.load()
        let phone = try samples.phone()
        func open(_ envelope: Samples.Envelope) throws -> Data {
            let blob = try Data(validatingHex: envelope.envelopeHex)
            let sender = try Curve25519.KeyAgreement.PublicKey(
                rawRepresentation: Data(validatingHex: envelope.expectedSenderPubkeyHex))
            return envelope.openAs == "auth"
                ? try SealedPushPayload.openAuthenticated(blob, using: phone, authenticatedBy: sender)
                : try SealedPushPayload.openAuthenticated(blob, using: phone, authenticatedBy: sender, secret: envelope.secret())
        }
        #expect(samples.opens.count == 4 && samples.mustNotOpen.count == 13)
        for envelope in samples.opens {
            let text = try #require(envelope.textUtf8)
            #expect(try open(envelope) == Data(text.utf8), "\(envelope.name)")
            #expect(try envelope.secret().idHex == envelope.pskIdHex, "\(envelope.name)")
        }
        let failures: [String: SealedPushPayload.OpenFailure] = [
            "Aead": .authenticationFailed, "KeyIdMismatch": .keyIDMismatch, "ModeMismatch": .modeMismatch, "Malformed": .malformed]
        for envelope in samples.mustNotOpen {
            let failure = try #require(failures[envelope.error ?? ""], "\(envelope.name)")
            #expect(throws: failure, "\(envelope.name)") { try open(envelope) }
        }
    }

    /// An alert that needs the secret is never tried without it, so nobody can
    /// pass one of the older version off as it.
    @Test func anAlertWithASecretOpensOnlyWithTheSecretOfItsKey() throws {
        let samples = try Samples.load()
        let phone = try samples.phone(), short = try samples.short()
        func open(secret: PushSecret?) throws -> AuthenticatedPushOpener.Opened {
            let sender = PushSenderComputer(computerID: Self.computer, keys: [try samples.senderKey(secret: secret)])
            return try AuthenticatedPushOpener.open(short.blob, trying: [phone], senders: [sender])
        }
        let opened = try open(secret: short.secret)
        #expect(opened.plaintext == Data(short.text.utf8) && opened.sender.routeComputerID == Self.computer)
        #expect(throws: AuthenticatedPushRefusal.missingSecret) { try open(secret: nil) }
        let other = try #require(PushSecret(bytes: Data(repeating: 7, count: 32)))
        #expect(throws: SealedPushPayload.OpenFailure.authenticationFailed) { try open(secret: other) }
    }

    /// The extension shows the sender's own words, as for any alert that it
    /// can't open, and notes why.
    @MainActor
    @Test(arguments: [true, false])
    func theExtensionSaysThatASecretIsMissing(isHeld: Bool) throws {
        let samples = try Samples.load()
        let phone = try samples.phone(), short = try samples.short()
        let sender = PushSenderComputer(computerID: Self.computer, keys: [try samples.senderKey(secret: isHeld ? short.secret : nil)])
        let alert = UNMutableNotificationContent()
        alert.title = "Alfonso"
        alert.userInfo = [PushPayloadKeys.sealedBlob: short.blob.base64EncodedString()]
        var shown: UNNotificationContent?
        let marks = AuthenticatedPushFixtures.freshMarks()
        NotificationService(sealingKeys: { [phone] }, senderComputers: { [sender] }, replayMarks: { marks })
            .didReceive(UNNotificationRequest(identifier: UUID().uuidString, content: alert, trigger: nil)) { shown = $0 }
        // Its text is a sentence and names no record, so an opened one stops at the next check.
        #expect(shown?.userInfo[PushPayloadKeys.extensionStage] as? String
            == (isHeld ? PushExtensionStage.noAskID : PushExtensionStage.missingSecret))
        #expect(shown?.title == "Alfonso")
    }

    @Test func aSecretStaysWithItsKeyForAsLongAsTheKeyOpensAlerts() throws {
        let samples = try Samples.load()
        let store = PushSenderKeyStore(service: "io.cortexkit.alfonso.tests.push-secret.\(UUID().uuidString)", accessGroup: nil)
        defer { try? store.retain(only: []) }
        let secret = try samples.short().secret
        let key = try samples.senderKey(secret: nil)
        let other = Curve25519.KeyAgreement.PrivateKey().publicKey
        let next = PushSenderKey(keyID: SealedPushPayload.keyID(for: other), publicKey: other.rawRepresentation, state: .next)
        let pairing = store.pairingGeneration(forComputer: Self.computer)
        func held() throws -> PushSenderComputer { try #require(try store.computer(Self.computer)) }

        try store.replaceKeys([key], forComputer: Self.computer, generation: pairing)
        // The vault can name a key that the listing doesn't have yet.
        try store.recordSecrets([key.keyID: secret, next.keyID: secret], forComputer: Self.computer, generation: pairing)
        #expect(try held().keys.map(\.secret) == [secret])

        try store.replaceKeys([next, key], forComputer: Self.computer, generation: pairing)
        #expect(try held().keys.map(\.secret) == [nil, secret], "a listing took a secret away or gave one to another key")

        try store.replaceKeys([next], forComputer: Self.computer, generation: pairing)
        #expect(try held().openingKey(key.keyID, at: Date())?.secret == secret, "a late alert couldn't be opened any more")

        try store.retain(only: [])
        #expect(throws: PushSenderKeyStore.Failure.pairingChanged) {
            try store.recordSecrets([key.keyID: secret], forComputer: Self.computer, generation: pairing)
        }
        #expect(try store.computer(Self.computer) == nil)
    }

    /// The vault derives a secret for each phone. The phone gets only the secret,
    /// and has to name it as the vault does, or the computer wouldn't seal with it.
    @Test func theVaultsSecretsHaveTheNamesTheVaultGivesThem() throws {
        struct Recorded: Decodable {
            struct Derived: Decodable { let psk_b64url, psk_hex, psk_id: String }
            let derivation: [Derived]
        }
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/push-secret-v1/cases.json")
        let recorded = try JSONDecoder().decode(Recorded.self, from: Data(contentsOf: file)).derivation
        #expect(!recorded.isEmpty)
        for derived in recorded {
            let bytes = try #require(WanMaterial.dataFromBase64URL(derived.psk_b64url))
            #expect(HexEncoding.encode(bytes) == derived.psk_hex)
            #expect(try #require(PushSecret(bytes: bytes)).idHex == derived.psk_id)
        }
    }

    @Test func aSecretIsNeverPrinted() throws {
        let samples = try Samples.load()
        let secret = try samples.short().secret
        let key = try samples.senderKey(secret: secret)
        var dumped = ""
        dump(key, to: &dumped)
        for text in ["\(secret)", String(reflecting: secret), "\(key)", String(reflecting: key), dumped] {
            #expect(!text.contains(secret.bytes.base64EncodedString()) && !text.contains(HexEncoding.encode(secret.bytes)), "\(text)")
        }
        #expect("\(secret)" == "PushSecret(\(secret.idHex))")
    }
}

extension SecretPushTests.Samples.Envelope {
    func secret() throws -> PushSecret {
        let psk = try #require(pskHex)
        return try #require(PushSecret(bytes: try Data(validatingHex: psk)))
    }
}
