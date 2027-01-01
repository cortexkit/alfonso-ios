import SignedKit
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

struct ApprovalFeatureTests {
    /// Approvals lets a module file a newer kind of card only when every app of the person names it. So the app names all that the shared
    /// page can show, and a simulator, which can't sign, does too: one that named less would hold the card back for everybody.
    @Test func theAppNamesEverythingThatItsPageCanShow() throws {
        #expect(CingulateClientFeatures.declared == (try ApprovalMachine.clientFeatures))
        for feature in ["option-group", "served-time", "option-presence", "option-grant", "transient-preview", "transient-preview-once",
                        "sandbox-escape-always-label", "grant-card-alternatives", "config-plan-files", "secret-use-envelope", "secret-hour", "grant-hour",
                        "secret-sign-in", "secret-rule-port", "flow-install-fleet-statements", "vault-access-approval", "vault-recovery-passkey"] {
            #expect(CingulateClientFeatures.declared.contains(feature), "\(feature)")
        }
    }

    @Test func theRecordingsAreTheSharedOnes() throws {
        let samples = ServedSampleFolder(name: "option-grant-v1",
                                         manifest: "e92450f63de448bbed64205f68f6580848ebf4625d4a42ead296c6621d252002")
        try samples.checkManifest()
    }
}
