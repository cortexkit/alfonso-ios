import SubcFed
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// What a browsing surface says when the app cannot reach the computer.
///
/// A failed dial is described by the transport as a nested value listing every
/// candidate with its stage and reason. That detail localises a fault and is
/// kept verbatim in the connection screen's timing report, but rendering it over
/// the fleet list fills the screen with internal names and offers nothing to act
/// on. These assert the sentence that replaces it, and that an unrecognised
/// cause gets no invented explanation.
///
/// Every case is built from a REAL failure value. An earlier version passed
/// hand-written strings resembling the transport's output, which meant the
/// tests kept passing after the transport changed how it renders itself and two
/// remedies had silently stopped matching.
struct DialFailureSummaryTests {

    /// The Noise responder closes without sending a byte when the initiator's
    /// static key is not a provisioned peer — identical at the transport layer
    /// to a dead port, which is why it needs naming.
    @Test func namesAnUnprovisionedKeyForAZeroByteClose() {
        let summary = FedManagementClient.dialFailureSummary(
            FedFailure.noEligibleCandidates([
                CandidateFailure(candidateID: "lan-learned-0", stage: .carrierConnect,
                                 reason: .transport(.eof)),
            ]),
            relayNote: nil)

        #expect(summary.contains("may not know this device any more"))
        #expect(summary.contains("Connection screen"), "a recognised cause must name its remedy")
    }

    /// An unreachable host on WiFi is most often iOS's local-network permission,
    /// which fails silently rather than reporting a denial.
    @Test func namesLocalNetworkPermissionForAnUnreachableHost() {
        let summary = FedManagementClient.dialFailureSummary(
            FedFailure.noEligibleCandidates([
                CandidateFailure(candidateID: "lan-learned-0", stage: .carrierConnect,
                                 reason: .timedOut(.carrierConnect)),
            ]),
            relayNote: nil)

        #expect(summary.contains("Local Network"))
    }

    /// Off WiFi the LAN rung is rejected by design rather than failing to
    /// connect, so a permission suggestion would send the reader to a setting
    /// that is not the problem.
    @Test func doesNotBlameLocalNetworkWhenTheLANRungWasCorrectlyRejected() {
        let summary = FedManagementClient.dialFailureSummary(
            FedFailure.noEligibleCandidates([
                CandidateFailure(candidateID: "lan-learned-0", stage: .carrierConnect,
                                 reason: .rejected(.outsideObservedPrivateSubnet)),
            ]),
            relayNote: nil)

        #expect(summary.contains("Local Network") == false)
        #expect(summary.contains("not on this network"))
    }

    /// A relay failure names the relay, since the remedy is different: nothing
    /// about this device's settings will help if the computer is asleep.
    @Test func namesTheRelayWhenTheRelayLegFailed() {
        let summary = FedManagementClient.dialFailureSummary(
            FedFailure.relayAuthenticationFailed(code: "4003"), relayNote: nil)

        #expect(summary.contains("relay"))
        #expect(summary.contains("asleep") || summary.contains("offline"))
    }

    /// An unrecognised failure states the outcome without guessing a cause.
    ///
    /// A wrong explanation is worse than none: it sends the reader to a setting
    /// that is not the problem, and they stop looking where the fault is.
    @Test func anUnrecognisedFailureGetsNoInventedCause() {
        let summary = FedManagementClient.dialFailureSummary(
            FedFailure.framingViolation, relayNote: nil)

        #expect(summary == "Could not reach the computer.")
    }

    /// Nothing that reaches the screen carries internal type names.
    ///
    /// This is the property the whole helper exists for, asserted directly
    /// rather than implied by the cases above: whatever the transport said, the
    /// sentence must be free of the enum spelling.
    @Test func noSummaryLeaksTransportInternals() {
        let failures: [FedFailure] = [
            .noEligibleCandidates([
                CandidateFailure(candidateID: "lan-learned-0", stage: .carrierConnect,
                                 reason: .rejected(.outsideObservedPrivateSubnet)),
            ]),
            .noEligibleCandidates([
                CandidateFailure(candidateID: "relay-01KZ", stage: .relayAuthentication,
                                 reason: .timedOut(.relayAuthentication)),
            ]),
            .framingViolation,
        ]

        for failure in failures {
            let summary = FedManagementClient.dialFailureSummary(failure, relayNote: nil)
            #expect(summary.contains("SubcFed.") == false, "leaked a module-qualified type: \(summary)")
            #expect(summary.contains("CandidateFailure") == false, "leaked an internal type: \(summary)")
            #expect(summary.contains("[") == false, "leaked the enum's list syntax: \(summary)")
        }
    }

    /// When the relay rung could not be built at all, the reason is appended.
    ///
    /// Without it an off-WiFi failure reads as a purely local problem, and the
    /// reader looks at their WiFi rather than at enrollment.
    @Test func anUnavailableRelayIsNamed() {
        let summary = FedManagementClient.dialFailureSummary(
            FedFailure.noEligibleCandidates([
                CandidateFailure(candidateID: "lan-learned-0", stage: .carrierConnect,
                                 reason: .timedOut(.carrierConnect)),
            ]),
            relayNote: "no device token — enroll first")

        #expect(summary.contains("relay unavailable"))
        #expect(summary.contains("enroll first"))
    }
}

