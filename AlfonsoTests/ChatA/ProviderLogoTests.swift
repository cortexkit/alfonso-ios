import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// API-key provider ids draw their vendor's logo.
@MainActor
@Suite struct ProviderLogoTests {
    @Test func apiKeyAccountsDrawTheirVendorsLogo() throws {
        for (account, vendor) in ["anthropic-platform": "anthropic", "openai-platform": "openai"] {
            guard case let .logo(accountImage) = ProviderLogo.lookup(account) else {
                Issue.record("\(account) draws no logo")
                continue
            }
            guard case let .logo(vendorImage) = ProviderLogo.lookup(vendor) else {
                Issue.record("\(vendor)'s logo isn't bundled")
                continue
            }
            #expect(accountImage.renderingMode == .alwaysTemplate, "drawn in the text colour")
            let accountPNG = try #require(accountImage.pngData())
            let vendorPNG = try #require(vendorImage.pngData())
            #expect(accountPNG == vendorPNG, "\(account) doesn't draw \(vendor)'s logo")
        }
        // A provider with no logo still gets its letter mark.
        #expect(ProviderLogo.lookup("sakana") == .letter("S"))
    }

    /// Xcode draws each SVG of the catalog as bitmaps of its declared size. One logo that declared 12,540 points a side
    /// took every build four minutes and 26 GB of memory. `scripts/fit-logo.py` declares them small.
    @Test func everyDrawingInTheCatalogDeclaresASmallSize() throws {
        let catalog = AppStoresPlacesTestsHelpers.root.appendingPathComponent("Alfonso/Resources/Assets.xcassets")
        let drawings = try #require(FileManager.default.enumerator(at: catalog, includingPropertiesForKeys: nil))
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "svg" }
        #expect(drawings.count > 200, "the scan didn't reach the catalog")
        for url in drawings {
            let name = url.deletingLastPathComponent().lastPathComponent
            let root = try #require(try String(contentsOf: url, encoding: .utf8).firstMatch(of: /<svg\b[^>]*>/), "\(name)").output
            for side in [/\swidth="([0-9.]+)"/, /\sheight="([0-9.]+)"/] {
                let points = try #require(root.firstMatch(of: side)?.output.1, "\(name) declares no size")
                #expect(try #require(Double(points)) <= 200, "\(name) is \(points) points large")
            }
        }
    }
}
