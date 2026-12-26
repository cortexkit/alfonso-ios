import UIKit

/// A fading ring played by Core Animation without waking the main thread.
final class PulseHaloView: UIView {
    static let animationKey = "pulse"
    static let duration: CFTimeInterval = 1.6

    let ring = CALayer()
    private var color: UIColor = .clear
    private var ringAlpha: CGFloat = 0
    private var scale: CGFloat = 1
    private var animates = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        // The ring is only ever seen mid-animation; at rest it is invisible.
        ring.opacity = 0
        layer.addSublayer(ring)
        // iOS strips running animations when the app leaves the foreground.
        NotificationCenter.default.addObserver(
            self, selector: #selector(restart),
            name: UIApplication.willEnterForegroundNotification, object: nil)
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: PulseHaloView, _: UITraitCollection) in
            view.applyColor()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func configure(color: UIColor, alpha: CGFloat, scale: CGFloat, animates: Bool) {
        let changed = scale != self.scale || animates != self.animates
        self.color = color
        ringAlpha = alpha
        self.scale = scale
        self.animates = animates
        applyColor()
        if changed { restart() }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        ring.frame = bounds
        ring.cornerRadius = bounds.width / 2
        CATransaction.commit()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        // A view leaving the window loses its animations, so one coming
        // back, as a reused page does, starts its pulse again.
        restart()
    }

    private func applyColor() {
        ring.backgroundColor = color.resolvedColor(with: traitCollection).withAlphaComponent(ringAlpha).cgColor
    }

    @objc private func restart() {
        ring.removeAnimation(forKey: Self.animationKey)
        guard animates, window != nil else { return }
        let grow = CABasicAnimation(keyPath: "transform.scale")
        grow.preferredFrameRateRange = AppFrameRate.standard
        grow.fromValue = 1
        grow.toValue = scale
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.preferredFrameRateRange = AppFrameRate.standard
        fade.fromValue = 1
        fade.toValue = 0
        let pulse = CAAnimationGroup()
        pulse.preferredFrameRateRange = AppFrameRate.standard
        pulse.animations = [grow, fade]
        pulse.duration = Self.duration
        pulse.timingFunction = CAMediaTimingFunction(name: .easeOut)
        pulse.repeatCount = .infinity
        ring.add(pulse, forKey: Self.animationKey)
    }
}
