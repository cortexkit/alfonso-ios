import Foundation
import SubcFed
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The transport bar's text during a dial.
///
/// The state this exists for — authenticated on the relay pipe, waiting for the
/// computer to arrive — is indistinguishable from a hang without it, and it is the
/// one phase where the natural response to a hang (quit and retry) actively
/// destroys the pending meeting rather than helping.
struct DialStatusTests {

    /// The peer wait says what is being waited on.
    @Test func thePeerWaitIsNamed() throws {
        let text = FedManagementClient.dialStatusText(for: .awaitingPeer(
            attemptID: "a1", candidateID: "relay-p", pipeID: "pipe1", untilEpochMs: 1_800_000_060_000), computerName: "home-server")

        let rendered = try #require(text)
        #expect(rendered.contains("waiting"))
        #expect(rendered == "waiting for home-server to answer")
    }

    /// It must not read as a failure. A healthy wait shown in the language of
    /// errors is the bug this state was added to remove, one layer up.
    @Test func thePeerWaitDoesNotReadAsAFailure() throws {
        let rendered = try #require(FedManagementClient.dialStatusText(for: .awaitingPeer(
            attemptID: "a1", candidateID: "relay-p", pipeID: "pipe1", untilEpochMs: 1)))

        for alarming in ["fail", "error", "unable", "problem", "lost", "timed out", "retry"] {
            #expect(rendered.lowercased().contains(alarming) == false,
                    "a healthy wait must not say '\(alarming)'")
        }
    }

    /// Reaching a settled state clears the dial text, so a finished dial never
    /// leaves the bar claiming the app is still waiting.
    @Test func settledStatesClearTheDialText() {
        let settled: [FedConnectionState] = [
            .ready(sessionID: "s1"),
            .idle,
            .dormant,
            .disconnected(reason: .responderKeyMismatch),
        ]
        for state in settled {
            #expect(FedManagementClient.dialStatusText(for: state) == "",
                    "\(state) should clear the dial text")
        }
    }

    /// A phase with nothing of its own to say returns nil rather than an empty
    /// string, so the bar keeps its current text instead of blanking. The two
    /// answers are different on purpose: nil means "leave it", "" means "clear
    /// it", and collapsing them would make the line flicker on every transition.
    @Test func phasesWithoutTextLeaveTheBarAlone() {
        let quiet: [FedConnectionState] = [
            .dialing(attemptID: "a1", candidateID: "lan-mdns-0", stage: .carrierConnect),
            .authenticating(attemptID: "a1", candidateID: "lan-mdns-0", kind: .noise),
            .negotiating(attemptID: "a1", candidateID: "lan-mdns-0"),
        ]
        for state in quiet {
            #expect(FedManagementClient.dialStatusText(for: state) == nil,
                    "\(state) should leave the current text in place")
        }
    }

    /// A state this mapping does not name leaves the bar untouched.
    ///
    /// The forward-compatible property: the transport vocabulary is owned upstream
    /// and grows, and a state added there arrives here unrecognised. Falling through
    /// to nil keeps the bar showing the live route, so an unfamiliar healthy phase is
    /// INVISIBLE. Falling through to "" would blank the route, and any alarming
    /// default would render a healthy phase as a fault.
    ///
    /// Exercised through `reconnectWaiting`, which is a real state this mapping does
    /// not name, so the assertion runs against the actual fall-through arm rather
    /// than a hypothetical one.
    @Test func anUnnamedStateLeavesTheBarUntouched() {
        let unnamed = FedConnectionState.reconnectWaiting(
            deadlineNanoseconds: 1, lastFailure: .disconnected)

        #expect(FedManagementClient.dialStatusText(for: unnamed) == nil, """
            an unnamed transport state changes the bar, so a phase added upstream \
            would either blank the route or present as a fault
            """)
    }
}

/// Which dial failures name an action the reader can take.
///
/// These match on the failure VALUE rather than its rendered text. The previous
/// version searched the description for words like "relayAuthentication" and
/// "timedOut"; when the transport gained human-readable descriptions those words
/// stopped appearing, and two remedies silently stopped firing while still
/// reading as live code. Constructing real failure values here is what makes
/// these tests able to notice that — a test that builds its own string proves
/// the function works and never that anything can reach it.
struct DialRemedyTests {

    /// A relay refusal points at the computer being asleep, which is the common cause
    /// away from home and the one thing the reader can check.
    @Test func aRelayRefusalNamesASleepingMac() {
        let remedy = FedManagementClient.remedy(
            for: FedFailure.relayAuthenticationFailed(code: "4003"))

        #expect(remedy?.contains("asleep") == true, """
            got \(String(describing: remedy)); a relay refusal must name the \
            likely cause rather than restating that the dial failed
            """)
    }

    /// A LAN rung refused for being off-subnet means the computer is elsewhere.
    @Test func anOffSubnetCandidateSaysTheMacIsElsewhere() {
        let failure = FedFailure.noEligibleCandidates([
            CandidateFailure(
                candidateID: "lan-mdns-0",
                stage: .carrierConnect,
                reason: .rejected(.outsideObservedPrivateSubnet)),
        ])

        #expect(FedManagementClient.remedy(for: failure)?.contains("not on this network") == true)
    }

    /// A candidate that died during carrier connect on this network points at
    /// Local Network permission, which is the usual cause and is fixable in
    /// iOS Settings.
    @Test func aCarrierConnectTimeoutPointsAtLocalNetworkPermission() {
        let failure = FedFailure.noEligibleCandidates([
            CandidateFailure(
                candidateID: "lan-mdns-0",
                stage: .carrierConnect,
                reason: .timedOut(.carrierConnect)),
        ])

        #expect(FedManagementClient.remedy(for: failure)?.contains("Local Network") == true)
    }

    /// A refused key names re-pairing rather than a network problem.
    @Test func aKeyMismatchNamesRePairing() {
        #expect(FedManagementClient.remedy(for: FedFailure.responderKeyMismatch)?
            .contains("Re-pair") == true)
    }

    /// An unrecognised failure yields no remedy, so the caller states the plain
    /// fact instead of guessing.
    ///
    /// A wrong explanation is worse than none: it sends the reader somewhere
    /// there is nothing to find.
    @Test func anUnrecognisedFailureNamesNoRemedy() {
        #expect(FedManagementClient.remedy(for: FedFailure.framingViolation) == nil)
        #expect(FedManagementClient.remedy(for: ManagementCallError(message: "x")) == nil)
    }

    /// The summary falls back to a plain statement, and still appends the relay
    /// note when the relay rung was never built.
    @Test func theSummaryFallsBackPlainlyAndKeepsTheRelayNote() {
        let plain = FedManagementClient.dialFailureSummary(
            FedFailure.framingViolation, relayNote: nil)
        #expect(plain == "Could not reach the computer.")

        let noted = FedManagementClient.dialFailureSummary(
            FedFailure.framingViolation, relayNote: "no account key pinned")
        #expect(noted.contains("relay unavailable: no account key pinned"))
    }
}
