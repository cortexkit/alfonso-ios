import AVKit
import Observation
import UIKit

struct AttachmentPagePosition: Equatable {
    let index: Int
    let count: Int
    var text: String { String(localized: .Asks.stepPlace(number: index + 1, count: count)) }
    var accessibilityLabel: String { String(localized: .Asks.attachmentPosition(number: index + 1, count: count)) }
}

@MainActor
@Observable
final class AskAttachmentReaderState {
    let model: AskListViewModel
    let requestID: String
    let items: [OpenAskAttachment]
    let reviewTarget: ReviewTarget?
    let computerName: String?
    /// Set by the question's page while its question is open.
    var goesWithAnswer = false
    private(set) var index: Int
    @ObservationIgnored private var pages: [Int: AskAttachmentPageState] = [:]
    @ObservationIgnored private var fetches: [Int: Task<Void, Never>] = [:]
    private var isClosed = false

    init(model: AskListViewModel, requestID: String, items: [OpenAskAttachment],
         opening: AskAttachmentRef, reviewTarget: ReviewTarget? = nil, computerName: String? = nil) {
        precondition(!items.isEmpty)
        self.model = model
        self.requestID = requestID
        self.items = items
        // Notes go to the Fonso that asked. While its question lies with
        // another Fonso, the person can read the files but not write on them.
        self.reviewTarget = model.recipient(of: requestID) == nil ? reviewTarget : nil
        self.computerName = computerName
        index = items.firstIndex { $0.ref == opening } ?? 0
    }

    var current: OpenAskAttachment { items[index] }
    var position: AttachmentPagePosition? {
        items.count > 1 ? AttachmentPagePosition(index: index, count: items.count) : nil
    }
    var nearby: ClosedRange<Int> { max(0, index - 1)...min(items.count - 1, index + 1) }

    /// Only neighbouring page containers decode and own images.
    var nearbyImages: [Int: AttachmentPagerImage] {
        var images: [Int: AttachmentPagerImage] = [:]
        for index in nearby {
            guard case let .loaded(payload) = model.attachmentFetchState(requestID: requestID, ref: items[index].ref),
                  AskDetailView.isImage(mime: payload.mime), let data = payload.data else { continue }
            images[index] = AttachmentPagerImage(data: data, title: items[index].title)
        }
        return images
    }

    func select(_ next: Int) {
        guard items.indices.contains(next), next != index else { return }
        pages[index]?.leave()
        index = next
    }

    func page(at index: Int) -> AskAttachmentPageState {
        if let page = pages[index] { return page }
        let page = AskAttachmentPageState(item: items[index], requestID: requestID,
                                          client: model.attachmentClient(for: requestID), services: model.reviews,
                                          goesWithAnswer: goesWithAnswer)
        pages[index] = page
        return page
    }

    /// Fetch bytes, not decoded images. Videos keep their range-based loader
    /// and start only on the current page, rather than downloading whole.
    func prefetch() async {
        let current = index
        let indices = nearby.filter { !VideoPlayerModel.isVideo(mime: items[$0].mime, title: items[$0].title) }
        await withTaskGroup(of: Void.self) { group in
            for index in indices {
                group.addTask {
                    await ManagementReadPriority.withBackground(if: index != current) { await self.fetch(index) }
                }
            }
        }
    }

    /// A read belongs to the reader, not a transient page. A
    /// swipe must not cancel a read that the new page still needs as a neighbour.
    func fetch(_ index: Int) async {
        guard !isClosed else { return }
        if let task = fetches[index] { await task.value; return }
        let ref = items[index].ref
        let task = Task { [weak self, model, requestID] in
            await model.fetchAttachment(requestID: requestID, ref: ref)
            self?.fetches[index] = nil
        }
        fetches[index] = task
        await task.value
    }

    func close() {
        isClosed = true
        for task in fetches.values { task.cancel() }
        for page in pages.values {
            page.leave()
            page.page?.close()
        }
    }
}

/// Lightweight page-owned state survives eviction of its rendered view. It
/// holds no image, and a video player exists only while its page is current.
@MainActor
@Observable
final class AskAttachmentPageState {
    let page: PageViewModel?
    @ObservationIgnored private var review: ReviewReaderModel?
    private(set) var video: VideoPlayerModel?
    private let item: OpenAskAttachment
    private let requestID: String
    private let client: any ManagementClient
    private let services: ReviewServices
    /// Whether the question is still open, so notes written here go with its
    /// answer.
    private let goesWithAnswer: Bool
    private var hasOpened = false

