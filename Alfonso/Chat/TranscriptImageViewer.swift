import ImageIO
import UIKit
import UniformTypeIdentifiers

struct TranscriptImageDelivery: Sendable {
    /// The encoded picture. Empty for a picture the app drew itself, which is
    /// shown as it is instead of being encoded and decoded again.
    let bytes: Data
    let pixelSize: CGSize
    private let drawn: UIImage?

    /// The picture to show, or nil when `bytes` can't be decoded.
    var image: UIImage? { drawn ?? UIImage(data: bytes) }

    init(drawn image: UIImage, pixelSize: CGSize) {
        bytes = Data()
        drawn = image
        self.pixelSize = pixelSize
    }

    @MainActor
    init?(bytes: Data, pixelSize: CGSize? = nil) {
        guard let image = UIImage(data: bytes) else { return nil }
        let encoded = OccipitalMedia.imageSize(bytes).map { CGSize(width: $0.width, height: $0.height) }
        let resolvedSize = pixelSize ?? encoded ?? image.pixelSize
        guard resolvedSize.width > 0, resolvedSize.height > 0 else { return nil }
        self.bytes = bytes
        self.pixelSize = resolvedSize
        drawn = nil
    }

    func hasMorePixels(than other: TranscriptImageDelivery) -> Bool {
        pixelSize.width * pixelSize.height > other.pixelSize.width * other.pixelSize.height
    }
}

/// Supplies pixels without tying the viewer to the transcript's thumbnail cache.
///
/// The initial delivery opens immediately. Later deliveries let another provider
/// replace it with better pixels without rebuilding or re-presenting the viewer.
@MainActor
protocol TranscriptImageSourceProviding {
    var identity: TranscriptImageSource.Identity { get }
    var initialDelivery: TranscriptImageDelivery { get }
    func subsequentDeliveries() -> AsyncStream<TranscriptImageDelivery>
    /// Whether the initial delivery is only a preview and the original isn't
    /// here. It is true while the original loads, and stays true if it can't be
    /// loaded.
    var fullImageUnavailable: Bool { get }
    var keptPhotoKey: SentPhotoKey? { get }
}

extension TranscriptImageSourceProviding {
    var fullImageUnavailable: Bool { false }
    var keptPhotoKey: SentPhotoKey? { nil }
}

/// Stable identity and replaceable bytes for one image shown by the transcript.
struct TranscriptImageSource: TranscriptImageSourceProviding {
    enum Identity: Hashable {
        case attachment(TranscriptAttachmentThumbnailReference)
        case localSent(messageID: String, attachmentIndex: Int)
        case localTurn(messageID: String, previewIndex: Int)
        case spokenMessage(entryID: String, mediaIndex: Int)
        case diagram(UUID)
        case toolResult(sha256: String)
    }

    let identity: Identity
    let initialDelivery: TranscriptImageDelivery
    let keptPhotoKey: SentPhotoKey?
    /// Loads the whole file when `initialDelivery` is only its small version,
    /// or answers nil when it can't be loaded.
    let wholeFile: (@Sendable () async -> Data?)?
    private let deliveryUpdates: @MainActor () -> AsyncStream<TranscriptImageDelivery>

    var bytes: Data { initialDelivery.bytes }
    var pixelSize: CGSize { initialDelivery.pixelSize }

    @MainActor
    init?(
        identity: Identity,
        bytes: Data,
        pixelSize: CGSize? = nil,
        keptPhotoKey: SentPhotoKey? = nil,
        wholeFile: (@Sendable () async -> Data?)? = nil,
        subsequentDeliveries: @escaping @MainActor () -> AsyncStream<TranscriptImageDelivery> = {
            AsyncStream { $0.finish() }
        }
    ) {
        guard let delivery = TranscriptImageDelivery(bytes: bytes, pixelSize: pixelSize) else {
            return nil
        }
        self.identity = identity
        self.initialDelivery = delivery
        self.deliveryUpdates = subsequentDeliveries
        self.keptPhotoKey = keptPhotoKey
        self.wholeFile = wholeFile
    }

    init(
        identity: Identity,
        initialDelivery: TranscriptImageDelivery,
        subsequentDeliveries: @escaping @MainActor () -> AsyncStream<TranscriptImageDelivery>
    ) {
        self.identity = identity
        self.initialDelivery = initialDelivery
        self.deliveryUpdates = subsequentDeliveries
        self.keptPhotoKey = nil
        self.wholeFile = nil
    }

    @MainActor
    func subsequentDeliveries() -> AsyncStream<TranscriptImageDelivery> {
        deliveryUpdates()
    }
}

/// Adds one viewer-scoped original-image request to an already visible thumbnail.
///
/// The source keeps no full-resolution reply after handing it to the viewer. A new
/// viewer gets a new source, so transport failures can retry on the next open while a
/// coded refusal cannot spin inside the screen that received it.
@MainActor
final class TranscriptAttachmentFullImageSource: TranscriptImageSourceProviding {
    let identity: TranscriptImageSource.Identity
    let initialDelivery: TranscriptImageDelivery
    let keptPhotoKey: SentPhotoKey?

