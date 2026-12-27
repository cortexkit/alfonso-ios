import CoreFoundation
import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import os
import Testing
import UIKit
import UniformTypeIdentifiers
@testable import Alfonso

@MainActor
struct CatalogLogoTests {
    nonisolated private static let set = "catalog-browse-icon-v1"
    nonisolated private static let pinnedHash = "f68d581ed440b1aae9ecccd7e7696c3d3157c81fae0e39e9eccd073af648c73e"
    nonisolated private static let logoURL = "https://catalog.cortexkit.io/v1/connectors/icons/\(pinnedHash)"

    @Test func recordedBrowseKeepsTheRowWithAndTheRowWithoutALogo() throws {
        let fixture = try CatalogFixtures.object(Self.set, "browse-icon.json")
        let page = try CatalogBrowseDecoder.decode(CatalogFixtures.body(fixture, key: "complete"))
        #expect(page.packages.map(\.displayTitle) == ["Ink stamp · @vendor", "Plain label · @vendor"])
        #expect(page.packages.map(\.logoHash?.text) == [Self.pinnedHash, nil])
        #expect(!page.droppedRow)

        let installed = try catalogInstalledSnapshot([
            catalogLocalRow(kind: "skill", name: "@vendor/skill-logo-display-sample-art", version: "1.0.0"),
            catalogLocalRow(kind: "skill", name: "@vendor/not-in-browse", version: "1.0.0"),
        ])
        let content = CatalogListContent(browse: .init(packages: page.packages, state: .complete, isStale: false),
                                         snapshots: ["one": installed], computerKeys: ["one"])
        let installedRows = content.packages.filter { !$0.installations.isEmpty }
        #expect(installedRows.map(\.logoHash?.text) == [Self.pinnedHash, nil])
        #expect(content.logoHashes.count == 1)
    }

    @Test func pluginFacesAreReadOnceAnHourAndKeptForTheNextLaunch() async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "faces-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        func plugin(_ name: String, _ title: String, icon: Any) -> [String: Any] {
            var row = Self.row(name: name, icon: icon)
            row["kind"] = "plugin"
            row["title"] = title
            return row
        }
        let rows = [plugin("@cortexkit/plugin-linear", "Linear", icon: ["sha256": Self.pinnedHash, "url": Self.logoURL]),
                    plugin("@cortexkit/plugin-notes", "Notes", icon: NSNull()), Self.row(name: "@cortexkit/a-skill", icon: NSNull())]
        let packages = try CatalogBrowseDecoder.decode(catalogPage(rows: rows)).packages
        let reads = OSAllocatedUnfairLock(initialState: 0)
        var now = ContinuousClock.now
        let faces = CatalogPluginFaces(read: {
            // The first walk breaks off after one plugin, the second is whole.
            let count = reads.withLock { $0 += 1; return $0 }
            return count == 1 ? .init(packages: Array(packages.prefix(1)), state: .incomplete, isStale: false)
                : .init(packages: packages, state: .complete, isStale: false)
        }, file: file, now: { now })
        #expect(faces["@cortexkit/plugin-linear"] == nil && faces[nil] == nil)
        await faces.refresh()?.value
        #expect(faces["@cortexkit/plugin-linear"]?.title == "Linear" && faces["@cortexkit/plugin-notes"] == nil)
        await faces.refresh()?.value
        #expect(faces["@cortexkit/plugin-notes"] == .init(title: "Notes", logo: nil))
        #expect(faces["@cortexkit/plugin-linear"]?.logoHash?.text == Self.pinnedHash)
        #expect(faces.faces.count == 2, "only plugins")
        #expect(faces.refresh() == nil, "the list is an hour old at most")
        now += CatalogPluginFaces.readGap
        await faces.refresh()?.value
        #expect(reads.withLock { $0 } == 3)

        let next = CatalogPluginFaces(read: nil, file: file, now: { now })
        #expect(next.faces == faces.faces)
    }

    @Test func malformedIconFieldsNeverDropTheirRows() throws {
        let url = "https://example.com/not-the-catalog"
        let invalid: [Any] = [
            NSNull(), "icon.png", [], [:],
            ["sha256": Self.pinnedHash], ["sha256": Self.pinnedHash, "url": 7], ["sha256": 5, "url": url],
            ["sha256": Self.pinnedHash.uppercased(), "url": url],
            ["sha256": String(Self.pinnedHash.dropLast()), "url": url],
            ["sha256": Self.pinnedHash + "0", "url": url],
            ["sha256": String(repeating: "g", count: 64), "url": url],
        ]
        let rows = invalid.enumerated().map { index, icon in
            Self.row(name: "@vendor/bad-\(index)", icon: icon)
        }
        let page = try CatalogBrowseDecoder.decode(catalogPage(rows: rows))
        #expect(page.packages.count == invalid.count)
        #expect(page.packages.allSatisfy { $0.logoHash == nil })
        #expect(!page.droppedRow)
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
        try await withCatalogNetwork {
            let wireURL = "http://example.com/untrusted-wire-url"
            let target = "https://catalog.cortexkit.io/v1/connectors/icons/redirect-target"
            let row = Self.row(name: "@vendor/logo", icon: ["sha256": Self.pinnedHash, "url": wireURL])
            let page = try CatalogBrowseDecoder.decode(catalogPage(rows: [row]))
            let package = try #require(page.packages.first)
            let hash = try #require(package.logoHash)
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
            CatalogURLStub.install([.init(url: CatalogURLStub.browseURL(cursor: nil), body: catalogPage(rows: rows))])
            let profile = UserProfileStore(computers: { [] }, permitsWrites: false)
            let model = CatalogSessionModel(accountID: "test", profileStore: profile, readers: .init(publicClient: CatalogURLStub.client()))
            model.start()
            defer { model.stop() }
            try #require(await Self.until { model.browse != nil })

            let network = LogoReplies([.received(try Self.bytes("icon.png"))], held: true)
            defer { Task { await network.release() } }
            let store = CatalogLogoStore(source: network, directory: nil)
            let list = CatalogListPage(model: model, logoStore: store, onBack: {}, onSelection: { _ in })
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

    nonisolated private static func row(name: String, icon: Any) -> [String: Any] {
        var row = catalogRow(kind: "skill", name: name)
        row["icon"] = icon
        return row
    }

    nonisolated private static func bytes(_ file: String) throws -> Data {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/\(set)")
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
