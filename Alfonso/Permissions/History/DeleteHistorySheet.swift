import UIKit

/// Asks before one computer's history is deleted, and stays until it's known
/// what became of it.
final class DeleteHistorySheet: MenuScrollPage {
    private enum Stage: Equatable {
        case asking(notice: TroubleNote?)
        case verifying, deleting
    }

    private let history: AnswerHistoryModel
    private let computer: PermissionsComputer
    private let ownerCheck: DeviceOwnerCheck
    private let confirmOwner: (String) async -> Bool
    private var stage = Stage.asking(notice: nil)
    private var measuredHeight: CGFloat = 400

    init(history: AnswerHistoryModel, computer: PermissionsComputer, ownerCheck: DeviceOwnerCheck = .current(),
         confirmOwner: @escaping (String) async -> Bool = CommandOwnerCheck.confirm(reason:)) {
        self.history = history
        self.computer = computer
        self.ownerCheck = ownerCheck
        self.confirmOwner = confirmOwner
        super.init()
    }

    required init?(coder: NSCoder) { nil }
    override var sides: CGFloat { 22 }
    override var topPadding: CGFloat { 28 }
    override var bottomPadding: CGFloat { 16 }
    override var scrollsUnderBottomSafeArea: Bool { false }

    func present(from presenter: UIViewController) {
        PaperSheetStyle.apply(to: self, detents: [PaperSheetStyle.fittedDetent { [weak self] in self?.measuredHeight ?? 400 }])
        // A form in a regular width, where a sheet's own height doesn't count.
        modalPresentationStyle = .formSheet
        preferredContentSize = CGSize(width: Self.confirmationForm.width, height: measuredHeight)
        presenter.present(self, animated: true)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        scroll.alwaysBounceVertical = false
    }

    override func refresh() {
        super.refresh()
        let height = scroll.contentSize.height
        guard height > 0, abs(height - measuredHeight) > 0.5 else { return }
        measuredHeight = height
        preferredContentSize.height = height
        sheetPresentationController?.invalidateDetents()
    }

    private var name: String? { history.names.computer(computer.id) }

    override func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        let body = PaperText.font(.subheadline, category: category)
        let strong = PaperText.font(.subheadline, category: category, weight: .semibold)
        let buttonFont = PaperText.font(.body, category: category, weight: .semibold)
        var result = [
            MenuBox.text(String(localized: .Permissions.answersDeleteTitle(computer: name)), PaperSheetStyle.titleFont(category), PaperPalette.ink, width: width, header: true),
            AnswerHistoryLayout.runs([(String(localized: .Permissions.answersDeleteWhat(computer: name)) + " ", body, PaperPalette.inkSoft),
                                      (String(localized: .Permissions.answersDeletePermissionsStay), strong, PaperPalette.ink)], width: width).inset(top: 10),
            MenuBox.text(String(localized: .Permissions.answersDeleteBackups), body, PaperPalette.inkSoft, width: width)
                .inset(top: 12),
        ]
        if case let .asking(notice?) = stage {
            result.append(notice.box(.subheadline, PaperPalette.brick, weight: .semibold, width: width, category: category) {
                .text($0, strong, PaperPalette.brick, width: width)
            }.inset(top: 12))
        }
        let waits: Bool = if case .asking = stage { false } else { true }
        isModalInPresentation = waits
        result.append(deleteButton(width: width, font: buttonFont, category: category).inset(top: 20))
        result.append(MenuBox.capsule(String(localized: .Permissions.cancel), font: buttonFont, width: width, fullWidth: true, enabled: !waits) { [weak self] in
            self?.dismiss(animated: true)
        }.inset(top: 10))
        return result
    }

    private func deleteButton(width: CGFloat, font: UIFont, category: UIContentSizeCategory) -> MenuBox {
        // White on the light theme's red, and the reverse on the dark theme's paler one.
        let ink = PaperPalette.onAmber
        let words: MenuBox
        let title: String
        switch stage {
        case .asking:
            title = String(localized: .Permissions.answersDeleteButton(check: ownerCheck.biometry))
            words = .text(title, font, ink, width: width - 36, alignment: .center)
        case .verifying, .deleting:
            title = stage == .verifying ? VerificationWords.waiting : String(localized: .Permissions.answersDeleting)
            let spinner = MenuBox.spinner(ink, category: category)
            words = .line([spinner, .text(title, font, ink, width: width - 36 - spinner.size.width - 8)], gap: 8)
        }
        let content = words.inset(top: 14, bottom: 14, width: width, centered: true)
        let button = content.card(.init(radius: content.size.height / 2, fill: PaperPalette.brick, border: .init(width: 0, color: .clear), shadow: nil))
        guard case .asking = stage else { return button.combined(title) }
        return button.action(title) { [weak self] in Task { await self?.delete() } }
    }

    private func show(_ stage: Stage) {
        self.stage = stage
        refresh()
    }

    func delete() async {
        guard case .asking = stage else { return }
        show(.verifying)
        guard await confirmOwner(String(localized: .Permissions.answersDeleteReason(computer: name))) else {
            show(.asking(notice: TroubleNote(String(localized: .Permissions.answersNotDeleted(why: VerificationWords.incomplete)))))
            return
        }
        show(.deleting)
        switch await history.delete(on: computer) {
        case .deleted:
            dismiss(animated: true)
        case .refused:
            show(.asking(notice: PermissionNotes.note(
                String(localized: .Permissions.answersDeleteRefused(computer: name)), history.deletionCauses,
                after: String(localized: .Permissions.answersDeletionRefused) + " ", changes: true, on: name)))
        case .notSent:
            show(.asking(notice: TroubleNote(String(localized: .Permissions.answersDeleteNotSent(computer: name)))))
        case .unconfirmed:
            show(.asking(notice: TroubleNote(String(localized: .Permissions.answersDeleteUnsure(computer: name)))))
        }
    }
}
