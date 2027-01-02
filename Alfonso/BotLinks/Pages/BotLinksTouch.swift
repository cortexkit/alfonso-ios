import UIKit
import UIKit.UIGestureRecognizerSubclass

/// Keeps the controls of a drawing under the same fingers until they lift.
@MainActor
final class BotLinksTouch: UIGestureRecognizer, UIGestureRecognizerDelegate {
    private var fingers: Set<UITouch> = []
    private let changed: (Bool) -> Void

    init(changed: @escaping (Bool) -> Void) {
        self.changed = changed
        super.init(target: nil, action: nil)
        delegate = self
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        if fingers.isEmpty { changed(true) }
        fingers.formUnion(touches)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) { remove(touches) }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { remove(touches) }

    override func reset() {
        super.reset()
        if !fingers.isEmpty { fingers.removeAll(); changed(false) }
    }

    private func remove(_ touches: Set<UITouch>) {
        fingers.subtract(touches)
        if fingers.isEmpty {
            changed(false)
            state = .failed
        }
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool { true }
}

/// A touch in a newly reordered list might have been aimed at the previous row.
struct BotLinksPeopleTouchGate {
    private var keys: [UInt64]?
    private var changed: ContinuousClock.Instant?

    mutating func drew(_ keys: [UInt64], at time: ContinuousClock.Instant = .now) {
        guard self.keys != keys else { return }
        self.keys = keys
        changed = time
    }

    func allows(touchBegan: ContinuousClock.Instant?) -> Bool {
        guard let touchBegan, let changed else { return true }
        return touchBegan - changed >= .milliseconds(500)
    }
}

@MainActor
final class BotLinksPersonControl: UIButton {
    private var touchBegan: ContinuousClock.Instant?
    private var press: ((ContinuousClock.Instant?) -> Void)?

    func whenPressed(_ press: @escaping (ContinuousClock.Instant?) -> Void) {
        self.press = press
        addTarget(self, action: #selector(pressed(_:event:)), for: .touchUpInside)
    }

    override func beginTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        let accepted = super.beginTracking(touch, with: event)
        touchBegan = accepted ? .now : nil
        return accepted
    }

    @objc private func pressed(_ sender: UIButton, event: UIEvent?) {
        press?(event?.type == .touches ? touchBegan : nil)
    }

    override func accessibilityActivate() -> Bool {
        guard isEnabled, let press else { return false }
        press(nil)
        return true
    }
}