    private let harness: String
    private let session: String
    private let reference: TranscriptAttachmentThumbnailReference
    private let client: any ManagementClient
    private let recordRefusal: @MainActor () -> Void
    private var didStart = false
    private var fetchTask: Task<Void, Never>?
    private(set) var fullImageUnavailable = true

    init(
        source: any TranscriptImageSourceProviding,
        harness: String,
        session: String,
        reference: TranscriptAttachmentThumbnailReference,
        client: any ManagementClient,
        recordRefusal: @escaping @MainActor () -> Void
    ) {
        identity = source.identity
        initialDelivery = source.initialDelivery
        self.harness = harness
        self.session = session
        self.reference = reference
        self.client = client
        self.recordRefusal = recordRefusal
        keptPhotoKey = source.keptPhotoKey
    }

    func subsequentDeliveries() -> AsyncStream<TranscriptImageDelivery> {
        guard didStart == false else {
            return AsyncStream { $0.finish() }
        }
        didStart = true

        return AsyncStream { continuation in
            let harness = harness
            let session = session
            let reference = reference
            let client = client
            let recordRefusal = recordRefusal
            let task = Task { @MainActor [weak self] in
                defer { continuation.finish() }
                do {
                    let reply = try await client.agentAttachmentFull(
                        harness: harness, session: session, reference: reference)
                    guard Task.isCancelled == false else { return }
                    switch reply {
                    case .unavailable:
                        recordRefusal()
                    case .available(let image):
                        guard let delivery = TranscriptImageDelivery(
                            bytes: image.bytes,
                            pixelSize: CGSize(width: image.width, height: image.height))
                        else { return }
                        self?.fullImageUnavailable = false
                        continuation.yield(delivery)
                    }
                } catch {
                    // A coded daemon error has answered the request and is stable for
                    // this conversation screen. An uncoded transport failure remains
                    // retryable when the reader opens the image again.
                    if (error as? ManagementCallError)?.code != nil {
                        recordRefusal()
                    }
                }
            }
            fetchTask = task
            continuation.onTermination = { @Sendable _ in task.cancel() }
        }
    }
}

/// Opens a photo this phone sent from the phone's own full-size copy, and asks
/// the computer only when that copy is gone. A picture a Fonso sent opens the
/// same way: `kept` then loads its whole file, and there is no fallback.
///
/// A photo the reader sent a moment ago would otherwise open at thumbnail
/// size and then download back from the computer at full size.
@MainActor
final class TranscriptKeptPhotoSource: TranscriptImageSourceProviding {
    let identity: TranscriptImageSource.Identity
    let initialDelivery: TranscriptImageDelivery
    let keptPhotoKey: SentPhotoKey?

    private let kept: @Sendable () async -> Data?
    private let fallback: (any TranscriptImageSourceProviding)?
    private var didStart = false
    private(set) var fullImageUnavailable = true

    /// `kept` reads the phone's copy. `fallback` is asked only when there is
    /// none; nil means the photo is never fetched from the computer.
    init(
        source: any TranscriptImageSourceProviding,
        kept: @escaping @Sendable () async -> Data?,
        fallback: (any TranscriptImageSourceProviding)?
    ) {
        identity = source.identity
        initialDelivery = source.initialDelivery
        self.kept = kept
        self.fallback = fallback
        keptPhotoKey = source.keptPhotoKey
    }

    func subsequentDeliveries() -> AsyncStream<TranscriptImageDelivery> {
        guard didStart == false else {
            return AsyncStream { $0.finish() }
        }
        didStart = true

        return AsyncStream { continuation in
            let kept = kept
            let fallback = fallback
            let task = Task { @MainActor [weak self] in
                defer { continuation.finish() }
                if let bytes = await kept(), let delivery = TranscriptImageDelivery(bytes: bytes) {
                    guard Task.isCancelled == false else { return }
                    // These are the original bytes, so there is nothing
                    // better to fetch. They are delivered even when they are no
                    // larger than what is showing, because Share hands them over.
                    self?.fullImageUnavailable = false
                    continuation.yield(delivery)
                    return
                }
                guard let fallback else { return }
                for await delivery in fallback.subsequentDeliveries() {
                    continuation.yield(delivery)
                }
                self?.fullImageUnavailable = fallback.fullImageUnavailable
            }
            continuation.onTermination = { @Sendable _ in task.cancel() }
        }
    }
}

/// Navigation chrome frames measured from the conversation that presents the viewer.
///
/// The leading control is the system back button and the trailing control is the
/// conversation-content menu. Capturing those realized controls keeps the viewer
/// coupled to UIKit's navigation-bar geometry instead of maintaining a second set
/// of offsets that can drift when the system chrome changes.
@MainActor
struct ConversationNavigationChromeGeometry: Equatable {
    static let edgeCenterInset: CGFloat = 38
    static let centerOffsetFromSafeAreaTop: CGFloat = 22
    static let leadingDiameter: CGFloat = 44
    static let trailingDiameter: CGFloat = 36

    let leadingFrame: CGRect
    let trailingFrame: CGRect

    /// Where the viewer draws its share control: the conversation's trailing
    /// CENTER at the leading control's DIAMETER. The conversation's own trailing
    /// control is smaller than its back button, and mirroring that made the
    /// viewer's two buttons visibly unequal — a pair floating over one black
    /// backdrop reads as one set of controls and should match in size, while the
    /// centers still align with the chrome underneath.
    var viewerTrailingFrame: CGRect {
        let diameter = Self.leadingDiameter
        return CGRect(
            x: trailingFrame.midX - diameter / 2,
            y: trailingFrame.midY - diameter / 2,
            width: diameter,
            height: diameter)
    }

