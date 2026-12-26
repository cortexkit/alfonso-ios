import Foundation
import Testing
@testable import Alfonso

/// A local path that fails must be visible, not silently absorbed by the relay.
///
/// The relay covers for a dead LAN rung completely: the app connects, the
/// screens fill, and the only difference is that every request crosses the
/// internet to reach a machine in the same room. That state ran for weeks here
/// with no discovery path except someone remarking it felt slow, because
/// nothing distinguished "connected" from "connected the long way round".
struct LANFallbackVisibilityTests {

    /// Attempted and lost is a fault worth naming.
    ///
    /// The LAN candidate is only ever attempted when the hygiene check admits
    /// it, which means the computer's address was on this network. Losing from there
    /// is a failure, not a routing preference.
    @Test func aLostLANCandidateCountsAsUnavailable() {
        let attempts = [
            DialAttempt(candidateID: "lan-learned-0", lastStage: "carrierConnect"),
            DialAttempt(candidateID: "relay-01KZ", lastStage: "waiting for peer"),
        ]

        #expect(FedManagementClient.lanUnavailable(
            attempts: attempts, winner: "relay-01KZ"))
    }

    /// A LAN candidate that WON is not unavailable.
    @Test func aWinningLANCandidateIsNotUnavailable() {
        let attempts = [DialAttempt(candidateID: "lan-learned-0", lastStage: "carrierConnect")]

        #expect(FedManagementClient.lanUnavailable(
            attempts: attempts, winner: "lan-learned-0") == false)
    }

    /// A LAN candidate never attempted is not a fault.
    ///
    /// Off WiFi the hygiene check rejects it before any attempt, which is the
    /// system working correctly. Reporting "unreachable" there would cry wolf on
    /// every cellular connection and train the reader to ignore the line.
    @Test func aLANCandidateNeverAttemptedIsNotAFault() {
        let attempts = [DialAttempt(candidateID: "relay-01KZ", lastStage: "waiting for peer")]

        #expect(FedManagementClient.lanUnavailable(
            attempts: attempts, winner: "relay-01KZ") == false)
    }

    /// No winner at all — a wholly failed dial — is not reported as a LAN fault.
    ///
    /// The dial failure itself is already surfaced with its own message; adding
    /// this would describe one symptom of it as though it were a separate
    /// finding.
    @Test func aFailedDialIsNotReportedAsALANFault() {
        let attempts = [DialAttempt(candidateID: "lan-learned-0", lastStage: "carrierConnect")]

        #expect(FedManagementClient.lanUnavailable(attempts: attempts, winner: nil) == false)
    }

    @Test @MainActor func theTransportBarPrintsTheAddressThatWon() {
        let text = AppEnvironment.liveTransportDescription(
            path: .lanDirect,
            connectedAddress: "192.168.50.23:7841",
            lanPathUnavailable: false)

        #expect(text == "fed LAN-direct → 192.168.50.23:7841")
    }

    @Test @MainActor func theTransportBarOmitsAMissingAddress() {
        let text = AppEnvironment.liveTransportDescription(
            path: .lanDirect,
            connectedAddress: "   ",
            lanPathUnavailable: false)

        #expect(text == "fed LAN-direct")
        #expect(!text.contains("→"), "an arrow with no destination renders an empty address")
    }
}
