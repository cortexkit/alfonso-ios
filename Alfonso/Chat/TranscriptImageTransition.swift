import UIKit

/// Geometry is independent of animation timing and of the display's refresh rate.
struct TranscriptImageTransitionGeometry {
    static let dimAlpha: CGFloat = 0.175
    static let displayCornerRadius: CGFloat = 55

    static func scale(distance: CGFloat) -> CGFloat {
        max(0.45, 1 - max(0, distance) / 900)
    }

    static func mask(viewport: CGSize, targetAspect: CGFloat, distance: CGFloat) -> CGRect {
        let progress = min(1, max(0, distance) / viewport.height)
        let targetHeight = min(viewport.height, viewport.width / max(0.01, targetAspect))
        return CGRect(x: 0, y: 0, width: viewport.width,
                      height: viewport.height + (targetHeight - viewport.height) * progress)
    }

    static func landing(image: CGRect, thumbnail: CGRect, viewport: CGSize,
                        thumbnailCornerRadius: CGFloat = 10,
                        aspectFill: Bool = true) -> (scale: CGFloat, center: CGPoint, crop: CGRect, cornerRadius: CGFloat) {
        // Tray and grouped transcript photos fill a centered crop. A lone
        // transcript photo fits, including any padding from pixel-rounded sizing.
        let horizontal = thumbnail.width / max(1, image.width)
        let vertical = thumbnail.height / max(1, image.height)
        let scale = aspectFill ? max(horizontal, vertical) : min(horizontal, vertical)
        let crop = CGRect(x: image.midX - thumbnail.width / scale / 2,
                          y: image.midY - thumbnail.height / scale / 2,
                          width: thumbnail.width / scale, height: thumbnail.height / scale)
        return (scale, CGPoint(
            x: thumbnail.midX + (viewport.width / 2 - image.midX) * scale,
            y: thumbnail.midY + (viewport.height / 2 - image.midY) * scale), crop, thumbnailCornerRadius / scale)
    }

    /// Keep the release's settle small in points, rather than letting a fixed
    /// spring exaggerate a long flight or disappear on a short one.
    static func collapseDamping(travel: CGFloat) -> CGFloat {
        let overshoot = min(0.04, 2.5 / max(1, travel))
        let decay = log(overshoot)
        return sqrt(decay * decay / (.pi * .pi + decay * decay))
    }
}

/// The photo surface shared by sent images and local composer previews. Each
/// screen keeps its own controls and supplies a live thumbnail lookup.
@MainActor
protocol TranscriptImageTransitionParticipant: UIViewController {
    var card: UIView { get }
    var cardMask: UIView { get }
    var dimmingView: UIView { get }
    var cardShadow: UIView { get }
    var closeButton: UIButton { get }
    var scrollView: UIScrollView { get }
    var openingAnimations: [UIViewPropertyAnimator] { get set }
    func zoomSourceView() -> UIView?
    func imageFrame(in view: UIView) -> CGRect
    func setChromeAlpha(_ alpha: CGFloat)
    func dismissViewer()
    func reportDismissal()
}

@MainActor
final class TranscriptImageTransition: NSObject, UIViewControllerAnimatedTransitioning {
    private weak var viewer: (any TranscriptImageTransitionParticipant)?
    private let presenting: Bool
    private var animator: UIViewPropertyAnimator?

    init(viewer: any TranscriptImageTransitionParticipant, presenting: Bool) {
        self.viewer = viewer
        self.presenting = presenting
    }

    func transitionDuration(using transitionContext: UIViewControllerContextTransitioning?) -> TimeInterval {
        presenting ? 0.32 : 0.35
    }

    func animateTransition(using transitionContext: UIViewControllerContextTransitioning) {
        interruptibleAnimator(using: transitionContext).startAnimation()
    }

