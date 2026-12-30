import UIKit

/// Asks before a form in a sheet closes over words or choices that the person hasn't saved.
///
/// The form's own Close button calls `close()`. A swipe down and the Escape key ask the same question: iOS tells only the
/// sheet's delegate about such a swipe (`SheetSwipeGuard`), and Escape goes to a `GuardedPageDismissal`.
@MainActor
package final class UnsavedForm {
    private weak var page: UIViewController?
    private let isUnsaved: () -> Bool
    private var isBusy = false
    private lazy var swipes = SheetSwipeGuard { [weak self] in self?.close() }

    package init(_ page: UIViewController, isUnsaved: @escaping () -> Bool) {
        self.page = page
        self.isUnsaved = isUnsaved
    }

    /// Call it once the form is on screen, and whenever what it holds or its state has changed. A busy form can't be closed.
    package func update(busy: Bool = false) {
        guard let page else { return }
        isBusy = busy
        let holds = busy || isUnsaved()
        swipes.watch(page)
        swipes.holds(holds)
        if page.isModalInPresentation != holds { page.isModalInPresentation = holds }
    }

    package func close() {
        guard !isBusy, let page, page.presentedViewController == nil else { return }
        guard isUnsaved() else { return page.dismiss(animated: true) }
        Self.confirmDiscard(from: page) { [weak page] in page?.dismiss(animated: true) }
    }

    /// Uses the same question for a form that leaves by going back rather than dismissing a sheet.
    package static func confirmDiscard(from page: UIViewController, discard: @escaping () -> Void) {
        PaperConfirmationController(.init(
            title: String(localized: .Shared.formDiscardAsk),
            confirmTitle: String(localized: .Shared.makeupDiscardYes),
            cancelTitle: String(localized: .Shared.makeupKeepEditing)), onConfirm: discard).present(from: page)
    }
}
