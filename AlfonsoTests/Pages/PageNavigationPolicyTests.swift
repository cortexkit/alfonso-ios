import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The page's navigation rules, driven as plain decisions.
struct PageNavigationPolicyTests {
    static let entry = URL(string: "alfonso-page://0123456789abcdef0123456789abcdef/index.html")!

    private func request(
        _ address: String?, mainFrame: Bool = true, link: Bool = false, download: Bool = false,
        jump: Bool = true
    ) -> PageNavigationRequest {
        PageNavigationRequest(
            url: address.flatMap(URL.init(string:)), isMainFrame: mainFrame,
            isLinkActivation: link, canJumpWithinPage: jump, shouldPerformDownload: download)
    }

    @Test func onlyTheFirstMainFrameLoadOfTheEntryIsAllowed() {
        var policy = PageNavigationPolicy(entryURL: Self.entry)
        #expect(policy.decide(request(Self.entry.absoluteString)) == .allow)
        #expect(policy.hasLoadedEntry)
        // Loading it again, a reload included, is a later navigation.
        #expect(policy.decide(request(Self.entry.absoluteString)) == .refuse)
        #expect(policy.decide(request(Self.entry.absoluteString, link: true)) == .refuse)
    }

    @Test func theEntryIsNotAllowedInASubframeOrAsADownload() {
        var policy = PageNavigationPolicy(entryURL: Self.entry)
        #expect(policy.decide(request(Self.entry.absoluteString, mainFrame: false)) == .refuse)
        #expect(policy.decide(request(Self.entry.absoluteString, download: true)) == .refuse)
        #expect(!policy.hasLoadedEntry)
    }

    @Test(arguments: [
        "alfonso-page://ffffffffffffffffffffffffffffffff/index.html",  // another page's host
        "alfonso-page://0123456789abcdef0123456789abcdef/other.html",
        "alfonso-page://0123456789abcdef0123456789abcdef/index.html?x=1",
        "alfonso-page://0123456789abcdef0123456789abcdef:1/index.html",
        "https://example.com/",
    ])
    func aFirstLoadOfAnythingButTheEntryIsRefused(address: String) {
        var policy = PageNavigationPolicy(entryURL: Self.entry)
        #expect(policy.decide(request(address)) == .refuse)
        #expect(!policy.hasLoadedEntry)
    }

