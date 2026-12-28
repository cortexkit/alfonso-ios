import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The website icon rules shared with Desktop, run against a stand-in
/// network that records every name it resolves and every URL it is asked
/// for, so a refused website is proven to cost no request at all.
@MainActor
@Suite(.serialized)
struct SiteIconTests {
    // MARK: Refused websites

    @Test func everyRefusedHostKindSendsNoRequest() async {
        let refused = [
            "192.168.1.1", "8.8.8.8", "127.1", "::1", "[::1]", "2001:db8::1", "fe80::1",
            "localhost", "localhost.", "printer.local", "db.internal", "nas.lan", "router.home.arpa",
            "intranet", "*.example.com", "example.com:8443", "user@example.com", "",
        ]
        for host in refused {
            let network = StandInSiteNetwork()
            #expect(await SiteIconFetcher(network: network).fetch(site: host) == nil, "\(host)")
            let store = SiteIconStore(network: network, directory: nil)
            #expect(store.want(host) == nil, "\(host)")
            #expect(await network.requests.isEmpty, "\(host)")
            #expect(await network.resolutions.isEmpty, "\(host)")
        }
    }

    @Test func onlyHTTPSOriginsOnTheDefaultPortNameAWebsite() {
        #expect(SiteIconPolicy.host(origin: "https://Example.com") == "example.com")
        #expect(SiteIconPolicy.host(origin: "https://example.com:443") == "example.com")
        #expect(SiteIconPolicy.host(origin: "http://example.com") == nil)
        #expect(SiteIconPolicy.host(origin: "https://example.com:8443") == nil)
        #expect(SiteIconPolicy.host(origin: "https://192.168.0.4") == nil)
        #expect(SiteIconPolicy.host(origin: "https://[::1]") == nil)
        #expect(SiteIconPolicy.host(origin: "https://nas.local") == nil)
        #expect(SiteIconPolicy.host(apiKeyHost: "API.Example.com") == "api.example.com")
        #expect(SiteIconPolicy.host(apiKeyHost: "*.example.com") == nil)
    }