    init(item: OpenAskAttachment, requestID: String, client: any ManagementClient,
         services: ReviewServices = .shared, goesWithAnswer: Bool = false) {
        self.services = services
        self.goesWithAnswer = goesWithAnswer
        self.item = item
        self.requestID = requestID
        self.client = client
        page = item.page(requestID: requestID, client: client)
    }

    func loadVideo(isCurrent: () -> Bool) async {
        let video = VideoPlayerModel(address: item.ref.address(requestID: requestID), client: client, title: item.title)
        self.video = video
        await video.load()
        // The file check in video.load() can finish after a swipe leaves this page.
        if Task.isCancelled || !isCurrent() || self.video !== video { video.stop() }
    }

    func leave() {
        video?.stop()
        video = nil
    }

    func openDocument() {
        guard !hasOpened else { return }
        hasOpened = true
        page?.showPage()
    }

    /// Build the note-capable reader before displaying the loaded file.
    /// Rendering a plain Markdown reader first would lay out the document twice.
    func review(for state: AskAttachmentFetchState?, target: ReviewTarget?, cache: AskAttachmentCache) -> ReviewReaderModel? {
        guard case let .loaded(payload) = state, let checksum = payload.sha256 else { return nil }
        if review?.sha256 != checksum {
            review = ReviewReaderModel.forAttachment(payload, ref: item.ref, requestID: requestID, target: target,
                                                     client: client, services: services, cache: cache)
            review?.goesWithAnswer = goesWithAnswer
        }
        return review
    }
}

struct AttachmentPagerImage {
    let data: Data
    let title: String
}

/// Image scroll views are direct children, so the pager and zoomer can
/// coordinate their pan gestures without a hosting view between them.
final class AttachmentPageContainer: UIView {
    private(set) var imageScrollView: ZoomingImageScrollView?
    private(set) var document: UIViewController?
    private var imageData: Data?
    private let imageDivider = UIView()

    @discardableResult
    func update(image: AttachmentPagerImage?, isCurrent: Bool, parent: UIViewController,
                content: () -> UIViewController) -> Bool {
        if imageData == image?.data, imageScrollView != nil || document != nil {
            if !isCurrent, imageScrollView?.zoomScale != imageScrollView?.minimumZoomScale { resetZoom() }
            if !isCurrent { (document as? AskAttachmentPageController)?.returnToFittedScale() }
            return false
        }
        imageData = image?.data
        if let image, let decoded = UIImage(data: image.data) {
            removeDocument()
            imageScrollView?.removeFromSuperview()
            let scrollView = ZoomingImageScrollView(image: decoded)
            scrollView.isAccessibilityElement = true
            scrollView.accessibilityTraits = .image
            scrollView.accessibilityLabel = image.title
            addSubview(scrollView)
            imageScrollView = scrollView
            imageDivider.backgroundColor = AgentPagePalette.UIColors.hairline
            addSubview(imageDivider)
        } else {
            imageDivider.removeFromSuperview()
            imageScrollView?.removeFromSuperview()
            imageScrollView = nil
            if document == nil {
                let controller = content()
                parent.addChild(controller)
                addSubview(controller.view)
                controller.didMove(toParent: parent)
                document = controller
            }
        }
        setNeedsLayout()
        return true
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let dividerHeight = 1 / traitCollection.displayScale
        imageDivider.frame = CGRect(x: 0, y: 0, width: bounds.width, height: dividerHeight)
        imageScrollView?.frame = CGRect(x: 0, y: dividerHeight, width: bounds.width,
                                        height: max(0, bounds.height - dividerHeight))
        document?.view.frame = bounds
    }

    func resetZoom() {
        guard let imageScrollView else { return }
        imageScrollView.setZoomScale(imageScrollView.minimumZoomScale, animated: false)
    }

    func removeDocument() {
        document?.willMove(toParent: nil)
        document?.view.removeFromSuperview()
        document?.removeFromParent()
        document = nil
    }
}

/// Native paging around ordinary page containers. Image scroll views are
/// direct children of those containers, with no hosting view in their ancestry.
final class AttachmentPagingScrollView: UIScrollView {
    var move: ((Int) -> Bool)?