    /// After the entry, every navigation in any frame is refused, even to the
    /// page's own host, whether a script or the reader started it. Only a jump
    /// within the page is allowed (`aJumpWithinThePageIsAllowed`).
    @Test(arguments: [
        "alfonso-page://0123456789abcdef0123456789abcdef/other.html",
        "alfonso-page://0123456789abcdef0123456789abcdef/other.html#section",
        "alfonso-page://0123456789abcdef0123456789abcdef/index.html?x=1#section",
        "alfonso-page://1123456789abcdef0123456789abcdef/index.html#section",
        "about:blank", "about:srcdoc", "data:text/html,<p>hi</p>", "javascript:alert(1)",
        "blob:alfonso-page://0123456789abcdef0123456789abcdef/1234", "file:///etc/passwd",
        "alfonso://ask/1", "tel:123", "mailto:a@example.com", "ftp://example.com/",
    ])
    func laterNavigationsAreRefusedInEveryFrame(address: String) {
        var policy = PageNavigationPolicy(entryURL: Self.entry)
        _ = policy.decide(request(Self.entry.absoluteString))
        for mainFrame in [true, false] {
            for link in [true, false] {
                #expect(policy.decide(request(address, mainFrame: mainFrame, link: link)) == .refuse,
                        "\(address) mainFrame=\(mainFrame) link=\(link)")
            }
        }
    }

    /// A page's table of contents works: a jump to a part of the loaded page,
    /// in its main frame. A reload, a form or a frame at the same address isn't
    /// one.
    @Test(arguments: ["#section", "#"])
    func aJumpWithinThePageIsAllowed(part: String) {
        let address = Self.entry.absoluteString + part
        var policy = PageNavigationPolicy(entryURL: Self.entry)
        #expect(policy.decide(request(address, link: true)) == .refuse, "nothing is loaded yet")
        _ = policy.decide(request(Self.entry.absoluteString))
        #expect(policy.decide(request(address, link: true)) == .allow)
        #expect(policy.decide(request(address)) == .allow)
        #expect(policy.decide(request(address, jump: false)) == .refuse)
        #expect(policy.decide(request(address, mainFrame: false, link: true)) == .refuse)
        #expect(policy.decide(request(address, link: true, download: true)) == .refuse)
        #expect(policy.decide(request(Self.entry.absoluteString, link: true)) == .refuse)
        #expect(policy.decideNewWindow(request(address, link: true)) == .refuse)
    }

    /// A web link the reader taps is offered through the address sheet with
    /// its exact URL; the same address reached any other way is refused.
    @Test func aTappedWebLinkOffersTheAddressSheet() throws {
        var policy = PageNavigationPolicy(entryURL: Self.entry)
        _ = policy.decide(request(Self.entry.absoluteString))
        let address = "https://Example.com/path/../x?q=1&utm_source=page#frag"
        let decision = policy.decide(request(address, link: true))
        guard case let .offerAddressSheet(target) = decision else {
            Issue.record("expected the address sheet, got \(decision)")
            return
        }
        #expect(target.url.absoluteString == address)
        #expect(target.displayHost == "example.com")
        #expect(policy.decide(request("http://example.com/", mainFrame: false, link: true))
                == .offerAddressSheet(try #require(PageAddressTarget(url: URL(string: "http://example.com/")!))))
        // A script, a redirect or a form going to the same address is refused.
        #expect(policy.decide(request(address, link: false)) == .refuse)
        // So is a tapped link WebKit would download.
        #expect(policy.decide(request(address, link: true, download: true)) == .refuse)
    }

    @Test func newWindowsAreNeverOpened() {
        let policy = PageNavigationPolicy(entryURL: Self.entry)
        #expect(policy.decideNewWindow(request(Self.entry.absoluteString, mainFrame: false)) == .refuse)
        #expect(policy.decideNewWindow(request("about:blank", mainFrame: false)) == .refuse)
        #expect(policy.decideNewWindow(request("https://example.com/", mainFrame: false)) == .refuse)
        // A tapped web link that asked for a new window is offered like any
        // other tapped link, and still opens no window.
        if case .offerAddressSheet = policy.decideNewWindow(request("https://example.com/", mainFrame: false, link: true)) {
        } else {
            Issue.record("a tapped web link asking for a new window was not offered")
        }
    }

    @Test func downloadsAreRefused() {
        let policy = PageNavigationPolicy(entryURL: Self.entry)
        #expect(policy.decideResponse(url: Self.entry, isMainFrame: true, canShowMIMEType: true) == .allow)
        #expect(policy.decideResponse(url: Self.entry, isMainFrame: true, canShowMIMEType: false) == .refuse)
        #expect(policy.decideResponse(url: Self.entry, isMainFrame: false, canShowMIMEType: true) == .refuse)
        #expect(policy.decideResponse(
            url: URL(string: "https://example.com/a.zip"), isMainFrame: true, canShowMIMEType: true) == .refuse)
    }

    @Test func mediaCaptureIsDenied() {
        #expect(PageNavigationPolicy.mediaCaptureDecision == .refuse)
    }

    // MARK: Address sheet targets

    @Test(arguments: [
        "https://example.com", "http://example.com/a", "HTTPS://example.com/", "https://example.com:8443/x",
        "https://example.com/%2e%2e/x?a=b#c", "https://192.168.1.1/",
    ])
    func webAddressesWithAHostAreTargets(address: String) throws {
        let url = try #require(URL(string: address))
        let target = try #require(PageAddressTarget(url: url))
        // Nothing is stripped.
        #expect(target.url == url)
        #expect(target.url.absoluteString == address)
    }

    @Test(arguments: [
        "ftp://example.com/", "file:///etc/passwd", "javascript:alert(1)", "data:text/html,x",
        "about:blank", "mailto:a@example.com", "alfonso-page://abc/index.html", "blob:https://example.com/1",
        "https:///path", "https:path", "http://",
        "https://user@example.com/", "https://user:pw@example.com/", "https://:pw@example.com/", "https://@example.com/",
    ])
    func otherAddressesAreNotTargets(address: String) {
        guard let url = URL(string: address) else { return }
        #expect(PageAddressTarget(url: url) == nil, "\(address) became a target")
    }

    /// The host is shown in its punycode form, so a look-alike Unicode host
    /// can't pass for a familiar one.
    @Test func theHostIsShownAsIDNA() throws {
        let unicode = try #require(URL(string: "https://b\u{FC}cher.example/"))
        #expect(PageAddressTarget(url: unicode)?.displayHost == "xn--bcher-kva.example")
        let cyrillic = try #require(URL(string: "https://\u{0430}pple.com/"))
        #expect(PageAddressTarget(url: cyrillic)?.displayHost == "xn--pple-43d.com")
        let ascii = try #require(URL(string: "https://xn--bcher-kva.example/"))
        #expect(PageAddressTarget(url: ascii)?.displayHost == "xn--bcher-kva.example")
    }

    @Test(arguments: [
        ("bücher", "bcher-kva"), ("münchen", "mnchen-3ya"), ("日本語", "wgv71a119e"),
        ("пример", "e1afmkfd"), ("ü", "tda"),
    ])
    func punycodeMatchesRFC3492(label: String, encoded: String) {
        #expect(PageIDNA.punycode(label) == encoded)
    }
}
