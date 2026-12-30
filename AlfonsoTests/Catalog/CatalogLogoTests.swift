import CoreFoundation
import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import os
import SignedKit
import Testing
import UIKit
import UniformTypeIdentifiers
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor
struct CatalogLogoTests {
    nonisolated private static let set = "catalog-browse-category-v1"
    nonisolated private static let pinnedHash = "f68d581ed440b1aae9ecccd7e7696c3d3157c81fae0e39e9eccd073af648c73e"
    nonisolated private static let logoURL = "https://catalog.cortexkit.io/v1/connectors/icons/\(pinnedHash)"

    @Test func recordedBrowseKeepsTheRowWithAndTheRowWithoutALogo() async throws {
        let fixture = try CatalogFixtures.object(Self.set, "browse-icon.json")
        let body = try CatalogFixtures.body(fixture, key: "complete")
        let driver = try await withListing(body, count: 2)
        defer { driver.stop() }
        let rows = try #require(driver.list?.rows)
        #expect(rows.map(\.picture) == [Self.pinnedHash, nil])
        let text = CatalogText(layout: .init(width: 350, category: .large, scale: 3))
        #expect(rows.map { text.string($0.title) } == ["Ink stamp", "Plain label"])
    }

    @Test func drawingTheInstalledPackageKeepsItsRegistryLogo() async throws {
        let fixture = try CatalogFixtures.object(Self.set, "browse-icon.json")
        let listing = try CatalogFixtures.body(fixture, key: "complete")
        let key = CatalogRules.PackageKey(kind: "skill", name: "@vendor/skill-logo-display-sample-art")
        let reply = try #require(PretendCatalog.object(PretendCatalog.installed(4))["result"] as? [String: Any])
        let rows = try #require(reply["packages"] as? [[String: Any]])
        var pinned = rows[0]
        pinned["kind"] = key.kind
        pinned["name"] = key.name
        let installed = catalogData(["result": ["packages": [pinned]]])
        let hands = try PretendCatalog(fetch: { _ in .answer(status: 200, body: listing) }, read: { ask, _ in
            ask.operation == .installed ? .answer(body: installed) : .noAnswer
        })
        let driver = hands.driver(computers: [PretendCatalog.place(.init())])
        defer { driver.stop() }
        driver.appears()
        driver.opens(key)
        try await readTestProgress("The package did not show its computer and logo") {
            guard case let .page(page) = driver.package(key) else { return false }
            return page.computers.count == 1 && page.picture != nil
        }
        #expect(driver.picture(of: key) == Self.pinnedHash)
        driver.look(filter: .plugins)
        #expect(driver.list?.rows.isEmpty == true && driver.picture(of: key) == Self.pinnedHash)
    }

    @Test func onlyThePinnedPNGIsAccepted() throws {
        let hash = try #require(CatalogLogoHash(Self.pinnedHash))
        let correct = try Self.bytes("icon.png")
        let wrong = try Self.bytes("icon-wrong-bytes.png")
        let decoded = try #require(CatalogLogoImage.decode(correct, matching: hash))
        #expect(decoded.width == 96 && decoded.height == 96)
        #expect(CatalogLogoImage.decode(wrong, matching: hash) == nil)
        let wrongHash = try Self.hash(wrong)
        #expect(CatalogLogoImage.decode(wrong, matching: wrongHash) != nil)
    }

