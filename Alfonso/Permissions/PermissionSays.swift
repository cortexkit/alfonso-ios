import Foundation
import SignedKit

/// Writes what the shared rules for permissions say, each part with the language that VoiceOver reads it in.
struct PermissionSays {
    private let text: CauseText

    init(now: Date) { text = CauseText(now: now) }

    func callAsFunction(_ sentence: SharedSentence) -> PermissionText { .init(text.string(sentence), language: sentence.language) }

    /// One text for each paragraph. What a computer has written itself has no language that anybody knows.
    func callAsFunction(_ reading: PermissionRules.Reading) -> [PermissionText] {
        switch reading {
        case let .ours(paragraphs):
            paragraphs.filter { !$0.isEmpty }.map { .init($0.map(text.string).joined(separator: "\n"), language: $0.first?.language) }
        case let .asWritten(text): [.init(text)]
        case .other: []
        }
    }

    /// The paragraphs in one piece, for a place that has room for one text.
    func whole(_ reading: PermissionRules.Reading) -> PermissionText {
        let parts = self(reading)
        return .init(parts.map(\.text).joined(separator: "\n"), language: parts.first?.language)
    }

    /// Old history records don't name the language of their unstructured text. For speech, keep the same fallback as those records had.
    func history(_ reading: HistoryRules.Reading) -> [PermissionText] {
        switch reading {
        case let .ours(paragraphs): paragraphs.flatMap { $0.map { self($0) } }
        case let .asWritten(text): [.init(text, language: "en")]
        case .other: []
        }
    }
}

extension PermissionRules.HolderKey {
    /// The groups that the list always has, also when nothing is in them.
    static let standing: [Self] = [.modules, .programs, .flows, .yours]
}
