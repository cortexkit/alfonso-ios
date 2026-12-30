import SignedKit
import UIKit

/// Both folder entry points show the same confirmation, and only the visit that opened it can act on it.
@MainActor
struct FolderPageVisit {
    let driver: FolderDriver
    private let visit: FolderDriver.Visit
    private let project: String?

    init(driver: FolderDriver, computer: String, project: String? = nil) {
        self.driver = driver
        self.visit = driver.open(on: computer)
        self.project = project
    }

    var page: FolderRules.Page? { driver.page(visit, project: project) }
    var isOpen: Bool { driver.isOpen(visit) }
    func close() { driver.close(visit) }
    func look() { driver.look(visit) }
    func approve(_ id: UInt64) { driver.approve(id, on: visit) }
    func dismiss() { driver.dismiss(on: visit) }

    func press(_ row: String, from presenter: UIViewController) {
        guard presenter.presentedViewController == nil else { return }
        driver.press(row, on: visit)
        if page?.sheet != nil { FolderApprovalSheet(visit: self).present(from: presenter) }
    }
}

private final class FolderApprovalSheet: MenuScrollPage {
    private let visit: FolderPageVisit
    private var measuredHeight: CGFloat = 400
    private var closing = false

    init(visit: FolderPageVisit) {
        self.visit = visit
        super.init()
    }

    required init?(coder: NSCoder) { nil }
    override var sides: CGFloat { 22 }
    override var topPadding: CGFloat { 16 }
    override var bottomPadding: CGFloat { 16 }
    override var scrollsUnderBottomSafeArea: Bool { false }

    override func viewDidLoad() {
        super.viewDidLoad()
        // The question stands alone, also for VoiceOver and on an iPad, where the page stays in sight behind the form.
        view.accessibilityViewIsModal = true
    }

    func present(from presenter: UIViewController) {
        PaperSheetStyle.applyFittedForm(to: self, width: Self.confirmationForm.width) { [weak self] in self?.measuredHeight ?? 400 }
        presenter.present(self, animated: true)
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isBeingDismissed || presentingViewController == nil { visit.dismiss() }
    }

    override func refresh() {
        super.refresh()
        if visit.page?.sheet == nil, !closing { closeSheet() }
        let height = scroll.contentSize.height
        guard height > 0, abs(height - measuredHeight) > 0.5 else { return }
        measuredHeight = height
        preferredContentSize.height = height
        sheetPresentationController?.invalidateDetents()
    }

    override func renderToken() -> MenuRenderToken { MenuRenderToken(visit.page?.sheet) }

    override func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        guard let sheet = visit.page?.sheet else { return [] }
        return FolderApprovalLayout(width: width, category: category).confirmation(sheet) { [weak self] in
            self?.confirm(sheet.id)
        } cancel: { [weak self] in
            self?.closeSheet()
        }
    }

    private func confirm(_ id: UInt64) {
        guard !closing else { return }
        visit.approve(id)
        // Start dismissing before the computer can present its own confirmation over this sheet.
        if visit.page?.sheet == nil { closeSheet() }
    }

    private func closeSheet() {
        guard !closing else { return }
        closing = true
        visit.dismiss()
        dismiss(animated: true)
    }
}
