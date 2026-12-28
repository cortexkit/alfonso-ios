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
                                         manifest: "d9f99f20042f5a8a87eb09051120bac402042df5fdb1963f3955c73aa5ae155f")
        try samples.checkManifest()
    }
}
