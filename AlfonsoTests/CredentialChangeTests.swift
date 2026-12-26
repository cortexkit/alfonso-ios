import Foundation
import Testing
@testable import Alfonso

/// Enrollment drops the live session, because the credential it replaces is the one
/// that session authenticated with.
///
/// The transport reads the device token once when it builds a session and reuses that
/// session while it stays healthy. A device that just enrolled therefore keeps
/// authenticating as whoever it used to be, and the new credential sits unused until
/// the process restarts — which reads as the enrollment having failed, since the
/// screen shows the same unreachable peers for the same reason as before.
@MainActor
struct CredentialChangeTests {

    /// The enrollment flow notifies before reporting success.
    ///
    /// Ordering matters: reporting done first would let the UI act on a session still
    /// bound to the previous identity.
    @Test func theflowNotifiesBeforeReportingDone() throws {
        let source = try Self.read("Alfonso/Enrollment/LiveEnrollmentService.swift")
        let start = try #require(source.range(of: "private func finishHandover("))
        let end = try #require(source.range(of: "\n    }\n", range: start.upperBound..<source.endIndex))
        let handover = source[start.upperBound..<end.lowerBound]
        let notify = try #require(handover.range(of: "await onCredentialChanged?()"))
        let done = try #require(handover.range(of: "step = .done"))
        #expect(notify.lowerBound < done.lowerBound, """
            the flow reports success before dropping the session, so the app can act \
            on a session bound to the previous credential
            """)
    }

    /// Something actually assigns the callback.
    ///
    /// A declared-and-invoked callback that nothing sets is silently inert: the call
    /// site exists, the suite passes, and no session is ever dropped.
    @Test func thecallbackIsAssignedAtBootstrap() throws {
        let source = try Self.read("Alfonso/AppEnvironment.swift")
        #expect(source.contains("loginModel.onCredentialChanged = {"), """
            nothing assigns onCredentialChanged, so enrollment never drops the stale \
            session and the new credential goes unused until the app restarts
            """)
        #expect(source.contains("await environment?.credentialDidChange()"), """
            the callback is assigned but does not reach the transport teardown
            """)
    }

    /// The teardown disconnects every computer's live client and closes the shared
    /// rendezvous socket, which also authenticated with the old credential. Changing
    /// the transport status text alone would leave the stale sessions active.
    @Test func theteardownDropsTheSession() throws {
        func dropsEverySession(_ body: String) -> Bool {
            body.split(whereSeparator: \.isWhitespace).joined(separator: " ")
                .contains("for computer in computerClients { await computer.client.disconnect(initiator: .enrollment, cause: .enrollmentChanged) }")
                && body.contains("await link?.dropRendezvous()")
        }
        // The check itself, on a teardown that drops everything and on one that
        // only changes the status text.
        #expect(dropsEverySession("""
            for computer in computerClients {
                await computer.client.disconnect(initiator: .enrollment, cause: .enrollmentChanged)
            }
            await link?.dropRendezvous()
            """))
        #expect(!dropsEverySession("transportDescription = \"reconnecting with the new credential\""))

        let source = try Self.read("Alfonso/AppEnvironment.swift")
        let start = try #require(source.range(of: "func credentialDidChange() async {"))
        let end = try #require(source.range(of: "\n    }\n", range: start.upperBound..<source.endIndex))
        let body = String(source[start.upperBound..<end.lowerBound])
        #expect(dropsEverySession(body), """
            credentialDidChange doesn't drop every computer's session and the shared \
            rendezvous socket, so the stale credential stays in use
            """)
    }

    private static func read(_ path: String) throws -> String {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(path)
        let source = try String(contentsOf: url, encoding: .utf8)
        try #require(!source.isEmpty, "scanned nothing at \(path)")
        return source
    }
}
