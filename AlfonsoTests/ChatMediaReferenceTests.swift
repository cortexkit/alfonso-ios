import AVFoundation
import AVKit
import Network
import Synchronization
import Testing
import UIKit
import WebKit
@testable import Alfonso

@MainActor @Suite(.serialized)
struct ChatMediaReferenceTests {
    private static let references = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/uikit-port/chat-media")
    private static let artifacts = UIKitComparison.ReviewArtifacts(area: "chat-media").folder

    private enum State: String, CaseIterable {
        case image, imageZoomed, imagePreview
        case loading, markdown, longMarkdown, plain, columnar, source, sourceWindow, documentImage, reviewMarkdown, reviewSource
        case undecodableText, undecodableImage, unknown, refused, failed
        case htmlSource, htmlPreparing, htmlOffline, htmlLockedDown, htmlFull, htmlPhoneLocked, htmlRefused, htmlFailed, htmlStopped
        case confirmAddress, confirmRunFully
        case videoChecking, videoPlaying, videoWriting, videoRefused, videoFailed

        var usesDynamicType: Bool {
            rawValue.hasPrefix("html") || rawValue.hasPrefix("confirm") || self == .imagePreview
        }

        var isConfirmation: Bool { self == .confirmAddress || self == .confirmRunFully }
    }