    @Test func wrongSizeAnimatedAndCutOffPNGsAreRefusedEvenWithTheirOwnDigest() throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let wrongSize = UIGraphicsImageRenderer(size: CGSize(width: 511, height: 512), format: format).pngData { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 511, height: 512))
        }
        let correct = try Self.bytes("icon.png")
        let other = try Self.bytes("icon-wrong-bytes.png")
        let animated = try Self.animatedPNG(frames: [correct, other])
        let cutOff = Data(correct.dropLast(12))
        for data in [wrongSize, animated, cutOff] {
            let hash = try Self.hash(data)
            #expect(CatalogLogoImage.decode(data, matching: hash) == nil)
        }
    }

    @Test func aSquareTileGetsRoundCornersAndATransparentLogoGetsNoBackground() throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        func alphas(inset: CGFloat) throws -> (corner: UInt8, edge: UInt8, center: UInt8) {
            let bounds = CGRect(x: 0, y: 0, width: 512, height: 512)
            let data = UIGraphicsImageRenderer(size: bounds.size, format: format).pngData { context in
                UIColor.white.setFill()
                context.fill(bounds.insetBy(dx: inset, dy: inset))
            }
            let image = try #require(CatalogLogoImage.decode(data, matching: Self.hash(data)))
            let edge = image.width
            #expect(edge == CatalogLogoImage.thumbnailEdge && image.height == edge)
            var pixels = [UInt8](repeating: 0, count: edge * edge)
            let context = try #require(CGContext(data: &pixels, width: edge, height: edge, bitsPerComponent: 8, bytesPerRow: edge,
                                                 space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue))
            context.draw(image, in: CGRect(x: 0, y: 0, width: edge, height: edge))
            return (pixels[edge + 1], pixels[edge / 2], pixels[edge * edge / 2 + edge / 2])
        }
        let tile = try alphas(inset: 0)
        #expect(tile == (corner: 0, edge: 255, center: 255))
        let mark = try alphas(inset: 128)
        #expect(mark == (corner: 0, edge: 0, center: 255))
    }

    @Test func oversizedResponseIsRefusedWithOrWithoutDeclaredLength() async throws {
        try await withCatalogNetwork {
            let hash = try #require(CatalogLogoHash(Self.pinnedHash))
            let bytes = Data(count: 262_145)
            for headers in [["Content-Length": "262145"], [:]] {
                CatalogURLStub.install([.init(url: Self.logoURL, headers: headers, body: bytes)])
                let network = CatalogLogoNetwork(configuration: CatalogURLStub.configuration())
                guard case .refused = await network.download(hash) else {
                    Issue.record("Expected the oversized response to be refused")
                    continue
                }
                #expect(CatalogURLStub.sent().map(\.url) == [Self.logoURL])
            }
        }
    }

    @Test func redirectIsNotFollowedAndWireURLIsNotRequested() async throws {
        try await withCatalogNetwork { @MainActor in
            let wireURL = "http://example.com/untrusted-wire-url"
            let target = "https://catalog.cortexkit.io/v1/connectors/icons/redirect-target"
            let row = Self.row(name: "@vendor/logo", icon: ["sha256": Self.pinnedHash, "url": wireURL])
            let driver = try await withListing(catalogPage(rows: [row]), count: 1)
            defer { driver.stop() }
            let picture = try #require(driver.list?.rows.first?.picture)
            let hash = try #require(CatalogLogoHash(picture))
            CatalogURLStub.install([
                .init(url: Self.logoURL, status: 302, headers: ["Location": target], body: Data()),
                .init(url: target, body: try Self.bytes("icon.png")),
            ])
            let network = CatalogLogoNetwork(configuration: CatalogURLStub.configuration())
            guard case .refused = await network.download(hash) else {
                Issue.record("Expected the redirect to be refused")
                return
            }
            #expect(CatalogURLStub.sent().map(\.url) == [Self.logoURL])
            #expect(CatalogURLStub.forbiddenRequestCount() == 0)
        }
    }

    @Test func aRefusalIsRememberedButANetworkFailureCanRetry() async throws {
        let hash = try #require(CatalogLogoHash(Self.pinnedHash))
        let correct = try Self.bytes("icon.png")
        let wrong = try Self.bytes("icon-wrong-bytes.png")
        let mismatch = LogoReplies([.received(wrong), .received(correct)])
        let refusingStore = CatalogLogoStore(source: mismatch, directory: nil)
        #expect(await refusingStore.image(for: hash) == nil)
        #expect(await refusingStore.image(for: hash) == nil)
        #expect(await mismatch.requests == [hash])

        let retry = LogoReplies([.unavailable, .received(correct)])
        let retryingStore = CatalogLogoStore(source: retry, directory: nil)
        #expect(await retryingStore.image(for: hash) == nil)
        #expect(await retryingStore.image(for: hash) != nil)
        #expect(await retry.requests == [hash, hash])
    }

    @Test func aChangedDiskFileIsRejectedAndFetchedAgain() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("CatalogLogos-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let hash = try #require(CatalogLogoHash(Self.pinnedHash))
        let correct = try Self.bytes("icon.png")
        let wrong = try Self.bytes("icon-wrong-bytes.png")
        let initial = LogoReplies([.received(correct)])
        #expect(await CatalogLogoStore(source: initial, directory: directory).image(for: hash) != nil)

        let reopened = LogoReplies([.received(correct)])
        #expect(await CatalogLogoStore(source: reopened, directory: directory).image(for: hash) != nil)
        #expect(await reopened.requests.isEmpty)

        let file = directory.appendingPathComponent("\(hash.text).png")
        try wrong.write(to: file)
        #expect(await CatalogLogoStore(source: reopened, directory: directory).image(for: hash) != nil)
        #expect(await reopened.requests == [hash])
        #expect(try Data(contentsOf: file) == correct)
    }

    @Test func twoCatalogRowsShareOneRequestAndKeepEveryFrameWhenTheLogoArrives() async throws {
        try await withCatalogNetwork { @MainActor in
            let hash = try #require(CatalogLogoHash(Self.pinnedHash))
            let icon = ["sha256": hash.text, "url": Self.logoURL]
            let rows = [Self.row(name: "@vendor/one", icon: icon), Self.row(name: "@vendor/two", icon: icon)]
            let profile = UserProfileStore(computers: { [] }, permitsWrites: false)
            let driver = try await withListing(catalogPage(rows: rows), count: rows.count)
            defer { driver.stop() }
            let directory = CatalogDirectoryModel(reader: .init(client: CatalogURLStub.client()), profile: profile)

            let network = LogoReplies([.received(try Self.bytes("icon.png"))], held: true)
            defer { Task { await network.release() } }
            let store = CatalogLogoStore(source: network, directory: nil)
            let list = CatalogListPage(driver: driver, directory: directory, logoStore: store, onBack: {})
            list.loadViewIfNeeded()
            let rowsBox = try #require(list.render(width: 350, category: .large).last)
            let view = rowsBox.make()
            view.frame = CGRect(origin: .zero, size: rowsBox.size)
            let symbolSize = MenuBox.icon("book", size: 17).size
            let marks = Self.descendants(of: view).compactMap { $0 as? UIImageView }
                .filter { $0.image?.isSymbolImage == true && $0.bounds.size == symbolSize }
            try #require(marks.count == 2)
            #expect(marks.allSatisfy { !$0.isAccessibilityElement && $0.accessibilityElementsHidden })

            let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 350, height: 600))
            window.addSubview(view)
            defer { view.removeFromSuperview() }
            view.layoutIfNeeded()
            let before = Self.descendants(of: view).map(\.frame)
            try #require(await Self.until { await network.requests.count == 1 })
            #expect(marks.allSatisfy { $0.image?.isSymbolImage == true })
            await network.release()
            try #require(await Self.until { marks.allSatisfy { $0.image?.isSymbolImage == false } })
            view.layoutIfNeeded()
            #expect(Self.descendants(of: view).map(\.frame) == before)
            #expect(view.frame.height == rowsBox.size.height)
            #expect(await network.requests == [hash])
        }
    }

    private func withListing(_ body: Data, count: Int) async throws -> CatalogDriver {
        let hands = try PretendCatalog(fetch: { _ in .answer(status: 200, body: body) }, read: { _, _ in .noAnswer })
        let driver = hands.driver(computers: [])
        driver.appears()
        try await readTestProgress("The Catalog rows did not arrive") { driver.list?.rows.count == count }
        return driver
    }

    nonisolated private static func row(name: String, icon: Any) -> [String: Any] {
        var row = catalogRow(kind: "skill", name: name)
        row["icon"] = icon
        return row
    }

    nonisolated private static func bytes(_ file: String) throws -> Data {
        let folder = TestFolders.fixtures.appendingPathComponent("\(set)")
        return try Data(contentsOf: folder.appendingPathComponent(file))
    }

    private static func hash(_ bytes: Data) throws -> CatalogLogoHash {
        try #require(CatalogLogoHash(SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()))
    }

    private static func animatedPNG(frames: [Data]) throws -> Data {
        let output = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, frames.count, nil))
        CGImageDestinationSetProperties(destination, [kCGImagePropertyPNGDictionary: [kCGImagePropertyAPNGLoopCount: 0]] as CFDictionary)
        for data in frames {
            let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
            let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
            CGImageDestinationAddImage(destination, image, [kCGImagePropertyPNGDictionary: [kCGImagePropertyAPNGDelayTime: 0.1]] as CFDictionary)
        }
        try #require(CGImageDestinationFinalize(destination))
        let data = output as Data
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        try #require(CGImageSourceGetCount(source) == frames.count)
        return data
    }

    private static func descendants(of view: UIView) -> [UIView] {
        [view] + view.subviews.flatMap { descendants(of: $0) }
    }

    private static func until(_ condition: @MainActor () async -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(30)
        while ContinuousClock.now < deadline, !Task.isCancelled {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return false
    }
}

private actor LogoReplies: CatalogLogoSource {
    private var replies: [CatalogLogoDownload]
    private var held: Bool
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private(set) var requests: [CatalogLogoHash] = []

    init(_ replies: [CatalogLogoDownload], held: Bool = false) {
        self.replies = replies
        self.held = held
    }

    func download(_ hash: CatalogLogoHash) async -> CatalogLogoDownload {
        requests.append(hash)
        if held { await withCheckedContinuation { waiters.append($0) } }
        return replies.isEmpty ? .unavailable : replies.removeFirst()
    }

    func release() {
        held = false
        for waiter in waiters { waiter.resume() }
        waiters.removeAll()
    }
}
