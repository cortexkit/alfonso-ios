import UIKit

extension UIScrollView {
    /// Places the scroll view, but only when its frame changes. UIKit clamps
    /// the content offset to the scroll range whenever a scroll view's frame is
    /// assigned, even an unchanged one, so a layout pass during a bounce past
    /// either end made the content snap back in one frame instead of springing
    /// back.
    package func setFrameKeepingBounce(_ frame: CGRect) {
        // UIKit reconstructs the origin from the center and size. With a
        // fractional height, that round trip can change the last bit of y
        // even though assigning the frame would put it in the same place.
        let current = self.frame
        if current.size == frame.size, current.midX == frame.midX, current.midY == frame.midY { return }
        self.frame = frame
    }
}