    @Test func theSecretsRowsNameTheirWebsitesInLineOrder() {
        #expect(SecretPresentation.siteHosts(.apiKey(host: "api.example.com", pathPrefix: nil, location: "header:Authorization"))
            == ["api.example.com"])
        #expect(SecretPresentation.siteHosts(.siteLogin(origin: "https://login.example.com")) == ["login.example.com"])
        #expect(SecretPresentation.siteHosts(.siteLogin(origin: "http://login.example.com")) == [nil])
        let rules = [SecretHostRule(host: "*.example.com", pathPrefix: "/"), SecretHostRule(host: "api.example.org", pathPrefix: "/")]
        #expect(SecretPresentation.siteHosts(.extended(.apiKey(rules: rules, location: "header:Authorization")))
            == [nil, "api.example.org"])
        #expect(SecretPresentation.siteHosts(.unreadable) == [])
    }

    @Test func aHostResolvingToAnyPrivateAddressSendsNoRequest() async {
        let refused: [[SiteIconPolicy.Address]] = [
            [.v4([10, 0, 0, 5])], [.v4([127, 0, 0, 1])], [.v4([169, 254, 1, 1])], [.v4([172, 16, 0, 1])],
            [.v4([172, 31, 255, 1])], [.v4([192, 168, 0, 1])], [.v4([100, 64, 0, 1])], [.v4([100, 127, 255, 1])],
            [.v4([0, 0, 0, 0])], [.v6(Self.v6(last: 1))], [.v6(Self.v6(first: [0xFE, 0x80], last: 1))],
            [.v6(Self.v6(first: [0xFC, 0x00], last: 1))], [.v6(Self.v6(first: [0xFD, 0x12], last: 1))],
            [.v6(Self.v6(mappedV4: [10, 1, 2, 3]))],
            [.v4([93, 184, 216, 34]), .v4([192, 168, 1, 1])],
        ]
        for addresses in refused {
            let network = StandInSiteNetwork()
            await network.resolve("api.example.com", to: addresses)
            await network.resolve("example.com", to: addresses)
            #expect(await SiteIconFetcher(network: network).fetch(site: "api.example.com") == nil, "\(addresses)")
            #expect(await network.requests.isEmpty, "\(addresses)")
        }
        // Neighbours of the private ranges are public and do get asked.
        for address in [[172, 32, 0, 1], [100, 128, 0, 1], [169, 255, 0, 1], [11, 0, 0, 1]] as [[UInt8]] {
            let network = StandInSiteNetwork()
            await network.resolve("example.com", to: [.v4(address)])
            _ = await SiteIconFetcher(network: network).fetch(site: "example.com")
            #expect(await network.requests.first == "https://example.com/", "\(address)")
        }
    }

    @Test func anUnresolvableHostSendsNoRequest() async {
        let network = StandInSiteNetwork()
        await network.resolve("api.example.com", to: nil)
        await network.resolve("example.com", to: nil)
        #expect(await SiteIconFetcher(network: network).fetch(site: "api.example.com") == nil)
        #expect(await network.requests.isEmpty)
    }

    // MARK: Order

    @Test func thePageLinkWinsAndStopsTheSearch() async {
        let network = StandInSiteNetwork()
        await network.reply("https://api.example.com/", .page(#"<head><link rel="icon" href="/icon.png"></head>"#))
        await network.reply("https://api.example.com/icon.png", SiteIconReply(status: 200, body: Self.png()))
        await network.reply("https://api.example.com/favicon.ico", SiteIconReply(status: 200, body: Self.png()))
        #expect(await SiteIconFetcher(network: network).fetch(site: "api.example.com") != nil)
        #expect(await network.requests == ["https://api.example.com/", "https://api.example.com/icon.png"])
    }

    @Test func faviconIsTriedWhenThePageHasNoUsableLink() async {
        let network = StandInSiteNetwork()
        await network.reply("https://api.example.com/", .page(#"<link rel="stylesheet" href="/a.css"><link rel="icon" href="/i.svg">"#))
        await network.reply("https://api.example.com/favicon.ico", SiteIconReply(status: 200, body: Self.png()))
        #expect(await SiteIconFetcher(network: network).fetch(site: "api.example.com") != nil)
        #expect(await network.requests == ["https://api.example.com/", "https://api.example.com/favicon.ico"])
    }

    @Test func theRegistrableDomainIsTriedOnceAfterTheHostFails() async {
        let network = StandInSiteNetwork()
        await network.reply("https://example.com/", .page(#"<LINK REL='shortcut icon' HREF="https://cdn.example.com/s.jpg">"#))
        await network.reply("https://cdn.example.com/s.jpg", SiteIconReply(status: 200, body: Self.jpeg()))
        #expect(await SiteIconFetcher(network: network).fetch(site: "api.example.com") != nil)
        #expect(await network.requests == [
            "https://api.example.com/", "https://api.example.com/favicon.ico",
            "https://example.com/", "https://cdn.example.com/s.jpg",
        ])

        let bare = StandInSiteNetwork()
        #expect(await SiteIconFetcher(network: bare).fetch(site: "example.com") == nil)
        #expect(await bare.requests == ["https://example.com/", "https://example.com/favicon.ico"])
    }

    @Test func theRegistrableDomainHeuristic() {
        #expect(SiteIconPolicy.registrableDomain("a.b.example.com") == "example.com")
        #expect(SiteIconPolicy.registrableDomain("api.example.co.uk") == "example.co.uk")
        #expect(SiteIconPolicy.registrableDomain("example.co.uk") == "example.co.uk")
        #expect(SiteIconPolicy.parentDomain("example.com") == nil)
        #expect(SiteIconPolicy.parentDomain("api.example.com") == "example.com")
    }

    @Test func anICOGivesItsLargestFrame() throws {
        let ico = try #require(Self.ico(sides: [16, 64, 32]))
        let png = try #require(SiteIconImage.normalized(ico))
        let image = try #require(UIImage(data: png))
        #expect(image.size.width * image.scale == 64)
        #expect(SiteIconImage.normalized(Data("<svg xmlns='http://www.w3.org/2000/svg'/>".utf8)) == nil)
    }

    // MARK: Size caps

    @Test func anIconOverTheCapIsRefused() async {
        let network = StandInSiteNetwork()
        await network.reply("https://example.com/", .page(#"<link rel="apple-touch-icon" href="/big.png">"#))
        var big = Self.png()
        big.append(Data(count: SiteIconPolicy.iconByteLimit + 1 - big.count))
        await network.reply("https://example.com/big.png", SiteIconReply(status: 200, body: big))
        #expect(await SiteIconFetcher(network: network).fetch(site: "example.com") == nil)
        #expect(await network.requests == ["https://example.com/", "https://example.com/big.png", "https://example.com/favicon.ico"])
    }

    @Test func aPageOverTheCapIsNotRead() async {
        let link = #"<link rel="icon" href="/icon.png">"#
        for (size, followed) in [(SiteIconPolicy.pageByteLimit, true), (SiteIconPolicy.pageByteLimit + 1, false)] {
            let network = StandInSiteNetwork()
            await network.reply("https://example.com/", .page(link + String(repeating: " ", count: size - link.utf8.count)))
            await network.reply("https://example.com/icon.png", SiteIconReply(status: 200, body: Self.png()))
            _ = await SiteIconFetcher(network: network).fetch(site: "example.com")
            #expect(await network.requests.contains("https://example.com/icon.png") == followed, "\(size)")
        }
    }

    // MARK: Redirects

    @Test func aRedirectToHTTPOrAnotherDomainIsRefused() async {
        for target in ["http://example.com/", "https://example.org/", "https://example.com:8443/", "https://10.0.0.1/"] {
            let network = StandInSiteNetwork()
            await network.reply("https://example.com/", SiteIconReply(status: 301, location: target))
            await network.reply("https://example.com/favicon.ico", SiteIconReply(status: 302, location: target + "favicon.ico"))
            #expect(await SiteIconFetcher(network: network).fetch(site: "example.com") == nil, "\(target)")
            #expect(await network.requests == ["https://example.com/", "https://example.com/favicon.ico"], "\(target)")
        }
        // A link to another domain or to http is never asked for either.
        let network = StandInSiteNetwork()
        await network.reply("https://example.com/", .page(#"<link rel="icon" href="http://example.com/a.png"><link rel="icon" href="https://icons.example.net/b.png">"#))
        _ = await SiteIconFetcher(network: network).fetch(site: "example.com")
        #expect(await network.requests == ["https://example.com/", "https://example.com/favicon.ico"])
    }

    @Test func redirectsOnTheSameDomainAreFollowedUpToThree() async {
        let network = StandInSiteNetwork()
        await network.reply("https://example.com/", SiteIconReply(status: 301, location: "https://www.example.com/"))
        await network.reply("https://www.example.com/", .page(#"<link rel="icon" href="i.png">"#))
        await network.reply("https://www.example.com/i.png", SiteIconReply(status: 200, body: Self.png()))
        #expect(await SiteIconFetcher(network: network).fetch(site: "example.com") != nil)
        #expect(await network.requests == ["https://example.com/", "https://www.example.com/", "https://www.example.com/i.png"])

        let looping = StandInSiteNetwork()
        for hop in 0..<3 {
            await looping.reply("https://example.com/\(hop)", SiteIconReply(status: 307, location: "/\(hop + 1)"))
        }
        await looping.reply("https://example.com/", SiteIconReply(status: 302, location: "/0"))
        await looping.reply("https://example.com/3", .page(#"<link rel="icon" href="/i.png">"#))
        await looping.reply("https://example.com/i.png", SiteIconReply(status: 200, body: Self.png()))
        #expect(await SiteIconFetcher(network: looping).fetch(site: "example.com") == nil)
        // Three redirects reach /2, whose own redirect would be the fourth,
        // so /3 and its icon are never asked for.
        #expect(await looping.requests == ["https://example.com/", "https://example.com/0", "https://example.com/1",
                                           "https://example.com/2", "https://example.com/favicon.ico"])
    }

    // MARK: Cache

    @Test func aFoundIconIsKeptForThirtyDays() async throws {
        let clock = StandInClock()
        let network = StandInSiteNetwork()
        await network.reply("https://example.com/favicon.ico", SiteIconReply(status: 200, body: Self.png()))
        let store = SiteIconStore(network: network, directory: nil, clock: clock.read)
        await store.want("example.com")?.value
        #expect(store.image(for: "example.com") != nil)
        #expect(await network.pageRequests == 1)
        clock.advance(days: 29.9)
        #expect(store.want("example.com") == nil)
        clock.advance(days: 0.2)
        await store.want("example.com")?.value
        #expect(await network.pageRequests == 2)
    }

    @Test func aMissIsRememberedForSevenDays() async throws {
        let clock = StandInClock()
        let network = StandInSiteNetwork()
        let store = SiteIconStore(network: network, directory: nil, clock: clock.read)
        await store.want("example.com")?.value
        #expect(store.image(for: "example.com") == nil)
        #expect(await network.pageRequests == 1)
        clock.advance(days: 6.9)
        #expect(store.want("example.com") == nil)
        clock.advance(days: 0.2)
        await store.want("example.com")?.value
        #expect(await network.pageRequests == 2)
    }

    @Test func theDiskCacheServesAFreshIconWithoutARequest() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "SiteIconTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let clock = StandInClock()
        let first = StandInSiteNetwork()
        await first.reply("https://example.com/favicon.ico", SiteIconReply(status: 200, body: Self.png()))
        await SiteIconStore(network: first, directory: directory, clock: clock.read).want("example.com")?.value

        clock.advance(days: 10)
        let second = StandInSiteNetwork()
        let reopened = SiteIconStore(network: second, directory: directory, clock: clock.read)
        await reopened.want("example.com")?.value
        #expect(reopened.image(for: "example.com") != nil)
        #expect(await second.requests.isEmpty)

        clock.advance(days: 21)
        let third = StandInSiteNetwork()
        await SiteIconStore(network: third, directory: directory, clock: clock.read).want("example.com")?.value
        #expect(await third.pageRequests == 1)
    }

    // MARK: Scheduling

    @Test func atMostFourWebsitesAreFetchedAtOnce() async throws {
        let network = StandInSiteNetwork()
        await network.hold()
        let store = SiteIconStore(network: network, directory: nil)
        let tasks = (1...6).compactMap { store.want("site\($0).com") }
        #expect(tasks.count == 6)
        try await Self.eventually { await network.active == 4 }
        try await Task.sleep(for: .milliseconds(200))
        #expect(await network.active == 4)
        #expect(await network.requests.count == 4)
        await network.release()
        for task in tasks { await task.value }
        #expect(await network.peak == 4)
        #expect(await network.pageRequests == 6)
    }

    @Test func fetchesForTheSameWebsiteAreCoalesced() async throws {
        let network = StandInSiteNetwork()
        await network.hold()
        let store = SiteIconStore(network: network, directory: nil)
        let first = try #require(store.want("example.com"))
        let second = try #require(store.want("Example.com."))
        #expect(first == second)
        try await Self.eventually { await network.active == 1 }
        await network.release()
        await first.value
        #expect(await network.pageRequests == 1)
    }

    // MARK: The row

    @Test func theRowKeepsItsHeightAndMarkFrameWhenTheIconArrives() async throws {
        let network = StandInSiteNetwork()
        await network.reply("https://example.com/favicon.ico", SiteIconReply(status: 200, body: Self.png(side: 48)))
        let store = SiteIconStore(network: network, directory: nil)
        let layout = SecretLayout(category: .large)
        let details: [SecretScopeDetail] = [.destination("Used on example.com, every path", explanation: nil),
                                            .location("Key goes in the Authorization header.")]
        let plain = layout.scopedDetails(details, width: 320, siteIcons: store)
        let waiting = layout.scopedDetails(details, width: 320, sites: ["example.com"], siteIcons: store)
        #expect(waiting.size == plain.size)

        let view = waiting.make()
        view.frame = CGRect(origin: .zero, size: waiting.size)
        let mark = try #require(Self.imageViews(in: view).first)
        let frameBefore = mark.convert(mark.bounds, to: view)
        let symbol = mark.image
        await store.want("example.com")?.value
        #expect(mark.image !== symbol)
        #expect(mark.convert(mark.bounds, to: view) == frameBefore)

        let arrived = layout.scopedDetails(details, width: 320, sites: ["example.com"], siteIcons: store)
        #expect(arrived.size == plain.size)
        let redrawn = arrived.make()
        redrawn.frame = CGRect(origin: .zero, size: arrived.size)
        let redrawnMark = try #require(Self.imageViews(in: redrawn).first)
        #expect(redrawnMark.image?.renderingMode == .alwaysOriginal)
        #expect(redrawnMark.image?.isSymbolImage == false)
        #expect(redrawnMark.convert(redrawnMark.bounds, to: redrawn) == frameBefore)
    }

    // MARK: Helpers

    private static func imageViews(in view: UIView) -> [UIImageView] {
        ((view as? UIImageView).map { [$0] } ?? []) + view.subviews.flatMap(imageViews(in:))
    }

    private static func eventually(_ condition: () async -> Bool) async throws {
        for _ in 0..<300 {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("The condition never held")
    }

    static func png(side: CGFloat = 32) -> Data {
        image(side: side).pngData() ?? Data()
    }

    static func jpeg() -> Data {
        image(side: 40).jpegData(compressionQuality: 0.8) ?? Data()
    }

    private static func image(side: CGFloat) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { context in
            UIColor.systemTeal.setFill()
            context.fill(CGRect(x: 0, y: 0, width: side, height: side))
        }
    }

    /// An ICO file holding one PNG frame per side, in the given order.
    static func ico(sides: [Int]) -> Data? {
        let frames = sides.map { png(side: CGFloat($0)) }
        var data = Data([0, 0, 1, 0, UInt8(sides.count), 0])
        var offset = 6 + 16 * sides.count
        for (side, frame) in zip(sides, frames) {
            let edge = UInt8(side >= 256 ? 0 : side)
            data.append(contentsOf: [edge, edge, 0, 0, 1, 0, 32, 0])
            data.append(contentsOf: withUnsafeBytes(of: UInt32(frame.count).littleEndian, Array.init))
            data.append(contentsOf: withUnsafeBytes(of: UInt32(offset).littleEndian, Array.init))
            offset += frame.count
        }
        frames.forEach { data.append($0) }
        return data
    }

    private static func v6(first: [UInt8] = [], last: UInt8) -> [UInt8] {
        var bytes = first + [UInt8](repeating: 0, count: 16 - first.count)
        bytes[15] = last
        return bytes
    }

    private static func v6(mappedV4: [UInt8]) -> [UInt8] {
        [UInt8](repeating: 0, count: 10) + [0xFF, 0xFF] + mappedV4
    }
}

private extension SiteIconReply {
    static func page(_ html: String) -> SiteIconReply { SiteIconReply(status: 200, body: Data(html.utf8)) }
}

/// A network that answers from a table, records every resolution and
/// request, and can hold requests open to show how many run at once.
private actor StandInSiteNetwork: SiteIconNetwork {
    private(set) var requests: [String] = []
    private(set) var resolutions: [String] = []
    private(set) var active = 0
    private(set) var peak = 0
    private var replies: [String: SiteIconReply] = [:]
    private var addresses: [String: [SiteIconPolicy.Address]?] = [:]
    private var held = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    /// Requests for a home page, one per website attempt.
    var pageRequests: Int { requests.filter { URL(string: $0)?.path == "/" }.count }

    func reply(_ url: String, _ reply: SiteIconReply) { replies[url] = reply }
    func resolve(_ host: String, to addresses: [SiteIconPolicy.Address]?) { self.addresses[host] = .some(addresses) }
    func hold() { held = true }

    func release() {
        held = false
        waiters.forEach { $0.resume() }
        waiters.removeAll()
    }

    func resolve(_ host: String) async -> [SiteIconPolicy.Address]? {
        resolutions.append(host)
        if let configured = addresses[host] { return configured }
        return [.v4([93, 184, 216, 34])]
    }

    func get(_ url: URL, byteLimit: Int) async -> SiteIconReply? {
        requests.append(url.absoluteString)
        active += 1
        peak = max(peak, active)
        if held { await withCheckedContinuation { waiters.append($0) } }
        active -= 1
        return replies[url.absoluteString] ?? SiteIconReply(status: 404)
    }
}

/// A clock the cache tests move forward by hand.
private final class StandInClock: Sendable {
    private let now = LockedValue(Date(timeIntervalSince1970: 1_800_000_000))

    var read: @Sendable () -> Date { { [self] in now.withLock { $0 } } }

    func advance(days: Double) {
        now.withLock { $0.addTimeInterval(days * 24 * 60 * 60) }
    }
}