    func interruptibleAnimator(using context: UIViewControllerContextTransitioning) -> any UIViewImplicitlyAnimating {
        if let animator { return animator }
        guard let viewer else { return UIViewPropertyAnimator() }
        let container = context.containerView
        if presenting {
            viewer.view.frame = context.finalFrame(for: viewer)
            container.addSubview(viewer.view)
            viewer.view.layoutIfNeeded()
        } else if let destination = context.view(forKey: .to) {
            container.insertSubview(destination, belowSubview: viewer.view)
            destination.frame = container.bounds
            destination.layoutIfNeeded()
        }
        let image = viewer.imageFrame(in: viewer.card)
        let source = viewer.zoomSourceView()
        let target = source.map { $0.convert($0.bounds, to: container) }
        let landing = target.map {
            TranscriptImageTransitionGeometry.landing(
                image: image, thumbnail: $0, viewport: viewer.card.bounds.size,
                thumbnailCornerRadius: (source?.layer.cornerRadius ?? 0) * $0.width / max(1, source?.bounds.width ?? 1),
                aspectFill: source?.contentMode != .scaleAspectFit)
        }
        let animation: UIViewPropertyAnimator
        if presenting {
            viewer.dimmingView.alpha = 0
            viewer.setChromeAlpha(0)
            if let landing {
                viewer.cardMask.layer.cornerCurve = source?.layer.cornerCurve ?? .circular
                viewer.card.transform = CGAffineTransform(scaleX: landing.scale, y: landing.scale)
                viewer.card.center = landing.center
                viewer.cardMask.frame = landing.crop
                viewer.cardMask.layer.cornerRadius = landing.cornerRadius
            } else {
                viewer.card.alpha = 0
            }
            viewer.syncShadow()
            animation = UIViewPropertyAnimator(duration: 0.32, curve: .easeOut) {
                viewer.card.transform = .identity
                viewer.card.alpha = 1
                viewer.setChromeAlpha(1)
                viewer.cardMask.frame = viewer.card.bounds
                viewer.cardMask.layer.cornerRadius = TranscriptImageTransitionGeometry.displayCornerRadius
                viewer.dimmingView.alpha = TranscriptImageTransitionGeometry.dimAlpha
                viewer.syncShadow()
            }
            let position = UIViewPropertyAnimator(duration: 0.25, curve: .easeOut) {
                viewer.card.center = CGPoint(x: viewer.view.bounds.midX, y: viewer.view.bounds.midY)
                viewer.cardShadow.center = viewer.card.center
            }
            viewer.openingAnimations = [animation, position]
            animation.addCompletion { [weak viewer] _ in viewer?.openingAnimations.removeAll() }
            position.startAnimation()
            // UIKit's modal bookkeeping finishes at installation, not at the spring's
            // tail. The visible card animation remains interruptible by a first drag.
            context.completeTransition(true)
        } else {
            UIView.animate(withDuration: 0.1, delay: 0, options: [.allowUserInteraction, .beginFromCurrentState]) {
                viewer.setChromeAlpha(0)
                viewer.card.backgroundColor = .clear
                viewer.cardShadow.alpha = 0
            }
            let damping: CGFloat
            if let target {
                let current = viewer.imageFrame(in: container)
                let travel = max(abs(current.minX - target.minX), abs(current.maxX - target.maxX),
                                 abs(current.minY - target.minY), abs(current.maxY - target.maxY))
                damping = TranscriptImageTransitionGeometry.collapseDamping(travel: travel)
            } else { damping = 0.88 }
            animation = UIViewPropertyAnimator(duration: 0.35, dampingRatio: damping) {
                if let landing {
                    viewer.cardMask.layer.cornerCurve = source?.layer.cornerCurve ?? .circular
                    viewer.card.transform = CGAffineTransform(scaleX: landing.scale, y: landing.scale)
                    viewer.card.center = landing.center
                    viewer.cardMask.frame = landing.crop
                    viewer.cardMask.layer.cornerRadius = landing.cornerRadius
                } else {
                    viewer.card.alpha = 0
                }
                viewer.dimmingView.alpha = 0
                viewer.card.layer.shadowOpacity = 0
            }
            animation.addCompletion { [weak viewer] position in
                let completed = position == .end && !context.transitionWasCancelled
                if completed {
                    // Reveal the live row before removing the flying image, so there
                    // is no frame with neither image. Cancellation must not reveal it.
                    viewer?.reportDismissal()
                    viewer?.view.removeFromSuperview()
                } else {
                    viewer?.restoreCard()
                }
                context.completeTransition(completed)
            }
        }
        animator = animation
        return animation
    }
}

extension TranscriptImageTransitionParticipant {
    var allowsInteractiveDismissal: Bool {
        let pinchState = scrollView.pinchGestureRecognizer?.state
        let pinching = pinchState == .began || pinchState == .changed
        return !pinching && scrollView.zoomScale <= scrollView.minimumZoomScale + 0.01
    }

    func syncShadow() {
        cardShadow.bounds = card.bounds
        cardShadow.center = card.center
        cardShadow.transform = card.transform
        cardShadow.layer.shadowPath = UIBezierPath(
            roundedRect: cardMask.frame, cornerRadius: cardMask.layer.cornerRadius).cgPath
    }

