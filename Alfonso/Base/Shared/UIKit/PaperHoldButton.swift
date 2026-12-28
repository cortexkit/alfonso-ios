import UIKit

/// A tap doesn't commit the action. A continuous hold fills the capsule and
/// completes only while the touch is still within the allowed movement.
package final class PaperHoldButton: UIControl {
    package static let border = PaperBorder(width: 1, color: PaperPalette.amberLine)
    private let duration: TimeInterval
    private let ramp: Haptics.HoldRamp
    private let progress = UIView()
    private let words: UILabel
    private let icon = UIImageView()
    private var pending: Task<Void, Never>?
    private var start: CGPoint?
    private let action: () -> Void
    package var accessibilityConfirmation: (() -> Bool)?
    #if DEBUG
    private var renderProgress: CGFloat?

    package func setProgressForRendering(_ fraction: CGFloat) {
        renderProgress = fraction
        setNeedsLayout()
    }
    #endif

    package init(_ title: String, symbol: String, accessibilityLabel: String? = nil, hint: String? = nil,
         duration: TimeInterval = HoldToConfirm.duration,
         action: @escaping () -> Void) {
        words = PaperText.label(title)
        self.action = action
        self.duration = duration
        ramp = Haptics.HoldRamp(duration: duration)
        super.init(frame: .zero)
        words.font = PaperText.font(15, weight: .semibold, design: .rounded)
        words.numberOfLines = 1
        icon.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(font: words.font))
        icon.tintColor = PaperPalette.ink
        progress.backgroundColor = PaperPalette.amber.withAlphaComponent(0.45)
        backgroundColor = PaperPalette.amberWash
        clipsToBounds = true
        for child in [progress, icon, words] {
            child.isUserInteractionEnabled = false
            addSubview(child)
        }
        isAccessibilityElement = true
        accessibilityTraits = .button
        self.accessibilityLabel = accessibilityLabel ?? title
        accessibilityHint = hint
        registerForTraitChanges(UITraitCollection.systemTraitsAffectingColorAppearance) { (view: Self, _) in view.refreshEdge() }
        refreshEdge()
    }

    @available(*, unavailable)
    package required init?(coder: NSCoder) { fatalError("not from a nib") }

    package static func height(width _: CGFloat, category _: UIContentSizeCategory) -> CGFloat { 48 }

    package override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = min(bounds.width, bounds.height) / 2
        let image = icon.image?.size ?? .zero
        let gap: CGFloat = 8
        let label = PaperText.size(words.text ?? "", font: words.font, width: bounds.width - image.width - gap - 16, wraps: false)
        let x = bounds.midX - (label.width + image.width + gap) / 2
        icon.frame = CGRect(x: x, y: bounds.midY - image.height / 2, width: image.width, height: image.height)
        words.frame = CGRect(x: x + image.width + gap, y: bounds.midY - label.height / 2, width: label.width, height: label.height)
        if pending == nil {
            let fraction: CGFloat
            #if DEBUG
            fraction = renderProgress ?? 0
            #else
            fraction = 0
            #endif
            progress.frame = CGRect(x: 0, y: 0, width: bounds.width * fraction, height: bounds.height)
        }
        progress.layer.cornerRadius = layer.cornerRadius
    }

    private func refreshEdge() { Self.border.apply(to: layer, traits: traitCollection) }

    package override var isEnabled: Bool {
        didSet {
            if !isEnabled { cancelHold() }
            alpha = isEnabled ? 1 : 0.45
            if isEnabled { accessibilityTraits.remove(.notEnabled) } else { accessibilityTraits.insert(.notEnabled) }
        }
    }

    package override func beginTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        guard isEnabled, start == nil else { return false }
        start = touch.location(in: self)
        ramp.begin()
        if !UIAccessibility.isReduceMotionEnabled {
            UIView.animate(withDuration: duration, delay: 0, options: [.curveLinear, .allowUserInteraction]) {
                self.progress.frame = self.bounds
            }
        }
        pending = Task { [weak self, duration] in
            do { try await Task.sleep(for: .seconds(duration)) } catch { return }
            guard let self, pending != nil, isEnabled, window != nil else { return }
            pending = nil
            ramp.complete()
            clearProgress()
            action()
        }
        return true
    }

    package override func continueTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        guard let start else { return false }
        let location = touch.location(in: self)
        guard hypot(location.x - start.x, location.y - start.y) <= HoldToConfirm.allowedMovement else {
            cancelHold()
            return false
        }
        return true
    }

    package override func endTracking(_ touch: UITouch?, with event: UIEvent?) { cancelHold() }
    package override func cancelTracking(with event: UIEvent?) { cancelHold() }

    package override func accessibilityActivate() -> Bool {
        guard isEnabled else { return false }
        return accessibilityConfirmation?() ?? super.accessibilityActivate()
    }

    package override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { cancelHold() }
    }

    private func cancelHold() {
        start = nil
        guard let pending else { return }
        pending.cancel()
        self.pending = nil
        ramp.cancel()
        clearProgress()
    }

    private func clearProgress() {
        UIView.animate(withDuration: 0.25, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
            self.progress.frame.size.width = 0
        }
    }
}

/// The initial value is silent; a changed value plays only when the predicate accepts it.
@MainActor
package struct HapticTrigger<Value: Equatable> {
    private var last: Value
    private let pattern: Haptics.Pattern
    private let when: (Value) -> Bool
    private let play: @MainActor (Haptics.Pattern) -> Void

    package init(_ pattern: Haptics.Pattern, initial: Value, when: @escaping (Value) -> Bool = { _ in true },
         play: @escaping @MainActor (Haptics.Pattern) -> Void = Haptics.play) {
        last = initial
        self.pattern = pattern
        self.when = when
        self.play = play
    }

    package mutating func update(_ value: Value) {
        guard value != last else { return }
        last = value
        if when(value) { play(pattern) }
    }
}
