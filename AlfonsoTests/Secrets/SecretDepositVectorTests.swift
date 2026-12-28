import CryptoKit
import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The sealed deposit: its framing and digest against the sample, the sample's
/// opening under CryptoKit's HPKE Auth, and the phone's own seal round-tripping.
struct SecretDepositVectorTests {
    /// The AAD and plaintext rebuild from their parts exactly, and the deposit
    /// digest the vault records is the one the sample carries. This is the half
    /// of the deposit the vault rebuilds from the request, so a mismatch here is
    /// a deposit it would refuse or index differently.
    @Test func theSampleFramingAndDigestRebuildExactly() throws {
        let sample = try SecretVectors.deposit()
        let scope = SecretScope.apiKey(
            host: sample.host,
            pathPrefix: sample.pathPrefix,
            location: try SecretLocation(wire: sample.location))
        let aad = SecretFraming.depositAAD(
            depositID: sample.depositID, memberID: sample.memberID, name: sample.name, scope: scope)
        #expect(aad == sample.aad, "the AAD rebuilt to different bytes")

        let plaintext = SecretFraming.depositPlaintext(.apiKey(sample.apiKey))
        #expect(plaintext == sample.plaintext, "the plaintext rebuilt to different bytes")

        let digest = SecretFraming.depositDigest(
            depositID: sample.depositID, enc: sample.enc, ciphertext: sample.ciphertext, aad: aad)
        #expect(Hex.lowercase(digest) == sample.digest, "the deposit digest differs")
    }

    /// The framing is a u64 little-endian length before each field, not a big
    /// one, and the fields tile the AAD exactly.
    @Test func theFramingPrefixesEachFieldWithALittleEndianLength() throws {
        let sample = try SecretVectors.deposit()
        let tag = Data(SecretModule.depositAADTag.utf8)
        #expect(sample.aad.prefix(8) == lengthBytes(tag.count))
        #expect(sample.aad[8..<(8 + tag.count)] == tag)
        var offset = 0
        var fields: [Data] = []
        while offset < sample.aad.count {
            let prefix = sample.aad[offset..<(offset + 8)]
            let length = Int(prefix.reversed().reduce(0) { $0 << 8 | Int($1) })
            let start = offset + 8
            #expect(start + length <= sample.aad.count, "a field length runs past the AAD")
            fields.append(sample.aad[start..<(start + length)])
            offset = start + length
        }
        #expect(offset == sample.aad.count, "the fields do not tile the AAD exactly")
        #expect(fields.count == 8, "an API key's AAD is eight fields")
        #expect(String(decoding: fields[4], as: UTF8.self) == "agent_api_key")
        #expect(String(decoding: fields[7], as: UTF8.self) == sample.location)
    }

