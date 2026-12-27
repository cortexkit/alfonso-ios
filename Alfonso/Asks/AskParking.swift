import Foundation
import SubcChatAskSupport

struct AskParkMark: Equatable, Hashable, Sendable {
    let atMs: Int64
    let note: String?

    static let title = String(localized: .Asks.parkState)

    var listNote: String? {
        note.flatMap { $0.isEmpty ? nil : String(localized: .Asks.parkSavedNote(note: $0)) }
    }

    func title(now: Date) -> String {
        "\(Self.title) · \(AgentPagePresentation.compactAge(atMs, now: now))"
    }
}

enum AskParkingChange: Sendable {
    case park(note: String?)
    case unpark

    static func park(draft: String) -> Self {
        let trimmed = limitedNote(draft).trimmingCharacters(in: .whitespacesAndNewlines)
        return .park(note: trimmed.isEmpty ? nil : trimmed)
    }

    static func limitedNote(_ text: String) -> String {
        // The parking operation limits Unicode scalars. Stop before adding a
        // character that would exceed the limit so emoji and accents stay whole.
        var remaining = 200
        for index in text.indices {
            remaining -= text[index].unicodeScalars.count
            if remaining < 0 { return String(text[..<index]) }
        }
        return text
    }

    var params: [String: any Sendable] {
        switch self {
        case let .park(note): note.map { ["note": $0] } ?? [:]
        case .unpark: ["note": NSNull()]
        }
    }

    func matches(_ mark: AskParkMark?) -> Bool {
        switch self {
        case let .park(note): mark.map { $0.note == note } ?? false
        case .unpark: mark == nil
        }
    }
}

// The SDK mark contains only a timestamp and an optional string. This reply
// owns its copy and never shares mutable state across actors.
struct AskParkingReply: Decodable, @unchecked Sendable {
    let id: String
    let keptForLater: AskKeptForLater?

    var mark: AskParkMark? { keptForLater.map { .init(atMs: $0.atMs, note: $0.note) } }

    private enum CodingKeys: String, CodingKey {
        case id
        case keptForLater = "kept_for_later"
    }
}

extension AskParkingReply {
    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        keptForLater = try values.decode(AskKeptForLater?.self, forKey: .keptForLater)
    }
}

extension AskRequest {
    var appParkMark: AskParkMark? { keptForLater.map { .init(atMs: $0.atMs, note: $0.note) } }
}
