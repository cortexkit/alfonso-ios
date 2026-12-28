import Foundation
import SignedCore

/// A notice of the bell in the app's language, from the words that a part of CortexKit filed with it. In the English that came along, the
/// computer calls itself "this computer", so on a phone the words count for English, too.
public struct NoticeWords: Decodable, Equatable, Sendable {
    /// One or more lines.
    public typealias Paragraph = [SharedSentence]

    /// For VoiceOver's voice.
    public let language: String
    /// Nil where somebody's own words stand, which stay as they were filed.
    public let title: [Paragraph]?
    public let body: [Paragraph]?
    /// How it ended, once it's over.
    public let resolution: [Paragraph]?

    private struct Asked: Encodable {
        struct Computer: Encodable { let name: String, id: String? }

        let module: String, computer: Computer, languages: [String], names: CauseWords.Names
    }

    private struct Said: Decodable { let words: NoticeWords? }

    /// Nil when the notice has no words, or some that can't all be read: then all of it stays as it was filed.
    /// - Parameters:
    ///   - notice: The JSON with `title`, `body`, `resolution` and `words` as they came.
    ///   - module: The id of the part of CortexKit that wrote it.
    ///   - computer: What the person calls the computer that sent it, or nil without a name.
    ///   - languages: The app's languages, the wanted one first.
    public static func read(_ notice: Data, module: String, computer: String?, languages: [String], names: CauseWords.Names = .init()) -> Self? {
        guard let rest = try? Bridge.encode(Asked(module: module, computer: .init(name: computer ?? "", id: nil), languages: languages, names: names))
        else { return nil }
        let request = Data(#"{"notice":"#.utf8) + notice + Data(",".utf8) + rest.dropFirst()
        let answer: Result<Said, Refusal> = Bridge.call { reply in
            Bridge.withBytes(request) { rules_notice($0, $1, reply) }
        }.1
        return try? answer.get().words
    }
}
