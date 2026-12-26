import CryptoKit
import Foundation
import Testing
@testable import Alfonso

/// Cross-implementation conformance against the producer's checked-in corpus.
///
/// Every envelope assertion in this suite consumes producer bytes. CryptoKit does
/// not let this client choose HPKE's ephemeral key, so locally generated envelopes
/// cannot stand in for agreement on the wire format.
struct SealedPushConformanceTests {

    @Test func producerCorpusIsPresentAndNonempty() throws {
        let corpus = try requireCorpus()
        #expect(!corpus.cases.isEmpty, "a delivered corpus with no cases proves nothing")
    }

    /// The corpus metadata and opener constants describe the same protocol. This
    /// catches a changed version, context string, or key-id width before the first
    /// cryptographic failure obscures which parameter drifted.
    @Test func producerMetadataMatchesTheOpenerParameters() throws {
        let metadata = try requireCorpus().metadata

        #expect(metadata.versions.base == SealedPushPayload.baseModeVersion)
        #expect(metadata.versions.authenticated == SealedPushPayload.authenticatedModeVersion)
        #expect(Data(metadata.authInfoUTF8.utf8) == SealedPushPayload.authenticatedInfo)
        #expect(metadata.keyIDLength == SealedPushPayload.keyIDCount)
        #expect(metadata.keyIDDerivation == "first 8 bytes of SHA-256 over the sender public key bytes")
        #expect(metadata.suite.keyEncapsulationID == 32)
        #expect(metadata.suite.keyDerivationID == 1)
        #expect(metadata.suite.authenticatedEncryptionID == 3)
    }

    /// Iterating whatever decoded can only test what arrived. The independent set
    /// makes a dropped case fail instead of silently shortening a green run, while
    /// the count check also detects duplicate names hidden by Set conversion.
    @Test func corpusHoldsExactlyTheNineNormativeCases() throws {
        let cases = try requireCorpus().cases
        let present = Set(cases.map(\.name))
        let missing = PushVectorCorpus.requiredCaseNames.subtracting(present).sorted()
        let unexpected = present.subtracting(PushVectorCorpus.requiredCaseNames).sorted()

        #expect(missing.isEmpty, "corpus is missing normative cases: \(missing)")
        #expect(unexpected.isEmpty, "corpus carries cases the harness does not run: \(unexpected)")
        #expect(cases.count == present.count, "corpus contains duplicate case names")
    }

    /// The identifier is routing data, not a second authentication mechanism. Its
    /// derivation is still load-bearing because a disagreement refuses every valid
    /// payload before HPKE gets a chance to verify the sender.
    @Test func keyIDsMatchTheCorpusKeys() throws {
        let keys = try requireCorpus().keys
        try assertKeyID(keys.macSender)
        try assertKeyID(keys.imposter)
    }

    @Test func validAuthenticatedModeOpens() throws {
        try assertCase(
            named: "ep-valid-auth-mode",
            expects: .opens,
            openedAs: .authenticated)
    }

    /// The pinned corpus still describes the old base-mode contract; the phone
    /// now refuses those exact bytes instead of offering a base-mode opener.
    @Test func validBaseModeDowngradeIsRefused() throws {
        try assertUnsignedCase(
            named: "ep-valid-base-mode-downgrade",
            expects: .opens,
            openedAs: .base)
    }

    @Test func crossRoleMacIsRefusedAsAuthenticationFailure() throws {
        try assertCase(
            named: "ep-reject-cross-role-mac",
            expects: .malformed,
            openedAs: .authenticated,
            failure: .authenticationFailed)
    }

    @Test func crossRolePhoneSelfIsRefusedAsAuthenticationFailure() throws {
        try assertCase(
            named: "ep-reject-cross-role-phone-self",
            expects: .malformed,
            openedAs: .authenticated,
            failure: .authenticationFailed)
    }

    @Test func wrongSenderStaticIsRefusedAsAuthenticationFailure() throws {
        try assertCase(
            named: "ep-reject-wrong-sender-static",
            expects: .malformed,
            openedAs: .authenticated,
            failure: .authenticationFailed)
    }

    @Test func keyIDMismatchIsReportedSpecifically() throws {
        try assertCase(
            named: "ep-reject-key-id-mismatch",
            expects: .keyIDMismatch,
            openedAs: .authenticated,
            failure: .keyIDMismatch)
    }

    @Test func v1AsAuthenticatedIsReportedAsModeMismatch() throws {
        try assertCase(
            named: "ep-reject-mode-confusion-v1-as-auth",
            expects: .modeMismatch,
            openedAs: .authenticated,
            failure: .modeMismatch)
        try assertUnsignedCase(
            named: "ep-reject-mode-confusion-v1-as-auth", expects: .modeMismatch, openedAs: .authenticated)
    }

    /// This corpus case used to target the removed base-mode API. Its bytes are
    /// a valid version 2 envelope and must still open through authenticated HPKE.
    @Test func authenticatedEnvelopePreviouslyAddressedToV1StillOpens() throws {
        let corpus = try requireCorpus()
        let vector = try #require(corpus.cases.first { $0.name == "ep-reject-mode-confusion-auth-as-v1" })
        #expect(vector.expectation == .modeMismatch)
        #expect(vector.openAs == .base)
        #expect(try open(vector, from: corpus) == Data(corpus.plaintextUTF8.utf8))
    }

