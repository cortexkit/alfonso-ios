import Foundation
import SignedKit
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

extension ApprovalSignedPageTests {
    @Test(arguments: ["sudo-vault-get-pending", "ssh-vault-get-pending"])
    func aSignedCommandIsSelectableAndDoesNotUseTheServedTitle(_ file: String) throws {
        let (command, label) = file.hasPrefix("sudo")
            ? ("apt upgrade", "Only the signed sudo command is shown")
            : ("ssh alice@127.0.0.1", "Only the signed ssh command is shown")
        let outer = try LocalSecretServedSamples.object(LocalSecretServedV13Samples.bytes(file))
        var wire = try #require(outer["result"] as? [String: Any])
        wire["title"] = label
        let phone = try ApprovalSignedPageTestsHelpers.Phone(JSONSerialization.data(withJSONObject: wire), vault: LocalSecretServedV13Samples.memberID)
        func texts(in view: UIView) -> [UITextView] {
            ((view as? UITextView).map { [$0] } ?? []) + view.subviews.flatMap { texts(in: $0) }
        }
        let field = try #require(texts(in: phone.view).first { $0.text == command })
        #expect(field.isSelectable && !field.isEditable)
        #expect(field.textContainer.lineBreakMode == .byCharWrapping)
        #expect(!UIKitComparison.visibleTexts(in: phone.view).contains(label))
    }
}
