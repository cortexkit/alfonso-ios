import SignedKit
import UIKit

/// The history as drawn, without changing the order or the meaning of the rules' rows.
@MainActor
struct AnswerHistoryList: Equatable {
    typealias Rules = HistoryRules

    struct Row: Equatable {
        let key: String
        let title: [PermissionText]
        let asker: [PermissionText]
        let answer: [PermissionText]
        let by: PermissionText
        let day: PermissionText
        let time: PermissionText
        let refusal: Bool
        let creature: UIImage?

        var spoken: [PermissionText] { (title + asker + answer + [by, day, time]).filter { !$0.text.isEmpty } }
    }

    struct Day: Equatable {
        let title: PermissionText
        var rows: [Row]
    }

    let page: Rules.Page
    private(set) var days: [Day] = []

    init(_ page: Rules.Page, says: PermissionSays, creature: (String) -> UIImage?) {
        self.page = page
        for row in page.rows {
            let day = says(row.day)
            let shown = Row(key: row.key, title: says.history(row.title), asker: row.asker.flatMap(says.history), answer: says.history(row.answer),
                            by: says(row.by), day: day, time: HistoryTime.row(row.at, language: row.time.language),
                            refusal: row.refusal, creature: row.fonso.flatMap(creature))
            if days.last?.title == day { days[days.count - 1].rows.append(shown) } else { days.append(Day(title: day, rows: [shown])) }
        }
    }

    func boxes(_ layout: AnswerHistoryLayout, driver: HistoryDriver, open: @escaping (String) -> Void) -> [MenuBox] {
        let width = layout.width, category = layout.category
        let permissions = PermissionsLayout(width: width, category: category, says: layout.says)
        var result: [MenuBox] = []
        for deletion in page.deletions {
            var boxes = [permissions.notes([deletion.words])]
            if deletion.isOver {
                boxes.append(.capsule(String(localized: .Asks.askPageClose), font: PaperText.font(.footnote, category: category, weight: .semibold),
                                      width: width) { driver.tell(.putAway(computer: deletion.computer)) })
            }
            result.append(.column(boxes, gap: 6, width: width).inset(top: 12))
        }
        result += page.notes.enumerated().map { index, note in
            let lines = [note.title, note.text].compactMap(\.self).map { layout.note(layout.says($0)) }
            return .column(lines, gap: 2, width: width).inset(top: index == 0 ? 12 : 4)
        }
        for day in days {
            result.append(layout.heading(day.title).inset(top: 20))
            result.append(.scrollGroup(day.rows.enumerated().map { index, row in
                layout.row(row, divider: index < day.rows.count - 1) { open(row.key) }
            }, width: width, top: 10, style: .paper))
        }
        if let empty = page.empty {
            let words = layout.says(empty.words)
            var boxes = [MenuBox.text(words.text, PaperText.font(.subheadline, category: category), PaperPalette.inkSoft,
                                      width: width, alignment: .center).speaking(words.language)]
            if page.isReading { boxes.insert(.spinner(PaperPalette.inkSoft, category: category), at: 0) }
            if let reset = empty.reset {
                let words = layout.says(reset)
                boxes.append(.capsule(words.text, font: PaperText.font(.subheadline, category: category, weight: .semibold),
                                      width: width, perform: driver.showAll).speaking(words.language))
            }
            result.append(.column(boxes, gap: 12, centered: true, width: width).inset(top: 28))
        } else if let older = page.older {
            result.append(.column([.spinner(PaperPalette.inkSoft, category: category), layout.note(layout.says(older))],
                                  gap: 8, centered: true, width: width).inset(top: 16))
        }
        return result
    }
}
