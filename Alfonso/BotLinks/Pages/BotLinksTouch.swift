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
