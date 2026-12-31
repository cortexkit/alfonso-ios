import SignedKit
import UIKit

/// Draws the rules' question and progress. The driver owns the check and the deletion, not the sheet.
final class DeleteHistorySheet: MenuScrollPage {
    private let driver: HistoryDriver
    private var question: HistoryRules.QuestionWords
    private var shown: Snapshot?
    private var measuredHeight: CGFloat = 400
    private var closing = false

    private enum Snapshot: Equatable {
        case question(HistoryRules.QuestionWords)
        case working(HistoryRules.Heading)
    }

    init(driver: HistoryDriver, question: HistoryRules.QuestionWords) {
        (self.driver, self.question) = (driver, question)
        super.init()
    }

    required init?(coder: NSCoder) { nil }
    override var sides: CGFloat { 22 }
    override var topPadding: CGFloat { 28 }
    override var bottomPadding: CGFloat { 16 }
    override var scrollsUnderBottomSafeArea: Bool { false }

    func present(from presenter: UIViewController) {
        PaperSheetStyle.applyFittedForm(to: self, width: Self.confirmationForm.width) { [weak self] in self?.measuredHeight ?? 400 }
        presenter.present(self, animated: true)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        scroll.alwaysBounceVertical = false
        // The question stands alone, also for VoiceOver and on an iPad, where the page stays in sight behind the form.
        view.accessibilityViewIsModal = true
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if driver.question()?.id == question.id { driver.tell(.dismiss) }
    }

    override func refresh() {
        super.refresh()
        if shown == nil, !closing {
            // The final result is still on the list, even if the sheet or the page was closed meanwhile.
            closing = true
            dismiss(animated: true)
        }
        let height = scroll.contentSize.height
        guard height > 0, abs(height - measuredHeight) > 0.5 else { return }
        measuredHeight = height
        preferredContentSize.height = height
        sheetPresentationController?.invalidateDetents()
    }

    override func renderToken() -> MenuRenderToken {
        if let latest = driver.question(), latest.computer == question.computer {
            question = latest
            shown = .question(latest)
        } else if let status = driver.page()?.deletions.first(where: { $0.computer == question.computer && !$0.isOver }) {
            shown = .working(status.words)
        } else {
            shown = nil
        }
        return MenuRenderToken(shown)
    }

    override func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        guard let shown else { return [] }
        let says = PermissionSays(now: now)
        let body = PaperText.font(.subheadline, category: category)
        let strong = PaperText.font(.subheadline, category: category, weight: .semibold)
        let buttonFont = PaperText.font(.body, category: category, weight: .semibold)
        let title = says(question.title)
        var result = [MenuBox.text(title.text, PaperSheetStyle.titleFont(category), PaperPalette.ink, width: width, header: true).speaking(title.language)]
        let lines = question.paragraphs.map { says($0) }
        if let first = lines.first {
            let lead = Array(lines.prefix(2))
            let runs = [(first.text, body, PaperPalette.inkSoft)] + lead.dropFirst().map { (" " + $0.text, strong, PaperPalette.ink) }
            result.append(AnswerHistoryLayout.runs(runs, width: width).speaking(label: lead, separator: " ").inset(top: 10))
            result += lines.dropFirst(2).map { MenuBox.text($0.text, body, PaperPalette.inkSoft, width: width).speaking($0.language).inset(top: 12) }
        }
        switch shown {
        case let .question(question):
            isModalInPresentation = false
            let words = says(question.button)
            let symbol = DeviceOwnerCheck.current().symbol
            let style = PaperButton.Style(kind: .stop)
            let height = max(44, PaperButton.height(for: words.text, width: width, category: category, style: style, symbol: symbol))
            let confirm = MenuBox(size: CGSize(width: width, height: height)) { [driver] in
                PaperButton(words.text, symbol: symbol, style: style) { driver.tell(.confirm(id: question.id)) }
            }.speaking(words.language)
            result.append(confirm.inset(top: 20))
            result.append(MenuBox.capsule(String(localized: .Permissions.cancel), font: buttonFont, width: width, fullWidth: true) { [weak self] in
                self?.dismiss(animated: true)
            }.inset(top: 10))
        case let .working(status):
            isModalInPresentation = true
            result.append(workingButton(says(status.title), width: width, font: buttonFont, category: category).inset(top: 20))
            if let text = status.text {
                let words = says(text)
                result.append(MenuBox.text(words.text, body, PaperPalette.inkSoft, width: width).speaking(words.language).inset(top: 10))
            }
        }
        return result
    }

    private func workingButton(_ label: PermissionText, width: CGFloat, font: UIFont, category: UIContentSizeCategory) -> MenuBox {
        let ink = PaperPalette.onAmber
        let spinner = MenuBox.spinner(ink, category: category)
        let words = MenuBox.line([spinner, .text(label.text, font, ink, width: width - 36 - spinner.size.width - 8)], gap: 8)
        let content = words.inset(top: 14, bottom: 14, width: width, centered: true)
        let button = content.card(.init(radius: content.size.height / 2, fill: PaperPalette.brick, border: .init(width: 0, color: .clear), shadow: nil))
        return button.combined(label.text).speaking(label.language)
    }
}
