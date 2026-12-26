import Testing
import UIKit
@testable import Alfonso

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
}
