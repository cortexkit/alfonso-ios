import Foundation
import Testing
import UIKit
import WebKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Pages shown by WebKit itself, to test what depends on when and how it asks
/// the page's delegate.
@MainActor @Suite(.serialized)
struct PageInUseTests {
    private static let report = """
        <!doctype html><meta name="viewport" content="width=device-width"><title>Report</title>
        <a id="contents" href="#costs">Costs</a><a id="top" href="#">Top</a><a id="other" href="other.html#costs">Other</a>
        <form id="form" method="post" action="#costs"></form>
        <p>Text without a colour or a ground of its own.</p>
        <div style="height: 3000px"></div><h2 id="costs">Costs</h2><div style="height: 3000px"></div>
        """

    private func shown(network: String = "unknown", style: UIUserInterfaceStyle = .light,
                       _ body: (PageWebView, UIWindow) async throws -> Void) async throws {
        let html = Data(Self.report.utf8)
        let manifest = try PageManifest.decode(Data(#"""
            {"entry": "index.html", "files": {"index.html": {"artifact": "art_entry01", "sha256": "\#(PageStandIn.sha256(html))",
             "size": \#(html.count), "mime": "text/html"}}, "omitted": [], "network": "\#(network)",
             "agent": "a", "session": {"harness": "h", "session": "s"}, "created_at_ms": 1, "version": 1}
            """#.utf8))
        let loader = PageResourceLoader(manifest: manifest, client: PageArtifactClient(artifacts: ["art_entry01": html]))
        let page = PageWebView(loader: loader, allowsScripts: manifest.allowsNetwork, lockdown: true,
                               offerAddress: { _ in }, stopped: {})
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 700)
        window.overrideUserInterfaceStyle = style
        let root = UIViewController()
        root.view.backgroundColor = AgentPagePalette.UIColors.paper
        window.rootViewController = root
        window.makeKeyAndVisible()
        page.view.frame = window.bounds
        root.view.addSubview(page.view)
        defer { page.stop(); window.isHidden = true; window.rootViewController = nil }
        try #require(await WatchTestSupport.eventually(seconds: 60) { !page.view.isLoading && page.view.title == "Report" })
        try await body(page, window)
    }

    private func scroll(_ page: PageWebView) async throws -> Double {
        try #require(try await page.view.evaluateJavaScript("window.scrollY") as? Double)
    }

    /// A link in a table of contents moves to its part, with the page's own
    /// scripts on or off.
    @Test(arguments: ["unknown", "no"])
    func aLinkWithinThePageGoesToItsPart(network: String) async throws {
        try await shown(network: network) { page, _ in
            #expect(try await scroll(page) == 0)
            _ = try await page.view.evaluateJavaScript("document.getElementById('contents').click()")
            var reached = 0.0
            for _ in 0..<100 where reached < 1000 {
                try await Task.sleep(for: .milliseconds(20))
                reached = try await scroll(page)
            }
            #expect(reached > 2900 && reached < 3300, "scrolled to \(reached)")
        }
    }

    /// What only looks like a jump leaves the page where it is.
    @Test func aFormAndAnotherFileStayRefused() async throws {
        try await shown { page, _ in
            _ = try await page.view.evaluateJavaScript("window.mark = 1")
            for script in ["document.getElementById('form').submit()", "document.getElementById('other').click()",
                           "location.reload()"] {
                _ = try await page.view.evaluateJavaScript(script)
                try await Task.sleep(for: .milliseconds(300))
                #expect(try await page.view.evaluateJavaScript("window.mark") as? Int == 1, "\(script) loaded something")
            }
            #expect(try await scroll(page) == 0)
        }
    }

    /// A page that sets no colours is written for black text on white, and
    /// stays readable in dark mode.
    @Test func aPageWithoutAGroundIsWhiteInDarkModeToo() async throws {
        try await shown(style: .dark) { page, window in
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            var image = UIImage()
            var ground: [UInt8] = []
            // The page draws in a process of its own, some time after it has loaded.
            let isWhite = await WatchTestSupport.eventually(seconds: 20) {
                image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
                    window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
                }
                ground = Self.color(of: image, at: CGPoint(x: 200, y: 500))
                return ground.count == 4 && ground[0] > 240 && ground[1] > 240 && ground[2] > 240
            }
            if let folder = try TestRenders.folder("page-in-use") {
                try image.pngData()?.write(to: folder.appendingPathComponent("no-ground-dark.png"))
            }
            #expect(isWhite, "the ground is \(ground)")
        }
    }

    private static func color(of image: UIImage, at point: CGPoint) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: 4)
        guard let pixel = image.cgImage?.cropping(to: CGRect(origin: point, size: CGSize(width: 1, height: 1))),
              let context = CGContext(data: &bytes, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return [] }
        context.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return bytes
    }
}
