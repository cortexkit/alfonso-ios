import Foundation

/// A service's display text, not Markdown or a link. An unreadable optional message must not invalidate its reply.
struct ServiceNotice: Decodable, Equatable, Sendable {
    let line: String?

    init(from decoder: Decoder) throws {
        line = Self.read(try? decoder.singleValueContainer().decode(String.self))
    }

    static func read(_ value: Any?, maximumLength: Int? = nil) -> String? {
        guard let text = value as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              maximumLength.map({ text.count <= $0 }) ?? true,
              text.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil else { return nil }
        return text
    }
}
