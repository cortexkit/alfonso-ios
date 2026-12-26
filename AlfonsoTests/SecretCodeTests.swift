import Foundation
import Testing
@testable import Alfonso

/// Answers every call with an object that no secret reply can be read from.
private struct UnreadableReply: ManagementClient {
    func call(method: String, params: [String: any Sendable]) async throws -> Data { Data("{}".utf8) }
}

/// The vault's refusal codes as typed values: the class comes from the code, a
/// code this build doesn't know stays a string, and nothing is retried unless
/// the vault called it transient.
struct SecretCodeTests {
    @Test func localVaultFailuresNameTheComputerWithoutQuotingTheFault() {
        #expect(SecretCallFailure.local(.memberIDNotCanonical).sentence(computer: "Studio")
            == "Studio's vault sent a member id this app doesn't recognise.")
        #expect(SecretCallFailure.local(.noRecipientKey).sentence(computer: "Workshop")
            == "Workshop's vault published no deposit key to seal to.")
    }
    @Test func everyDocumentedCodeCarriesItsClass() {
        let expected: [SecretCode: SecretCodeClass?] = [
            .approvalInvalid: .permanent,
            .phoneNotRegistered: .permanent,
            .phoneKeyConflict: .permanent,
            .depositConflict: .permanent,
            .nameExists: .permanent,
            .secretSetupIncomplete: .permanent,
            .pairingUnavailable: .transient,
            .pendingLimit: .transient,
            .limitExceeded: .contextOverflow,
            .permissionsOperatorRequired: nil,
        ]
        for (code, codeClass) in expected {
            #expect(code.codeClass == codeClass, "\(code.rawValue) has the wrong class")
        }
    }

    @Test func flowEntryRefusalsExplainTheProblemWithoutSuggestingARetry() {
        let cases = [
            "grant_conflict": "This flow already uses this service with a different name, key or connection.",
            "credential_replaced": "The saved key changed or was removed.",
            "provider_not_flow_usable": "This service doesn't support the access the flow requested.",
        ]
        for (code, message) in cases {
            let refusal = SecretRefusal(code: code, sentClass: "transient")
            #expect(refusal.codeClass == .permanent)
            #expect(!refusal.isRetryable)
            #expect(refusal.sentence == message)
            #expect(FlowSecretsCard.resultLine(.refused(code: code, refusal: nil)) == "Not allowed. " + message)
        }
    }

    /// `invalid_params` arrives as a transport error frame with no class; its
    /// class here is the code's own, and no other code may claim it.
    @Test func invalidParamsCarriesNoClassButIsNotRetried() {
        let refusal = SecretRefusal(code: "invalid_params", sentClass: nil)
        #expect(refusal.known == .invalidParams)
        #expect(refusal.codeClass?.rawValue == "permanent")
        #expect(!refusal.isRetryable)
    }

    /// Only a transient code is retried, whatever class a reply claims.
    @Test func retryFollowsTheCodeNotTheReply() {
        #expect(SecretRefusal(code: "pairing_unavailable").isRetryable)
        #expect(SecretRefusal(code: "pending_limit").isRetryable)
        #expect(!SecretRefusal(code: "approval_invalid").isRetryable)
        // A reply that contradicts the code cannot make a hopeless request look
        // worth retrying.
        #expect(!SecretRefusal(code: "name_exists", sentClass: "transient").isRetryable)
        #expect(SecretRefusal(code: "name_exists", sentClass: "transient").codeClass == .permanent)
    }

    /// An unknown code stays a plain string, keeps whatever class it came with,
    /// and is never retried. It is shown only when it is shaped like a code.
    @Test func anUnknownCodeStaysAStringAndIsNeverRetried() {
        let unknown = SecretRefusal(code: "something_new", sentClass: "transient")
        #expect(unknown.known == nil)
        #expect(unknown.code == "something_new")
        #expect(!unknown.isRetryable, "an unknown code must never be retried")
        #expect(unknown.sentence == "The computer refused the request (something_new).")
        for odd in ["Something_New", "call me <now>", "", String(repeating: "a", count: 65), "café"] {
            #expect(SecretRefusal(code: odd).sentence == "The computer refused the request.", "\(odd) was shown")
        }
        #expect(SecretRefusal(code: String(repeating: "a", count: 64)).sentence.contains(String(repeating: "a", count: 64)))
    }

    /// A result refusal body decodes to its code and class, by shape only.
    @Test func aRefusalBodyDecodesItsCodeAndClass() throws {
        let body = Data(#"{"error":{"code":"limit_exceeded","class":"context_overflow"}}"#.utf8)
        let refusal = try #require(SecretRefusal(reply: body))
        #expect(refusal.known == .limitExceeded)
        #expect(refusal.codeClass == .contextOverflow)
        #expect(refusal.isRetryable == false)
        #expect(SecretRefusal(reply: Data(#"{"secrets":[]}"#.utf8)) == nil)
        #expect(SecretRefusal(reply: Data(#"{"error":"plain string"}"#.utf8)) == nil)
    }

    /// A transport failure is reported with its code, and a failure with no code
    /// is a transport problem rather than a refusal.
    @Test func aFailedCallSortsIntoARefusalOrATransportFailure() {
        let refusal = SecretCallFailure.reading(
            ManagementCallError(message: "refused", code: "phone_not_registered"))
        #expect(refusal == .refused(SecretRefusal(code: "phone_not_registered")))
        #expect(!refusal.isRetryable)

        // The transport's own wording is never carried to the screen.
        let transport = SecretCallFailure.reading(
            ManagementCallError(message: "the computer did not answer"))
        #expect(transport == .transport(SecretCallFailure.noAnswerSentence))
        #expect(transport.isRetryable, "a lost reply may be worth one more try")
    }

    /// A reply that arrives but can't be read is an answer, not a lost reply.
    @Test func anUnreadableReplyIsNotALostReply() async {
        do {
            _ = try await UnreadableReply().secretDepositKeys()
            Issue.record("an empty reply decoded as deposit keys")
        } catch {
            guard case .unreadable = error else {
                Issue.record("an unreadable reply was sorted as \(error)")
                return
            }
            #expect(error.isRetryable, "an unreadable reply keeps today's retry behaviour")
        }
    }

    /// Each code has a sentence of its own and none quotes a value.
    @Test func everyCodeHasItsOwnSentence() {
        let sentences = Set(SecretCode.allCases.map(\.sentence))
        #expect(sentences.count == SecretCode.allCases.count, "two codes share a sentence")
        #expect(sentences.allSatisfy { !$0.isEmpty })
    }
}
