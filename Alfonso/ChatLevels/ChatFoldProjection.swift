import Foundation

/// The library replaces a suffix of its entries, not a suffix of UIKit rows.
/// Even one stretch can occupy many rows after the person opens it.
struct ChatFoldProjection {
    struct Stretch: Decodable, Equatable {
        enum How: String, Decodable { case line, open, full }

        let id: String
        let items: [String]
        let phrases: [String]
        let how: How
        let newest: Bool
        let working: Bool
        let startHeld: Bool
        let arrivals: Int
        let failed: Int
        let firstMs: Int64?
        let lastMs: Int64?
    }

    enum Entry: Decodable, Equatable {
        case item(String)
        case apart(id: String, items: [String])
        case stretch(Stretch)

        private enum Keys: CodingKey { case type, id, items }
        private enum Kind: String, Decodable { case item, apart, stretch }

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: Keys.self)
            switch try fields.decode(Kind.self, forKey: .type) {
            case .item: self = .item(try fields.decode(String.self, forKey: .id))
            case .apart:
                self = .apart(id: try fields.decode(String.self, forKey: .id),
                              items: try fields.decode([String].self, forKey: .items))
            case .stretch: self = .stretch(try Stretch(from: decoder))
            }
        }

        var id: String {
            switch self {
            case .item(let id), .apart(let id, _): id
            case .stretch(let stretch): stretch.id
            }
        }
    }

    struct Update: Decodable {
        struct Rename: Decodable {
            let from: String
            let to: String
        }

        let from: Int
        let entries: [Entry]
        let renamed: [Rename]?
    }

    enum Failure: Error, Equatable { case invalidPrefix }

    private(set) var entries: [Entry] = []

    mutating func apply(_ update: Update, choices: inout [String: Bool]) throws {
        guard (0...entries.count).contains(update.from) else { throw Failure.invalidPrefix }
        if !choices.isEmpty && update.from < entries.count {
            // Only the replaced suffix can lose a stretch. Keep choices on
            // unrelated items (such as an expanded thought) and the prefix.
            let incoming = Set(update.entries.compactMap { entry -> String? in
                if case .stretch(let stretch) = entry { return stretch.id }
                return nil
            })
            let before = choices
            var claimed = Set<String>()
            for entry in entries[update.from...] {
                guard case .stretch(let stretch) = entry, before[stretch.id] != nil else { continue }
                if incoming.contains(stretch.id) { claimed.insert(stretch.id) }
                else { choices.removeValue(forKey: stretch.id) }
            }
            // An existing destination keeps an explicit pick. Otherwise the
            // first predecessor decides, even when it had no pick.
            for move in update.renamed ?? [] where incoming.contains(move.to) && claimed.insert(move.to).inserted {
                choices[move.to] = before[move.from]
            }
        }
        entries.replaceSubrange(update.from..., with: update.entries)
    }
}
