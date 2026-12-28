import UIKit

/// Lets a page inside a sheet be asked when somebody swipes the sheet down, while the page doesn't want to be closed without a question.
///
/// UIKit tells only the sheet's delegate about such a swipe, and whoever has presented the sheet can already be that. So this one stands in
/// front of it for as long as the page is there, and passes everything else on.
@MainActor
package final class SheetSwipeGuard: NSObject, UIAdaptivePresentationControllerDelegate {
    private let attempted: () -> Void
    private weak var sheet: UIViewController?
    private nonisolated(unsafe) weak var owner: (any UIAdaptivePresentationControllerDelegate)?

    package init(_ attempted: @escaping () -> Void) { self.attempted = attempted }

    /// Finds the sheet around this page. Does nothing if there's none, or if it's known already.
    package func watch(_ page: UIViewController) {
        var outer = page
        while let parent = outer.parent { outer = parent }
        guard outer !== sheet, outer.presentingViewController != nil, let presentation = outer.presentationController else { return }
        end()
        sheet = outer
        owner = presentation.delegate
        presentation.delegate = self
    }

    package func holds(_ value: Bool) { sheet?.isModalInPresentation = value }

    package func end() {
        guard let sheet else { return }
        sheet.isModalInPresentation = false
        if sheet.presentationController?.delegate === self { sheet.presentationController?.delegate = owner }
        self.sheet = nil
        owner = nil
    }

    package func presentationControllerDidAttemptToDismiss(_ presentationController: UIPresentationController) { attempted() }

    package nonisolated override func responds(to selector: Selector!) -> Bool {
        super.responds(to: selector) || owner?.responds(to: selector) == true
    }

    package nonisolated override func forwardingTarget(for selector: Selector!) -> Any? {
        owner?.responds(to: selector) == true ? owner : super.forwardingTarget(for: selector)
    }
}
