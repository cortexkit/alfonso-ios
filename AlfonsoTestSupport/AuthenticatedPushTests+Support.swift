import CryptoKit
import Darwin
import Foundation
import Observation
import Testing
@testable import Alfonso

/// The producer's keys and envelopes for version 2 pushes, from the sealed
/// payload corpus held in the test fixtures.
///
/// Conformance envelopes come from here: CryptoKit chooses HPKE's ephemeral
/// key itself, so locally sealed behaviour fixtures cannot prove agreement
/// with the producer's wire format.
enum AuthenticatedPushFixtures {
    static func corpus() throws -> PushVectorCorpus.Corpus {
        switch try PushVectorCorpus.load() {
        case .absent:
            return try #require(nil, "producer corpus missing at \(PushVectorCorpus.url.path)")
        case let .valid(corpus):
            return corpus
        }
    }

    static func envelope(_ name: String) throws -> Data {
        let vector = try #require(try corpus().cases.first { $0.name == name }, "corpus case \(name) is absent")
        return try Data(validatingHex: vector.envelopeHex)
    }

    /// The phone's recipient key every corpus envelope is sealed to.
    static func phoneKey() throws -> Curve25519.KeyAgreement.PrivateKey {
        try Curve25519.KeyAgreement.PrivateKey(
            rawRepresentation: Data(validatingHex: corpus().keys.phoneRecipient.privateKeyHex))
    }

    /// A corpus key pair as a stored sender key, with the producer's own key id.
    static func senderKey(
        _ pair: KeyPath<PushVectorCorpus.Keys, PushVectorCorpus.KeyPair>,
        state: PushSenderKey.State = .current
    ) throws -> PushSenderKey {
        let fixture = try corpus().keys[keyPath: pair]
        return PushSenderKey(
            keyID: try Data(validatingHex: try #require(fixture.keyIDHex)),
            publicKey: try Data(validatingHex: fixture.publicKeyHex),
            state: state)
    }

    /// The computer whose key sealed the corpus's valid version 2 envelope.
    static func macComputer(id: String = "aa".repeated(32), machineID: String? = "machine-from-hello")
        throws -> PushSenderComputer
    {
        PushSenderComputer(computerID: id, machineID: machineID, keys: [try senderKey(\.macSender)])
    }

    /// A computer holding only a key that sealed nothing in the corpus.
    static func otherComputer(id: String = "bb".repeated(32)) throws -> PushSenderComputer {
        PushSenderComputer(computerID: id, machineID: "other-machine", keys: [try senderKey(\.imposter)])
    }

    /// A replay store in a fresh temporary folder.
    static func freshMarks(capacity: Int = 4000) -> PushReplayMarks {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("replay-\(UUID().uuidString)", isDirectory: true)
        return PushReplayMarks(fileURL: folder.appendingPathComponent("marks.json"), capacity: capacity)
    }
}

/// Local version 2 envelopes for downstream behaviour, not wire conformance.
/// Each test instance owns its recipient, sender-key item and replay marks;
/// no test needs the phone's shared Keychain items to make a push open.
final class AuthenticatedPushHarness {
    let phone = Curve25519.KeyAgreement.PrivateKey()
    let sender = Curve25519.KeyAgreement.PrivateKey()
    let computerID = "ab".repeated(32)
    let marks = AuthenticatedPushFixtures.freshMarks()
    private let store = PushSenderKeyStore(
        service: "io.cortexkit.alfonso.tests.push-harness.\(UUID().uuidString)", accessGroup: nil)
    private var stamp: Int64 = 0

    deinit { try? store.retain(only: []) }

    func computers() throws -> [PushSenderComputer] {
        try store.replaceKeys([
            PushSenderKey(
                keyID: SealedPushPayload.keyID(for: sender.publicKey),
                publicKey: sender.publicKey.rawRepresentation, state: .current),
        ], forComputer: computerID)
        return try store.computers()
    }

    /// Synthetic events advance even when a test sends the same record again.
    func plaintext(_ fields: [String: Any]) throws -> Data {
        var fields = fields
        stamp += 1
        fields[PushPayloadKeys.eventAtMs] = stamp
        return try JSONSerialization.data(withJSONObject: fields)
    }

    func seal(_ plaintext: Data, to recipient: Curve25519.KeyAgreement.PublicKey? = nil) throws -> Data {
        let header = Data([SealedPushPayload.authenticatedModeVersion])
            + SealedPushPayload.keyID(for: sender.publicKey)
        var sealer = try HPKE.Sender(
            recipientKey: recipient ?? phone.publicKey,
            ciphersuite: SealedPushPayload.ciphersuite,
            info: SealedPushPayload.authenticatedInfo,
            authenticatedBy: sender)
        return try header + sealer.encapsulatedKey + sealer.seal(plaintext, authenticating: header)
    }

    func open(_ blob: Data, keys: [Curve25519.KeyAgreement.PrivateKey]? = nil) throws -> Data {
        let outcome = AppPushOpening.open(
            blob, sealingKeys: { keys ?? [self.phone] }, senderComputers: { try self.computers() }, marks: marks)
        if case let .opened(plaintext, _) = outcome { return plaintext }
        Issue.record("the authenticated fixture was not accepted: \(outcome)")
        throw SealedPushPayload.OpenFailure.authenticationFailed
    }

    func service(keys: (() throws -> [Curve25519.KeyAgreement.PrivateKey])? = nil) -> NotificationService {
        NotificationService(
            sealingKeys: keys ?? { [self.phone] }, senderComputers: { try self.computers() },
            replayMarks: { self.marks })
    }
}

extension String {
    func repeated(_ count: Int) -> String { String(repeating: self, count: count) }
}