/// A session ended by authority is not a network problem.
///
/// Two bye codes are authority terminals rather than protocol faults, and one of
/// them means this device's access was revoked — the single state where retrying
/// can never succeed. The generic dial message describes a network problem and
/// invites exactly that retry, so it must not be what a revoked device is told.
@MainActor
struct AuthorityTerminalTests {

    /// A revocation keeps its own explanation and its remedy.
    @Test func arevocationIsNotRenderedAsUnreachable() {
        let summary = FedManagementClient.dialFailureSummary(
            FedFailure.protocolViolation(byeCode: "fed_tombstoned"), relayNote: nil)

        #expect(summary.contains("Could not reach the computer") == false, """
            a revoked device was told it could not reach the computer, which describes \
            a network fault and sends the reader to retry something that cannot \
            succeed
            """)
        #expect(summary.lowercased().contains("revoked"), "lost the subject: \(summary)")
        #expect(summary.lowercased().contains("re-enroll"), "lost the remedy: \(summary)")
    }

    /// A peer that fenced ITSELF does not send this device to re-enroll.
    ///
    /// The subjects are opposite: this device is healthy, and telling its owner to
    /// re-enroll would have them repair something that is not broken.
    @Test func aselfFencedPeerDoesNotBlameThisDevice() {
        let summary = FedManagementClient.dialFailureSummary(
            FedFailure.protocolViolation(byeCode: "fed_local_membership_fenced"),
            relayNote: nil)

        #expect(summary.lowercased().contains("re-enroll") == false, """
            a peer that fenced its own membership sent this device to re-enroll, \
            repairing a device that has nothing wrong with it
            """)
        #expect(summary.contains("No action is needed on this device"))
    }

    /// A computer and an app without a common version need an update of the
    /// older one, not another network.
    @Test(arguments: [(FedOlderSide.us, "Update the app to use Studio."),
                      (.them, "Update CortexKit on Studio to use it from this phone."),
                      (.unknown, "Update the app, or CortexKit on Studio. One of them is too old for the other.")])
    func aMissingCommonVersionNamesWhatToUpdate(older: FedOlderSide, sentence: String) {
        #expect(FedManagementClient.remedy(for: FedFailure.noCommonVersion(older: older), computerName: "Studio") == sentence)
    }

    /// An unrecognised code still reports the code itself.
    ///
    /// The generic arm is the right answer for a code this build does not know —
    /// but it must carry the code, or a future terminal is unidentifiable from a
    /// screenshot.
    @Test func anunknownAuthorityCodeCarriesTheCode() {
        let summary = FedManagementClient.dialFailureSummary(
            FedFailure.protocolViolation(byeCode: "fed_something_later"), relayNote: nil)
        #expect(summary.contains("fed_something_later"), """
            an unrecognised terminal did not name its code, so it cannot be \
            identified from a screenshot
            """)
    }
}

/// A fault in this device's own stored state is not a reachability problem.
///
/// The transport's state store is opened while the client is built, which is on
/// the dial path — so a damaged local file arrives where a dial failure does. The
/// generic message names the computer, which sends the reader to check a network and a
/// machine that are both healthy while the damaged file sits on the phone.
@MainActor
struct LocalStateFaultTests {

    /// Each local fault says local, and none of them blames the computer.
    @Test func alocalFaultIsNotBlamedOnTheMac() {
        let localFaults: [FedFailure] = [
            .storeCorrupt, .storeUnavailable, .storeMigrationFailed, .storeLocked,
            .reservationFailed, .persistenceFailed,
        ]

        for failure in localFaults {
            let summary = FedManagementClient.dialFailureSummary(failure, relayNote: nil)
            #expect(summary.contains("Could not reach the computer") == false, """
                \(failure) rendered as a reachability failure, which points at the \
                network and the computer for a fault on this device
                """)
            // Asserting the transport's sentence SURVIVED, rather than searching
            // for a word: the five sentences legitimately differ ("stored data is
            // damaged", "could not reserve capacity"), and pinning a shared word
            // would test this test's vocabulary rather than the rule.
            #expect(summary == failure.description, """
                \(failure) did not keep the transport's own explanation, so what \
                the reader sees is this app's guess: \(summary)
                """)
        }
    }

    /// A genuine reachability failure still reads as one.
    ///
    /// The rule is about naming the right subject, not about suppressing the
    /// generic message — an unrecognised transport fault has no better sentence
    /// available, and inventing one would be the defect pointed the other way.
    @Test func agenuineReachabilityFailureIsUnchanged() {
        let summary = FedManagementClient.dialFailureSummary(
            FedFailure.disconnected, relayNote: nil)
        #expect(summary.contains("Could not reach the computer"), """
            an unrecognised transport failure lost the generic message, leaving \
            nothing to report: \(summary)
            """)
    }
}
