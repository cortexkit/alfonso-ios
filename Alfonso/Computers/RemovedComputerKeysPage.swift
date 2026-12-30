import SignedKit
import UIKit

final class RemovedComputerKeysPage: MenuScrollPage {
    private let id: String
    private let store: RemovedComputerKeyLists
    private let languages: [String]
    private let titleWords: SharedSentence

    init(id: String, store: RemovedComputerKeyLists, kept: RemovalRules.Kept, languages: [String], close: @escaping () -> Void) {
        self.id = id
        self.store = store
        self.titleWords = kept.page.title
        self.languages = languages
        super.init()
        self.close = close
    }

    required init?(coder: NSCoder) { nil }
    override var sides: CGFloat { 20 }
    override var topPadding: CGFloat { 14 }
    override var bottomPadding: CGFloat { 20 }

    override func viewDidLoad() {
        super.viewDidLoad()
        setBar(PermissionSays(now: now)(titleWords).text)
        scroll.rowGap = 12
    }

    override func didMove(toParent parent: UIViewController?) {
        super.didMove(toParent: parent)
        // A cancelled back swipe never removes the page from its parent.
        if parent == nil { try? store.deleteIfDone(id) }
    }

    override func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        guard let latest = try? store.list(id, languages: languages) else { return [] }
        let page = latest.page
        let drawing = RemovedComputerKeyDrawing(category: category)
        let rows = page.rows.enumerated().map { index, row in
            drawing.checklistRow(row, width: width, separated: index > 0) { [weak self] in
                guard let self, (try? store.list(id, languages: languages))?.list == latest.list else { return }
                _ = try? store.list(id, languages: languages, row: index)
            }
        }
        let delete = drawing.says(page.delete)
        return [drawing.line(page.text, width: width), .scrollGroup(rows, width: width, top: 0, style: .paper),
                drawing.line(page.incomplete, width: width),
                .capsule(delete.text, font: drawing.title, width: width, fullWidth: true) { [weak self] in
                    self?.confirmDelete(delete.text)
                }.speaking(delete.language)]
    }

    private func confirmDelete(_ label: String) {
        guard presentedViewController == nil else { return }
        let sheet = UIAlertController(title: nil, message: nil, preferredStyle: .actionSheet)
        sheet.addAction(UIAlertAction(title: label, style: .destructive) { [weak self] _ in
            guard let self else { return }
            do {
                try store.delete(id)
                close?()
            } catch {
                // Leave the list open if the phone couldn't remove it.
            }
        })
        sheet.addAction(UIAlertAction(title: String(localized: .Diagnostics.cancel), style: .cancel))
        sheet.popoverPresentationController?.sourceView = view
        sheet.popoverPresentationController?.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.maxY - 44, width: 1, height: 1)
        present(sheet, animated: true)
    }
}

@MainActor struct RemovedComputerKeyDrawing {
    let category: UIContentSizeCategory
    let says = PermissionSays(now: Date())
    var title: UIFont { PaperText.font(.subheadline, category: category, weight: .semibold) }
    var body: UIFont { PaperText.font(.footnote, category: category) }

    func line(_ value: SharedSentence, width: CGFloat, emphasized: Bool = false, color: UIColor = PaperPalette.inkSoft) -> MenuBox {
        let text = says(value)
        return MenuBox.text(text.text, emphasized ? title : body, color, width: width, bodyLeading: !emphasized).speaking(text.language)
    }

    func previewRow(_ row: RemovalRules.KeyRow, width: CGFloat) -> MenuBox {
        MenuBox.column([name(row, width: width, strike: false)] + (row.kind.map { [line($0, width: width)] } ?? []), gap: 2, width: width)
    }

    func checklistRow(_ row: RemovalRules.KeyRow, width: CGFloat, separated: Bool, perform: @escaping () -> Void) -> MenuBox {
        let mark = MenuBox.icon(row.changed ? "checkmark.circle.fill" : "circle", size: 20,
                                color: row.changed ? PaperPalette.moss : PaperPalette.inkFaint)
        let wordsWidth = max(1, width - 28 - mark.size.width - 12)
        let kind = row.kind.map { line($0, width: wordsWidth) }
        let words = MenuBox.column([name(row, width: wordsWidth, strike: row.changed)] + (kind.map { [$0] } ?? []), gap: 2, width: wordsWidth)
        let content = MenuBox.line([mark, words], gap: 12).inset(x: 14, top: 10, bottom: 10, width: width)
        let state = says(row.state)
        let detail = [row.kind.map { says($0).text }, state.text].compactMap { $0 }.joined(separator: ", ")
        let button = content.action(VisibleCodes.display(row.name), value: detail, perform: perform).speaking(state.language)
        return MenuBox.column((separated ? [divider(width: width - 28).inset(x: 14, width: width)] : []) + [MenuBox(size: button.size) {
            let control = button.make()
            if row.changed { control.accessibilityTraits.insert(.selected) }
            return control
        }], gap: 0, width: width)
    }

    func overviewCard(_ card: RemovedComputerKeyLists.Card, width: CGFloat, perform: @escaping () -> Void) -> MenuBox {
        let chevron = MenuBox.icon("chevron.right", size: 11)
        let wordsWidth = max(1, width - 28 - chevron.size.width - 10)
        let text = MenuBox.column([
            line(card.words.title, width: wordsWidth, emphasized: true, color: PaperPalette.warning),
            line(card.words.text, width: wordsWidth, color: PaperPalette.ink),
        ], gap: 4, width: wordsWidth)
        let title = says(card.words.title)
        return MenuBox.line([text, chevron], gap: 10).inset(x: 14, top: 12, bottom: 12, width: width)
            .card(.lost).action(title.text, value: says(card.words.text).text, perform: perform).speaking(title.language)
    }

    func divider(width: CGFloat, amber: Bool = false) -> MenuBox {
        MenuBox(size: CGSize(width: width, height: 1 / max(1, UITraitCollection.current.displayScale))) {
            let view = UIView()
            view.backgroundColor = amber ? PaperPalette.warning.withAlphaComponent(0.24) : PaperPalette.hairline
            view.accessibilityElementsHidden = true
            return view
        }
    }

    private func name(_ row: RemovalRules.KeyRow, width: CGFloat, strike: Bool) -> MenuBox {
        let text = VisibleCodes.display(row.name)
        let color = strike ? PaperPalette.inkFaint : PaperPalette.ink
        let box = MenuBox.text(text, title, color, width: width)
        guard strike else { return box }
        return MenuBox(size: box.size) {
            let view = box.make()
            guard let label = view as? UILabel else { return view }
            let words = NSMutableAttributedString(attributedString: label.attributedText ?? NSAttributedString(string: text))
            words.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: NSRange(location: 0, length: words.length))
            label.attributedText = words
            return label
        }
    }
}
