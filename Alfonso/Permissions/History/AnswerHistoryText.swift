import Foundation
import SignedKit

/// Words for the list and the open page. The located entry still supplies identity, routing and effects.
struct AnswerHistoryText {
    struct Fact {
        let label: PermissionText
        let value: PermissionText
        var code = false
        /// When the value is a list of picks, each line can have its own speech language.
        var picked: [PermissionText] = []
    }

    private let entry: AnswerHistoryEntry
    private let record: PermissionRecordText?

    init(_ located: LocatedAnswer, names: AnswerHistoryNames, languages: [String] = Bundle.main.preferredLocalizations) {
        entry = located.entry
        record = entry.displayRecord.flatMap {
            PermissionWords.read($0, kind: .entry, module: "cingulate", computer: names.computer(located.computerID),
                                 languages: languages, names: .init(computers: names.computersByMachineID))
        }.map { PermissionRecordText(words: $0) }
    }

    private func text(_ path: String, _ filed: String) -> PermissionText {
        record?.text(at: path, filed: filed) ?? PermissionText(filed, language: "en")
    }

    var summary: PermissionText { text("summary", entry.summary) }

    var title: PermissionText {
        if let record, !record.hasWords(at: "title") { return summary }
        return text("title", entry.title)
    }

    var prompt: PermissionText? {
        if let record, !record.hasWords(at: "prompt") { return nil }
        return entry.prompt.map { text("prompt", $0) }
    }

    var answer: PermissionText? {
        if let answer = entry.choice?.answer { return text("choice/answer", answer) }
        return AnswerHistoryWords.answer(entry).map { PermissionText($0) }
    }

    func asker(names: AnswerHistoryNames) -> PermissionText? {
        // A subject without words is a name, not a sentence in the language of the entry.
        let subject = record.flatMap { $0.hasWords(at: "subject/label") ? $0.text(at: "subject/label", filed: entry.subject?.label) : nil }
        return AnswerHistoryWords.asker(entry, names: names, subjectLabel: subject?.text).map {
            PermissionText($0, language: $0 == subject?.text ? subject?.language : nil)
        }
    }

    private var filed: [String: Any]? {
        guard record != nil, let data = entry.displayRecord else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    var requestFacts: [Fact] {
        let filed = filed
        var facts = self.facts(entry.facts, at: "facts", in: filed)
        let picks: [PermissionText]
        if let raw = filed?["picked"] as? [Any] {
            picks = raw.enumerated().compactMap { index, value in
                AnswerHistoryReader.text(value).map { text("picked/\(index)", $0) }
            }
        } else {
            picks = entry.picked.map { PermissionText($0, language: "en") }
        }
        if !picks.isEmpty {
            let value = PermissionText(picks.map(\.text).joined(separator: "\n"))
            facts.append(.init(label: PermissionText(String(localized: .Permissions.answersPicked)), value: value, picked: picks))
        }
        return facts
    }

    var details: [Fact] { facts(entry.details, at: "details", in: filed) }
    var refused: [Fact] { facts(entry.refused, at: "refused", in: filed) }

    private func facts(_ original: [AnswerHistoryEntry.Fact], at path: String, in filed: [String: Any]?) -> [Fact] {
        // Paths use the served index, not the index after unreadable facts have been left out.
        if let raw = filed?[path] as? [Any] {
            return raw.enumerated().compactMap { index, value in
                AnswerHistoryReader.fact(value).map { fact in
                    Fact(label: text("\(path)/\(index)/label", fact.label), value: text("\(path)/\(index)/value", fact.value), code: fact.code)
                }
            }
        }
        return original.map { Fact(label: PermissionText($0.label, language: "en"), value: PermissionText($0.value, language: "en"), code: $0.code) }
    }
}
