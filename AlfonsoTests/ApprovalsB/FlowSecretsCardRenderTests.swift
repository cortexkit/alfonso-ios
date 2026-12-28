import Foundation
import SignedKit
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

extension ApprovalSignedPageTests {
    @Test func anInstallDrawsNoRequestSwitches() throws {
        let install = try #require(try RecordedApprovalCards.cards(in: "flow-install-secrets-v1/phone-get.json", isSigned: true).first)
        let batch = try #require(try RecordedApprovalCards.cards(in: "secret-use-approval-v1/batch-phone-get.json", isSigned: true).first)
        func open(_ sample: SignedSample) throws -> ApprovalSignedPageTestsHelpers.Phone {
            let wire = try sample.object()
            let phone = try ApprovalSignedPageTestsHelpers.Phone(sample.data, vault: SignedSample.home(wire))
            phone.view.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
            phone.view.layoutIfNeeded()
            return phone
        }
        func switches(_ root: UIView) -> [AskPageButton] {
            if let button = root as? AskPageButton, button.accessibilityTraits.contains(.selected) { return [button] }
            return root.subviews.flatMap(switches)
        }
        let flow = try open(install)
        guard case let .install(facts)? = flow.page?.signed?.facts else {
            Issue.record("The recording did not open an automation install")
            return
        }
        #expect(facts.requests.count == 2)
        #expect(switches(flow.view).isEmpty)
        let use = try open(batch)
        #expect(!switches(use.view).isEmpty, "The control must find a selected request on the approval page")
    }
}
