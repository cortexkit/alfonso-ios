import UIKit

/// Asks which computer keeps a secret alone. Nothing is picked at first, and
/// the button names the computer only once the person has picked it.
@MainActor
final class SecretKeeperSheet: MenuScrollPage {
    let choice: SecretKeeperChoice
    private let onConfirm: @MainActor () -> Void
    private var closing = false

    init(choice: SecretKeeperChoice, onConfirm: @escaping @MainActor () -> Void) {
        self.choice = choice
        self.onConfirm = onConfirm
        super.init()
        PaperSheetStyle.apply(to: self, detents: [.medium(), .large()])
    }

    required init?(coder: NSCoder) { nil }
    override var sides: CGFloat { 24 }
    override var topPadding: CGFloat { 31 }
    override var bottomPadding: CGFloat { 12 }

    var canConfirm: Bool { !closing && choice.isLive() && choice.review != nil }

    func confirm() {
        guard canConfirm else { return }
        closing = true
        let onConfirm = onConfirm
        dismiss(animated: true) { onConfirm() }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // A dismissal asked for while the sheet was still opening is ignored.
        if closing { dismiss(animated: true) }
    }

    /// The question belongs to the list whose card opened it. Once the page
    /// reads another vault, the sheet goes and nothing is sent.
    private func closeIfStale() {
        guard !closing, !choice.isLive() else { return }
        closing = true
        // Closing changes the page behind, so it can't happen during a render.
        Task { @MainActor [weak self] in self?.dismiss(animated: true) }
    }

    override func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        closeIfStale()
        let body = PaperText.font(.body, category: category)
        var rows = [MenuBox.text(SignInsWords.whichComputerKeeps(choice.entry.name), PaperSheetStyle.titleFont(category),
                                 PaperPalette.ink, width: width, header: true),
                    MenuBox.text(SignInsWords.othersDeleteIt, body, PaperPalette.ink, width: width).inset(top: 8)]
        let picked = choice.picked
        if choice.rows.isEmpty {
            rows.append(MenuBox.text(SignInsWords.changedMeanwhile, body, PaperPalette.inkSoft, width: width).inset(top: 16))
        } else {
            let options = choice.rows.enumerated().map { index, row in
                SignInChoiceSheet.option(
                    .init(id: row.place.key, title: row.place.name,
                          detail: row.state == .notConnected ? SignInsWords.notConnected : nil, badge: nil),
                    isChosen: row.place == picked, isAvailable: row.canBePicked, width: width, category: category,
                    divider: index < choice.rows.count - 1) { [choice] in choice.pick(row.place.key) }
            }
            rows.append(MenuBox.column(options, gap: 0, width: width).card(.paper).inset(top: 16))
        }
        let title = picked.map { SignInsWords.keepOnlyOn($0.name) } ?? SignInsWords.keepOnOneComputer
        rows.append(SignInChoiceSheet.button(title, style: .init(kind: .primary), width: width, category: category,
                                             enabled: canConfirm) { [weak self] in self?.confirm() }.inset(top: 20))
        rows.append(SignInChoiceSheet.button(SignInsWords.cancel, style: .init(), width: width, category: category,
                                             enabled: true) { [weak self] in self?.dismiss(animated: true) }.inset(top: 9))
        return rows
    }
}
