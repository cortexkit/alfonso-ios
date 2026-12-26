import CryptoKit
import Foundation
import Testing
import UserNotifications
@testable import Alfonso

/// Held samples of push sender key operations and version 2 envelopes.
enum PushAuthVectorCorpus {
    /// The operation samples, each a readable `.json`, canonical `.jcs` and
    /// the producer's `.sha256` of the canonical bytes.
    static let sampleNames = [
        "sender-keys-current", "sender-keys-retiring", "sender-keys-vault-outage",
        "sender-key-ack", "sender-key-ack-unknown",
    ]

    /// Independent pins for every file, the producer's digest files included:
    /// comparing a canonical file only to its neighbouring digest would accept
    /// both being replaced together.
    static let expectedSHA256: [String: String] = [
        "README.md": "c1b7cdd22c02f01f5ed08bb6e303c7728d4fa6c4a03e05ddad512943c394dddb",
        "SHA256SUMS": "02a820b00adbc2d0ec66f220eb5552f78e7bc2ba709acd423e52b9b93ea9c49c",
        "push-sealed-payload.json": "b05e1b6018ad87a9e79650ecb048b773a9405659810a3dab1a52ac2ace548f9f",
        "sealed-envelopes.json": "5d1f43e6e8821b67774f7ab6e73a44ff56ca174a5c407a5537ae766efe4d2a98",
        "sender-key-ack-unknown.jcs": "b6dfd80f66bc8d79044f1e34fc0bb5a39d83f7ccf530e84fef50aee6a85e7706",
        "sender-key-ack-unknown.json": "e9bfb4a14d89a3a2391ff101f85e53afaf6868b53ba14f2db478c6f5cb1761b9",
        "sender-key-ack-unknown.sha256": "5629b68a8ddbc39885833bdbbce5081e5e71bbad67aa21624b2a8b47b8da2792",
        "sender-key-ack.jcs": "9a766a4b4b52e909fa917db3df75a26f720de653fbdfda08a15264794bb91117",
        "sender-key-ack.json": "b3bfc9f5fb87e319b18dfa74f043513c0e114f1e22eeed7ca8e6ed48855acaec",
        "sender-key-ack.sha256": "68cb1c7799c35cba7f9812b08112a3c7630632ee296869e5c3b3f5ddd01bcc29",
        "sender-keys-current.jcs": "8eca38d2354a92978ba5eac5e91d64a9110594a50c29037d1b9674aed5c9d687",
        "sender-keys-current.json": "b4aae47aead977406734639618b9190723b4bc9d95bb1fac31dfa6fe32bb338e",
        "sender-keys-current.sha256": "b22b313dca6edf330650561e75784a22ce0cfe8f0b4cc7a42f2d2a4fd3a1f4af",
        "sender-keys-retiring.jcs": "31e0976895d89dd78e27bb8ab55e731ca5a350d6692abd3d0ceebdd6e1c7732b",
        "sender-keys-retiring.json": "e403f8b3ab46f90f4119274414ef591aca723f00736846256a12012628bc705d",
        "sender-keys-retiring.sha256": "f3caa5eca183953af9bb54d3dbd519cb0238d1a19e26a294717afa13961f9f7e",
        "sender-keys-vault-outage.jcs": "df317d829d26c19e593d9df4daca0e4c449479176a68ca483a02d6da14ebd545",
        "sender-keys-vault-outage.json": "6a783b96cd3b93dc156d572d6f146ea03196ee163725f78baa6c3ad88af286d9",
        "sender-keys-vault-outage.sha256": "dcec1a4233500e0593780d1974de71a556a843b98b9db8b7f8db4d2ac4202988",
    ]

    /// The two corpus sender keys the samples list, as prefrontal spells them.
    static let macSenderKeyID = "d19bf3f082782c87"
    static let macSenderPublicKey = "7b4e909bbe7ffe44c465a220037d608ee35897d31ef972f07f74892cb0f73f13"
    static let imposterKeyID = "19bd195f8fa9ecb9"
    static let imposterPublicKey = "7b0d47d93427f8311160781c7c733fd89f88970aef490d8aa0ee19a4cb8a1b14"

