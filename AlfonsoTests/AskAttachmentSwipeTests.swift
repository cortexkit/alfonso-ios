import AVFoundation
import SubcChatAskSupport
import SubcFed
import Testing
import UIKit
@testable import Alfonso

@MainActor
@Suite(.serialized)
struct AskAttachmentSwipeTests {
    @Test func aBinaryMP4AttachmentOpensTheVideoPageWithoutPrefetching() async throws {
        let file = OpenAskAttachment(ref: .inline(0), title: "clip.mp4",
                                     mime: "application/octet-stream", digest: "Binary")
        let client = SwipeAttachmentClient(video: true)
        let state = reader([file], opening: file.ref, client: client)
        let owned = state.page(at: 0)
        let host = AskAttachmentReaderController(reader: state)
        let window = try mount(host)
        defer {
            state.close()
            finish(window)
        }
        await state.prefetch()
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(30))
        while owned.video == nil, clock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        let video = try #require(owned.video, "the pager must choose its video surface for a binary MP4")
        #expect(video.address == .ask(requestID: "ask_swipe", index: 0))
        #expect(await client.requested.isEmpty, "videos must stream ranges instead of fetching the whole attachment")
    }

    private func items(_ count: Int = 5) -> [OpenAskAttachment] {
        (0..<count).map { OpenAskAttachment(ref: .inline($0), title: "Shot \($0 + 1).png",
                                           mime: "image/png", digest: "PNG · 12 KB") }
    }

    private func reader(_ items: [OpenAskAttachment], opening: AskAttachmentRef,
                        client: any ManagementClient = SwipeAttachmentClient()) -> AskAttachmentReaderState {
        AskAttachmentReaderState(model: AskListViewModel(client: client), requestID: "ask_swipe",
                                 items: items, opening: opening)
    }

    @Test func opensAtTheTappedFileInAskOrderWithAQuietPosition() {
        let files = [items()[3], items()[0], items()[4]]
        let state = reader(files, opening: .inline(0))
        #expect(state.items.map(\.ref) == [.inline(3), .inline(0), .inline(4)])
        #expect(state.index == 1)
        #expect(state.current.title == "Shot 1.png")
        #expect(state.position?.text == "2 of 3")
        #expect(state.position?.accessibilityLabel == "Attachment 2 of 3")
        state.select(2)
        #expect(state.current.ref == .inline(4))
        state.select(3)
        #expect(state.index == 2)
    }

    @Test func fileInventoryPreservesMixedAttachmentOrder() {
        let attachments = [
            AskAttachment(index: 8, artifactID: nil, title: "eight.png", mime: "image/png", byteCount: 12, sealed: true),
            AskAttachment(index: nil, artifactID: "art_middle", title: "middle.md", mime: "text/markdown", byteCount: 15, sealed: true),
            AskAttachment(index: 2, artifactID: nil, title: "two.png", mime: "image/png", byteCount: 18, sealed: true),
            AskAttachment(index: nil, artifactID: nil, title: "unavailable", mime: "text/plain", byteCount: nil, sealed: nil),
        ]
        let files = OpenAskAttachment.files(in: attachments)
        #expect(files.map(\.ref) == [.inline(8), .artifact("art_middle"), .inline(2)])
        #expect(reader(files, opening: .artifact("art_middle")).index == 1)
    }

    @Test func pageSourceChoiceSurvivesLeavingAndRenderedPageEviction() throws {
        let html = OpenAskAttachment(ref: .inline(0), title: "report.html", mime: "text/html", digest: "HTML")
        let state = reader([html] + Array(items().dropFirst()), opening: .inline(0))
        let owned = state.page(at: 0)
        owned.openDocument()
        let page = try #require(owned.page)
        #expect(page.mode == .page)
        page.showSource()
        state.select(4)
        state.select(0)
        #expect(state.page(at: 0) === owned)
        owned.openDocument()
        #expect(page.mode == .source)
        state.close()
    }

    @Test func prefetchesOnlyCurrentAndImmediateNeighbours() async {
        let client = SwipeAttachmentClient()
        let state = reader(items(), opening: .inline(2), client: client)
        await state.prefetch()
        #expect(await client.requested.sorted() == [1, 2, 3])
        state.select(3)
        await state.prefetch()
        #expect(await client.requested.sorted() == [1, 2, 3, 4], "cached neighbours must not be fetched again")
        let firstClient = SwipeAttachmentClient()
        await reader(items(), opening: .inline(0), client: firstClient).prefetch()
        #expect(await firstClient.requested.sorted() == [0, 1])
        let lastClient = SwipeAttachmentClient()
        await reader(items(), opening: .inline(4), client: lastClient).prefetch()
        #expect(await lastClient.requested.sorted() == [3, 4])
    }

    @Test func oneFileHasNeitherPagingNorPosition() throws {
        let state = reader(items(1), opening: .inline(0))
        let pager = AttachmentPagerController(count: 1, selection: 0, select: { state.select($0) },
                                              content: { _ in UIViewController() })
        let window = try mount(pager)
        defer { finish(window) }
        #expect(state.position == nil)
        #expect(!pager.scrollView.isPagingEnabled)
        #expect(!pager.scrollView.isScrollEnabled)
        #expect(!pager.scrollView.accessibilityScroll(.left))
        #expect(!pager.move(to: 1, animated: false))
    }

    @Test func aSwipeDoesNotCancelReadsStillNeededByTheNewPage() async throws {
        let client = SwipeAttachmentClient(delay: .milliseconds(100))
        let state = reader(items(), opening: .inline(2), client: client)
        let departingPage = Task { await state.prefetch() }
        for _ in 0..<100 {
            if await client.requested.count == 3 { break }
            await Task.yield()
        }
        try #require(await client.requested.count == 3, "the first neighbourhood never started loading")
        departingPage.cancel()
        state.select(3)
        await state.prefetch()
        await departingPage.value
        #expect(await client.requested.sorted() == [1, 2, 3, 4])
        for index in 1...4 {
            guard case .loaded = state.model.attachmentFetchState(requestID: "ask_swipe", ref: .inline(index)) else {
                Issue.record("swiping cancelled the read of attachment \(index)")
                return
            }
        }
    }

    @Test func voiceOverPagesAndFarAwayRenderedViewsAreReleased() async throws {
        let state = reader(items(), opening: .inline(2))
        let pager = AttachmentPagerController(count: 5, selection: 2, select: { state.select($0) },
                                              content: { _ in UIViewController() })
        let window = try mount(pager)
        defer { finish(window) }
        #expect(pager.scrollView.isPagingEnabled)
        #expect(pager.scrollView.contentOffset.x == 2 * pager.scrollView.bounds.width)
        #expect(Set(pager.pages.keys) == [1, 2, 3])
        weak var evicted = pager.pages[1]
        #expect(pager.scrollView.accessibilityScroll(.left))
        #expect(state.index == 3)
        #expect(Set(pager.pages.keys) == [2, 3, 4])
        await settle()
        #expect(evicted == nil)
        #expect(pager.scrollView.accessibilityScroll(.right))
        #expect(state.index == 2)
    }

    @Test func leavingAVideoPausesItsPlayerAndReleasesIt() async throws {
        let files = [OpenAskAttachment(ref: .inline(0), title: "clip.mp4", mime: "video/mp4", digest: "MP4"), items()[1]]
        let state = reader(files, opening: .inline(0), client: SwipeAttachmentClient(video: true))
        let page = state.page(at: 0)
        await page.loadVideo { state.index == 0 }
        let video = try #require(page.video)
        let player = try #require(video.player)
        player.rate = 1
        state.select(1)
        #expect(player.rate == 0)
        #expect(video.player == nil)
        #expect(page.video == nil)
    }

    @Test func theReaderReportsTheCurrentRowBeforeClosing() async throws {
        let files = items(3)
        var landing: AskAttachmentRef?
        var closedOn: AskAttachmentRef?
        let host = AskAttachmentReaderController(model: AskListViewModel(client: SwipeAttachmentClient()),
                                       requestID: "ask_swipe", item: files[0], items: files,
                                       selectionChanged: { landing = $0 }, close: { closedOn = landing })
        let window = try mount(host)
        defer { finish(window) }
        await settle()
        #expect(landing == .inline(0))
        let pager = try #require(findController(AttachmentPagerController.self, in: host))
        pager.move(to: 2, animated: false)
        await settle()
        #expect(landing == .inline(2))
        // Invoke the same close closure the bar owns after the selection report.
        host.close()
        #expect(closedOn == .inline(2))
        let source = try String(contentsOf: URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Alfonso/Asks/AskDetailView.swift"), encoding: .utf8)
        #expect(source.contains("selectionChanged: { [weak self] in self?.openedAttachment = $0 }"))
        #expect(source.contains("let ref = openedAttachment, let source = attachmentSources[ref]?.view"))
    }

    @Test func mountedNativePagerAndImageHaveFittedAndZoomedScrollExtents() async throws {
        let files = items(3)
        let host = AskAttachmentReaderController(
            model: AskListViewModel(client: SwipeAttachmentClient()), requestID: "ask_swipe",
            item: files[1], items: files, close: {})
        let window = try mount(host)
        defer { finish(window) }
        await settle()
        let pager = try #require(findController(AttachmentPagerController.self, in: host))
        let page = try #require(pager.pages[1])
        #expect(await WatchTestSupport.eventually { page.imageScrollView != nil })
        let image = try #require(descendants(ZoomingImageScrollView.self, in: page).first)
        #expect(image.window === window)
        #expect(image.isDescendant(of: pager.scrollView))
        #expect(image.zoomScale == image.minimumZoomScale)
        #expect(image.contentSize.width <= image.bounds.width)
        #expect(pager.scrollView.isPagingEnabled)
        #expect(pager.scrollView.contentSize.width == 3 * pager.scrollView.bounds.width)
        image.setZoomScale(2.5, animated: false)
        image.layoutIfNeeded()
        #expect(image.contentSize.width > image.bounds.width)
        let pagerOffset = pager.scrollView.contentOffset
        image.contentOffset.x = (image.contentSize.width - image.bounds.width) / 2
        #expect(pager.scrollView.contentOffset == pagerOffset)
        pager.move(to: 2, animated: false)
        await settle()
        #expect(image.zoomScale == image.minimumZoomScale, "leaving a page must discard its zoom")
    }

    @Test func lightAndDarkReaderPagingRenders() async throws {
        for style in [UIUserInterfaceStyle.light, .dark] {
            let files = items(3)
            let host = AskAttachmentReaderController(
                model: AskListViewModel(client: SwipeAttachmentClient()), requestID: "ask_swipe",
                item: files[1], items: files, close: {})
            let window = try mount(host, style: style)
            defer { finish(window) }
            await settle()
            let pager = try #require(findController(AttachmentPagerController.self, in: host))
            let theme = style == .dark ? "dark" : "light"
            try snapshot(window, name: "attachment-second-\(theme)")
            pager.scrollView.contentOffset.x = pager.scrollView.bounds.width * 1.5
            try snapshot(window, name: "attachment-mid-swipe-\(theme)")
            pager.scrollView.contentOffset.x = pager.scrollView.bounds.width
            let page = try #require(pager.pages[1])
            #expect(await WatchTestSupport.eventually { page.imageScrollView != nil })
            let image = try #require(descendants(ZoomingImageScrollView.self, in: page).first)
            image.setZoomScale(2.5, animated: false)
            try snapshot(window, name: "attachment-zoomed-\(theme)")
        }
    }

    @Test func imagePagesNestUIKitScrollViewsWithoutAHostingBoundary() async throws {
        let files = items(3)
        let host = AskAttachmentReaderController(
            model: AskListViewModel(client: SwipeAttachmentClient()), requestID: "ask_swipe",
            item: files[1], items: files, close: {})
        let window = try mount(host)
        defer { finish(window) }
        await settle()
        let pager = try #require(findController(AttachmentPagerController.self, in: host))
        let page = try #require(pager.pages[1])
        #expect(await WatchTestSupport.eventually { page.imageScrollView != nil })
        let image = try #require(descendants(ZoomingImageScrollView.self, in: page).first)
        #expect(await WatchTestSupport.eventually { image.bounds.width > 0 })
        let outer = pager.scrollView
        #expect(page.imageScrollView === image)
        #expect(page.document == nil)
        #expect(image.superview === page)
        #expect(page.superview === outer)
        #expect(image.bounds.width == pager.view.bounds.width)
        #expect(image.accessibilityLabel == files[1].title)
        #expect(outer.panGestureRecognizer.delegate === outer)
        #expect(image.panGestureRecognizer.delegate === image)
        image.setZoomScale(2.5, animated: false)
        image.layoutIfNeeded()
        let viewport = image.bounds.width
        #expect(abs(image.contentSize.width - 2.5 * viewport) < 0.5)
        #expect(image.horizontalOffsetRange.lowerBound == 0)
        #expect(abs(image.horizontalOffsetRange.upperBound - 1.5 * viewport) < 0.5)
        image.contentOffset.x = 0
        let origin = outer.contentOffset.x
        // UIKit owns both pans. This checks the mounted hierarchy and scroll
        // range, not real-touch recognition or edge handoff.
        image.setContentOffset(CGPoint(x: 300, y: image.contentOffset.y), animated: false)
        #expect(abs(image.contentOffset.x - 300) < 0.5)
        #expect(outer.contentOffset.x == origin)
        let rightEdge = image.horizontalOffsetRange.upperBound
        image.setContentOffset(CGPoint(x: rightEdge, y: image.contentOffset.y), animated: false)
        #expect(image.contentOffset.x == rightEdge)
        #expect(outer.contentOffset.x == origin)
        #expect(image.accessibilityScroll(.left))
        await settle()
        #expect(pager.selection == 2)
        #expect(image.zoomScale == image.minimumZoomScale)
    }

    @Test func pageGapKeepsContentFullWidthAndUsesTheWiderPagingStride() throws {
        let pager = AttachmentPagerController(count: 3, selection: 1, select: { _ in },
                                              content: { _ in UIViewController() })
        let window = try mount(pager)
        defer { finish(window) }
        let middle = try #require(pager.pages[1])
        let next = try #require(pager.pages[2])
        #expect(pager.pageStride == pager.view.bounds.width + 16)
        #expect(middle.frame.width == pager.view.bounds.width)
        #expect(next.frame.width == pager.view.bounds.width)
        #expect(next.frame.minX - middle.frame.maxX == 16)
        #expect(pager.scrollView.bounds.width == pager.pageStride)
        #expect(pager.scrollView.contentOffset.x == pager.pageStride)
        #expect(pager.view.clipsToBounds)
        pager.scrollView.contentOffset.x = 2 * pager.pageStride
        pager.scrollViewDidEndDecelerating(pager.scrollView)
        #expect(pager.selection == 2)
    }

    @Test func aLoadedImageReplacesItsLoadingDocumentAndKeepsZoomOnUpdates() async throws {
        let bytes = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 60)).pngData { context in
            UIColor.systemBlue.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 40, height: 60))
        }
        let images = [1: AttachmentPagerImage(data: bytes, title: "shot.png")]
        let content: (Int) -> UIViewController = { _ in UIViewController() }
        let pager = AttachmentPagerController(count: 3, selection: 1, select: { _ in }, content: content)
        let window = try mount(pager)
        defer { finish(window) }
        let page = try #require(pager.pages[1])
        weak var loadingDocument = page.document
        try #require(loadingDocument != nil)
        pager.update(images: images)
        window.layoutIfNeeded()
        let image = try #require(page.imageScrollView)
        #expect(page.document == nil)
        #expect(image.superview === page)
        #expect(page.superview === pager.scrollView)
        image.setZoomScale(2.5, animated: false)
        pager.update(images: images)
        #expect(page.imageScrollView === image)
        #expect(image.zoomScale == 2.5)
        await settle()
        #expect(loadingDocument == nil)
        pager.move(to: 2, animated: false)
        #expect(image.zoomScale == image.minimumZoomScale)
        #expect(pager.pages[2]?.document != nil, "other document kinds keep their native reader")
    }

    @Test func equalInputsDoNotRebuildPagesOrRenderNewSurfaces() throws {
        let files = items(20)
        let state = reader(files, opening: files[4].ref)
        let pager = AttachmentPagerController(count: 20, selection: 4, select: { state.select($0) }) {
            AskAttachmentPageController(reader: state, index: $0)
        }
        let window = try mount(pager)
        defer { finish(window) }
        let page = try #require(pager.pages[4]?.document as? AskAttachmentPageController)
        let neighbourhoods = pager.neighbourhoodsApplied
        let reconfigurations = pager.pagesReconfigured
        let surfaces = page.surfacesReconfigured
        #expect(neighbourhoods == 1)
        #expect(reconfigurations == 3)
        #expect(surfaces == 1)
        pager.update(images: state.nearbyImages)
        window.layoutIfNeeded()
        #expect(pager.neighbourhoodsApplied == neighbourhoods)
        #expect(pager.pagesReconfigured == reconfigurations)
        #expect(page.surfacesReconfigured == surfaces)
    }

    @Test func markdownReflowsWithoutReopeningAndDoesNotMountTheWholeLog() async throws {
        let bytes = AskAttachmentLaunchFixture.document(.runLog)
        #expect((1_499_980...1_500_000).contains(bytes.count))
        #expect((59_980...60_000).contains(AskAttachmentLaunchFixture.document(.document).count))
        #expect(AskAttachmentLaunchFixture.Variant.pager.pageCount == 20)
        let scroll = AskAttachmentMarkdownScroll(markdown: String(decoding: bytes, as: UTF8.self))
        scroll.isViewportVisible = true
        let controller = UIViewController()
        controller.view = scroll
        let window = try mount(controller)
        defer { finish(window) }
        window.traitOverrides.preferredContentSizeCategory = .large
        try await waitForMarkdown(scroll, installations: 2)
        let height = scroll.contentSize.height
        try #require(height > scroll.bounds.height * 20)
        let counter = scroll.blocksMounted
        #expect((1...24).contains(counter))
        scroll.setNeedsLayout()
        scroll.layoutIfNeeded()
        #expect(scroll.blocksMounted == counter)
        #expect(scroll.layoutInstallations == 2)
        window.traitOverrides.preferredContentSizeCategory = .accessibilityExtraLarge
        try await waitForMarkdown(scroll, installations: 4)
        #expect(scroll.contentSize.height > height)
        #expect(scroll.blocksMounted > counter)
        #expect(scroll.window === window)
    }

    @Test func fencedCodeFillsTheReadingWidthWhileLongLinesScroll() async throws {
        let longLine = String(repeating: "validated manifest; ", count: 30)
        let scroll = AskAttachmentMarkdownScroll(markdown: "```text\nshort\n```\n\n```text\n\(longLine)\n```")
        scroll.isViewportVisible = true
        let controller = UIViewController()
        controller.view = scroll
        let window = try mount(controller)
        defer { finish(window) }
        try await waitForMarkdown(scroll, installations: 1)

        let fences = scroll.subviews.flatMap { descendants(UIScrollView.self, in: $0) }.sorted {
            $0.convert(CGPoint.zero, to: scroll).y < $1.convert(CGPoint.zero, to: scroll).y
        }
        try #require(fences.count == 2)
        for fence in fences {
            let box = try #require(fence.superview)
            #expect(box.frame.minX == 20)
            #expect(box.frame.maxX == scroll.bounds.width - 20)
            #expect(fence.frame.minX == 8)
            #expect(fence.frame.maxX == box.bounds.width - 8)
        }
        #expect(fences[0].contentSize.width <= fences[0].bounds.width)
        #expect(fences[1].contentSize.width > fences[1].bounds.width)
    }

    @Test func multilineFencesKeepTheReaderLinePitch() async throws {
        let rows = (0..<14).map { "Build checkpoint \($0)" }
        let scroll = AskAttachmentMarkdownScroll(markdown: "```text\n\(rows.joined(separator: "\n"))\n```")
        scroll.isViewportVisible = true
        let controller = UIViewController()
        controller.view = scroll
        let window = try mount(controller)
        defer { finish(window) }
        window.traitOverrides.preferredContentSizeCategory = .large
        try await waitForMarkdown(scroll, installations: 1)

        let text = try #require(descendants(AskAttachmentTextView.self, in: scroll).first)
        let manager = text.layoutManager
        manager.ensureLayout(for: text.textContainer)
        let start = manager.lineFragmentRect(forGlyphAt: 0, effectiveRange: nil).minY
        let end = manager.lineFragmentRect(forGlyphAt: manager.numberOfGlyphs - 1, effectiveRange: nil).minY
        #expect(abs(end - start - 13 * 18) <= 1)
    }

    private func waitForMarkdown(_ scroll: AskAttachmentMarkdownScroll, installations: Int) async throws {
        let deadline = ContinuousClock.now + .seconds(30)
        while scroll.layoutInstallations < installations && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(scroll.layoutInstallations == installations)
    }

    @Test func distantNativeImagePagesReleaseTheirDecodedViews() async throws {
        let bytes = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 60)).pngData { context in
            UIColor.systemBlue.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 40, height: 60))
        }
        let images = Dictionary(uniqueKeysWithValues: (0..<5).map {
            ($0, AttachmentPagerImage(data: bytes, title: "Shot \($0)"))
        })
        let pager = AttachmentPagerController(count: 5, selection: 1, select: { _ in }, images: images,
                                              content: { _ in UIViewController() })
        let window = try mount(pager)
        defer { finish(window) }
        weak var evicted = pager.pages[0]?.imageScrollView
        try #require(evicted != nil)
        #expect(pager.pages.values.compactMap(\.imageScrollView).count == 3)
        pager.move(to: 3, animated: false)
        await settle()
        #expect(evicted == nil)
        #expect(Set(pager.pages.keys) == [2, 3, 4])
        #expect(pager.pages.values.compactMap(\.imageScrollView).count == 3)
    }

    private func mount(_ controller: UIViewController, style: UIUserInterfaceStyle = .light) throws -> UIWindow {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        window.overrideUserInterfaceStyle = style
        window.rootViewController = controller
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        controller.view.layoutIfNeeded()
        return window
    }

    private func finish(_ window: UIWindow) {
        window.isHidden = true
        window.rootViewController = nil
    }

    private func settle() async { try? await Task.sleep(for: .milliseconds(250)) }

    private func descendants<T: UIView>(_ type: T.Type, in view: UIView) -> [T] {
        (view as? T).map { [$0] } ?? [] + view.subviews.flatMap { descendants(type, in: $0) }
    }

    private func findController<T: UIViewController>(_ type: T.Type, in controller: UIViewController) -> T? {
        if let match = controller as? T { return match }
        return controller.children.compactMap { findController(type, in: $0) }.first
    }

    private func snapshot(_ window: UIWindow, name: String) throws {
        window.layoutIfNeeded()
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let data = try #require(UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }.pngData())
        #expect(data.count > 5_000)
        if let directory = try TestRenders.folder("attachment-paging-renders") {
            try data.write(to: directory.appendingPathComponent("\(name).png"))
        }
    }
}

