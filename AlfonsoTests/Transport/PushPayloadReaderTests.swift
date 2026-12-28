import CryptoKit
import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Reading an APNs payload, which is the step before decryption.
///
/// Every rule here decides between "deliver the placeholder" and "substitute
/// something" — and the placeholder is what a reader sees on failure, so a rule
/// that wrongly accepts produces a notification that opens to nothing rather
/// than an error anyone could act on.
struct PushPayloadReaderTests {
    @Test func aSealedBlobIsReadFromTheAgreedKey() {
        let blob = Data([0x01, 0x02, 0x03])
        let userInfo: [AnyHashable: Any] = [
            PushPayloadKeys.sealedBlob: blob.base64EncodedString()
        ]
        #expect(PushPayloadReader.sealedBlob(in: userInfo) == blob)
    }

    /// The negative half: a payload under any other key is not read.
    ///
    /// Paired with the positive above so neither can pass vacuously — a reader
    /// that returned nil for everything would satisfy this alone.
    @Test func aBlobUnderAnotherKeyIsNotRead() {
        let userInfo: [AnyHashable: Any] = [
            "somethingElse": Data([0x01]).base64EncodedString()
        ]
        #expect(PushPayloadReader.sealedBlob(in: userInfo) == nil)
    }

    /// A value that is not valid base64 yields nil rather than partial bytes.
    ///
    /// Foundation's decoder is lenient about some malformed input, so this pins
    /// that a non-base64 string produces nothing to decrypt instead of a
    /// truncated blob — which would fail at the tag and be indistinguishable
    /// from a locked phone.
    @Test func aNonBase64ValueYieldsNothing() {
        let userInfo: [AnyHashable: Any] = [PushPayloadKeys.sealedBlob: "not base64!!"]
        #expect(PushPayloadReader.sealedBlob(in: userInfo) == nil)
    }

    @Test func theAskIDIsReadFromDecryptedPlaintext() throws {
        let plaintext = try #require(#"{"askId":"ask_c7459aba"}"#.data(using: .utf8))
        #expect(PushPayloadReader.askID(inPlaintext: plaintext) == "ask_c7459aba")
    }

    @Test func agentAttributionIsReadWithoutChangingTheSubjectRules() throws {
        let plaintext = Data(#"{"askId":"ask_ada","agentName":"Ada","agentId":"agent-ada"}"#.utf8)
        #expect(PushPayloadReader.agentName(inPlaintext: plaintext) == "Ada")
        #expect(PushPayloadReader.agentID(inPlaintext: plaintext) == "agent-ada")
        #expect(PushPayloadReader.subject(inPlaintext: plaintext) == .ask("ask_ada"))

        let ambiguous = Data(#"{"askId":"ask_ada","elicitationId":"el_head","agentName":"Ada","agentId":"agent-ada"}"#.utf8)
        #expect(PushPayloadReader.subject(inPlaintext: ambiguous) == nil)
        #expect(PushPayloadReader.agentName(inPlaintext: ambiguous) == "Ada")
        #expect(PushPayloadReader.agentID(inPlaintext: ambiguous) == "agent-ada")
    }

    @Test func absentEmptyOrNonStringAgentFieldsYieldNothing() {
        for json in [
            #"{}"#,
            #"{"agentName":"","agentId":""}"#,
            #"{"agentName":42,"agentId":false}"#,
            #"{"agentName":null,"agentId":["agent-ada"]}"#,
            "not JSON", "[]",
        ] {
            let plaintext = Data(json.utf8)
            #expect(PushPayloadReader.agentName(inPlaintext: plaintext) == nil)
            #expect(PushPayloadReader.agentID(inPlaintext: plaintext) == nil)
        }
    }

    /// An empty ask id is refused rather than passed through.
    ///
    /// Passing it on would route the app to a lookup that cannot match, which
    /// renders as "this ask was already answered" — blaming the ask for a defect
    /// in the payload, and sending anyone debugging it to the wrong system.
    @Test func anEmptyAskIDIsRefused() throws {
        let plaintext = try #require(#"{"askId":""}"#.data(using: .utf8))
        #expect(PushPayloadReader.askID(inPlaintext: plaintext) == nil)
    }

    /// Plaintext that is not the expected shape yields nil rather than throwing.
    ///
    /// The extension has one job on failure — deliver the placeholder — so every
    /// unreadable shape must converge on the same answer.
    @Test func unreadablePlaintextYieldsNothing() throws {
        let notJSON = try #require("plain text".data(using: .utf8))
        let wrongShape = try #require("[1,2,3]".data(using: .utf8))
        let missingField = try #require(#"{"other":"x"}"#.data(using: .utf8))
        #expect(PushPayloadReader.askID(inPlaintext: notJSON) == nil)
        #expect(PushPayloadReader.askID(inPlaintext: wrongShape) == nil)
        #expect(PushPayloadReader.askID(inPlaintext: missingField) == nil)
    }

    /// This repository's sealing and reading agree end to end.
    ///
    /// Seals a realistic payload, encodes it as an APNs value, and drives both
    /// steps the extension performs on delivery.
    ///
    /// It seals with the same library it opens with, so it proves these two
    /// halves fit each other and NOTHING about the service that will really send
    /// these notifications — that one is a separate implementation in another
    /// repository, and agreement with it is established by test data it
    /// produces and this side opens.
    @Test func aSealedAskIDSurvivesTheWholeReadPath() throws {
        let harness = AuthenticatedPushHarness()
        let plaintext = try harness.plaintext(["askId": "ask_c7459aba"])
        let blob = try harness.seal(plaintext)

        let userInfo: [AnyHashable: Any] = [
            PushPayloadKeys.sealedBlob: blob.base64EncodedString()
        ]
        let read = try #require(PushPayloadReader.sealedBlob(in: userInfo))
        let opened = try harness.open(read)
        #expect(PushPayloadReader.askID(inPlaintext: opened) == "ask_c7459aba")
    }
}