    static func derived(in bounds: CGRect, safeAreaInsets: UIEdgeInsets) -> Self {
        let centerY = bounds.minY + safeAreaInsets.top + centerOffsetFromSafeAreaTop
        return Self(
            leadingFrame: CGRect(
                x: bounds.minX + edgeCenterInset - leadingDiameter / 2,
                y: centerY - leadingDiameter / 2,
                width: leadingDiameter,
                height: leadingDiameter),
            trailingFrame: CGRect(
                x: bounds.maxX - edgeCenterInset - trailingDiameter / 2,
                y: centerY - trailingDiameter / 2,
                width: trailingDiameter,
                height: trailingDiameter))
    }

    static func captured(by presenter: UIViewController, in window: UIWindow) -> Self? {
        var ancestor: UIViewController? = presenter
        var navigationBar: UINavigationBar?
        while let current = ancestor {
            if let navigationController = current as? UINavigationController {
                navigationBar = navigationController.navigationBar
                break
            }
            if let enclosing = current.navigationController {
                navigationBar = enclosing.navigationBar
                break
            }
            ancestor = current.parent
        }
        guard let navigationBar,
              let leading = largestFrame(
                in: navigationBar,
                window: window,
                matching: { view in
                    view is UIControl
                        && view.convert(view.bounds, to: window).midX < window.bounds.midX
                }),
              let trailing = largestFrame(
                in: navigationBar,
                window: window,
                matching: {
                     $0.accessibilityLabel == ChatDetailGear.accessibilityLabel
                })
        else { return nil }
        return Self(leadingFrame: leading, trailingFrame: trailing)
    }

    private static func largestFrame(
        in root: UIView,
        window: UIWindow,
        matching predicate: (UIView) -> Bool
    ) -> CGRect? {
        var candidates: [CGRect] = []
        func visit(_ view: UIView) {
            if predicate(view), view.isHidden == false, view.alpha > 0 {
                let accessibilityFrame = window.convert(view.accessibilityFrame, from: nil)
                let frame = accessibilityFrame.isEmpty
                    ? view.convert(view.bounds, to: window)
                    : accessibilityFrame
                if frame.isEmpty == false, frame.isNull == false {
                    candidates.append(frame)
                }
            }
            view.subviews.forEach(visit)
        }
        visit(root)
        return candidates.max { lhs, rhs in
            lhs.width * lhs.height < rhs.width * rhs.height
        }
    }
}

/// Everything presentation needs from the tapped row without retaining its recycled view.
@MainActor
struct TranscriptImageSelection {
    let source: any TranscriptImageSourceProviding
    /// The transcript's thumbnail of this image as it is on screen now, or nil
    /// when no thumbnail of it is on screen. It is looked up by the image's
    /// identity each time it is called, never kept: the zoom transition calls
    /// it as the viewer opens and again as it starts to close, and by then the
    /// transcript may have scrolled or rebuilt the row, so the tapped view can
    /// be in the wrong place or show another message.
    let sourceView: () -> UIView?
    let navigationChrome: ConversationNavigationChromeGeometry?

    init(
        source: any TranscriptImageSourceProviding,
        sourceView: @escaping () -> UIView?,
        navigationChrome: ConversationNavigationChromeGeometry? = nil
    ) {
        self.source = source
        self.sourceView = sourceView
        self.navigationChrome = navigationChrome
    }
}

private extension UIImage {
    var pixelSize: CGSize {
        if let cgImage {
            return CGSize(width: cgImage.width, height: cgImage.height)
        }
        return CGSize(width: size.width * scale, height: size.height * scale)
    }
}


/// A black, full-screen image viewport independent of the transcript's image loader.
///
/// The whole page grows out of the thumbnail as an interruptible rounded card.
/// The viewer owns the visual completion, so restoring the transcript and
/// accepting input never have to wait for a system transition's spring tail.
@MainActor
final class TranscriptImageViewerViewController: UIViewController, UIScrollViewDelegate, TranscriptImageTransitionParticipant {
    private enum Route { case close, share }

    /// One source pixel may cover at most one physical display pixel while zooming —
    /// the density at which a source stops adding detail. Higher-resolution sources
    /// automatically earn a higher ceiling from this rule.
    static let maximumSourcePixelsPerDisplayPixel: CGFloat = 1

    /// Magnification every image is allowed regardless of its pixel density.
    ///
    /// The density rule alone reads as a broken pinch on exactly the images a reader
    /// most wants to inspect: a phone screenshot fitted to the phone's own screen is
    /// already near one source pixel per display pixel, so its density ceiling is ~1x
    /// and two fingers do nothing. Readers magnify to READ SOMETHING SMALL — a log
    /// line, a diff hunk — and softness past native density is expected and under
    /// their control, the same trade Photos makes. The floor guarantees that range;
    /// the density rule still lifts the ceiling above it for larger sources.
    static let magnificationFloor: CGFloat = 4

