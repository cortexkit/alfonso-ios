import UIKit

/// A list to pick one thing from, with a search field above it that stays while the list moves.
@MainActor
final class HiringPickerSheet: HiringSheet {
    struct Row {
        let title: String
        var detail: String? = nil
        var symbol: String? = nil
        var picture: UIImage? = nil
        var isSelected = false
        /// It makes something, or leads on to where something is made.
        var isAction = false
        var isEnabled = true
        /// What a tap does. False keeps the list open.
        let pick: () -> Bool
    }

    struct Section {
        var title: String? = nil
        let rows: [Row]
    }

    struct Content {
        var sections: [Section]
        /// Below the rows: what is still being read, or missing.
        var notes: [String] = []
    }

    private let content: (_ typed: String) -> Content
    private let search: PaperSearchRow
    private var typed = ""

    init(title: String, prompt: String, content: @escaping (_ typed: String) -> Content) {
        self.content = content
        search = PaperSearchRow(prompt: prompt)
        super.init(title: title, closes: true)
        PaperSheetStyle.apply(to: self)
        search.onQuery = { [weak self] typed in
            self?.typed = typed
            self?.scrollToStart()
            self?.redraw()
        }
    }

    /// For a row that asks for a name: the caret goes into the field, and the typed name gets a row of its own.
    func askForName() { search.beginEditing() }

    override func boxesWithPinnedParts(_ layout: HiringLayout) -> (content: MenuBox, footer: MenuBox, pinned: PinnedParts?) {
        search.configure(query: typed, category: layout.category)
        let content = content(typed)
        var boxes = content.sections.map { section in
            let card = layout.group(section.rows.map { row($0, layout) }, ruleStart: ruleStart(section, layout), padded: false)
            return section.title.map { MenuBox.column([MenuBox.section($0, width: layout.width, category: layout.category, scales: true, header: true), card], gap: 6) } ?? card
        }
        boxes += content.notes.map { layout.note($0) }
        let header = layout.box(search, width: layout.width, height: PaperSearchRow.height(layout.category))
        let list = MenuBox.column(boxes, gap: 14, width: layout.width)
        return (list, .empty(0), PinnedParts(header: header, alternate: list))
    }

    private static let symbolWidth: CGFloat = 22

    private func ruleStart(_ section: Section, _ layout: HiringLayout) -> CGFloat {
        layout.cardInset + (section.rows.contains { $0.symbol != nil } ? Self.symbolWidth + layout.leadingGap : 0)
    }

    private func row(_ row: Row, _ layout: HiringLayout) -> MenuBox {
        let ink = row.isAction ? PaperPalette.info : PaperPalette.ink
        let symbol = row.symbol.map { name in
            MenuBox(size: CGSize(width: Self.symbolWidth, height: 22)) {
                let view = UIImageView(image: UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: 16)))
                view.contentMode = .center
                view.tintColor = row.isAction ? PaperPalette.info : PaperPalette.inkSoft
                return view
            }
        }
        let mark: MenuBox? = row.isSelected ? .icon("checkmark", size: 14, weight: .semibold, color: PaperPalette.info)
            : row.picture.map { layout.creature($0, side: 26) }
        let box = layout.row(leading: symbol, trailing: mark) { width in
            .column([layout.words(row.title, width: width, weight: .semibold, color: ink)]
                + (row.detail.map { [layout.note($0, width: width)] } ?? []), gap: 2)
        }
        return layout.touchRow(box).action(row.title, value: row.detail, enabled: row.isEnabled, selected: row.isSelected) { [weak self] in
            if row.pick() { self?.dismiss(animated: true) }
        }
    }
}