    @Test func mediaAccessibilityAndRenderMatrix() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = try #require(scene.keyWindow)
        let size = scene.effectiveGeometry.coordinateSpace.bounds.size
        let geometry = "\(Int(size.width))x\(Int(size.height))"
        try #require(["402x874", "820x1180", "1180x820"].contains(geometry))
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size)
        defer { window.isHidden = true; window.rootViewController = nil; previous.makeKey() }

        let before = UIKitComparison.ReviewArtifacts(folder: Self.artifacts.appendingPathComponent("before"))
        let after = UIKitComparison.ReviewArtifacts(folder: Self.artifacts.appendingPathComponent("after"))
        let exports = ProcessInfo.processInfo.environment["ALFONSO_CHAT_MEDIA_CAPTURE"] == "after"
        let environment = ProcessInfo.processInfo.environment
        let selected = environment["ALFONSO_CHAT_MEDIA_STATES"]?.split(separator: ",").map(String.init)
        let states = State.allCases.filter { selected?.contains($0.rawValue) ?? true }
        try #require(!states.isEmpty)
        let categories: [UIContentSizeCategory] = switch environment["ALFONSO_CHAT_MEDIA_TEXT_SIZE"] {
        case "large": [.large]
        case "axl": [.accessibilityExtraLarge]
        case "max": [.accessibilityExtraExtraExtraLarge]
        default: [.large, .accessibilityExtraLarge, .accessibilityExtraExtraExtraLarge]
        }
        let movie = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).mp4")
        let movieBytes = try await VideoPlayerTests.movie(fileType: .mp4)
        try movieBytes.write(to: movie)
        defer { try? FileManager.default.removeItem(at: movie) }
        let darkAndLight: [UIUserInterfaceStyle] = [.light, .dark]
        for style in darkAndLight {
            window.overrideUserInterfaceStyle = style
            let theme = style == .light ? "light" : "dark"
            for category in categories {
                window.traitOverrides.preferredContentSizeCategory = category
                for state in states where category == .large || (category == .accessibilityExtraLarge && state.usesDynamicType)
                    || (category == .accessibilityExtraExtraExtraLarge && state.isConfirmation) {
                    let surface = try await surface(for: state, movie: movie)
                    window.rootViewController = surface.controller
                    window.makeKeyAndVisible()
                    window.layoutIfNeeded()
                    surface.present?()
                    if let viewer = surface.controller as? TranscriptImageViewerViewController, state == .imageZoomed {
                        viewer.scrollView.setZoomScale(2, animated: false)
                    }
                    let delay = state.rawValue.hasPrefix("confirm") ? 1250
                        : state.rawValue.hasPrefix("html") || state == .videoPlaying ? 1000 : 400
                    try await Task.sleep(for: .milliseconds(delay))
                    // While a sheet still comes in, it takes no tap.
                    if state.isConfirmation {
                        try #require(await WatchTestSupport.eventually { surface.controller.presentedViewController?.isBeingPresented == false })
                    }
                    window.layoutIfNeeded()
                    // A page of text is laid out off the main thread.
                    if state == .markdown {
                        try #require(await WatchTestSupport.eventually { UIKitComparison.accessibility(in: window).count > 5 })
                        try #require(await WatchTestSupport.stands(window))
                    }
                    let suffix = category == .large ? "" : category == .accessibilityExtraLarge ? "-axl" : "-max"
                    let stem = "chat-media-\(state.rawValue)-\(geometry)-\(theme)\(suffix)"
                    if state == .videoPlaying {
                        // The system's player comes once the movie's start has been read, which takes up to half a minute on a slow machine.
                        try #require(await WatchTestSupport.eventually(seconds: 90) {
                            surface.controller.children.contains { $0 is AVPlayerViewController }
                        })
                        try await Task.sleep(for: .milliseconds(600))
                        window.layoutIfNeeded()
                        let player = try #require(surface.controller.children.compactMap { $0 as? AVPlayerViewController }.first)
                        #expect(player.showsPlaybackControls && player.player != nil)
                    }
                    let capture = try exports ? UIKitComparison.capture(window) : nil
                    if let capture {
                        try capture.writeAccessibility(to: after.folder, named: stem)
                        try after.writeReferencePNG(capture.png, named: stem)
                    }
                    let review = UIKitComparison.ReviewArtifacts(folder: Self.artifacts.appendingPathComponent("diff"),
                        referencePNGFolder: exports ? before.folder : nil)
                    let differences = try UIKitComparison.compare(window, referenceIn: Self.references, named: stem, review: review, capture: capture,
                        select: { comparisonElements($0, state: state, viewport: window.bounds) })
                    #expect(differences.isEmpty, "\(stem): \(differences.prefix(6).map { String($0.prefix(160)) }.joined(separator: "; "))")
                    checkTaps(window: window, root: surface.controller.presentedViewController ?? surface.controller, stem: stem)
                    if state.isConfirmation {
                        let sheet = try #require(surface.controller.presentedViewController)
                        try checkConfirmationButtons(in: sheet, action: state == .confirmRunFully ? "Run fully" : "Open", category: category)
                    }
                    if surface.present != nil {
                        await withCheckedContinuation { continuation in
                            surface.controller.dismiss(animated: false) { continuation.resume() }
                        }
                    }
                    surface.cleanup()
                }
            }
        }
    }

    private func comparisonElements(_ elements: [UIKitComparison.Element], state: State, viewport: CGRect) -> [UIKitComparison.Element] {
        switch state {
        case .longMarkdown:
            // Outside the realized viewport, rows become accessible as the reader scrolls to them.
            return elements.filter { ($0.frame?.midY ?? 0) < viewport.maxY }.enumerated().map { index, entry in
                var element = entry
                element.readingOrder = index
                return element
            }
        case .videoPlaying:
            // AVKit's generic surface can say either “Media” or “Video”; the reader supplies neither label.
            return elements.map { entry in
                var element = entry
                if element.label == "Media", element.traits == 0, element.frame?.width == viewport.width {
                    element.label = "Video"
                }
                return element
            }
        default: return elements
        }
    }

    @Test func unchangedInputDoesNotReconfigureMedia() async throws {
        try await inWindow { window in
            let movie = URL(fileURLWithPath: "/unused.mp4")
            let image = try await surface(for: .image, movie: movie)
            let viewer = try #require(image.controller as? TranscriptImageViewerViewController)
            window.rootViewController = viewer
            window.layoutIfNeeded()
            let imageCount = viewer.imagesInstalled, layouts = viewer.viewportLayouts
            #expect(imageCount > 0 && layouts > 0)
            viewer.view.setNeedsLayout()
            viewer.view.layoutIfNeeded()
            #expect(viewer.imagesInstalled == imageCount && viewer.viewportLayouts == layouts)

            let html = try await htmlSurface(for: .htmlLockedDown)
            defer { html.cleanup() }
            let reader = try #require(html.controller as? DocumentReaderPage)
            window.rootViewController = reader
            window.layoutIfNeeded()
            let page = try #require(reader.bodyController as? PageContentController)
            let mounted = reader.surfacesReconfigured, configured = page.surfacesReconfigured
            #expect(mounted > 0 && configured > 0)
            reader.refresh()
            page.refresh()
            window.layoutIfNeeded()
            #expect(reader.surfacesReconfigured == mounted && page.surfacesReconfigured == configured)

            let video = try await surface(for: .videoChecking, movie: movie)
            let player = try #require(video.controller as? VideoPlayerPage)
            window.rootViewController = player
            window.layoutIfNeeded()
            let videoSurfaces = player.surfacesReconfigured
            #expect(videoSurfaces > 0)
            player.refresh()
            #expect(player.surfacesReconfigured == videoSurfaces)
        }
    }

    @Test func sourceAndVirtualMarkdownRemainReachableByAccessibilityScroll() async throws {
        try await inWindow { window in
            let text = (1...600).map { "Harbour source line \($0)" }.joined(separator: "\n")
            let reader = DocumentReaderPage(title: "Harbour.txt", mime: "text/plain", digest: "Text", noun: "file",
                reading: .source(text, line: 100))
            window.rootViewController = reader
            window.layoutIfNeeded()
            let scroll = try #require(reader.bodyView as? AskAttachmentLiteralScroll)
            let block = try #require(scroll.subviews.compactMap { $0 as? UITextView }.first)
            #expect(block.accessibilityLabel == text)
            #expect(block.accessibilityFrame.height > window.bounds.height * 3)
            #expect(block.accessibilityFrame.minY < 0)
            #expect(scroll.convert(scroll.bounds, to: window).maxY == window.bounds.maxY)
            let initial = scroll.contentOffset.y
            #expect(scroll.accessibilityScroll(.down))
            #expect(await pageEventually { scroll.contentOffset.y > initial })

            let markdown = String(decoding: ChatMediaLaunchFixture.documentBytes(), as: UTF8.self) + "\n\nLast report line."
            let report = DocumentReaderPage(title: "Harbour.md", mime: "text/markdown", digest: "Markdown", noun: "file",
                reading: .markdown(markdown))
            window.rootViewController = report
            window.layoutIfNeeded()
            let prose = try #require(report.bodyView as? AskAttachmentMarkdownScroll)
            try #require(await pageEventually { prose.contentSize.height > 4_000 })
            #expect(!UIKitComparison.accessibility(in: window).contains { $0.label == "Last report line." })
            #expect(prose.accessibilityScroll(.down))
            #expect(await pageEventually { prose.contentOffset.y > 0 })
            prose.setContentOffset(CGPoint(x: 0, y: prose.contentSize.height + prose.adjustedContentInset.bottom - prose.bounds.height), animated: false)
            prose.setNeedsLayout()
            prose.layoutIfNeeded()
            #expect(UIKitComparison.accessibility(in: window).contains { $0.label == "Last report line." })
        }
    }

    @Test func htmlConfirmationRetainsRestrictionsUntilConfirmed() async throws {
        try await inWindow { window in
            let client = PageArtifactClient()
            client.update { $0.artifacts["art_manifest01"] = PageStandIn.manifestJSON(network: "yes") }
            let domain = "PageConfirmation-\(UUID())"
            let defaults = try #require(UserDefaults(suiteName: domain))
            defer { defaults.removePersistentDomain(forName: domain) }
            let model = PageViewModel(path: "/harbour/report.html", session: .init(harness: "opencode", session: "harbour"),
                client: client, runFully: PageRunFullyStore(defaults: defaults), phoneLockedDown: false)
            defer { model.close() }
            model.showPage()
            try #require(await pageEventually { model.phase == .ready })
            var opened: [URL] = []
            let page = PageContentController(model: model, openAddress: { opened.append($0) })
            window.rootViewController = page
            window.layoutIfNeeded()
            let web = try #require(page.view.subviews.compactMap { $0 as? WKWebView }.first)
            try #require(await pageEventually { web.url?.scheme == PageResourceLoader.scheme })
            let entry = web.url
            let target = try #require(PageAddressTarget(url: URL(string: "https://example.com/harbour")!))

            let run = try button("Run fully", in: page.view)
            run.sendActions(for: .touchUpInside)
            let runSheet = try #require(page.presentedViewController as? PageConfirmationController)
            #expect(!model.runsFully && web.configuration.defaultWebpagePreferences.isLockdownModeEnabled)
            try await cancel(runSheet, from: page)
            #expect(!model.runsFully && web.url == entry)
            #expect(page.view.subviews.contains { $0 === web })

            page.offerAddress(target)
            let addressSheet = try #require(page.presentedViewController as? PageConfirmationController)
            page.offerAddress(try #require(PageAddressTarget(url: URL(string: "https://example.org/other")!)))
            #expect(page.presentedViewController === addressSheet)
            #expect(opened.isEmpty && web.url == entry)
            try await cancel(addressSheet, from: page)
            #expect(opened.isEmpty && web.url == entry)
            page.offerAddress(target)
            let confirmAddress = try #require(page.presentedViewController as? PageConfirmationController)
            try #require(await pageEventually { !confirmAddress.isBeingPresented })
            try button("Open", in: confirmAddress.view).sendActions(for: .touchUpInside)
            #expect(opened == [target.url] && web.url == entry)
            try #require(await pageEventually { page.presentedViewController == nil })

            run.sendActions(for: .touchUpInside)
            let confirmRun = try #require(page.presentedViewController as? PageConfirmationController)
            try #require(await pageEventually { !confirmRun.isBeingPresented })
            #expect(!model.runsFully)
            try button("Run fully", in: confirmRun.view).sendActions(for: .touchUpInside)
            #expect(model.runsFully)
            try #require(await pageEventually { !page.view.subviews.contains { $0 === web } })
        }
    }

    /// WebKit connects for a page's `preconnect` lines, and asks for the names in its `dns-prefetch` lines, without scripts and
    /// without asking a delegate. Only `PageWebView`'s block list stops both. A plain web view proves that these lines do connect.
    @Test func aPageWithoutNetworkCantOpenAConnectionAhead() async throws {
        let connections = Mutex(0)
        let listener = try NWListener(using: .tcp)
        listener.newConnectionHandler = {
            connections.withLock { $0 += 1 }
            $0.cancel()
        }
        listener.start(queue: .global())
        defer { listener.cancel() }
        try #require(await pageEventually { (listener.port?.rawValue ?? 0) != 0 })
        let line = "<link rel='preconnect' href='http://127.0.0.1:\(try #require(listener.port?.rawValue))'>"
        let html = "<!doctype html><title>Report</title>\(line)<iframe srcdoc=\"\(line)\"></iframe>"
        try await inWindow { window in
            let host = try #require(window.rootViewController).view!
            let entry = Data(html.utf8)
            var artifacts = PageStandIn.artifacts
            artifacts["art_entry01"] = entry
            let loader = PageResourceLoader(manifest: try PageStandIn.manifest(entry: entry), client: PageArtifactClient(artifacts: artifacts))
            defer { loader.close() }
            let page = PageWebView(loader: loader, allowsScripts: loader.manifest.allowsNetwork, lockdown: true, offerAddress: { _ in }, stopped: {})
            page.view.frame = window.bounds
            host.addSubview(page.view)
            try #require(await pageEventually { page.view.title == "Report" && !page.view.isLoading })
            try await Task.sleep(for: .seconds(1))
            #expect(connections.withLock { $0 } == 0)
            page.stop()

            let plain = WKWebView(frame: window.bounds)
            host.addSubview(plain)
            plain.loadHTMLString(html, baseURL: nil)
            #expect(await pageEventually { connections.withLock { $0 } > 0 }, "these lines don't connect in a plain web view either")
        }
    }

    @Test func aStoppedPageKeepsItsDelegatesAndRefusesNavigation() async throws {
        try await inWindow { window in
            let loader = PageResourceLoader(manifest: try PageStandIn.manifest(network: "yes"), client: PageArtifactClient())
            defer { loader.close() }
            var offers: [PageAddressTarget] = []
            let page = PageWebView(loader: loader, allowsScripts: true, lockdown: true,
                offerAddress: { offers.append($0) }, stopped: {})
            let web = page.view
            let coordinator = try #require(web.navigationDelegate as? PageWebView.Coordinator)
            let events = PageNavigationEvents(forwardingTo: coordinator)
            web.navigationDelegate = events
            try #require(window.rootViewController).view.addSubview(web)
            web.frame = window.bounds
            try #require(await pageEventually { web.url == loader.entryURL && !web.isLoading })
            let response = try #require(events.response)
            #expect(response.isForMainFrame && response.canShowMIMEType && response.response.url == loader.entryURL)
            let action = try await events.captureLink(in: web)
            web.navigationDelegate = coordinator

            page.stop()

            #expect(web.navigationDelegate === coordinator, "Stopping must keep the navigation delegate attached")
            #expect(web.uiDelegate === coordinator, "Stopping must keep the permission delegate attached")
            coordinator.webView(web, decidePolicyFor: action) { #expect($0 == .cancel) }
            #expect(offers.isEmpty, "A stopped page must not offer an address")
            coordinator.webView(web, decidePolicyFor: response) { #expect($0 == .cancel, "A stopped page must refuse even its own entry response") }
        }
    }

    @Test func startingARemovalWithoutFinishingStillOffersAddresses() async throws {
        try await inWindow { window in
            let client = PageArtifactClient()
            client.update { $0.artifacts["art_manifest01"] = PageStandIn.manifestJSON(network: "yes") }
            let model = PageViewModel(path: "/harbour/report.html", session: .init(harness: "opencode", session: "harbour"),
                client: client, phoneLockedDown: false)
            defer { model.close() }
            model.showPage()
            try #require(await pageEventually { model.phase == .ready })
            let root = try #require(window.rootViewController)
            let page = PageContentController(model: model, openAddress: { _ in Issue.record("The sheet was not confirmed") })
            root.addChild(page)
            root.view.addSubview(page.view)
            page.view.frame = root.view.bounds
            page.didMove(toParent: root)
            let web = try #require(page.view.subviews.compactMap { $0 as? WKWebView }.first)
            try #require(await pageEventually { web.url?.scheme == PageResourceLoader.scheme && !web.isLoading })
            let coordinator = try #require(web.navigationDelegate as? PageWebView.Coordinator)
            let events = PageNavigationEvents(forwardingTo: coordinator)
            web.navigationDelegate = events
            let action = try await events.captureLink(in: web)
            web.navigationDelegate = coordinator

            page.willMove(toParent: nil)

            let stillAttached = web.navigationDelegate as? PageWebView.Coordinator
            #expect(stillAttached === coordinator, "Starting a removal must not detach the navigation policy")
            #expect(web.uiDelegate === coordinator)
            stillAttached?.webView(web, decidePolicyFor: action) { #expect($0 == .cancel) }
            let sheet = (page.presentedViewController ?? root.presentedViewController) as? PageConfirmationController
            #expect(sheet != nil, "An unfinished removal must still offer the link's address sheet")
            if let sheet { try await cancel(sheet, from: root) }
        }
    }

    @Test func theShownPagePickerRelayoutsWhenTextSizeChanges() async throws {
        try await inWindow { window in
            let html = try await htmlSurface(for: .htmlSource)
            defer { html.cleanup() }
            window.traitOverrides.preferredContentSizeCategory = .large
            window.rootViewController = html.controller
            window.layoutIfNeeded()
            let chip = try button("Page", in: html.controller.view)
            let base = chip.frame
            window.traitOverrides.preferredContentSizeCategory = .accessibilityExtraLarge
            try #require(await pageEventually {
                window.layoutIfNeeded()
                return chip.frame.height > base.height && chip.frame.width > base.width
            })
            #expect(html.controller.view.window === window)
        }
    }

    /// Captures real WebKit events and cancels the fixture link before it can reach the network.
    private final class PageNavigationEvents: NSObject, WKNavigationDelegate {
        private let coordinator: PageWebView.Coordinator
        private var link: WKNavigationAction?
        private(set) var response: WKNavigationResponse?

        init(forwardingTo coordinator: PageWebView.Coordinator) { self.coordinator = coordinator }

        func captureLink(in web: WKWebView) async throws -> WKNavigationAction {
            _ = try await web.evaluateJavaScript("""
                const link = document.createElement('a');
                link.href = 'https://example.com/harbour';
                document.body.appendChild(link);
                link.click();
                """)
            try #require(await pageEventually { link != nil })
            let action = try #require(link)
            #expect(action.navigationType == .linkActivated && action.targetFrame?.isMainFrame == true)
            return action
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
            if action.request.url?.scheme == "https" {
                link = action
                decisionHandler(.cancel)
            } else {
                coordinator.webView(webView, decidePolicyFor: action, decisionHandler: decisionHandler)
            }
        }

        func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
                     decisionHandler: @escaping @MainActor (WKNavigationResponsePolicy) -> Void) {
            if response.isForMainFrame { self.response = response }
            coordinator.webView(webView, decidePolicyFor: response, decisionHandler: decisionHandler)
        }
    }

    @Test func aDocumentFromAReviewTapPresentsOverTheCurrentController() async throws {
        try await inWindow { window in
            let root = try #require(window.rootViewController)
            let front = UIViewController()
            front.modalPresentationStyle = .overFullScreen
            // UIKit lists the front controller before it can present another modal.
            var frontPresented = false
            root.present(front, animated: true) { frontPresented = true }
            try #require(await pageEventually { frontPresented })
            let tap = NotificationTapClaim(userInfo: [PushPayloadKeys.reviewID: "<review-1>"])
            guard case let .review(id) = tap else { Issue.record("The notification did not claim a review"); return }
            let review = try ReviewVectors.data("open-with-three-notes.json", ["open", "reply", "review"])
            let status = Data(#"{"entries":[{"path":"<project-root>/plan.md","status":"exists","size":772,"mtimeMs":1}]}"#.utf8)
            let client = ReviewTestClient([.data(review), .data(status), .lost])
            let opened = try await ReviewOpening.resolve(reviewID: id, computerID: ReviewVectors.computer,
                client: client, agentName: { _ in "Ada" })
            let presenter = try #require(ReviewOpening.topController())
            #expect(presenter === front)
            ChatDocumentReaderController.open(opened.document, scope: opened.scope, from: nil, over: presenter)
            let modal = try #require(front.presentedViewController as? ChatDocumentReaderController)
            #expect(root.presentedViewController === front && modal.modalPresentationStyle == .fullScreen)
            guard case let .document(model) = modal.content else { Issue.record("The review did not open a document"); return }
            #expect(model.document == .file(path: ReviewVectors.path, line: nil, size: 772))
            try #require(await pageEventually { !modal.isBeingPresented })
            await withCheckedContinuation { continuation in root.dismiss(animated: false) { continuation.resume() } }
        }
    }

    private func inWindow(_ run: (UIWindow) async throws -> Void) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIViewController()
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
        try await run(window)
    }

    private func button(_ title: String, in root: UIView) throws -> UIControl {
        func visit(_ view: UIView) -> UIControl? {
            guard !view.isHidden else { return nil }
            if let button = view as? UIControl, button.accessibilityLabel == title { return button }
            if let button = view as? UIButton, button.titleLabel?.text == title || button.configuration?.title == title { return button }
            return view.subviews.lazy.compactMap(visit).first
        }
        return try #require(visit(root), "No \(title) button")
    }

    private func checkConfirmationButtons(in sheet: UIViewController, action: String, category: UIContentSizeCategory) throws {
        let cancel = try #require(try button("Cancel", in: sheet.view) as? PaperButton)
        let confirm = try #require(try button(action, in: sheet.view) as? PaperButton)
        #expect(cancel.style.kind == .quiet && confirm.style.kind == .primary)
        #expect(cancel.frame.width == confirm.frame.width)
        #expect(abs(confirm.frame.minX - cancel.frame.maxX - 12) < 0.01)
        for button in [cancel, confirm] {
            let height = PaperButton.height(for: button.title, width: button.bounds.width, category: category, style: button.style)
            #expect(button.bounds.height >= height, "\(button.title) does not fit at \(category.rawValue)")
        }
    }

    private func cancel(_ sheet: UIViewController, from presenter: UIViewController) async throws {
        try #require(await pageEventually { !sheet.isBeingPresented })
        try button("Cancel", in: sheet.view).sendActions(for: .touchUpInside)
        try #require(await pageEventually { presenter.presentedViewController == nil })
    }

    private struct Surface {
        let controller: UIViewController
        var present: (() -> Void)?
        var cleanup: () -> Void = {}
    }

    private func surface(for state: State, movie: URL) async throws -> Surface {
        let image = ChatMediaLaunchFixture.imageBytes(size: CGSize(width: 800, height: 600))
        switch state {
        case .image, .imageZoomed, .imagePreview:
            let delivery = try #require(TranscriptImageDelivery(bytes: image))
            let source = ViewerSource(initialDelivery: delivery, fullImageUnavailable: state == .imagePreview)
            let viewer = try #require(TranscriptImageViewerViewController(selection: .init(source: source, sourceView: { nil })))
            return Surface(controller: viewer)
        case .confirmAddress:
            let url = try #require(URL(string: "https://example.com/harbour?report=latest"))
            return confirmation(.address(try #require(PageAddressTarget(url: url))))
        case .confirmRunFully:
            return confirmation(.runFully)
        case .videoChecking, .videoPlaying, .videoWriting, .videoRefused, .videoFailed:
            let model: VideoPlayerModel
            if state == .videoFailed || state == .videoPlaying {
                model = VideoPlayerModel(local: state == .videoPlaying ? AVURLAsset(url: movie) : nil)
            } else {
                model = VideoPlayerModel(address: .artifact("art_clip01"),
                    client: MovieComputer(wait: state == .videoChecking, available: state != .videoRefused), computerName: "Studio")
            }
            return Surface(controller: VideoPlayerPage(title: "Harbour.mp4", mime: "video/mp4", digest: "Video", model: model, close: {}))
        case .htmlSource, .htmlPreparing, .htmlOffline, .htmlLockedDown, .htmlFull, .htmlPhoneLocked, .htmlFailed, .htmlRefused, .htmlStopped:
            return try await htmlSurface(for: state)
        case .reviewMarkdown, .reviewSource:
            let text = state == .reviewMarkdown ? "# Harbour notes\n\nChange the first line." : "<p>Change the first line.</p>"
            let client = ReviewTestClient([])
            let services = ReviewServices(drafts: try ReviewDraftStore(url: ReviewVectors.temporaryURL("drafts.json")),
                reads: try ReviewReadStore(url: ReviewVectors.temporaryURL("reads.json")))
            let review = ReviewReaderModel(path: ReviewVectors.path, file: text, sha256: ReviewVectors.sha,
                computerID: ReviewVectors.computer, target: AttachmentVectors.target,
                client: client, computerName: "Studio", services: services)
            let reading: DocumentReading = state == .reviewMarkdown ? .markdown(text) : .source(text, line: nil)
            return Surface(controller: DocumentReaderPage(title: "Harbour report", mime: "text/plain",
                digest: "~/Reports • 60 KB", noun: "file", reading: reading, review: review))
        default:
            let reading: DocumentReading
            let lines = (1...180).map { "Port \($0) checked against the harbour plan; the light was working." }
            switch state {
            case .loading: reading = .loading
            case .markdown: reading = .markdown("# Harbour field report\n\nThe **harbour** has three markers.\n\n- Inner light\n- Outer light\n\n> Bring the survey." )
            case .longMarkdown: reading = .markdown(String(decoding: ChatMediaLaunchFixture.documentBytes(), as: UTF8.self))
            case .plain: reading = .plain(lines.joined(separator: "\n\n"))
            case .columnar: reading = .columnar(lines.joined(separator: "\n"))
            case .source: reading = .source(lines.joined(separator: "\n"), line: 45)
            case .sourceWindow: reading = .source(Array(repeating: lines, count: 24).flatMap { $0 }.joined(separator: "\n"), line: 2_200)
            case .documentImage: reading = .image(image)
            case .undecodableText: reading = .undecodableText
            case .undecodableImage: reading = .undecodableImage
            case .unknown: reading = .unknown(digest: "application/pdf • 2 KB")
            case .refused: reading = .refused("The file isn't there anymore.")
            case .failed: reading = .failed("The file kept changing while it was read.")
            default: preconditionFailure("Not a document state")
            }
            return Surface(controller: DocumentReaderPage(title: "Harbour report", mime: "text/plain",
                digest: "~/Reports • 60 KB", noun: "file", reading: reading))
        }
    }

    private func htmlSurface(for state: State) async throws -> Surface {
        let html = "<!doctype html><meta name='viewport' content='width=device-width'><meta name='color-scheme' content='light dark'><h1>The harbour</h1><p>The lighthouse notes are ready.</p>"
        let bytes = Data(html.utf8)
        let network = state == .htmlOffline ? "no" : "yes"
        var manifest = try #require(JSONSerialization.jsonObject(with: PageStandIn.manifestJSON(network: network)) as? [String: Any])
        var files = try #require(manifest["files"] as? [String: Any])
        files["index.html"] = ["artifact": "art_entry01", "sha256": PageStandIn.sha256(bytes), "size": bytes.count, "mime": "text/html"]
        manifest["files"] = files
        let encoded = try JSONSerialization.data(withJSONObject: manifest)
        let client = PageArtifactClient()
        client.update {
            $0.artifacts["art_manifest01"] = encoded
            $0.artifacts["art_entry01"] = bytes
            $0.holdStats = state == .htmlPreparing
            if state == .htmlFailed { $0.pageBundleResult = .failure(URLError(.networkConnectionLost)) }
            if state == .htmlRefused { $0.pageBundleResult = .failure(ManagementCallError(message: "refused", code: "entry_unreadable")) }
        }
        let domain = "ChatMediaRunFully-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        let page = PageViewModel(path: "/Harbour/report.html", session: PageSession(harness: "opencode", session: "harbour"),
            client: client, computerName: "Studio", runFully: PageRunFullyStore(defaults: defaults), phoneLockedDown: state == .htmlPhoneLocked)
        if state != .htmlSource {
            page.showPage()
            if state != .htmlPreparing { try #require(await pageEventually { page.phase != .preparing }) }
            if state == .htmlStopped { page.webContentStopped() }
            if state == .htmlFull { page.runFully() }
        }
        return Surface(controller: DocumentReaderPage(title: "Harbour.html", mime: "text/html",
            digest: "~/Reports • HTML", noun: "file", reading: .source(html, line: nil), page: page), cleanup: {
            page.close()
            defaults.removePersistentDomain(forName: domain)
        })
    }

    private func confirmation(_ kind: PageConfirmationController.Prompt) -> Surface {
        let host = UIViewController()
        host.view.backgroundColor = .systemBackground
        return Surface(controller: host, present: { PageConfirmationController(kind, onConfirm: {}).present(from: host) })
    }

    private func checkTaps(window: UIWindow, root: UIViewController, stem: String) {
        func visit(_ view: UIView, clipping: CGRect) {
            guard !view.isHidden, view.alpha > 0.01 else { return }
            let frame = view.convert(view.bounds, to: window)
            let available = view.clipsToBounds ? clipping.intersection(frame) : clipping
            guard !available.isEmpty else { return }
            if let control = view as? UIControl, control.isEnabled, control.isUserInteractionEnabled,
               control.isAccessibilityElement, !frame.isEmpty {
                let center = CGPoint(x: frame.midX, y: frame.midY)
                if available.contains(center) {
                    let hit = window.hitTest(center, with: nil)
                    #expect(hit === control || hit?.isDescendant(of: control) == true,
                        "\(stem): \(control.accessibilityLabel ?? String(describing: type(of: control))) does not receive a tap at \(center)")
                }
            }
            for subview in view.subviews { visit(subview, clipping: available) }
        }
        visit(root.view, clipping: window.bounds)
    }

    private struct ViewerSource: TranscriptImageSourceProviding {
        let identity = TranscriptImageSource.Identity.localTurn(messageID: "harbour", previewIndex: 0)
        let initialDelivery: TranscriptImageDelivery
        let fullImageUnavailable: Bool
        func subsequentDeliveries() -> AsyncStream<TranscriptImageDelivery> { AsyncStream { $0.finish() } }
    }

    private struct MovieComputer: ManagementClient {
        let wait: Bool
        let available: Bool
        func isOperationAvailable(_ method: String) async -> Bool { available }
        func call(method: String, params: [String: any Sendable]) async throws -> Data {
            if wait { try await Task.sleep(for: .seconds(10)) }
            return Data(#"{"size":123,"sealed":false,"mime":"video/mp4","title":"Harbour.mp4"}"#.utf8)
        }
    }
}