    override func accessibilityScroll(_ direction: UIAccessibilityScrollDirection) -> Bool {
        switch direction {
        case .left: return move?(1) ?? false
        case .right: return move?(-1) ?? false
        default: return false
        }
    }
}

@MainActor
final class AttachmentPagerController: UIViewController, UIScrollViewDelegate {
    static let pageGap: CGFloat = 16
    let scrollView = AttachmentPagingScrollView()
    let count: Int
    private(set) var selection: Int
    private(set) var pages: [Int: AttachmentPageContainer] = [:]
    private var images: [Int: AttachmentPagerImage]
    private let select: (Int) -> Void
    private let content: (Int) -> UIViewController
    private(set) var neighbourhoodsApplied = 0
    private(set) var pagesReconfigured = 0
    private var pageSize: CGSize = .zero
    var pageStride: CGFloat { pageSize.width + (count > 1 ? Self.pageGap : 0) }

    init(count: Int, selection: Int, select: @escaping (Int) -> Void,
          images: [Int: AttachmentPagerImage] = [:], content: @escaping (Int) -> UIViewController) {
        self.count = count
        self.selection = selection
        self.select = select
        self.content = content
        self.images = images
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        scrollView.isPagingEnabled = count > 1
        scrollView.isScrollEnabled = count > 1
        scrollView.isDirectionalLockEnabled = true
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.showsVerticalScrollIndicator = false
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.delegate = self
        view.clipsToBounds = true
        view.backgroundColor = AgentPagePalette.UIColors.paper
        scrollView.move = { [weak self] step in
            guard let self else { return false }
            return self.move(to: self.selection + step, animated: true)
        }
        view.addSubview(scrollView)
        rebuildPages()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let stride = view.bounds.width + (count > 1 ? Self.pageGap : 0)
        scrollView.setFrameKeepingBounce(CGRect(x: 0, y: 0, width: stride, height: view.bounds.height))
        scrollView.contentSize = CGSize(width: stride * CGFloat(count), height: view.bounds.height)
        for (index, page) in pages {
            page.frame = CGRect(x: CGFloat(index) * stride, y: 0,
                                     width: view.bounds.width, height: view.bounds.height)
        }
        if pageSize != view.bounds.size {
            pageSize = view.bounds.size
            scrollView.contentOffset = CGPoint(x: CGFloat(selection) * pageStride, y: 0)
        }
        updateDrawingVisibility()
    }

    func update(images: [Int: AttachmentPagerImage]) {
        self.images = images
        if isViewLoaded { rebuildPages() }
    }

    @discardableResult
    func move(to index: Int, animated: Bool) -> Bool {
        guard (0..<count).contains(index), index != selection else { return false }
        selection = index
        select(index)
        if isViewLoaded {
            rebuildPages()
            view.setNeedsLayout()
            view.layoutIfNeeded()
            scrollView.setContentOffset(CGPoint(x: CGFloat(index) * pageStride, y: 0), animated: animated)
            UIAccessibility.post(notification: .pageScrolled,
                                 argument: AttachmentPagePosition(index: index, count: count).accessibilityLabel)
        }
        return true
    }

    private func rebuildPages() {
        let nearby = max(0, selection - 1)...min(count - 1, selection + 1)
        let previous = Set(pages.keys)
        for index in Array(pages.keys) where !nearby.contains(index) {
            let page = pages.removeValue(forKey: index)!
            page.removeDocument()
            page.removeFromSuperview()
        }
        for index in nearby {
            let page = pages[index] ?? AttachmentPageContainer()
            if pages[index] == nil {
                pages[index] = page
                scrollView.addSubview(page)
            }
            if page.update(image: images[index], isCurrent: index == selection, parent: self, content: { content(index) }) {
                pagesReconfigured += 1
            }
        }
        if previous != Set(pages.keys) {
            neighbourhoodsApplied += 1
            scrollView.accessibilityElements = nearby.compactMap { pages[$0] }
            view.setNeedsLayout()
        }
        updateDrawingVisibility()
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) { updateDrawingVisibility() }

    private func updateDrawingVisibility() {
        let viewport = CGRect(origin: scrollView.contentOffset, size: view.bounds.size)
        for (index, page) in pages {
            let visible = page.frame.isEmpty ? index == selection : page.frame.intersects(viewport)
            (page.document as? AskAttachmentPageController)?.setDrawingVisible(visible)
        }
    }

