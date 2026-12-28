import Foundation
import Testing
import UIKit
@testable import Alfonso

@MainActor
enum ComposerPageBarTestsHelpers {
    /// Whether `bar`'s bottom is held to the top of `page`'s keyboard layout
    /// guide by an active constraint, written either way round.
    static func standsOnKeyboardGuide(_ bar: UIView, in page: UIView) -> Bool {
        let guide = page.keyboardLayoutGuide
        return page.constraints.contains { constraint in
            guard constraint.isActive, constraint.relation == .equal, constraint.constant == 0 else { return false }
            let barBottomToGuideTop = constraint.firstItem === bar && constraint.firstAttribute == .bottom
                && constraint.secondItem === guide && constraint.secondAttribute == .top
            let guideTopToBarBottom = constraint.firstItem === guide && constraint.firstAttribute == .top
                && constraint.secondItem === bar && constraint.secondAttribute == .bottom
            return barBottomToGuideTop || guideTopToBarBottom
        }
    }

    /// The height a screen has given its bar, before any layout pass applies
    /// it: the bar's required height constraint. The bar has no intrinsic
    /// size, so this constraint alone decides its height.
    static func heightConstant(of bar: UIView) -> CGFloat? {
        bar.constraints.first {
            $0.isActive && $0.firstItem === bar && $0.firstAttribute == .height
                && $0.secondItem == nil && $0.priority == .required
        }?.constant
    }
}