    static var directory: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures", isDirectory: true)
            .appendingPathComponent("push-auth-v1", isDirectory: true)
    }

    static func bytes(_ name: String) throws -> Data {
        try Data(contentsOf: directory.appendingPathComponent(name))
    }

    static func sha256(_ name: String) throws -> String {
        SHA256.hash(data: try bytes(name)).map { String(format: "%02x", $0) }.joined()
    }

    /// One operation sample's readable form, `{method, params, result}` or
    /// `{method, params, error}`.
    static func sample(_ name: String) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: bytes("\(name).json")) as? [String: Any])
    }

    /// A sample as the fed wire carries it: the reply envelope holding its
    /// `result` or its `error` frame body.
    static func wireBody(_ name: String) throws -> Data {
        let sample = try sample(name)
        var envelope: [String: Any] = [:]
        if let result = sample["result"] { envelope["result"] = result }
        if let error = sample["error"] { envelope["error"] = error }
        return try JSONSerialization.data(withJSONObject: envelope)
    }

    /// A sample's reply as `FedManagementClient.call` returns it: the result,
    /// unwrapped and normalized, or the typed refusal it throws.
    static func reply(_ name: String) throws -> Data {
        let method = try #require(try sample(name)["method"] as? String)
        return try FedManagementClient.decodeReply(body: wireBody(name), method: method)
    }

    /// The vendored copy of commons' sealed-payload corpus, whose keys sealed
    /// `sealed-envelopes.json`.
    static func corpus() throws -> PushVectorCorpus.Corpus {
        try JSONDecoder().decode(PushVectorCorpus.Corpus.self, from: bytes("push-sealed-payload.json"))
    }

    struct Envelopes: Decodable {
        let authInfoUTF8: String
        let cases: [Envelope]

        private enum CodingKeys: String, CodingKey {
            case authInfoUTF8 = "auth_info_utf8"
            case cases
        }
    }

    struct Envelope: Decodable {
        let name: String
        let envelopeHex: String
        let expectation: String
        let plaintextSample: String
        let plaintextSHA256: String
        let recipient: String
        let sender: String

        private enum CodingKeys: String, CodingKey {
            case name
            case envelopeHex = "envelope_hex"
            case expectation = "expect"
            case plaintextSample = "plaintext_sample"
            case plaintextSHA256 = "plaintext_sha256"
            case recipient
            case sender
        }
    }

    static func envelopes() throws -> Envelopes {
        try JSONDecoder().decode(Envelopes.self, from: bytes("sealed-envelopes.json"))
    }
}