    func scrollViewWillEndDragging(_ scrollView: UIScrollView, withVelocity velocity: CGPoint,
                                  targetContentOffset: UnsafeMutablePointer<CGPoint>) {
        guard pageStride > 0 else { return }
        let proposed = Int((targetContentOffset.pointee.x / pageStride).rounded())
        let index = min(count - 1, max(0, min(selection + 1, max(selection - 1, proposed))))
        targetContentOffset.pointee.x = CGFloat(index) * pageStride
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        settle()
    }
    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate {
            settle()
        }
    }

    private func settle() {
        guard pageStride > 0 else { return }
        let index = Int((scrollView.contentOffset.x / pageStride).rounded())
        _ = move(to: index, animated: false)
    }

}

/// Renders one mounted page. The lightweight model stays in the reader when
/// the page leaves the three-page window.
final class AskAttachmentPageController: UIViewController {
    private enum Input: Equatable {
        case document(AskAttachmentFetchState?)
        case html
        case video(VideoPlayback, AVPlayer?)
    }

    private let reader: AskAttachmentReaderState
    private let index: Int
    private let owned: AskAttachmentPageState
    private let item: OpenAskAttachment
    private let isVideo: Bool
    private let divider = UIView()
    private var picker: PageModePickerController?
    private var bodyController: UIViewController?
    private var bodyView: UIView?
    private var input: Input?
    private var isDrawingVisible = false
    private(set) var surfacesReconfigured = 0

