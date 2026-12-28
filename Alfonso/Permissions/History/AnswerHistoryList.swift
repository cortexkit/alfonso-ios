import UIKit

/// What the Permissions page shows while "History" is chosen, as one value: the
/// page draws again only when it changed.
@MainActor
struct AnswerHistoryList: Equatable {
    struct Row: Equatable {
        let answer: String?
        let tone: AnswerHistoryWords.Tone
        let title: String
        let asker: String?
        let place: String?
        let time: String
        let creature: UIImage?
        let day: String
        let opens: Bool
        let located: LocatedAnswer
        var titleLanguage: String? = nil
        var answerLanguage: String? = nil
        var askerLanguage: String? = nil

        /// VoiceOver reads a row as one button, with the day that a glance finds in the heading.
        var spoken: String { spokenParts.map(\.text).joined(separator: ", ") }

        var spokenParts: [PermissionText] {
            [PermissionText(title, language: titleLanguage), asker.map { PermissionText($0, language: askerLanguage) },
             answer.map { PermissionText($0, language: answerLanguage) }, place.map { PermissionText($0) },
             PermissionText(day), PermissionText(time)].compactMap { $0 }
        }
    }

    struct Day: Equatable {
        let title: String
        var rows: [Row]
    }

    static let reading = String(localized: .Permissions.answersReading)
    static let empty = String(localized: .Permissions.answersEmpty)
    static let emptyFiltered = String(localized: .Permissions.answersEmptyFiltered)

    var days: [Day] = []
    var absences: [TroubleNote] = []
    var unreachable: TroubleNote?
    var isLoading = false
    var isReadingOn = false
    var isEmpty = false
    var filters = AnswerHistoryFilters.Choice()

    init(_ model: AnswerHistoryModel, now: Date, languages: [String] = Bundle.main.preferredLocalizations, creature: (String) -> UIImage?) {
        let names = model.names
        for located in model.answers {
            let entry = located.entry
            let text = AnswerHistoryText(located, names: names, languages: languages)
            let summary = text.summary, answer = text.answer, asker = text.asker(names: names)
            let day = AnswerHistoryWords.day(entry.answeredAt, now: now)
            let row = Row(answer: answer?.text, tone: AnswerHistoryWords.tone(entry), title: summary.text,
                          asker: asker?.text, place: AnswerHistoryWords.place(located, names: names),
                          time: AnswerHistoryWords.time(entry.answeredAt), creature: entry.shownFonsoID.flatMap(creature),
                          day: day, opens: entry.opensPage, located: located,
                          titleLanguage: summary.language, answerLanguage: answer?.language, askerLanguage: asker?.language)
            if days.last?.title == day { days[days.count - 1].rows.append(row) } else { days.append(Day(title: day, rows: [row])) }
        }
        absences = model.absences
        unreachable = model.unreachable
        isLoading = model.isLoading
        isReadingOn = model.isReadingOn
        isEmpty = model.isEmpty
        filters = .init(answerer: model.answerer, fonsoID: model.fonsoID, fonsos: model.fonsos)
    }

    func boxes(width: CGFloat, category: UIContentSizeCategory, open: @escaping (LocatedAnswer) -> Void) -> [MenuBox] {
        let layout = AnswerHistoryLayout(width: width, category: category)
        var result: [MenuBox] = absences.enumerated().map { index, line in layout.note(line).inset(top: index == 0 ? 12 : 4) }
        for day in days {
            result.append(layout.heading(day.title).inset(top: 20))
            result.append(.scrollGroup(day.rows.enumerated().map { index, row in
                layout.row(row, divider: index < day.rows.count - 1) { open(row.located) }
            }, width: width, top: 10, style: .paper))
        }
        if let unreachable {
            result.append(PermissionsLayout(width: width, category: category).notices([unreachable]).inset(top: 16))
        }
        if isLoading {
            result.append(Self.reading(width: width, category: category).inset(top: 28))
        } else if isEmpty {
            result.append(MenuBox.text(filters.isStart ? Self.empty : Self.emptyFiltered, PaperText.font(.subheadline, category: category),
                                       PaperPalette.inkSoft, width: width, alignment: .center).inset(top: 28, width: width, centered: true))
        } else if isReadingOn {
            result.append(MenuBox.column([.spinner(PaperPalette.inkSoft, category: category)], gap: 0, centered: true, width: width).inset(top: 16))
        }
        return result
    }

    /// Where each answer's row starts in a column of `boxes`, in the list's order.
    func tops(in boxes: [MenuBox], from start: CGFloat) -> [(id: LocatedAnswer.Key, top: CGFloat)] {
        var ids = days.flatMap(\.rows).map(\.located.id)[...]
        var result: [(id: LocatedAnswer.Key, top: CGFloat)] = []
        var y = start
        for box in boxes {
            defer { y += box.size.height }
            guard let group = box.group else { continue }
            var top = y + group.top
            for row in group.rows {
                guard let id = ids.popFirst() else { return result }
                result.append((id, top))
                top += row.size.height
            }
        }
        return result
    }

    private static func reading(width: CGFloat, category: UIContentSizeCategory) -> MenuBox {
        .column([.spinner(PaperPalette.inkSoft, category: category),
                 .text(reading, PaperText.font(.footnote, category: category), PaperPalette.inkSoft, width: width, alignment: .center)],
                gap: 12, centered: true, width: width)
    }
}