    func interruptOpening() {
        let transform = card.layer.presentation()?.affineTransform() ?? card.transform
        let position = card.layer.presentation()?.position ?? card.center
        let maskFrame = cardMask.layer.presentation()?.frame ?? cardMask.frame
        let radius = cardMask.layer.presentation()?.cornerRadius ?? cardMask.layer.cornerRadius
        let chromeAlpha = CGFloat(closeButton.layer.presentation()?.opacity ?? Float(closeButton.alpha))
        openingAnimations.filter { $0.state == .active }.forEach { $0.stopAnimation(true) }
        openingAnimations.removeAll()
        card.transform = transform
        card.center = position
        cardMask.frame = maskFrame
        cardMask.layer.cornerRadius = radius
        setChromeAlpha(chromeAlpha)
        syncShadow()
    }

    func restoreCard() {
        let animation = UIViewPropertyAnimator(duration: 0.25, dampingRatio: 0.86) {
            self.card.transform = .identity
            self.card.alpha = 1
            self.card.center = CGPoint(x: self.view.bounds.midX, y: self.view.bounds.midY)
            self.cardMask.frame = self.card.bounds
            self.cardMask.layer.cornerRadius = TranscriptImageTransitionGeometry.displayCornerRadius
            self.card.backgroundColor = .black
            self.setChromeAlpha(1)
            self.dimmingView.alpha = TranscriptImageTransitionGeometry.dimAlpha
            self.cardShadow.alpha = 1
            self.syncShadow()
        }
        animation.addCompletion { [weak self] _ in self?.openingAnimations.removeAll() }
        openingAnimations = [animation]
        animation.startAnimation()
    }
}

/// A fitted photo gives a one-finger drag to dismissal, including while its
/// opening animation is still running. Pinching or zooming the photo disables
/// the drag-to-dismiss gesture so the scroll view can pan and zoom the image.
@MainActor
final class TranscriptImageDragDismissal: NSObject, UIGestureRecognizerDelegate {
    private weak var viewer: (any TranscriptImageTransitionParticipant)?
    private var dragOrigin = CGPoint.zero
    private var dragScale: CGFloat = 1
    private var dragMask = CGRect.zero
    private var dragTargetAspect: CGFloat = 1

    init(viewer: any TranscriptImageTransitionParticipant) {
        self.viewer = viewer
        super.init()
        let drag = UIPanGestureRecognizer(target: self, action: #selector(dragged(_:)))
        drag.maximumNumberOfTouches = 1
        drag.delegate = self
        viewer.view.addGestureRecognizer(drag)
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let viewer else { return false }
        return viewer.allowsInteractiveDismissal && !viewer.isBeingDismissed
    }

    @objc func dragged(_ pan: UIPanGestureRecognizer) {
        guard let viewer else { return }
        let translation = pan.translation(in: viewer.view)
        switch pan.state {
        case .began:
            viewer.interruptOpening()
            dragOrigin = viewer.card.center
            dragScale = viewer.card.transform.a
            dragMask = viewer.cardMask.frame
            let target = viewer.zoomSourceView()?.bounds.size ?? viewer.imageFrame(in: viewer.card).size
            dragTargetAspect = target.width / max(1, target.height)
        case .changed:
            let distance = max(0, translation.y)
            let scale = dragScale * TranscriptImageTransitionGeometry.scale(distance: distance)
            viewer.card.transform = CGAffineTransform(scaleX: scale, y: scale)
            viewer.card.center = CGPoint(x: dragOrigin.x + translation.x, y: dragOrigin.y + translation.y)
            let mask = TranscriptImageTransitionGeometry.mask(
                viewport: viewer.card.bounds.size, targetAspect: dragTargetAspect, distance: distance)
            viewer.cardMask.frame = CGRect(x: dragMask.minX, y: dragMask.minY,
                                           width: dragMask.width, height: min(dragMask.height, mask.height))
            viewer.cardMask.layer.cornerRadius = TranscriptImageTransitionGeometry.displayCornerRadius
            viewer.dimmingView.alpha = TranscriptImageTransitionGeometry.dimAlpha
            viewer.syncShadow()
        case .ended:
            if translation.y > 120 || pan.velocity(in: viewer.view).y > 700 {
                viewer.dismissViewer()
            } else {
                viewer.restoreCard()
            }
        case .cancelled, .failed:
            viewer.restoreCard()
        default: break
        }
    }
}

@MainActor
final class TranscriptImageTopScrim: UIView {
    override class var layerClass: AnyClass { CAGradientLayer.self }

    init() {
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        let gradient = layer as! CAGradientLayer
        gradient.colors = [UIColor.black.withAlphaComponent(0.4).cgColor, UIColor.clear.cgColor]
        gradient.locations = [0, 1]
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }
}
