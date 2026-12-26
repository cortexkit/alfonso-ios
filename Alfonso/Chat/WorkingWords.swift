import UIKit

/// The soft light that sweeps across words naming what an Alfonso is doing,
/// as the desktop draws it: a band of the chat's paper colour, clear at its
/// edges, slides across the words every 3 seconds and is clipped to them, so
/// only the letters it crosses lighten. The render server moves it on its own
/// clock; nothing is laid out again for it.
@MainActor
final class WorkingWordsGlow {
    /// How wide the band is, and how far it travels: from just before the
    /// words to past the longest line they can take.
    static let band: CGFloat = 160
    static let travel: CGFloat = 960
    /// The sweep crosses in 2.25 s, then rests out of sight for 0.75 s.
    static let crossing: CFTimeInterval = 2.25
    static let period: CFTimeInterval = 3

    private let light = CAGradientLayer()
    private weak var label: UILabel?

    /// Puts the band over `label`'s words, clipping it to the label.
    init(over label: UILabel) {
        self.label = label
        label.layer.masksToBounds = true
        light.startPoint = CGPoint(x: 0, y: 0.5)
        light.endPoint = CGPoint(x: 1, y: 0.5)
        light.locations = [0, 0.5, 1]
        light.name = "working-glow"
        label.layer.addSublayer(light)
    }

    /// Takes the band off the label, for a label that goes on to show other
    /// words.
    func remove() {
        light.removeAllAnimations()
        light.removeFromSuperlayer()
        label?.layer.masksToBounds = false
    }

    /// Sizes the band to the label and starts the sweep, or keeps it resting
    /// before the words under Reduce Motion. Call after the label is laid out
    /// and when its traits change, so the band takes the current paper colour.
    func refresh() {
        guard let label else { return }
        let paper = AgentPagePalette.UIColors.paper.resolvedColor(with: label.traitCollection)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        light.colors = [paper.withAlphaComponent(0).cgColor, paper.withAlphaComponent(0.75).cgColor,
                        paper.withAlphaComponent(0).cgColor]
        light.frame = CGRect(x: -Self.band, y: 0, width: Self.band, height: label.bounds.height)
        CATransaction.commit()
        guard !UIAccessibility.isReduceMotionEnabled, !label.isHidden, label.window != nil else {
            light.removeAnimation(forKey: "sweep")
            return
        }
        guard light.animation(forKey: "sweep") == nil else { return }
        let sweep = CAKeyframeAnimation(keyPath: "transform.translation.x")
        sweep.preferredFrameRateRange = AppFrameRate.standard
        sweep.values = [0, Self.travel, Self.travel]
        sweep.keyTimes = [0, NSNumber(value: Self.crossing / Self.period), 1]
        sweep.duration = Self.period
        sweep.repeatCount = .infinity
        sweep.calculationMode = .linear
        sweep.preferredFrameRateRange = AppFrameRate.standard
        light.add(sweep, forKey: "sweep")
    }
}

/// A small ring with one part of it turning, beside "Working": the desktop's
/// spinner, 12 points across. It holds still under Reduce Motion.
final class WorkingSpinner: UIView {
    static let side: CGFloat = 12
    private let track = CAShapeLayer()
    private let arc = CAShapeLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        for layer in [track, arc] {
            layer.fillColor = UIColor.clear.cgColor
            layer.lineWidth = 1.5
            layer.lineCap = .round
            self.layer.addSublayer(layer)
        }
        arc.strokeEnd = 0.25
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        let ink = AgentPagePalette.UIColors.inkSoft.resolvedColor(with: traitCollection)
        let path = UIBezierPath(ovalIn: bounds.insetBy(dx: 0.75, dy: 0.75)).cgPath
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for layer in [track, arc] {
            layer.frame = bounds
            layer.path = path
        }
        track.strokeColor = ink.withAlphaComponent(0.25).cgColor
        arc.strokeColor = ink.cgColor
        CATransaction.commit()
        turn()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        turn()
    }

    private func turn() {
        guard window != nil, !UIAccessibility.isReduceMotionEnabled else {
            arc.removeAnimation(forKey: "turn")
            return
        }
        guard arc.animation(forKey: "turn") == nil else { return }
        let turn = CABasicAnimation(keyPath: "transform.rotation.z")
        turn.preferredFrameRateRange = AppFrameRate.standard
        turn.fromValue = 0
        turn.toValue = 2 * Double.pi
        turn.duration = 0.9
        turn.repeatCount = .infinity
        arc.add(turn, forKey: "turn")
    }
}