    let source: any TranscriptImageSourceProviding
    let scrollView = UIScrollView()
    let imageView: UIImageView
    let closeButton = UIButton(type: .system)
    let shareButton = UIButton(type: .system)
    private let canShare = AppStores.current.reachesOutside
    let card = UIView()
    let cardMask = UIView()
    let dimmingView = UIView()
    let cardShadow = UIView()
    let topScrim = TranscriptImageTopScrim()
    let previewNotice = UILabel()
    var openingAnimations: [UIViewPropertyAnimator] = []
    private var dragDismissal: TranscriptImageDragDismissal?
    private var viewportSize = CGSize.zero
    private let sourceView: () -> UIView?
    private let navigationChrome: ConversationNavigationChromeGeometry?
    /// Called once, when the viewer has finished closing: after the collapse
    /// into the thumbnail lands, or after the fade-out when there was no
    /// thumbnail on screen to collapse into.
    var onDismiss: (() -> Void)?

    /// What is on screen, with the bytes it was decoded from.
    private(set) var shown: TranscriptImageDelivery
    /// Makes the system's share sheet for an item. The sheet calls the closure
    /// when it is done with the item. Tests put a plain page in its place,
    /// because making a real one asks a service of iOS that can keep a busy
    /// simulator waiting for good.
    var makeShareSheet: (Any, @escaping () -> Void) -> UIViewController = { item, finish in
        let activity = UIActivityViewController(activityItems: [item], applicationActivities: nil)
        activity.completionWithItemsHandler = { _, _, _, _ in finish() }
        return activity
    }
    private var currentPixelSize: CGSize
    private var laidOutViewportSize = CGSize.zero
    private var hasReportedDismissal = false
    private var imageUpdateTask: Task<Void, Never>?
    private(set) var imagesInstalled = 1
    private(set) var viewportLayouts = 0

    init?(selection: TranscriptImageSelection) {
        let delivery = selection.source.initialDelivery
        guard let image = delivery.image else { return nil }
        self.source = selection.source
        self.shown = delivery
        self.currentPixelSize = delivery.pixelSize
        self.imageView = UIImageView(image: image)
        self.sourceView = selection.sourceView
        self.navigationChrome = selection.navigationChrome
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .custom
        modalPresentationCapturesStatusBarAppearance = true
        transitioningDelegate = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    deinit {
        imageUpdateTask?.cancel()
    }

    override var prefersStatusBarHidden: Bool { true }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        dimmingView.backgroundColor = .black
        dimmingView.isUserInteractionEnabled = false
        view.addSubview(dimmingView)
        cardShadow.isUserInteractionEnabled = false
        cardShadow.layer.shadowColor = UIColor.black.cgColor
        cardShadow.layer.shadowRadius = 20
        cardShadow.layer.shadowOpacity = 0.35
        cardShadow.layer.shadowOffset = CGSize(width: 0, height: 8)
        view.addSubview(cardShadow)
        view.addSubview(card)
        cardMask.backgroundColor = .black
        card.mask = cardMask
        dragDismissal = TranscriptImageDragDismissal(viewer: self)
        let view = card
        view.backgroundColor = .black

        scrollView.backgroundColor = .clear
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.delegate = self
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.showsVerticalScrollIndicator = false
        scrollView.bouncesZoom = true
        scrollView.decelerationRate = .fast
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scrollView)

        imageView.contentMode = .scaleAspectFit
        imageView.isAccessibilityElement = true
        imageView.accessibilityLabel = String(localized: .Chat.imageFull)
        imageView.accessibilityIdentifier = "transcript-image-viewer-image"
        imageView.isUserInteractionEnabled = true
        scrollView.addSubview(imageView)

