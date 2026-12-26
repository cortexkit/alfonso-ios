import Foundation
import Testing
import UIKit
import WebKit
@testable import Alfonso

/// Review pictures of the Artifacts tab over prefrontal's `list-default`
/// sample, on a phone and an iPad, and of a listed HTML artifact opened on its
/// page. Written only when `MOCK_RENDER_DIR` names a folder (`TestRenders`);
/// the drawing is still checked either way.
@MainActor
@Suite(.serialized)
struct ArtifactsTabRenderTests {
    /// The agent's computer, for the tab's two lists: no reviews, and the
    /// sampled artifact list.
    private actor ListComputer: ManagementClient {
        let artifacts: Data

        init() throws {
            let sample = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
                .appendingPathComponent("Fixtures/artifacts-list-v1/list-default.json")
            let object = try JSONSerialization.jsonObject(with: Data(contentsOf: sample)) as? [String: Any]
            let reply = try JSONSerialization.data(withJSONObject: object?["reply"] as Any)
            let decoded = try FedManagementClient.decodeReply(body: reply, method: FedOperation.artifactListForUser.rawValue)
            // The samples were made in 1970; the picture shows them made two
            // hours and two days ago, so their ages read as they would.
            var page = try JSONSerialization.jsonObject(with: decoded) as? [String: Any] ?? [:]
            let now = Int64(Date().timeIntervalSince1970 * 1_000)
            page["items"] = (page["items"] as? [[String: Any]] ?? []).enumerated().map { index, item in
                var item = item
                item["createdAt"] = now - (index == 0 ? 7_200_000 : 172_800_000)
                return item
            }
            artifacts = try JSONSerialization.data(withJSONObject: page)
        }

        func call(method: String, params: [String: any Sendable]) async throws -> Data {
            switch method {
            case FedOperation.reviewList.rawValue: Data(#"{"reviews": [], "nextCursor": null}"#.utf8)
            case FedOperation.artifactListForUser.rawValue: artifacts
            default: throw ManagementCallError(message: "No fixture reply for \(method)")
            }
        }
    }

    @Test(arguments: [("iphone", CGFloat(402), CGFloat(874)), ("ipad", CGFloat(820), CGFloat(1180))])
    func theTabShowsEachFileOnce(device: String, width: CGFloat, height: CGFloat) async throws {
        let source = try await BoardUITestComputer(lanes: [], fallback: try ListComputer()).source()
        await source.artifacts.refresh()
        #expect(source.artifacts.rows.map(\.title) == ["report.html", "notes.html"])
        let suite = "artifacts-tab-render-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(AgentPageTab.artifacts.rawValue, forKey: AgentPageTab.storageKey)
        let page = AgentBoardPageController(source: source, defaults: defaults, openAsk: { _ in }, openConsent: { _ in })
        page.overrideUserInterfaceStyle = .light
        let window = try await BoardUITestComputer.show(page, width: width, height: height)
        defer { window.isHidden = true }
        try #require(await WatchTestSupport.eventually {
            page.rowIDs.contains(.artifact("artifact:art_00000000000000a3"))
        })
        #expect(page.rowIDs.contains(.artifact("artifact:art_00000000000000a1")))
        page.collectionView.layoutIfNeeded()
        guard let folder = try TestRenders.folder("artifacts-tab") else { return }
        try UIKitComparison.capture(window).png.write(to: folder.appendingPathComponent("tab-\(device)-light.png"))
    }

    /// A listed HTML artifact opened as the tab opens it: read, then shown on
    /// its page, with the line naming the stylesheet its source couldn't give.
    @Test(arguments: ["ready", "refused"])
    func anOpenedListedPage(state: String) async throws {
        let html = "<!doctype html><meta name='viewport' content='width=device-width'><h1>Release notes</h1><p>Everything shipped on time.</p>"
        let bytes = Data(html.utf8)
        var manifest = try #require(try JSONSerialization.jsonObject(
            with: PageStandIn.manifestJSON(network: "no")) as? [String: Any])
        manifest["files"] = ["index.html": [
            "artifact": "art_entry01", "sha256": PageStandIn.sha256(bytes), "size": bytes.count, "mime": "text/html",
        ]]
        manifest["omitted"] = [["path": "style.css", "reason": "source_missing"]]
        let reply = try JSONSerialization.data(withJSONObject: [
            "bundle": "art_manifest01", "entry": "index.html", "files": 1, "bytes": bytes.count,
            "omitted": [["path": "style.css", "reason": "source_missing"]], "reused": false,
        ] as [String: Any])
        let client = PageArtifactClient(artifacts: [
            "art_00000000000000a1": bytes, "art_entry01": bytes,
            "art_manifest01": try JSONSerialization.data(withJSONObject: manifest),
        ])
        client.update {
            $0.pageBundleResult = state == "ready" ? .success(reply)
                : .failure(ManagementCallError(message: "refused", code: "artifact_not_found"))
        }
        let scope = ChatLinkScope(client: client, links: ChatLinks())
        scope.computerName = "Studio"
        var summary = ArtifactSummary(id: "art_00000000000000a1", title: "notes.html", kind: "file",
                                      mime: "text/html", byteCount: bytes.count, url: nil)
        summary.opensAsListedPage = true
        let model = ChatDocumentReaderModel(document: .artifact(summary), scope: scope)
        let reader = DocumentReaderPage(model: model, close: {})
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        window.overrideUserInterfaceStyle = .light
        window.rootViewController = reader
        window.makeKeyAndVisible()
        defer { window.isHidden = true; model.page?.close() }
        try #require(await pageEventually(timeout: .seconds(10)) {
            guard let page = model.page else { return false }
            return page.phase != .idle && page.phase != .preparing
        })
        let page = try #require(model.page)
        #expect(page.mode == .page)
        if state == "ready" {
            #expect(page.phase == .ready)
            #expect(page.omittedLine == "style.css was left out: the page's original file can't be found.")
        } else {
            #expect(page.phase == .refused("Studio doesn't have this file anymore."))
        }
        // Gives WebKit a moment to draw the page before the picture.
        try await Task.sleep(for: .milliseconds(1_500))
        window.layoutIfNeeded()
        guard let folder = try TestRenders.folder("artifacts-tab") else { return }
        try UIKitComparison.capture(window).png.write(to: folder.appendingPathComponent("page-\(state)-iphone-light.png"))
        // The window capture leaves WebKit's layer out, so the page itself is
        // saved as WebKit draws it.
        func webView(in view: UIView) -> WKWebView? {
            view as? WKWebView ?? view.subviews.lazy.compactMap(webView).first
        }
        if let web = webView(in: window), let image = try? await web.takeSnapshot(configuration: nil),
           let png = image.pngData() {
            try png.write(to: folder.appendingPathComponent("page-\(state)-iphone-light-web.png"))
        }
    }
}
