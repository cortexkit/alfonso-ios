import UIKit

/// Starts visual feedback at touch-down, before UIKit recognizes the hold.
/// Only the recognizer's recognized state may authorize the stop callback.
final class ComposerStopHoldRecognizer: UILongPressGestureRecognizer {
    var onPressingChanged: ((Bool) -> Void)?

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesBegan(touches, with: event)
        onPressingChanged?(true)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesMoved(touches, with: event)
        if let touch = touches.first, let view {
            cancelIfOutside(touch.location(in: view))
        }
        if state == .failed || state == .cancelled { onPressingChanged?(false) }
    }

    func cancelIfOutside(_ point: CGPoint) {
        guard let view, !view.bounds.contains(point) else { return }
        onPressingChanged?(false)
        isEnabled = false
        isEnabled = true
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesEnded(touches, with: event)
        onPressingChanged?(false)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesCancelled(touches, with: event)
        onPressingChanged?(false)
    }
}

final class ComposerSendButton: UIButton {
    var confirmStop: (() -> Void)?

    override func accessibilityActivate() -> Bool {
        guard isEnabled else { return false }
        if let confirmStop {
            confirmStop()
            return true
        }
        return super.accessibilityActivate()
    }
}
