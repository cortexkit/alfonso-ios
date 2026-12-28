import SubcFed
import Testing
import UIKit
@testable import Alfonso

@MainActor
enum AccountDeletionRenderTestsHelpers {
    static func approvalScreen() throws -> DeviceApprovalScreenModel {
        let center = DeviceApprovalHarness.center(service: FakeDeviceApprovalService(), signer: try SoftwareDeviceApprovalSigner.vectors())
        center.model.actionKey = .ready(phoneKeyID: DeviceApprovalVectors.approverKeyID)
        return DeviceApprovalScreenModel(center: center)
    }
}
