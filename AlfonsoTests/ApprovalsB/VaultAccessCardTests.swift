import Foundation
import SignedKit
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

extension ApprovalSignedPageTests {
    @Test func vaultAccessSpellsOutHiddenScalarsWithoutOfferingAYes() throws {
        let file = "grant-with-computer-get-reply"
        var wire = try VaultAccessSamples.rawCard(file)
        var statement = try VaultAccessSamples.statementObject(file)
        let selector = "apikey:open\u{200B}ai"
        statement["grants"] = [["selector_kind": "exact", "operation": "read", "selector": selector]]
        let bytes = try #require(SecretCanonicalJSON.encode(statement))
        wire["vaultAccess"] = ["statement_b64url": Base64URL.encode(bytes)]
        let phone = try ApprovalSignedPageTestsHelpers.Phone(JSONSerialization.data(withJSONObject: wire), vault: VaultAccessSamples.member)
        let text = UIKitComparison.visibleTexts(in: phone.view).joined(separator: "\n")
        #expect(text.contains("apikey:open⟨U+200B⟩ai"))
        #expect(!text.contains(selector))
        let page = try #require(phone.page)
        #expect(page.signed?.yes == nil)
        #expect(page.options.contains { $0.id == "decline" })
    }
}