struct PushAuthVectorTests {
    @Test func everyPushAuthFileMatchesItsPinnedDigest() throws {
        let expectedFiles = Set(PushAuthVectorCorpus.sampleNames.flatMap { name in
            ["\(name).json", "\(name).jcs", "\(name).sha256"]
        } + ["README.md", "SHA256SUMS", "push-sealed-payload.json", "sealed-envelopes.json"])
        #expect(Set(PushAuthVectorCorpus.expectedSHA256.keys) == expectedFiles)
        let held = try FileManager.default.contentsOfDirectory(atPath: PushAuthVectorCorpus.directory.path)
        #expect(Set(held) == expectedFiles, "the vendored folder holds files the pins don't name")
        for (name, expected) in PushAuthVectorCorpus.expectedSHA256 {
            #expect(try PushAuthVectorCorpus.sha256(name) == expected, "\(name) is not the byte-exact producer file")
        }
        for name in PushAuthVectorCorpus.sampleNames {
            let producerDigest = try #require(String(
                data: PushAuthVectorCorpus.bytes("\(name).sha256"), encoding: .utf8))
            #expect(producerDigest == PushAuthVectorCorpus.expectedSHA256["\(name).jcs"])
        }
    }

    /// The samples' corpus is commons' sealed-payload corpus exactly, the
    /// file the other push tests read from the commons checkout.
    @Test func theVendoredCorpusIsCommonsPinnedFile() throws {
        #expect(try PushAuthVectorCorpus.sha256("push-sealed-payload.json") == PushVectorCorpus.expectedSHA256)
    }

    @Test func theCurrentKeySampleDecodesToItsKey() throws {
        let keys = try PushSenderKeyWire.keys(from: PushAuthVectorCorpus.reply("sender-keys-current"))
        #expect(keys == [
            PushSenderKey(
                keyID: try Data(validatingHex: PushAuthVectorCorpus.macSenderKeyID),
                publicKey: try Data(validatingHex: PushAuthVectorCorpus.macSenderPublicKey),
                state: .current),
        ])
    }

    @Test func theRetiringSampleDecodesToBothKeysInOrder() throws {
        let keys = try PushSenderKeyWire.keys(from: PushAuthVectorCorpus.reply("sender-keys-retiring"))
        #expect(keys.map(\.keyIDHex) == [PushAuthVectorCorpus.imposterKeyID, PushAuthVectorCorpus.macSenderKeyID])
        #expect(keys.map(\.publicKey) == [
            try Data(validatingHex: PushAuthVectorCorpus.imposterPublicKey),
            try Data(validatingHex: PushAuthVectorCorpus.macSenderPublicKey),
        ])
        #expect(keys.map(\.state) == [.current, .retiring])
        // Every listed id is the digest of its key, so the store accepts the set.
        for key in keys {
            let publicKey = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: key.publicKey)
            #expect(SealedPushPayload.keyID(for: publicKey) == key.keyID)
        }
    }

    @Test func theAcknowledgementSampleNamesTheKeyCoreSealsWith() throws {
        #expect(try PushSenderKeyWire.sealWith(from: PushAuthVectorCorpus.reply("sender-key-ack"))
                == PushAuthVectorCorpus.imposterKeyID)
        let params = try #require(try PushAuthVectorCorpus.sample("sender-key-ack")["params"] as? [String: Any])
        #expect(params["keyIds"] as? [String]
                == [PushAuthVectorCorpus.macSenderKeyID, PushAuthVectorCorpus.imposterKeyID])
    }

    /// The refusals arrive as the wire carries them and come out with their
    /// codes as values, which is what the sync compares.
    @Test func theRefusalSamplesGiveTheirTypedCodes() throws {
        for (name, code) in [
            ("sender-keys-vault-outage", PushSenderKeyWire.unavailableCode),
            ("sender-key-ack-unknown", PushSenderKeyWire.unknownKeyCode),
        ] {
            do {
                _ = try PushAuthVectorCorpus.reply(name)
                Issue.record("\(name) decoded as a reply")
            } catch {
                #expect(error.managementCode == code, "\(name)")
            }
        }
        #expect(PushSenderKeyWire.unavailableCode == "sender_keys_unavailable")
        #expect(PushSenderKeyWire.unknownKeyCode == "unknown_sender_key")
    }

    /// One malformed key refuses the whole listing, so the phone never
    /// stores part of a reply it couldn't read.
    @Test func aListingWithOneMalformedKeyIsRefusedWhole() throws {
        let good = [
            "keyId": PushAuthVectorCorpus.macSenderKeyID,
            "publicKey": PushAuthVectorCorpus.macSenderPublicKey, "state": "current",
        ]
        func listing(_ second: [String: Any]) throws -> Data {
            try JSONSerialization.data(withJSONObject: ["keys": [good, second]])
        }
        let malformed: [[String: Any]] = [
            ["keyId": PushAuthVectorCorpus.imposterKeyID.uppercased(),
             "publicKey": PushAuthVectorCorpus.imposterPublicKey, "state": "next"],
            ["keyId": String(PushAuthVectorCorpus.imposterKeyID.dropLast(2)),
             "publicKey": PushAuthVectorCorpus.imposterPublicKey, "state": "next"],
            ["keyId": PushAuthVectorCorpus.imposterKeyID,
             "publicKey": PushAuthVectorCorpus.imposterPublicKey + "00", "state": "next"],
            ["keyId": "+" + PushAuthVectorCorpus.imposterKeyID.dropFirst(),
             "publicKey": PushAuthVectorCorpus.imposterPublicKey, "state": "next"],
            ["keyId": " " + PushAuthVectorCorpus.imposterKeyID.dropFirst(),
             "publicKey": PushAuthVectorCorpus.imposterPublicKey, "state": "next"],
            ["keyId": PushAuthVectorCorpus.imposterKeyID, "publicKey": PushAuthVectorCorpus.imposterPublicKey],
            ["keyId": PushAuthVectorCorpus.imposterKeyID, "publicKey": 7, "state": "next"],
        ]
        #expect(try PushSenderKeyWire.keys(from: listing(good)).count == 2)
        for entry in malformed {
            #expect(throws: ManagementCallError.self, "\(entry) was accepted") {
                try PushSenderKeyWire.keys(from: listing(entry))
            }
        }
        #expect(throws: ManagementCallError.self) {
            try PushSenderKeyWire.keys(from: Data(#"{"keys":{}}"#.utf8))
        }
        #expect(throws: ManagementCallError.self) {
            try PushSenderKeyWire.sealWith(from: Data(#"{"sealWith":"D19BF3F082782C87"}"#.utf8))
        }
    }

    /// A state this build doesn't know is a string like any other: the key
    /// decodes, stores and reads back with the state prefrontal sent.
    @Test(.isolatedSenderKeys) func anUnknownStateDecodesAndSurvivesTheStore() throws {
        let entry: [String: Any] = [
            "keyId": PushAuthVectorCorpus.macSenderKeyID,
            "publicKey": PushAuthVectorCorpus.macSenderPublicKey, "state": "standby",
        ]
        let keys = try PushSenderKeyWire.keys(
            from: JSONSerialization.data(withJSONObject: ["keys": [entry]]))
        #expect(keys.map(\.state) == [PushSenderKey.State(rawValue: "standby")])
        let store = PushSenderKeyStore.current
        #expect(store.serviceForTesting != PushSenderKeyStore.service)
        try store.replaceKeys(keys, forComputer: "aa".repeated(32))
        #expect(try store.computer("aa".repeated(32))?.keys.map(\.state.rawValue) == ["standby"])
        let encoded = try JSONEncoder().encode(PushSenderKey.State.retiring)
        #expect(String(data: encoded, encoding: .utf8) == #""retiring""#)
    }

    /// Prefrontal identifies the phone by its session, and both operations refuse
    /// fields they don't know, so neither body gets this device's identity.
    @Test func bothBodiesGoOutExactlyAsBuilt() throws {
        func wire(_ params: [String: any Sendable], _ operation: FedOperation) throws -> Any {
            let body = try FedManagementClient.wireParams(
                params, harness: "ck-app", sessionID: "ckios-test", callerDirectory: "/tmp/caller",
                method: operation.rawValue).jsonData()
            return try JSONSerialization.jsonObject(with: body)
        }
        #expect(try wire([:], .pushSenderKeys) as? [String: Any] != nil)
        #expect((try wire([:], .pushSenderKeys) as? [String: Any])?.isEmpty == true)
        let ack = try #require(try wire(
            ["keyIds": [PushAuthVectorCorpus.macSenderKeyID]], .pushSenderKeyAck) as? [String: Any])
        #expect(Set(ack.keys) == ["keyIds"])
        #expect(ack["keyIds"] as? [String] == [PushAuthVectorCorpus.macSenderKeyID])
        let sealKey = "5a".repeated(32)
        let naming = try #require(try wire(
            ["keyIds": [PushAuthVectorCorpus.macSenderKeyID], "sealKey": sealKey], .pushSenderKeyAck) as? [String: Any])
        #expect(Set(naming.keys) == ["keyIds", "sealKey"])
        #expect(naming["sealKey"] as? String == sealKey)
    }
}

