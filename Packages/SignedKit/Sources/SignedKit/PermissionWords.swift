import Foundation
import SignedCore

/// A permission row, an answer history entry or a question as read for display, never for a change to the record or for a signature.
public struct PermissionWords: Decodable, Equatable, Sendable {
    public enum Kind: String, Encodable, Sendable { case row, entry, question }
    public typealias Paragraph = [SharedSentence]

    public let language: String
    /// Paths relative to the record's `words`, or `text` for a question. A present nil is the filer's own text; an absent path had no words.
    public let texts: [String: [Paragraph]?]

    private struct Asked: Encodable {
        struct Computer: Encodable { let name: String, id: String? }

        let kind: Kind, module: String, computer: Computer, languages: [String], names: CauseWords.Names
    }

    private struct Said: Decodable { let words: PermissionWords? }

    /// Pass the JSON object as served, or `{text, words}` for a question, and the phone's name for the computer (nil when no single name
    /// applies). Nil means the entire record stays as served.
    public static func read(_ record: Data, kind: Kind, module: String, computer: String?, languages: [String],
                            names: CauseWords.Names = .init()) -> Self? {
        let asked = Asked(kind: kind, module: module, computer: .init(name: computer ?? "", id: nil), languages: languages, names: names)
        guard let rest = try? Bridge.encode(asked) else { return nil }
        let request = Data(#"{"record":"#.utf8) + record + Data(",".utf8) + rest.dropFirst()
        let answer: Result<Said, Refusal> = Bridge.call { reply in
            Bridge.withBytes(request) { rules_permission_words($0, $1, reply) }
        }.1
        return try? answer.get().words
    }
}
