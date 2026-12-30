import Foundation
import SignedCore

/// Which spellings a recording is told first. A question on the screen says "Fonso", so that is the word somebody most likely says in the answer.
/// All Alfonso apps share the rule (the crate `speech-hints` of github.com/cortexkit/alfonso-rules).
public enum SpeechHints {
    /// A spelling and how much it counts, from 0 to 1.
    public struct Term: Codable, Equatable, Sendable {
        public let text: String
        public let weight: Double

        public init(text: String, weight: Double) {
            self.text = text
            self.weight = weight
        }
    }

    private struct Request: Encodable { let languages: [String], visible: [String], terms: [Term] }
    private struct Answer: Decodable { let terms: [Term] }

    /// The terms that stand in `visible` first, then the public names that stand there, such as Fonso, and then the others. No other word of
    /// `visible` can come into the list, because it may go to a service in the internet. Give it what the person reads, never what they have
    /// written.
    public static func rank(_ terms: [Term], visible: [String], languages: [String]) -> [Term] {
        guard !visible.isEmpty, let request = try? Bridge.encode(Request(languages: languages, visible: visible, terms: terms)) else { return terms }
        let answer: Result<Answer, Refusal> = Bridge.call { reply in
            Bridge.withBytes(request) { rules_speech_hints($0, $1, reply) }
        }.1
        return (try? answer.get().terms) ?? terms
    }
}
