import UIKit

/// A capsule using the chat Stop recognizer: the ring starts on touching down,
/// but the recognized hold alone can approve a retirement by touch.
final class HireDecisionHold: UIView {
    private let capsule: AskPageButton
    private let track = CAShapeLayer()
    private let ring = CAShapeLayer()
    private let ramp = Haptics.HoldRamp(duration: HoldToConfirm.duration)
    private let accessibleConfirmation: (() -> Void)?
    private let approved: () -> Void

    init(_ title: String, traits: UITraitCollection, enabled: Bool,
         accessibleConfirmation: @escaping () -> Void, approved: @escaping () -> Void) {
        capsule = ApprovalUI.capsule(title, traits: traits, kind: .destructive, enabled: enabled, action: {})
        self.accessibleConfirmation = enabled ? accessibleConfirmation : nil
        self.approved = approved
        super.init(frame: .zero)
        addSubview(capsule)
        accessibilityIdentifier = "retire-hold"
        capsule.accessibilityLabel = title
        capsule.isAccessibilityElement = false
        isAccessibilityElement = true
        accessibilityLabel = title
        accessibilityTraits = enabled ? .button : [.button, .notEnabled]
        let hold = ComposerStopHoldRecognizer(target: self, action: #selector(recognized(_:)))
        hold.minimumPressDuration = HoldToConfirm.duration
        hold.allowableMovement = HoldToConfirm.allowedMovement
        hold.isEnabled = enabled
        hold.onPressingChanged = { [weak self] in self?.setPressing($0) }
        addGestureRecognizer(hold)
        for layer in [track, ring] {
            layer.fillColor = UIColor.clear.cgColor
            layer.lineWidth = ComposerMetrics.stopHoldRingWidth
            self.layer.addSublayer(layer)
        }
        ring.lineCap = .round
        setPressing(false)
        registerForTraitChanges(UITraitCollection.systemTraitsAffectingColorAppearance) { (view: Self, _) in view.setNeedsLayout() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used") }

    override func sizeThatFits(_ size: CGSize) -> CGSize { capsule.sizeThatFits(size) }

    override func accessibilityActivate() -> Bool {
        guard let accessibleConfirmation else { return false }
        accessibleConfirmation()
        return true
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        capsule.frame = bounds
        let width = ComposerMetrics.stopHoldRingWidth
        let outset = ComposerMetrics.stopHoldRingGap + width
        let frame = bounds.insetBy(dx: -outset, dy: -outset)
        let rect = CGRect(origin: .zero, size: frame.size).insetBy(dx: width / 2, dy: width / 2)
        let path = UIBezierPath(roundedRect: rect, cornerRadius: rect.height / 2).cgPath
        let ink = ApprovalUI.Palette.ink.resolvedColor(with: traitCollection).cgColor
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for layer in [track, ring] {
            layer.frame = frame
            layer.path = path
            layer.strokeColor = ink
        }
        CATransaction.commit()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { setPressing(false) }
    }

    @objc private func recognized(_ hold: UILongPressGestureRecognizer) {
        guard hold.state == .began else { return }
        ramp.complete()
        approved()
    }

    private func setPressing(_ pressing: Bool) {
        ring.removeAnimation(forKey: "hold")
        setProgress(pressing ? 1 : 0, visible: pressing)
        guard pressing else { ramp.cancel(); return }
        ramp.begin()
        let fill = CABasicAnimation(keyPath: "strokeEnd")
        fill.preferredFrameRateRange = AppFrameRate.standard
        fill.fromValue = 0
        fill.toValue = 1
        fill.duration = HoldToConfirm.duration
        fill.timingFunction = CAMediaTimingFunction(name: .linear)
        ring.add(fill, forKey: "hold")
    }

    private func setProgress(_ progress: CGFloat, visible: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        track.opacity = visible ? 0.18 : 0
        ring.strokeEnd = progress
        CATransaction.commit()
    }

    #if DEBUG
    func setProgressForTesting(_ progress: CGFloat) { setProgress(progress, visible: true) }
    #endif
}
