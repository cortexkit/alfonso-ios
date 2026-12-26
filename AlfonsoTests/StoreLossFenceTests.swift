import Foundation
import Testing

/// The transport refuses to dial when this device's key outlives its federation
/// state, because a device in that condition would dial with a watermark it
/// cannot produce and leak quota silently. Enrollment is the ceremony that
/// answers it.
///
/// Asserted by scanning source: the wiring runs between a view model, a
/// dependency container and an actor, and no unit test can evaluate whether the
/// three are connected — the same blindness that lets an unregistered navigation
/// destination pass a green suite.
@Suite("store-loss fence")
struct StoreLossFenceTests {
    // Resolved from this file's own location rather than the working directory,
    // which is the test host's and not the repository's.
    private func read(_ relativePath: String) throws -> String {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent(relativePath)
        return try String(contentsOf: url, encoding: .utf8)
    }

    /// The scan reaches the real files.
    ///
    /// Without this, a path that resolves to nothing makes every assertion below
    /// pass by never finding what it forbids.
    @Test func theScanReachesTheSources() throws {
        #expect(try read("Alfonso/AppEnvironment.swift").contains("AppEnvironment"))
        #expect(try read("Alfonso/Fed/FedManagementClient.swift").contains("FedManagementClient"))
    }

    /// A completed enrollment tells the transport, so its fence lifts.
    ///
    /// Unacknowledged, the device stays fenced having already performed the
    /// remedy the fence asks for — and the remedy is not one a reader can tell
    /// has been done.
    @Test func aCompletedEnrollmentIsAcknowledgedToTheTransport() throws {
        let login = try read("Alfonso/Enrollment/LiveEnrollmentService.swift")
        #expect(login.contains("await onEnrollmentComplete?("), """
            nothing announces a finished enrollment, so the transport is never \
            told and the device stays fenced after performing the remedy
            """)

        let environment = try read("Alfonso/AppEnvironment.swift")
        #expect(environment.contains("loginModel.onEnrollmentComplete"), """
            the completion hook is declared but nothing subscribes to it
            """)
        // A finished enrollment must reach every paired computer's client.
        // SubcFed refuses to dial when this device's keys outlive its transport
        // state (the store-loss fence) until it is told a re-enrollment
        // finished. Each client keeps that acknowledgment in memory as well as
        // in the shared store, so a client that isn't told keeps refusing to
        // dial until it is rebuilt. The wiring can't run without live
        // transport, so the source is checked, on whitespace-collapsed text:
        // first against a sample that tells every client, which must pass, and
        // one that tells only the first, which must fail.
        func acknowledgesEvery(_ source: String) -> Bool {
            source.split(whereSeparator: \.isWhitespace).joined(separator: " ").contains(
                "for computer in computerClients { await computer.client.acknowledgeReenrollment(enrollmentID: enrollmentID) }")
        }
        #expect(acknowledgesEvery("""
            for computer in computerClients {
                await computer.client.acknowledgeReenrollment(enrollmentID: enrollmentID)
            }
            """))
        #expect(!acknowledgesEvery(
            "await computerClients.first?.client.acknowledgeReenrollment(enrollmentID: enrollmentID)"))
        #expect(acknowledgesEvery(environment), """
            the subscriber does not reach every computer's transport, so the \
            computers it skips stay fenced
            """)
    }

    /// Announced once the account has ACCEPTED the enrollment, after the live
    /// session built with the old credential has been dropped.
    ///
    /// Acknowledging is itself transport work, so doing it before the session is
    /// dropped would do it on the session the enrollment just made stale. It does
    /// not wait for the push-route step of a key rotation: a route failure after
    /// the account accepted the enrollment leaves the device enrolled, and keeping
    /// the fence up then would refuse every dial on an enrolled device.
    @Test func theAcknowledgementIsNotTiedToTheCredentialSwap() throws {
        let login = try read("Alfonso/Enrollment/LiveEnrollmentService.swift")
        let complete = try #require(login.range(of: "await onEnrollmentComplete?("))
        let swap = try #require(login.range(of: "await onCredentialChanged?()"))

        #expect(complete.lowerBound > swap.upperBound, """
            the completion is announced before or at the credential swap, which \
            happens midway through the ceremony
            """)
    }

    /// The fence's own failure names the device, not the computer.
    ///
    /// It is raised before any network is touched, so the generic remedy would
    /// send the reader to check a connection that was never attempted.
    @Test func theFenceIsNotReportedAsAnUnreachableMac() throws {
        let source = try read("Alfonso/Fed/FedManagementClient.swift")
        #expect(source.contains("case .storeLossReenrollmentRequired"), """
            the store-loss fence falls through to the generic remedy, which \
            blames the computer for a refusal raised on this device before dialling
            """)
    }

    /// Acknowledging never mints a relay grant.
    ///
    /// A grant commits the computer to wait at a pipe for its lifetime, and nothing
    /// is coming: this writes a state document rather than opening a session.
    @Test func acknowledgingDoesNotBuildARelayRung() throws {
        let source = try read("Alfonso/Fed/FedManagementClient.swift")
        let start = try #require(source.range(of: "func acknowledgeReenrollment("))
        let end = try #require(
            source.range(of: "\n    }", range: start.upperBound..<source.endIndex))
        let body = source[start.upperBound..<end.lowerBound]

        #expect(body.contains("includeRelay: false"), """
            acknowledging builds the relay rung, which mints a single-use grant \
            and parks the computer at a pipe for its lifetime for nothing
            """)
    }
}