/// Prefrontal's version 2 envelopes open through the app's opener to the exact
/// plaintext samples they sealed.
struct PushAuthEnvelopeTests {
    private final class DeliveredBox {
        var content: UNNotificationContent?
    }

    private static let expectedCases = [
        "v2-ask-delivery", "v2-ask-delivery-question", "v2-ask-delivery-question-cut",
        "v2-ask-thread-update", "v2-elicitation-delivery", "v2-ask-retraction",
        "v2-card-sandbox-escape-worker-delivery", "v2-card-sandbox-escape-head-delivery",
    ]

    /// The computer holding the key that sealed the envelopes.
    private func mac(_ corpus: PushVectorCorpus.Corpus, id: String = "aa".repeated(32)) throws -> PushSenderComputer {
        PushSenderComputer(computerID: id, machineID: "machine-from-hello", keys: [
            PushSenderKey(
                keyID: try Data(validatingHex: try #require(corpus.keys.macSender.keyIDHex)),
                publicKey: try Data(validatingHex: corpus.keys.macSender.publicKeyHex),
                state: .current),
        ])
    }

    private func imposter(_ corpus: PushVectorCorpus.Corpus) throws -> PushSenderComputer {
        PushSenderComputer(computerID: "bb".repeated(32), machineID: "other-machine", keys: [
            PushSenderKey(
                keyID: try Data(validatingHex: try #require(corpus.keys.imposter.keyIDHex)),
                publicKey: try Data(validatingHex: corpus.keys.imposter.publicKeyHex),
                state: .current),
        ])
    }

    @Test func everyEnvelopeOpensToItsPlaintextSample() throws {
        let corpus = try PushAuthVectorCorpus.corpus()
        let envelopes = try PushAuthVectorCorpus.envelopes()
        #expect(envelopes.authInfoUTF8 == corpus.metadata.authInfoUTF8)
        #expect(envelopes.cases.map(\.name) == Self.expectedCases)
        let phone = try Curve25519.KeyAgreement.PrivateKey(
            rawRepresentation: Data(validatingHex: corpus.keys.phoneRecipient.privateKeyHex))
        let mac = try mac(corpus)
        for envelope in envelopes.cases {
            #expect(envelope.expectation == "opens")
            #expect(envelope.sender == "mac_sender" && envelope.recipient == "phone_recipient")
            let opened = try AuthenticatedPushOpener.open(
                Data(validatingHex: envelope.envelopeHex), trying: [phone],
                senders: [try imposter(corpus), mac])
            #expect(opened.sender == .computer(mac), "\(envelope.name)")
            let digest = SHA256.hash(data: opened.plaintext).map { String(format: "%02x", $0) }.joined()
            #expect(digest == envelope.plaintextSHA256, "\(envelope.name) opened to other bytes")
            let sampleName = try #require(envelope.plaintextSample.split(separator: "/").last.map(String.init))
            #expect(opened.plaintext == (try PushPlaintextVectorCorpus.bytes(sampleName)),
                    "\(envelope.name) is not the vendored plaintext sample")
        }
    }

    /// The whole path: a sync stores a computer's listing, and the extension,
    /// reading the stored computers, opens prefrontal's envelope and routes the tap
    /// to the computer whose stored key verified it.
    @MainActor
    @Test(.isolatedSenderKeys) func theExtensionRoutesAStoredKeysPushToItsComputer() async throws {
        let store = PushSenderKeyStore.current
        #expect(store.serviceForTesting != PushSenderKeyStore.service)
        let corpus = try PushAuthVectorCorpus.corpus()
        let macID = "aa".repeated(32)
        let core = SenderKeyCore(reads: [.success(try PushAuthVectorCorpus.reply("sender-keys-current"))])
        let outcomes = await PushSenderKeySync(store: store).sync(computerID: macID, client: core)
        #expect(outcomes == [.acknowledged(
            keyIDs: [PushAuthVectorCorpus.macSenderKeyID], sealWith: PushAuthVectorCorpus.macSenderKeyID)])
        try store.replaceKeys(try imposter(corpus).keys, forComputer: "bb".repeated(32))

        let envelope = try #require(try PushAuthVectorCorpus.envelopes().cases.first { $0.name == "v2-ask-delivery" })
        let phone = try Curve25519.KeyAgreement.PrivateKey(
            rawRepresentation: Data(validatingHex: corpus.keys.phoneRecipient.privateKeyHex))
        let marks = AuthenticatedPushFixtures.freshMarks()
        let service = NotificationService(
            sealingKeys: { [phone] }, senderComputers: { try store.computers() }, replayMarks: { marks })
        let content = UNMutableNotificationContent()
        content.title = "Alfonso"
        content.userInfo = [PushPayloadKeys.sealedBlob: try Data(validatingHex: envelope.envelopeHex).base64EncodedString()]
        let box = DeliveredBox()
        service.didReceive(
            UNNotificationRequest(identifier: "ask_pointer_only", content: content, trigger: nil)
        ) { box.content = $0 }
        let shown = try #require(box.content, "the extension never delivered a notification")
        #expect(shown.userInfo[PushPayloadKeys.extensionStage] as? String == PushExtensionStage.opened)
        #expect(shown.userInfo[PushPayloadKeys.askID] as? String == "ask_pointer_only")
        #expect(shown.userInfo[PushPayloadKeys.verifiedComputer] as? String == macID)
    }

    /// Prefrontal's sealed delivery of a single-question ask opens in the extension
    /// and shows its question in place of the sender's placeholder body.
    @MainActor
    @Test(.isolatedSenderKeys) func aSealedQuestionBecomesTheNotificationsBody() async throws {
        let store = PushSenderKeyStore.current
        #expect(store.serviceForTesting != PushSenderKeyStore.service)
        let corpus = try PushAuthVectorCorpus.corpus()
        try store.replaceKeys(try mac(corpus).keys, forComputer: "aa".repeated(32))
        let envelope = try #require(
            try PushAuthVectorCorpus.envelopes().cases.first { $0.name == "v2-ask-delivery-question" })
        let phone = try Curve25519.KeyAgreement.PrivateKey(
            rawRepresentation: Data(validatingHex: corpus.keys.phoneRecipient.privateKeyHex))
        let marks = AuthenticatedPushFixtures.freshMarks()
        let service = NotificationService(
            sealingKeys: { [phone] }, senderComputers: { try store.computers() }, replayMarks: { marks })
        let content = UNMutableNotificationContent()
        content.title = "Alfonso"
        content.body = "A decision needs you"
        content.userInfo = [PushPayloadKeys.sealedBlob: try Data(validatingHex: envelope.envelopeHex).base64EncodedString()]
        let box = DeliveredBox()
        service.didReceive(
            UNNotificationRequest(identifier: "ask_with_question", content: content, trigger: nil)
        ) { box.content = $0 }
        let shown = try #require(box.content, "the extension never delivered a notification")
        #expect(shown.userInfo[PushPayloadKeys.extensionStage] as? String == PushExtensionStage.opened)
        #expect(shown.body == "Should the operator approve the launch?")
    }

    @MainActor
    @Test func sealedSandboxCardsShowWhetherAWorkerAsked() throws {
        let corpus = try PushAuthVectorCorpus.corpus()
        let envelopes = try PushAuthVectorCorpus.envelopes()
        let phone = try Curve25519.KeyAgreement.PrivateKey(
            rawRepresentation: Data(validatingHex: corpus.keys.phoneRecipient.privateKeyHex))
        let computer = try mac(corpus)
        let marks = AuthenticatedPushFixtures.freshMarks()
        for (requester, expected) in [
            ("worker", "A worker of Grace asks to run a command outside its sandbox"),
            ("head", "Grace asks to run a command outside its sandbox"),
        ] {
            let name = "v2-card-sandbox-escape-\(requester)-delivery"
            let envelope = try #require(envelopes.cases.first { $0.name == name })
            let service = NotificationService(
                sealingKeys: { [phone] }, senderComputers: { [computer] }, replayMarks: { marks })
            let content = UNMutableNotificationContent()
            content.title = "Alfonso"
            content.body = "Approval needed"
            content.userInfo = [
                PushPayloadKeys.sealedBlob: try Data(validatingHex: envelope.envelopeHex).base64EncodedString(),
            ]
            let box = DeliveredBox()
            service.didReceive(UNNotificationRequest(
                identifier: "el_sandbox_\(requester).a033b79e34025474", content: content, trigger: nil)
            ) { box.content = $0 }
            let shown = try #require(box.content, "\(name) did not deliver a notification")
            #expect(shown.userInfo[PushPayloadKeys.extensionStage] as? String == PushExtensionStage.openedElicitation)
            #expect(shown.body == expected, "\(name)")
        }
    }
}
