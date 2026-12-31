import UIKit

extension UIViewController {
    /// `isMovingFromParent`, but only for a page that really goes.
    ///
    /// UIKit sometimes also says "moving" about a page that the next one only
    /// covers, when several pages open quickly or the device is slow. Such a
    /// page still stands in its navigation's stack, and the person comes back
    /// to it. A popped page is out of the stack before it begins to disappear.
    package var isLeavingParent: Bool {
        isMovingFromParent && navigationController?.viewControllers.contains { $0 === self } != true
    }

    /// For `viewDidDisappear` of a page in a navigation: whether it has left,
    /// alone or together with its navigation.
    ///
    /// UIKit draws only the last of several quick changes to a navigation. A
    /// page that was covered for a moment and then popped isn't "moving from
    /// its parent" and isn't told that it moved. It has no parent any more.
    /// A page that was still covered when it left never disappears a second
    /// time; it learns of it from `didMove(toParent:)`.
    package var hasLeftNavigation: Bool {
        parent == nil || isLeavingParent || isBeingDismissed || navigationController?.isBeingDismissed == true
    }
}
