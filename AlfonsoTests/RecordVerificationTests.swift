import Foundation
import Testing
@testable import Alfonso

/// How Diagnostics decides whether membership is confirmed.
///
/// The positive status must come from the check's typed result, not its wording.
///
struct RecordVerificationTests {

    private func source() throws -> String {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Alfonso/Diagnostics/DiagnosticsAccountPage.swift")
        return try String(contentsOf: url, encoding: .utf8)
    }

    /// The badge reads the verifier's own verdict.
    @Test func theBadgeReadsTheTypedVerdict() throws {
        let view = try source()

        #expect(view.contains("let confirmed = result == .confirmed"), """
            the trust badge is not driven by the verifier's verdict; if it \
            infers trust from the message text, a rewording changes what the \
            badge claims
            """)
        #expect(view.contains("DiagnosticsCheckAttempt<AccountClient.DeviceMembership>"),
                "the verification result must be typed rather than a bare string")
        #expect(view.contains("tone: confirmed ? .positive : .warning"))
    }

    /// Trust is never inferred from the message text.
    ///
    /// The previous version matched the substring "VERIFIED" inside a human
    /// sentence. That coupled a security indicator to wording, and the same
    /// coupling elsewhere in this app silently disabled two failure remedies
    /// when an upstream description was rewritten.
    @Test func trustIsNeverInferredFromProse() throws {
        let view = try source()

        #expect(view.contains(#"recordVerification.contains("VERIFIED")"#) == false, """
            the badge infers trust by searching the message for a word, so a \
            reworded message changes what it claims
            """)
        #expect(view.contains(#".contains("VERIFIED")"#) == false)
        #expect(view.contains("diagnosticsTitle.contains(") == false)
    }

    /// The scan reached the real source.
    @Test func theScanReachesTheView() throws {
        let view = try source()

        #expect(view.contains("final class DiagnosticsAccountPage"))
        #expect(view.contains("private func membership("))
    }
}