    /// The sample opens with CryptoKit's HPKE in Auth mode, under the sample's
    /// own recipient private key and the phone's published public key, with the
    /// contract's info and the rebuilt AAD — and gives back the plaintext the
    /// deposit was sealed from.
    @Test func theSampleOpensInAuthModeUnderThePhonesPublicKey() throws {
        let sample = try SecretVectors.deposit()
        let recipient = try Curve25519.KeyAgreement.PrivateKey(
            rawRepresentation: sample.recipientScalar)
        let opened = try SecretSealedBox.open(
            sample.ciphertext,
            aad: sample.aad,
            encapsulatedKey: sample.enc,
            recipient: recipient,
            sender: sample.phonePublicKey,
            info: SecretModule.depositInfo)
        #expect(opened == sample.plaintext, "the sample did not open to its plaintext")

        // What it opens to is the material the request named.
        let material = try #require(
            try? SecretFraming.decodeDepositPlaintext(kind: "agent_api_key", bytes: opened))
        #expect(material == SecretMaterial.apiKey(sample.apiKey))
    }

    /// The AAD is authenticated and the sender's key is bound into the
    /// schedule: a changed AAD, a changed info, another sender key, or base-mode
    /// opening all refuse.
    @Test func theSampleRefusesEveryWrongInput() throws {
        let sample = try SecretVectors.deposit()
        let recipient = try Curve25519.KeyAgreement.PrivateKey(
            rawRepresentation: sample.recipientScalar)
        var otherAAD = sample.aad
        otherAAD[otherAAD.count - 1] ^= 0x01
        var otherSender = sample.phonePublicKey
        otherSender[otherSender.count - 1] ^= 0x01
        #expect(throws: SecretSealedBox.Fault.openFailed, "a tampered AAD") {
            try SecretSealedBox.open(
                sample.ciphertext, aad: otherAAD, encapsulatedKey: sample.enc,
                recipient: recipient, sender: sample.phonePublicKey,
                info: SecretModule.depositInfo)
        }
        #expect(throws: SecretSealedBox.Fault.openFailed, "another sender key") {
            try SecretSealedBox.open(
                sample.ciphertext, aad: sample.aad, encapsulatedKey: sample.enc,
                recipient: recipient, sender: otherSender, info: SecretModule.depositInfo)
        }
        #expect(throws: SecretSealedBox.Fault.openFailed, "another info") {
            try SecretSealedBox.open(
                sample.ciphertext, aad: sample.aad, encapsulatedKey: sample.enc,
                recipient: recipient, sender: sample.phonePublicKey,
                info: Data("cortexkit/claustrum/secret-deposit/v2".utf8))
        }
        #expect(
            try SecretSealedBox.open(
                sample.ciphertext, aad: sample.aad, encapsulatedKey: sample.enc,
                recipient: recipient, sender: sample.phonePublicKey, info: SecretModule.depositInfo)
                == sample.plaintext)
    }

    /// A one-bit change to the sample refuses it: the tag covers every byte of
    /// the ciphertext and the AAD, so a flipped bit anywhere reaches the AEAD as
    /// a different message.
    @Test func aOneBitTamperOfTheSampleIsRefused() throws {
        let sample = try SecretVectors.deposit()
        let recipient = try Curve25519.KeyAgreement.PrivateKey(
            rawRepresentation: sample.recipientScalar)
        var tampered = sample.ciphertext
        tampered[tampered.count / 2] ^= 0x01
        #expect(tampered != sample.ciphertext, "the tamper must actually change a byte")
        #expect(throws: SecretSealedBox.Fault.openFailed) {
            try SecretSealedBox.open(
                tampered, aad: sample.aad, encapsulatedKey: sample.enc,
                recipient: recipient, sender: sample.phonePublicKey,
                info: SecretModule.depositInfo)
        }
        // The untouched sample still opens, so the refusal above is the tamper's.
        #expect(
            try SecretSealedBox.open(
                sample.ciphertext, aad: sample.aad, encapsulatedKey: sample.enc,
                recipient: recipient, sender: sample.phonePublicKey,
                info: SecretModule.depositInfo) == sample.plaintext)
    }

    /// The phone's own seal opens as the vault would open it, and only under the
    /// same info, AAD and sender. CryptoKit draws a fresh ephemeral key per
    /// seal, so this proves the construction, not a fixed byte string.
    @Test func thePhonesSealRoundTrips() throws {
        let sender = try SecretDepositKey(
            privateKeyRawRepresentation: Data(repeating: 0x03, count: 32))
        let recipient = Curve25519.KeyAgreement.PrivateKey()
        let aad = SecretFraming.depositAAD(
            depositID: "01HF7YAT000000000000000001",
            memberID: "fed-computer:22222222222222222222222222222222",
            name: "github",
            scope: .apiKey(host: "x.test", pathPrefix: nil, location: .header("X-Api-Key")))
        let plaintext = SecretFraming.depositPlaintext(.apiKey("ckios-fixed-api-key"))
        let sealed = try sender.seal(
            plaintext: plaintext, aad: aad,
            recipientPublicKey: recipient.publicKey.rawRepresentation)
        #expect(sealed.enc.count == 32)
        #expect(sealed.ciphertext.count == plaintext.count + 16, "the tag is appended")

        let opened = try SecretSealedBox.open(
            sealed.ciphertext, aad: aad, encapsulatedKey: sealed.enc, recipient: recipient,
            sender: sender.publicKeyRawRepresentation, info: SecretModule.depositInfo)
        #expect(opened == plaintext)

        // Sealed under another info or AAD, or claimed from another sender, it
        // opens nothing: the vault would rather refuse than trust it.
        var otherAAD = aad
        otherAAD[0] ^= 0x01
        for (label, openAAD, senderKey, info) in [
            ("a changed AAD", otherAAD, sender.publicKeyRawRepresentation, SecretModule.depositInfo),
            ("another info", aad, sender.publicKeyRawRepresentation, Data("other".utf8)),
            ("another sender", aad, recipient.publicKey.rawRepresentation, SecretModule.depositInfo),
        ] {
            #expect(throws: SecretSealedBox.Fault.openFailed, "\(label)") {
                try SecretSealedBox.open(
                    sealed.ciphertext, aad: openAAD, encapsulatedKey: sealed.enc,
                    recipient: recipient, sender: senderKey, info: info)
            }
        }
    }

    // MARK: Helpers

    private func lengthBytes(_ count: Int) -> Data {
        withUnsafeBytes(of: UInt64(count).littleEndian) { Data($0) }
    }
}

private extension Data {
    var withFlippedLastBit: Data {
        var copy = self
        copy[copy.count - 1] ^= 0x01
        return copy
    }
}
