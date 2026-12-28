import UIKit

extension UIViewController {
    /// For `viewDidDisappear` of a page in a navigation: whether it has left,
    /// alone or together with its navigation.
    ///
    /// UIKit draws only the last of several quick changes to a navigation. A
    /// page that was covered for a moment and then popped isn't "moving from
    /// its parent" and isn't told that it moved. It has no parent any more.
    /// A page that was still covered when it left never disappears a second
    /// time; it learns of it from `didMove(toParent:)`.
    package var hasLeftNavigation: Bool {
        parent == nil || isMovingFromParent || isBeingDismissed || navigationController?.isBeingDismissed == true
    }
}