    @Test func tamperedCiphertextIsRefusedAsAuthenticationFailure() throws {
        try assertCase(
            named: "ep-reject-tampered-ciphertext",
            expects: .malformed,
            openedAs: .authenticated,
            failure: .authenticationFailed)
    }

    private func assertKeyID(_ fixture: PushVectorCorpus.KeyPair) throws {
        let declared = try Data(validatingHex: try #require(fixture.keyIDHex))
        let publicKey = try Curve25519.KeyAgreement.PublicKey(
            rawRepresentation: Data(validatingHex: fixture.publicKeyHex))
        #expect(SealedPushPayload.keyID(for: publicKey) == declared)
    }

    /// Checks both the corpus's declared outcome and the concrete client failure.
    /// The latter prevents a truncated wrong-sender vector from passing merely
    /// because both truncation and failed authentication are refusals.
    private func assertCase(
        named name: String,
        expects expectation: PushVectorCorpus.Expectation,
        openedAs openMode: PushVectorCorpus.OpenMode,
        failure expectedFailure: SealedPushPayload.OpenFailure? = nil
    ) throws {
        let corpus = try requireCorpus()
        let vector = try #require(
            corpus.cases.first { $0.name == name },
            "required corpus case \(name) is absent")
        #expect(vector.expectation == expectation, "case \(name) changed its declared outcome")
        #expect(vector.openAs == openMode, "case \(name) changed which opener it exercises")

        if expectation == .opens {
            #expect(expectedFailure == nil, "an opening case cannot expect a failure")
            let plaintext = try open(vector, from: corpus)
            #expect(plaintext == Data(corpus.plaintextUTF8.utf8), "case \(name) opened to different bytes")
            return
        }

        let expectedFailure = try #require(
            expectedFailure, "negative case \(name) must name its concrete client failure")
        var observedFailure: SealedPushPayload.OpenFailure?
        do {
            _ = try open(vector, from: corpus)
        } catch let failure as SealedPushPayload.OpenFailure {
            observedFailure = failure
        }

        let observed = try #require(observedFailure, "negative case \(name) unexpectedly opened")
        #expect(
            observed == expectedFailure,
            "case \(name) expected \(expectedFailure), got \(observed)")
    }

    private func open(
        _ vector: PushVectorCorpus.VectorCase,
        from corpus: PushVectorCorpus.Corpus
    ) throws -> Data {
        let blob = try Data(validatingHex: vector.envelopeHex)
        let recipient = try Curve25519.KeyAgreement.PrivateKey(
            rawRepresentation: Data(validatingHex: corpus.keys.phoneRecipient.privateKeyHex))

        let senderHex: String
        switch vector.openAs {
        case .base:
            #expect(vector.expectedSenderPublicKeyHex == nil,
                    "base-mode case \(vector.name) unexpectedly supplies a sender pin")
            senderHex = corpus.keys.macSender.publicKeyHex
        case .authenticated:
            senderHex = try #require(
                vector.expectedSenderPublicKeyHex,
                "authenticated case \(vector.name) has no pinned sender")
        }
        let sender = try Curve25519.KeyAgreement.PublicKey(
            rawRepresentation: Data(validatingHex: senderHex))
        return try SealedPushPayload.openAuthenticated(
            blob, using: recipient, authenticatedBy: sender)
    }

    private func assertUnsignedCase(
        named name: String,
        expects expectation: PushVectorCorpus.Expectation,
        openedAs openMode: PushVectorCorpus.OpenMode
    ) throws {
        let corpus = try requireCorpus()
        let vector = try #require(corpus.cases.first { $0.name == name })
        #expect(vector.expectation == expectation)
        #expect(vector.openAs == openMode)
        if openMode == .base {
            #expect(vector.expectedSenderPublicKeyHex == nil,
                    "base-mode case \(vector.name) unexpectedly supplies a sender pin")
        }
        let phone = try AuthenticatedPushFixtures.phoneKey()
        #expect(AppPushOpening.open(
            try Data(validatingHex: vector.envelopeHex), sealingKeys: { [phone] },
            senderComputers: { try [AuthenticatedPushFixtures.macComputer()] },
            marks: AuthenticatedPushFixtures.freshMarks()) == .refused(PushExtensionStage.unsignedRefused))
    }

    /// A missing held corpus fails the test instead of silently skipping conformance.
    private func requireCorpus() throws -> PushVectorCorpus.Corpus {
        switch try PushVectorCorpus.load() {
        case .absent:
            return try #require(
                nil,
                "producer corpus missing at \(PushVectorCorpus.url.path)")
        case let .valid(corpus):
            return corpus
        }
    }
}

private enum HexDecodingError: Error {
    case oddLength
    case invalidByte
}

extension Data {
    /// Decodes producer fields without converting malformed hex to empty data. An
    /// empty fallback could make a negative pass through truncation rather than
    /// the cryptographic condition its case claims to exercise.
    init(validatingHex hex: String) throws {
        guard hex.count.isMultiple(of: 2) else { throw HexDecodingError.oddLength }

        var bytes: [UInt8] = []
        bytes.reserveCapacity(hex.count / 2)
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            guard let byte = UInt8(hex[index..<next], radix: 16) else {
                throw HexDecodingError.invalidByte
            }
            bytes.append(byte)
            index = next
        }
        self = Data(bytes)
    }
}
