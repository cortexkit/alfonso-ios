import Foundation
import SignedKit
import SubcChatAskSupport

extension VoiceWordList {
    /// The list for one recording: the spellings that the person has before their eyes come first (`SpeechHints`). `visible` is what they read when
    /// the recording begins, and none of it goes anywhere.
    func spelled(from visible: [String], languages: [String] = Bundle.main.preferredLocalizations) -> VoiceWordList {
        guard !visible.isEmpty else { return self }
        // The phone's own recognizer takes the heaviest, so the order without the screen is by weight for all.
        let terms = terms.sorted { $0.weight > $1.weight }.map { SpeechHints.Term(text: $0.text, weight: $0.weight) }
        var list = VoiceWordList(
            version: version, terms: SpeechHints.rank(terms, visible: visible, languages: languages).map { .init(text: $0.text, weight: $0.weight) },
            privacy: privacy, biasRemote: biasRemote, order: order)
        list.isInOrder = true
        return list
    }
}

extension AskRequest {
    /// What a question shows, without anything that the person has answered.
    var visibleWords: [String] {
        [question, context, whyItMatters, scope].compactMap { $0 } + (options ?? []).flatMap { [$0.label, $0.description, $0.tradeoff].compactMap { $0 } }
    }
}

extension AskFormQuestion {
    var visibleWords: [String] {
        [title, subtitle].compactMap { $0 } + (options ?? []).flatMap { [$0.label, $0.detail].compactMap { $0 } }
    }
}