private actor SwipeAttachmentClient: ManagementClient {
    private(set) var requested: [Int] = []
    private let video: Bool
    private let delay: Duration?
    init(video: Bool = false, delay: Duration? = nil) {
        self.video = video
        self.delay = delay
    }
    func isOperationAvailable(_ method: String) async -> Bool {
        method != FedOperation.artifactReadRange.rawValue || video
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        if method == FedOperation.artifactStat.rawValue { return try await VideoPlayerTests.sealedVideo() }
        guard method == FedOperation.askAttachmentContent.rawValue, let index = params["index"] as? Int else {
            throw ManagementCallError(message: "not served: \(method)")
        }
        requested.append(index)
        if let delay { try await Task.sleep(for: delay) }
        let bytes = await Self.picture(index)
        return try JSONSerialization.data(withJSONObject: [
            "requestID": "ask_swipe", "index": index, "title": "Shot \(index + 1).png", "mime": "image/png",
            "byteCount": bytes.count, "contentB64": bytes.base64EncodedString(),
        ])
    }

    @MainActor
    private static func picture(_ index: Int) -> Data {
        let size = CGSize(width: 900, height: 1300)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).pngData { context in
            [UIColor.systemTeal, .systemIndigo, .systemPink, .systemBlue, .systemGreen][index % 5].setFill()
            context.fill(CGRect(origin: .zero, size: size))
            for row in 0..<7 {
                UIColor.white.withAlphaComponent(0.18).setFill()
                context.fill(CGRect(x: 65, y: 170 + row * 145, width: 770 - row * 60, height: 85))
            }
            ("SCREENSHOT \(index + 1)" as NSString).draw(at: CGPoint(x: 65, y: 60), withAttributes: [
                .font: UIFont.boldSystemFont(ofSize: 46), .foregroundColor: UIColor.white,
            ])
        }
    }
}
