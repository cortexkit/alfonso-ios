import Foundation
import Testing
import SubcChatAskSupport
@testable import Alfonso
@testable import AlfonsoTestSupport

/// A link attachment on an ask opens in the browser, and only when its address
/// is a web address.
///
/// The computer sends a link as an attachment pointer with `kind: "link"` and
/// the address in `url`, and it refuses to read such a pointer as bytes. So
/// the phone never fetches a link; it hands the address to the browser.
@MainActor
struct AskLinkAttachmentTests {

    /// A pointer as the computer serves it, decoded through the SDK's own
    /// decoder.
    private func attachment(kind: String?, url: String?) throws -> AskAttachment {
        var fields: [String: Any] = [
            "artifactID": "art_0000000000000003", "title": "284",
            "mime": "text/uri-list", "sealed": true,
        ]
        if let kind { fields["kind"] = kind }
        if let url { fields["url"] = url }
        let data = try JSONSerialization.data(withJSONObject: fields)
        return try JSONDecoder().decode(AskAttachment.self, from: data)
    }

    @Test func aWebLinkOpensItsAddress() throws {
        for address in [
            "https://github.com/cortexkit/anthropic-auth/pull/284",
            "http://example.org/notes",
            "  https://example.org/padded  ",
        ] {
            let link = try attachment(kind: "link", url: address)
            let url = try #require(AskDetailView.linkDestination(link), "\(address) did not open")
            #expect(url.absoluteString == address.trimmingCharacters(in: .whitespaces))
        }
    }

    /// The address comes from an agent. Anything but a web address with a
    /// host could launch another app or open a local file on the reader's tap.
    @Test func anAddressThatIsNotOnTheWebNeverOpens() throws {
        for address in [
            "javascript:alert(1)",
            "file:///Users/someone/.ssh/id_ed25519",
            "x-apple-reminderkit://open",
            "tel:+15555550100",
            "https://",
            "github.com/cortexkit/anthropic-auth/pull/284",
            "",
        ] {
            let link = try attachment(kind: "link", url: address)
            #expect(AskDetailView.linkDestination(link) == nil, "\(address) would open")
        }
    }

    /// Only a pointer the computer marked as a link is ever opened: a file that
    /// happens to carry an address stays a file, fetched from the computer.
    @Test func onlyALinkPointerOpens() throws {
        let address = "https://example.org/report.md"
        #expect(AskDetailView.linkDestination(try attachment(kind: "file", url: address)) == nil)
        #expect(AskDetailView.linkDestination(try attachment(kind: nil, url: address)) == nil)
        #expect(AskDetailView.linkDestination(try attachment(kind: "link", url: nil)) == nil)
    }

    @Test func theLineUnderALinkIsItsAddressWithoutTheScheme() throws {
        let url = try #require(URL(string: "https://github.com/cortexkit/anthropic-auth/pull/284"))
        #expect(AskDetailView.linkLine(url) == "github.com/cortexkit/anthropic-auth/pull/284")
    }
}
