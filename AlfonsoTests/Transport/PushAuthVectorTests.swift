import CryptoKit
import Foundation
import Testing
import UserNotifications
@testable import Alfonso
@testable import AlfonsoTestSupport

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
