import SignedKit
import UIKit

/// A program, or the files that an update changes, over the review they belong to.
final class CatalogTextPage: MenuScrollPage {
    private let driver: CatalogDriver
    private let id: UInt64
    private let creature: (String) -> UIImage?
    private var showsAllUsers = false
    /// Everything that is there of the text. Nil when some of it couldn't be read: nobody may take a part of a program for the whole.
    private var read: (information: CatalogRules.TextInformation, lines: [CatalogRules.TextLine], changes: UInt64)?

    init(driver: CatalogDriver, id: UInt64, creature: @escaping (String) -> UIImage?, onBack: @escaping () -> Void) {
        (self.driver, self.id, self.creature) = (driver, id, creature)
        super.init()
        close = onBack
    }

    required init?(coder: NSCoder) { nil }
    override var sides: CGFloat { 20 }
    override var topPadding: CGFloat { 8 }
    override var bottomPadding: CGFloat { 20 }

    override func viewDidLoad() {
        super.viewDidLoad()
        scroll.rowGap = 12
    }

    override func accessibilityPerformEscape() -> Bool {
        close?()
        return true
    }

    private func readAll() {
        let changes = driver.textChanges
        guard read?.changes != changes else { return }
        read = nil
        guard var part = driver.text(id) else { return }
        let information = part.information
        var lines = part.lines, offset: UInt64 = 0
        while let next = part.nextOffset {
            guard next > offset, let more = driver.text(id, offset: next) else { return }
            lines += more.lines
            (part, offset) = (more, next)
        }
        read = (information, lines, changes)
    }

    override func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        readAll()
        guard let read else { return [] }
        let layout = HiringLayout(width: width, category: category, scale: max(1, traitCollection.displayScale))
        let text = CatalogText(layout: layout), said = read.information
        setBar(text.string(said.title))
        var boxes = [text.words(said.package, width: width, style: .headline)]
        if let state = said.state { boxes.append(text.words(state, width: width)) }
        if let loaded = said.loaded { boxes.append(text.note(loaded, width: width)) }
        if let again = said.tryAgain { boxes.append(text.capsule(again, primary: true) { [weak self] in self?.driver.readTextAgain() }) }
        if let cut = said.cut { boxes.append(text.warning(cut)) }
        func listing(_ file: Int?) -> MenuBox? {
            let lines = read.lines.filter { $0.file == file }
            return lines.isEmpty ? nil : text.listing(lines.map { CatalogText.string($0.line) }.joined(separator: "\n"))
        }
        if let program = listing(nil) {
            boxes.append(text.section(text.heading(said.language.map(text.string) ?? ""), [program]))
        }
        if let title = said.filesTitle, !said.files.isEmpty { boxes.append(text.heading(title)) }
        for (index, file) in said.files.enumerated() {
            var rows = [text.code(file.path), text.note(file.mark)] + [file.before, file.after].compactMap { $0 }.map(text.fact)
            if let lines = listing(index) { rows.append(lines) }
            if let none = file.noLines { rows.append(text.note(none)) }
            boxes.append(layout.group(rows, ruleStart: layout.cardInset))
        }
        if let users = said.usedBy {
            let chips = users.fonsos.map { CatalogUserChips.User(agentID: $0.id, label: text.string($0.name)) }
            var rows = CatalogUserChips(layout: layout, creature: creature).rows(chips, showAll: showsAllUsers ? nil : (text.string(users.showAll), { [weak self] in
                self?.showsAllUsers = true
                self?.refresh()
            }))
            if let note = users.note { rows.append(text.note(note)) }
            if !rows.isEmpty { boxes.append(text.section(text.heading(users.title), [.column(rows, gap: 8, width: layout.inside)])) }
        }
        return boxes
    }
}
