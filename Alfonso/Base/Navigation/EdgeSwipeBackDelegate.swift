import UIKit

@MainActor package protocol GuardedPageDismissal: AnyObject {
    func attemptedGuardedDismissal()
}

/// Shared by every container's two back gestures. The delegate reads the stack
/// from the gesture's own view and never retains a controller.
@MainActor
package final class EdgeSwipeBackDelegate: NSObject, UIGestureRecognizerDelegate {
    package static let shared = EdgeSwipeBackDelegate()

    /// A swipe cannot begin at the root, during a transition, or while the top
    /// controller is marked `isModalInPresentation`.
    package static func allowsSwipe(in navigation: UINavigationController?) -> Bool {
        guard let navigation else { return false }
        return navigation.viewControllers.count > 1 && navigation.transitionCoordinator == nil
            && navigation.topViewController?.isModalInPresentation != true
    }

    package func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        var responder: UIResponder? = gestureRecognizer.view
        while let current = responder, !(current is UINavigationController) { responder = current.next }
        let navigation = responder as? UINavigationController
        if navigation?.transitionCoordinator == nil, let page = navigation?.topViewController, page.isModalInPresentation {
            (page as? GuardedPageDismissal)?.attemptedGuardedDismissal()
            return false
        }
        return Self.allowsSwipe(in: navigation)
    }
}
