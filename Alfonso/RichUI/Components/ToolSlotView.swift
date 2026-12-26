import UIKit

@MainActor
final class ToolSlotView: ToolMeasuredView {
    private(set) var look: ToolSlotTiming.Look = .notKept
    private var waiting: Bool
    private let lines: Int
    private let padding: CGFloat
    private var context: ToolComponentContext
    private var content: UIView?
    private let skeleton = CAGradientLayer()
    private let skeletonMask = CAShapeLayer()
    private var deadlineTask: Task<Void, Never>?

    init(box: CGSize, waiting: Bool, lines: Int, context: ToolComponentContext, content: UIView?, padding: CGFloat = 0) {
        self.waiting = waiting
        self.lines = lines
        self.padding = padding
        self.context = context
        self.content = content
        super.init(box: box)
        if padding > 0 {
            backgroundColor = AgentCodeBlockScrollView.codeBackground
            layer.cornerRadius = AgentCodeBlockScrollView.cornerRadius
        }
        layer.addSublayer(skeleton)
        skeleton.mask = skeletonMask
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: ToolSlotView, _) in
            view.updateSkeletonColors()
        }
        skeleton.startPoint = CGPoint(x: 0, y: 0.5)
        skeleton.endPoint = CGPoint(x: 1, y: 0.5)
        skeleton.locations = [0, 0.5, 1]
        updateSkeletonColors()
        if let content { addSubview(content) }
        NotificationCenter.default.addObserver(self, selector: #selector(motionChanged),
                                              name: UIAccessibility.reduceMotionStatusDidChangeNotification, object: nil)
        refresh()
    }

    deinit { deadlineTask?.cancel() }

    /// Called with the newly evaluated children, never by the deadline clock.
    /// The owner has already checked that filling preserves the row's height.
    func update(waiting: Bool, context: ToolComponentContext, content: UIView?) {
        self.waiting = waiting
        self.context = context
        self.content?.removeFromSuperview()
        self.content = content
        if let content { addSubview(content) }
        refresh()
    }

    private func refresh() {
        deadlineTask?.cancel()
        deadlineTask = nil
        look = context.timing.look(waiting: waiting, nowMs: context.nowMs())
        content?.isHidden = look != .filled
        skeleton.isHidden = look == .filled || (padding > 0 && look == .notKept)
        isAccessibilityElement = look != .filled
        accessibilityLabel = look == .loading ? RichStateWording.loading : RichStateWording.unavailable
        updateSkeleton()
        if look == .loading, let deadline = context.timing.deadlineMs {
            let seconds = max((deadline - context.nowMs()) / 1_000, 0)
            deadlineTask = Task { @MainActor [weak self] in
                do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
                guard let self else { return }
                self.refresh()
            }
        }
        setNeedsLayout()
    }

    @objc private func motionChanged() { updateSkeleton() }

    /// Core Animation drops a repeating animation when its layer leaves the
    /// window, as a reused row or a backgrounded app does, so a loading Slot
    /// starts its shimmer again when it comes back.
    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { updateSkeleton() }
    }

    private func updateSkeletonColors() {
        let muted = RichPalette.hairline.resolvedColor(with: traitCollection)
        skeleton.colors = [muted.withAlphaComponent(0.5).cgColor, muted.cgColor, muted.withAlphaComponent(0.5).cgColor]
    }

    private func updateSkeleton() {
        skeleton.opacity = look == .notKept ? 0.45 : 1
        guard look == .loading, !context.reduceMotion() else {
            skeleton.removeAnimation(forKey: "loading")
            return
        }
        guard skeleton.animation(forKey: "loading") == nil else { return }
        let motion = CABasicAnimation(keyPath: "locations")
        motion.preferredFrameRateRange = AppFrameRate.standard
        motion.fromValue = [-1, -0.5, 0]
        motion.toValue = [1, 1.5, 2]
        motion.duration = 1.4
        motion.repeatCount = .infinity
        skeleton.add(motion, forKey: "loading")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // Skeleton geometry is decorative; the Slot's outer frame is always
        // the measured box, including when the number of visible bars changes.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let interior = bounds.insetBy(dx: min(padding, bounds.width / 2), dy: min(padding, bounds.height / 2))
        skeleton.frame = interior
        let path = UIBezierPath()
        let pitch = interior.height / CGFloat(max(lines, 1))
        for line in 0..<max(lines, 1) {
            let bar = CGRect(x: 0, y: CGFloat(line) * pitch + pitch * 0.3,
                             width: interior.width * (line == 0 ? 1 : 0.7), height: pitch * 0.4)
            path.append(UIBezierPath(roundedRect: bar, cornerRadius: bar.height / 2))
        }
        skeletonMask.path = path.cgPath
        CATransaction.commit()
        if padding > 0 {
            // The measured child frames already use the width inside the padding.
            content?.frame = interior
            content?.clipsToBounds = true
        } else {
            content?.frame.origin = .zero
        }
    }
}