    init(reader: AskAttachmentReaderState, index: Int) {
        self.reader = reader
        self.index = index
        owned = reader.page(at: index)
        item = reader.items[index]
        isVideo = VideoPlayerModel.isVideo(mime: item.mime, title: item.title)
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func willMove(toParent parent: UIViewController?) {
        super.willMove(toParent: parent)
        if parent == nil { (bodyView as? PDFReaderSurface)?.discardForEviction() }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        divider.backgroundColor = AgentPagePalette.UIColors.hairline
        if let page = owned.page {
            let controller = PageModePickerController(model: page)
            picker = controller
            attach(controller)
        }
        view.addSubview(divider)
        observe()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let height = picker?.height(for: view.bounds.width) ?? 0
        picker?.view.frame = CGRect(x: 0, y: 0, width: view.bounds.width, height: height)
        let traits = view.traitCollection
        // The document divider was a full point at accessibility sizes.
        let rule = traits.preferredContentSizeCategory.isAccessibilityCategory ? 1 : 1 / max(1, traits.displayScale)
        divider.frame = CGRect(x: 0, y: height, width: view.bounds.width, height: rule)
        bodyView?.frame = CGRect(x: 0, y: height + rule, width: view.bounds.width,
                                height: max(0, view.bounds.height - height - rule))
    }

    override func preferredContentSizeDidChange(forChildContentContainer container: any UIContentContainer) {
        super.preferredContentSizeDidChange(forChildContentContainer: container)
        if container === picker { view.setNeedsLayout() }
    }

    private func attach(_ child: UIViewController) {
        addChild(child)
        view.addSubview(child.view)
        child.didMove(toParent: self)
    }

    private func observe() {
        let newInput = withObservationTracking { () -> Input in
            if isVideo { return .video(owned.video?.playback ?? .checking, owned.video?.player) }
            if owned.page?.mode == .page { return .html }
            return .document(reader.model.attachmentFetchState(requestID: reader.requestID, ref: item.ref))
        } onChange: { [weak self] in
            Task { @MainActor in self?.observe() }
        }
        guard input != newInput else { return }
        input = newInput
        surfacesReconfigured += 1
        bodyController?.willMove(toParent: nil)
        bodyView?.removeFromSuperview()
        bodyController?.removeFromParent()
        bodyController = nil
        bodyView = nil
        switch newInput {
        case .html:
            if let page = owned.page { show(PageContentController(model: page)) }
        case .document(let state): showDocument(state)
        case .video(let status, let player): showVideo(status, player: player)
        }
        view.setNeedsLayout()
    }

    private func show(_ content: UIView) {
        bodyView = content
        (content as? AskAttachmentMarkdownScroll)?.isViewportVisible = isDrawingVisible
        view.addSubview(content)
    }

    func setDrawingVisible(_ visible: Bool) {
        guard visible != isDrawingVisible else { return }
        isDrawingVisible = visible
        (bodyView as? AskAttachmentMarkdownScroll)?.isViewportVisible = visible
    }

    /// A PDF left behind in the pager goes back to its fitted scale, as an
    /// image does, so it pages sideways again when the reader returns to it.
    func returnToFittedScale() {
        (bodyView as? PDFReaderSurface)?.returnToFit()
    }

    private func show(_ controller: UIViewController) {
        bodyController = controller
        bodyView = controller.view
        attach(controller)
    }

    private func retryDocument() {
        Task { [reader, index] in await reader.fetch(index) }
    }

    private func retryVideo() {
        Task { [owned, reader, index] in await owned.loadVideo { reader.index == index } }
    }

    private func showVideo(_ status: VideoPlayback, player: AVPlayer?) {
        let retry = { [weak self] in self?.retryVideo() ?? () }
        switch status {
        case .checking: show(AskAttachmentMessage())
        case .playing:
            guard let player else { return }
            let controller = AVPlayerViewController()
            controller.player = player
            controller.view.backgroundColor = .black
            show(controller)
        case .stillBeingWritten:
            show(AskAttachmentMessage(symbol: "hourglass", symbolLabel: String(localized: .Asks.videoPendingHeading), title: String(localized: .Asks.videoPendingTitle),
                detail: String(localized: .Asks.videoPendingDetail), retry: retry))
        case .refused(let message):
            show(AskAttachmentMessage(symbol: "nosign", symbolLabel: String(localized: .Asks.videoStoppedHeading), title: String(localized: .Asks.videoUnsupported), detail: message))
        case .failed(let message):
            show(AskAttachmentMessage(symbol: "exclamationmark.triangle", symbolLabel: String(localized: .Asks.contextWarning),
                title: String(localized: .Asks.videoPlayFailed), detail: message, retry: retry))
        }
    }

    private func showDocument(_ state: AskAttachmentFetchState?) {
        let review = reader.reviewTarget.flatMap { target in
            owned.review(for: state, target: target, cache: reader.model.attachmentCache)
        }
        if case .loaded = state, case let .artifact(artifact) = item.ref,
           let computer = reader.model.attachmentClient(for: reader.requestID).computerID {
            reader.model.reviews.news.opened(artifact: artifact, on: computer)
        }
        switch DocumentReading.of(state) {
        case .loading: show(AskAttachmentMessage())
        case .markdown where review != nil:
            if let review { show(ReviewReaderSurface(model: review, source: false)) }
        case .markdown(let text): show(AskAttachmentMarkdownScroll(markdown: text))
        case .plain(let text): show(AskAttachmentLiteralScroll(text: text, kind: .plain))
        case .columnar(let text): show(AskAttachmentLiteralScroll(text: text, kind: .columnar))
        case .source where review != nil:
            if let review { show(ReviewReaderSurface(model: review, source: true)) }
        case .source(let text, let line): show(AskAttachmentLiteralScroll(text: text, kind: .source(line: line)))
        case .image(let data):
            if let image = UIImage(data: data) {
                let zoom = ZoomingImageScrollView(image: image)
                zoom.isAccessibilityElement = true
                zoom.accessibilityTraits = .image
                zoom.accessibilityLabel = item.title
                show(zoom)
            }
        case .pdf(let data): show(PDFReaderSurface(data: data))
        case .undecodablePDF: show(PDFReaderSurface.unreadableNotice())
        case .undecodableText:
            show(AskAttachmentMessage(symbol: "exclamationmark.triangle", symbolLabel: String(localized: .Asks.contextWarning),
                                      title: String(localized: .Asks.attachmentNotText)))
        case .undecodableImage:
            show(AskAttachmentMessage(symbol: "exclamationmark.triangle", symbolLabel: String(localized: .Asks.contextWarning),
                                      title: String(localized: .Asks.attachmentNotImage)))
        case .unknown(let digest):
            show(AskAttachmentMessage(symbol: "doc", symbolLabel: String(localized: .Asks.attachmentUnsupportedHeading),
                                      title: String(localized: .Asks.attachmentUnsupportedBody), detail: digest))
        case .refused, .failed:
            guard let failure = state?.failure else { return }
            show(AskAttachmentMessage(failed: item, failure: failure, computerName: reader.computerName,
                                      retry: { [weak self] in self?.retryDocument() }))
        }
    }
}
