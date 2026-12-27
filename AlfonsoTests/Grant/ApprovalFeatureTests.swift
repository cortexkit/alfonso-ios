import Testing
@testable import Alfonso

struct ApprovalFeatureTests {
    @Test func theFeatureIsDeclaredOnlyWhereThePhoneCanSign() {
        #expect(CingulateClientFeatures.device.contains("option-grant"))
        #expect(CingulateClientFeatures.declared.contains("option-grant") == ConfigConsentBuild.canSign)
        #if targetEnvironment(simulator)
        #expect(!CingulateClientFeatures.declared.contains("option-grant"))
        #endif
    }

    @Test func theRecordingsAreTheSharedOnes() throws {
        let samples = ServedSampleFolder(name: "option-grant-v1",
                                         manifest: "d9f99f20042f5a8a87eb09051120bac402042df5fdb1963f3955c73aa5ae155f")
        try samples.checkManifest()
    }
}
