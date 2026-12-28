import SubcFed
import Testing
import UIKit
@testable import Alfonso

@MainActor
enum PairingReferenceTestsHelpers {
    static func controls(in view: UIView) -> [UIControl] {
        guard !view.isHidden, view.alpha > 0.01 else { return [] }
        return (view as? UIControl).map { [$0] } ?? view.subviews.flatMap { controls(in: $0) }
    }

    static func reveal(_ control: UIControl) {
        var ancestor = control.superview
        while let view = ancestor {
            if let scroll = view as? UIScrollView {
                scroll.scrollRectToVisible(control.convert(control.bounds, to: scroll), animated: false)
                scroll.layoutIfNeeded()
            }
            ancestor = view.superview
        }
    }

    static func wait(_ condition: () -> Bool) async throws {
        try #require(await WatchTestSupport.eventually { condition() }, "The action did not change the presentation")
    }
}