        configureChrome()
        configureGestures()
        previewNotice.text = String(localized: .Chat.imagePreviewOnly)
        previewNotice.textColor = .white
        previewNotice.font = .preferredFont(forTextStyle: .footnote)
        previewNotice.numberOfLines = 0
        previewNotice.textAlignment = .center
        previewNotice.backgroundColor = UIColor.black.withAlphaComponent(0.6)
        previewNotice.isHidden = true
        previewNotice.isUserInteractionEnabled = false
        previewNotice.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(previewNotice)
        NSLayoutConstraint.activate([
            previewNotice.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 24),
            previewNotice.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -24),
            previewNotice.bottomAnchor.constraint(equalTo: card.safeAreaLayoutGuide.bottomAnchor, constant: -24),
        ])

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])

        // A preview isn't what a person means to share, so Share waits for the
        // original, or for the notice that it isn't available.
        shareButton.isEnabled = !source.fullImageUnavailable
        startImageUpdates()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        ensureImageLayout(preservingZoomScale: false)
        UIAccessibility.post(notification: .screenChanged, argument: closeButton)
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        // Nonanimated dismissals may skip the animator. Animated collapses have
        // already revealed the thumbnail before completing the transition.
        if isBeingDismissed { reportDismissal() }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if viewportSize != view.bounds.size {
            viewportSize = view.bounds.size
            dimmingView.frame = view.bounds
            card.bounds = view.bounds
            card.center = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
            cardMask.frame = card.bounds
            syncShadow()
        }
        // The manually sized card must lay out its scroll viewport before the
        // image fit or the opening transition measures a zero-sized viewport.
        card.layoutIfNeeded()
        ensureImageLayout(preservingZoomScale: false)
    }

    static func maximumZoomScale(
        sourcePixelSize: CGSize,
        viewportSize: CGSize,
        displayScale: CGFloat
    ) -> CGFloat {
        guard sourcePixelSize.width > 0, sourcePixelSize.height > 0,
              viewportSize.width > 0, viewportSize.height > 0,
              displayScale > 0
        else { return 1 }
        let fitted = aspectFitSize(source: sourcePixelSize, viewport: viewportSize)
        guard fitted.width > 0, fitted.height > 0 else { return 1 }
        let horizontalDensity = sourcePixelSize.width / (fitted.width * displayScale)
        let verticalDensity = sourcePixelSize.height / (fitted.height * displayScale)
        let nativePixelCeiling = min(horizontalDensity, verticalDensity)
            * maximumSourcePixelsPerDisplayPixel
        return max(magnificationFloor, nativePixelCeiling)
    }

    static func aspectFitSize(source: CGSize, viewport: CGSize) -> CGSize {
        guard source.width > 0, source.height > 0,
              viewport.width > 0, viewport.height > 0
        else { return .zero }
        let scale = min(viewport.width / source.width, viewport.height / source.height)
        return CGSize(width: source.width * scale, height: source.height * scale)
    }

    static func allowsDragDismissal(
        zoomScale: CGFloat, minimumZoomScale: CGFloat
    ) -> Bool {
        zoomScale <= minimumZoomScale + 0.01
    }

    /// The thumbnail the zoom transition grows out of and collapses into,
    /// looked up when the transition asks, or nil when it isn't on screen.
    /// UIKit then closes the viewer without a thumbnail to land on.
    func zoomSourceView() -> UIView? {
        sourceView()
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }

    func scrollViewWillBeginZooming(
        _ scrollView: UIScrollView, with view: UIView?
    ) {
        updateGestureOwnership(pinchIsActive: true)
    }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        updateCenteringInsets()
        let pinchState = scrollView.pinchGestureRecognizer?.state
        updateGestureOwnership(
            pinchIsActive: pinchState == .began || pinchState == .changed)
    }

    func scrollViewDidEndZooming(
        _ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat
    ) {
        updateGestureOwnership()
    }

    func imageFrame(in view: UIView) -> CGRect {
        imageView.convert(imageView.bounds, to: view)
    }

    /// At its fitted size the image has nothing to pan, so the scroll view's
    /// own pan stays off and a drag reaches the zoom transition's dismissal.
    /// Zoomed in, the scroll view pans the image.
    func updateGestureOwnership(pinchIsActive: Bool = false) {
        let dragAllowed = Self.allowsDragDismissal(
            zoomScale: scrollView.zoomScale,
            minimumZoomScale: scrollView.minimumZoomScale)
        scrollView.panGestureRecognizer.isEnabled = dragAllowed == false || pinchIsActive
        scrollView.pinchGestureRecognizer?.isEnabled = true
    }

    private func configureChrome() {
        let view = card
        topScrim.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(topScrim)
        NSLayoutConstraint.activate([
            topScrim.topAnchor.constraint(equalTo: view.topAnchor),
            topScrim.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            topScrim.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            topScrim.heightAnchor.constraint(equalToConstant: 140),
        ])
        configureChromeButton(
            closeButton,
            symbol: "xmark",
            label: String(localized: .Chat.imageClose),
            diameter: navigationChrome?.leadingFrame.width
                ?? ConversationNavigationChromeGeometry.leadingDiameter)
        configureChromeButton(
            shareButton,
            symbol: "square.and.arrow.up",
            label: String(localized: .Chat.imageShare),
            diameter: navigationChrome?.viewerTrailingFrame.width
                ?? ConversationNavigationChromeGeometry.leadingDiameter)
        closeButton.accessibilityIdentifier = "transcript-image-viewer-close"
        shareButton.accessibilityIdentifier = "transcript-image-viewer-share"
        shareButton.isHidden = !canShare
        closeButton.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        shareButton.addTarget(self, action: #selector(shareTapped), for: .touchUpInside)

        view.addSubview(closeButton)
        view.addSubview(shareButton)
        if let navigationChrome {
            NSLayoutConstraint.activate([
                closeButton.leadingAnchor.constraint(
                    equalTo: view.leadingAnchor, constant: navigationChrome.leadingFrame.minX),
                closeButton.topAnchor.constraint(
                    equalTo: view.topAnchor, constant: navigationChrome.leadingFrame.minY),
                closeButton.widthAnchor.constraint(
                    equalToConstant: navigationChrome.leadingFrame.width),
                closeButton.heightAnchor.constraint(
                    equalToConstant: navigationChrome.leadingFrame.height),
                shareButton.leadingAnchor.constraint(
                    equalTo: view.leadingAnchor,
                    constant: navigationChrome.viewerTrailingFrame.minX),
                shareButton.topAnchor.constraint(
                    equalTo: view.topAnchor,
                    constant: navigationChrome.viewerTrailingFrame.minY),
                shareButton.widthAnchor.constraint(
                    equalToConstant: navigationChrome.viewerTrailingFrame.width),
                shareButton.heightAnchor.constraint(
                    equalToConstant: navigationChrome.viewerTrailingFrame.height),
            ])
        } else {
            let closeInset = ConversationNavigationChromeGeometry.edgeCenterInset
                - ConversationNavigationChromeGeometry.leadingDiameter / 2
            let shareInset = ConversationNavigationChromeGeometry.edgeCenterInset
                - ConversationNavigationChromeGeometry.leadingDiameter / 2
            NSLayoutConstraint.activate([
                closeButton.leadingAnchor.constraint(
                    equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: closeInset),
                closeButton.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
                closeButton.widthAnchor.constraint(
                    equalToConstant: ConversationNavigationChromeGeometry.leadingDiameter),
                closeButton.heightAnchor.constraint(
                    equalToConstant: ConversationNavigationChromeGeometry.leadingDiameter),
                shareButton.trailingAnchor.constraint(
                    equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -shareInset),
                shareButton.topAnchor.constraint(
                    equalTo: view.safeAreaLayoutGuide.topAnchor,
                    constant: ConversationNavigationChromeGeometry.centerOffsetFromSafeAreaTop
                        - ConversationNavigationChromeGeometry.leadingDiameter / 2),
                shareButton.widthAnchor.constraint(
                    equalToConstant: ConversationNavigationChromeGeometry.leadingDiameter),
                shareButton.heightAnchor.constraint(
                    equalToConstant: ConversationNavigationChromeGeometry.leadingDiameter),
            ])
        }
    }

    private func configureChromeButton(
        _ button: UIButton,
        symbol: String,
        label: String,
        diameter: CGFloat
    ) {
        var configuration = UIButton.Configuration.plain()
        configuration.image = UIImage(
            systemName: symbol,
            withConfiguration: UIImage.SymbolConfiguration(
                pointSize: 18, weight: .semibold))
        configuration.baseForegroundColor = .white
        configuration.background.backgroundColor = UIColor.white.withAlphaComponent(0.12)
        configuration.background.cornerRadius = diameter / 2
        button.configuration = configuration
        // The system's colour for a disabled button follows the phone's light
        // or dark appearance, and in light it can't be seen on this black page.
        button.configurationUpdateHandler = { button in
            button.configuration?.imageColorTransformer = button.isEnabled ? nil
                : UIConfigurationColorTransformer { _ in .white.withAlphaComponent(0.35) }
        }
        button.accessibilityLabel = label
        button.translatesAutoresizingMaskIntoConstraints = false
    }

    private func configureGestures() {
        let doubleTap = UITapGestureRecognizer(
            target: self, action: #selector(doubleTapped(_:)))
        doubleTap.numberOfTapsRequired = 2
        imageView.addGestureRecognizer(doubleTap)

        scrollView.pinchGestureRecognizer?.isEnabled = true
        updateGestureOwnership()
    }

    private func startImageUpdates() {
        let deliveries = source.subsequentDeliveries()
        imageUpdateTask = Task { [weak self] in
            for await delivery in deliveries {
                guard Task.isCancelled == false else { return }
                self?.install(delivery)
            }
            guard !Task.isCancelled, let self else { return }
            self.previewNotice.isHidden = !self.source.fullImageUnavailable
            // With the notice on screen the person knows they share a preview.
            self.shareButton.isEnabled = true
        }
    }

    private func stopImageUpdates() {
        imageUpdateTask?.cancel()
        imageUpdateTask = nil
    }

    private func install(_ delivery: TranscriptImageDelivery) {
        guard let image = delivery.image else { return }
        imagesInstalled += 1
        imageView.image = image
        shown = delivery
        shareButton.isEnabled = true
        // The same size lays out the same way. Laying it out again would only
        // move a picture the reader has already zoomed into.
        guard currentPixelSize != delivery.pixelSize else { return }
        currentPixelSize = delivery.pixelSize
        if scrollView.bounds.width > 0, scrollView.bounds.height > 0 {
            layoutImageContent(preservingZoomScale: true)
        }
    }

    private func ensureImageLayout(preservingZoomScale: Bool) {
        let viewportSize = scrollView.bounds.size
        let expectedSize = Self.aspectFitSize(
            source: currentPixelSize, viewport: viewportSize)
        guard expectedSize != .zero,
              viewportSize != laidOutViewportSize || imageView.bounds.size != expectedSize
        else { return }
        laidOutViewportSize = viewportSize
        layoutImageContent(preservingZoomScale: preservingZoomScale)
    }

    private func layoutImageContent(preservingZoomScale: Bool) {
        viewportLayouts += 1
        let viewportSize = scrollView.bounds.size
        let previousZoom = preservingZoomScale ? scrollView.zoomScale : 1
        // The point of the picture in the middle of the screen, as a fraction of
        // its size, so that new pixels don't move what the person zoomed into.
        let previousSize = scrollView.contentSize
        let middle = previousZoom > 1 && previousSize.width > 0 && previousSize.height > 0
            ? CGPoint(x: scrollView.bounds.midX / previousSize.width, y: scrollView.bounds.midY / previousSize.height) : nil
        scrollView.zoomScale = 1
        let fittedSize = Self.aspectFitSize(
            source: currentPixelSize, viewport: viewportSize)
        imageView.frame = CGRect(origin: .zero, size: fittedSize)
        scrollView.contentSize = fittedSize
        scrollView.minimumZoomScale = 1
        scrollView.maximumZoomScale = Self.maximumZoomScale(
            sourcePixelSize: currentPixelSize,
            viewportSize: viewportSize,
            displayScale: view.window?.screen.scale ?? traitCollection.displayScale)
        scrollView.zoomScale = min(scrollView.maximumZoomScale, max(1, previousZoom))
        updateCenteringInsets()
        if let middle { center(on: middle) }
        updateGestureOwnership()
    }

    private func center(on middle: CGPoint) {
        let inset = scrollView.contentInset, size = scrollView.contentSize, viewport = scrollView.bounds.size
        func offset(_ target: CGFloat, leading: CGFloat, end: CGFloat) -> CGFloat { max(-leading, min(target, max(-leading, end))) }
        scrollView.contentOffset = CGPoint(
            x: offset(middle.x * size.width - viewport.width / 2, leading: inset.left, end: size.width + inset.right - viewport.width),
            y: offset(middle.y * size.height - viewport.height / 2, leading: inset.top, end: size.height + inset.bottom - viewport.height))
    }

    private func updateCenteringInsets() {
        let horizontal = max(
            0, (scrollView.bounds.width - scrollView.contentSize.width) / 2)
        let vertical = max(
            0, (scrollView.bounds.height - scrollView.contentSize.height) / 2)
        scrollView.contentInset = UIEdgeInsets(
            top: vertical, left: horizontal, bottom: vertical, right: horizontal)
    }

    @objc private func closeTapped() {
        navigate(to: .close)
    }

    @objc private func shareTapped() {
        navigate(to: .share)
    }

    private func navigate(to route: Route) {
        switch route {
        case .close:
            dismissViewer()
        case .share:
            guard canShare, let image = imageView.image else { return }
            // The sheet gets a file when it can, because an image in memory is
            // encoded again by whatever receives it.
            let file = TranscriptImageShareFile(shown.bytes)
            let activity = makeShareSheet(file?.url ?? image) { file?.remove() }
            if let popover = activity.popoverPresentationController {
                popover.sourceView = shareButton
                popover.sourceRect = shareButton.bounds
            }
            present(activity, animated: true)
        }
    }

    @objc private func doubleTapped(_ recognizer: UITapGestureRecognizer) {
        let minimum = scrollView.minimumZoomScale
        let maximum = scrollView.maximumZoomScale
        guard maximum > minimum else { return }
        if scrollView.zoomScale > minimum + 0.01 {
            scrollView.setZoomScale(minimum, animated: true)
            return
        }

        let target = min(maximum, minimum * 2)
        let point = recognizer.location(in: imageView)
        let size = CGSize(
            width: scrollView.bounds.width / target,
            height: scrollView.bounds.height / target)
        scrollView.zoom(to: CGRect(
            x: point.x - size.width / 2,
            y: point.y - size.height / 2,
            width: size.width,
            height: size.height), animated: true)
    }

    func dismissViewer() {
        // Stop transport before the dismissal animation. Waiting for completion lets
        // a fast reply decode a large image for a screen that is already leaving.
        stopImageUpdates()
        interruptOpening()
        dismiss(animated: true)
    }

    func setChromeAlpha(_ alpha: CGFloat) {
        closeButton.alpha = alpha
        shareButton.alpha = alpha
        topScrim.alpha = alpha
        previewNotice.alpha = alpha
    }


    func reportDismissal() {
        guard hasReportedDismissal == false else { return }
        hasReportedDismissal = true
        stopImageUpdates()
        imageView.image = nil
        onDismiss?()
    }
}

/// A picture's bytes, unchanged, in a file of their own type that the share
/// sheet reads. The file goes with the last reference to this object, so it is
/// also deleted when a sheet is dismissed without saying that it is done.
final class TranscriptImageShareFile {
    let url: URL

    /// Nil when there are no bytes, as for a picture the app drew itself, or
    /// when they can't be written.
    init?(_ bytes: Data, folder: URL = FileManager.default.temporaryDirectory
        .appendingPathComponent("AlfonsoSharedPictures", isDirectory: true)) {
        guard let source = CGImageSourceCreateWithData(bytes as CFData, nil),
              let type = CGImageSourceGetType(source).flatMap({ UTType($0 as String) }),
              let suffix = type.preferredFilenameExtension else { return nil }
        // The file's name shows in the sheet and where the picture is saved, so
        // what makes it unique is its folder.
        let own = folder.appendingPathComponent(UUID().uuidString, isDirectory: true)
        url = own.appendingPathComponent(String(localized: .Chat.imageFileName)).appendingPathExtension(suffix)
        do {
            try FileManager.default.createDirectory(at: own, withIntermediateDirectories: true)
            try bytes.write(to: url, options: .completeFileProtectionUntilFirstUserAuthentication)
        } catch {
            return nil
        }
    }

    deinit { remove() }

    func remove() { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
}

extension TranscriptImageViewerViewController: UIViewControllerTransitioningDelegate, UIGestureRecognizerDelegate {
    func animationController(forPresented presented: UIViewController, presenting: UIViewController,
                             source: UIViewController) -> (any UIViewControllerAnimatedTransitioning)? {
        TranscriptImageTransition(viewer: self, presenting: true)
    }

    func animationController(forDismissed dismissed: UIViewController) -> (any UIViewControllerAnimatedTransitioning)? {
        TranscriptImageTransition(viewer: self, presenting: false)
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        dragDismissal?.gestureRecognizerShouldBegin(gestureRecognizer) ?? false
    }
}

#if DEBUG
@MainActor
final class TranscriptImageViewerFixtureHost: UINavigationController {
    private enum Route { case conversation }

    init() {
        super.init(nibName: nil, bundle: nil)
        setViewControllers([UIViewController(), controller(for: .conversation)], animated: false)
    }

    required init?(coder: NSCoder) { nil }

    static func makeController() -> UIViewController {
        let environment = ProcessInfo.processInfo.environment
        if environment["ALFONSO_COMPOSER_BANNER_FIXTURE"] != nil { return ComposerBannerRenderFixture.makeController() }
        if environment["ALFONSO_INLINE_QUOTE_FIXTURE"] != nil { return InlineQuoteRenderFixture.makeController() }
        if environment["ALFONSO_SEND_MORPH_SPIKE"] != nil { return SendMorphSpikeFixture.makeController() }
        return TranscriptImageViewerFixtureHost()
    }

    private func controller(for route: Route) -> UIViewController {
        switch route {
        case .conversation:
            return ConversationScreenController(label: "Image viewer fixture", session: "image-viewer-fixture",
                sender: TranscriptImageViewerFixtureSender(), client: Self.imageClient(),
                levelWiring: .fixture(level: nil))
        }
    }

    private static func imageClient() -> TranscriptImageViewerFixtureClient {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let size = CGSize(width: 1_800, height: 1_200)
        let bytes = UIGraphicsImageRenderer(size: size, format: format).pngData { context in
            UIColor(red: 0.08, green: 0.12, blue: 0.22, alpha: 1).setFill()
            context.fill(CGRect(origin: .zero, size: size))
            for column in 0..<12 {
                let color = column.isMultiple(of: 2)
                    ? UIColor.systemTeal : UIColor.systemIndigo
                color.withAlphaComponent(0.72).setFill()
                context.fill(CGRect(
                    x: CGFloat(column) * 150, y: CGFloat(column % 3) * 110,
                    width: 90, height: 900))
            }
            let title = "FULL RESOLUTION 1800 × 1200"
            title.draw(
                at: CGPoint(x: 120, y: 500),
                withAttributes: [
                    .font: UIFont.systemFont(ofSize: 72, weight: .bold),
                    .foregroundColor: UIColor.white,
                ])
        }
        return TranscriptImageViewerFixtureClient(bytes: bytes)
    }
}

private struct TranscriptImageViewerFixtureClient: ManagementClient {
    let bytes: Data

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        let reply: [String: Any]
        switch method {
        case FedOperation.sessionTranscriptPage.rawValue:
            let precedingMessages: [[String: Any]] = (0..<10).map { ordinal in
                [
                    "ordinal": ordinal,
                    "role": "assistant", "replyMethod": "text",
                    "text": "Fixture turn \(ordinal + 1) keeps the image row near the composer so keyboard-driven movement is visible on screen.",
                    "blockSummaries": [],
                    "createdAtMs": 1_787_299_990_000 + ordinal * 1_000,
                ]
            }
            let imageMessage: [String: Any] = [
                "ordinal": 10,
                "role": "user",
                "messageId": "viewer_fixture_message",
                "text": "Tap the image, zoom it, then drag down or close it.",
                "blockSummaries": [],
                "files": [[
                    "mime": "image/png",
                    "filename": "viewer-fixture.png",
                    "byteCount": bytes.count,
                    "sha256": AttachmentUploadPlan.digestHex(of: bytes),
                    "width": 1_800,
                    "height": 1_200,
                ]],
                "createdAtMs": 1_787_300_000_000,
            ]
            reply = [
                "messages": precedingMessages + [imageMessage],
                "reachedStart": true,
            ]
        case FedOperation.sessionMedia.rawValue:
            if params["size"] as? String == "thumb", let image = UIImage(data: bytes) {
                let thumbnail = UIGraphicsImageRenderer(size: CGSize(width: 900, height: 600)).pngData { _ in
                    image.draw(in: CGRect(x: 0, y: 0, width: 900, height: 600))
                }
                reply = ["data": thumbnail.base64EncodedString(), "mime": "image/png", "width": 900, "height": 600]
            } else {
                let offset = params["offset"] as? Int ?? 0
                let piece = bytes.subdata(in: offset..<min(offset + OccipitalMedia.pieceBytes, bytes.count))
                reply = ["data": piece.base64EncodedString(), "mime": "image/png", "size": bytes.count, "offset": offset]
            }
        default:
            reply = ["ok": true]
        }
        return try JSONSerialization.data(withJSONObject: reply)
    }

    func isOperationAvailable(_ method: String) async -> Bool { true }
}

private actor TranscriptImageViewerFixtureSender: AlfonChatSender {
    func availability() async -> AlfonChatAvailability { .available }

    func send(
        _ message: String, _ attachments: [MessageAttachment], clientMessageID _: String
    ) async throws -> EnqueueMessageOutcome {
        .delivered
    }
}
#endif
