import Foundation

extension ConnectionsWire {
    /// A tool that no Fonso gets before the person has approved it, as one
    /// answer listed it. The revision covers the tool's arguments and the
    /// server's address, so a yes to it can't reach a later form of the tool.
    package struct WaitingTool: Equatable, Sendable {
        /// The most tools the computer takes in one approval.
        package static let mostAtOnce = 1_024
        /// Longer texts can't be read to their end on a phone, so they aren't shown.
        package static let nameLimit = 1_024
        package static let wordsLimit = 16_384

        package let name: String
        package let revision: String
        /// What the server says about the tool. It is the server's own text, never the app's.
        package let serverWords: String?
        /// The computer's class of the tool. All but a read counts as a change.
        package let onlyReads: Bool
        package let hasChanged: Bool

        // Two spellings of one text are two texts to the computer.
        package static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.name.utf8.elementsEqual(rhs.name.utf8) && lhs.revision.utf8.elementsEqual(rhs.revision.utf8)
                && lhs.serverWords.map { Data($0.utf8) } == rhs.serverWords.map { Data($0.utf8) }
                && lhs.onlyReads == rhs.onlyReads && lhs.hasChanged == rhs.hasChanged
        }

        fileprivate enum Keys: String, CodingKey {
            case name, title, description, label, revision, status, heldReason = "held_reason"
        }

        fileprivate init?(_ fields: KeyedDecodingContainer<Keys>) {
            do {
                guard let name = try Self.text(.name, in: fields), name.utf8.count <= Self.nameLimit,
                      let revision = try Self.text(.revision, in: fields),
                      let label = try Self.text(.label, in: fields) else { return nil }
                serverWords = try Self.serverWords(of: name, in: fields)
                guard (serverWords?.utf8.count ?? 0) <= Self.wordsLimit else { return nil }
                self.name = name
                self.revision = revision
                onlyReads = label == "read"
                hasChanged = try Self.text(.heldReason, in: fields) == "tool_changed_requires_approval"
            } catch { return nil }
        }

        /// The description, or else the title. The computer makes up a title
        /// from the name when the server has none, and that isn't the server's text.
        private static func serverWords(of name: String, in fields: KeyedDecodingContainer<Keys>) throws -> String? {
            if let description = try text(.description, in: fields) { return description }
            guard let title = try text(.title, in: fields), title != name,
                  title != name.replacing("_", with: " ").replacing("-", with: " ") else { return nil }
            return title
        }

        /// Nil for a text that is missing or blank. Throws for anything that isn't a text.
        private static func text(_ key: Keys, in fields: KeyedDecodingContainer<Keys>) throws -> String? {
            guard let text = try fields.decodeIfPresent(String.self, forKey: key),
                  !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return text
        }
    }

    package struct ToolList: Decodable, Equatable, Sendable {
        package enum Listing: String, Sendable { case pending, listed, failed }

        package let listing: Listing
        package let waiting: [WaitingTool]
        /// Tools that wait too, but that the app can't show whole.
        package let unshown: Int

        private enum Row: Decodable {
            case waiting(WaitingTool), unshown, notWaiting

            init(from decoder: Decoder) {
                guard let fields = try? decoder.container(keyedBy: WaitingTool.Keys.self),
                      let status = try? fields.decode(String.self, forKey: .status) else { self = .unshown; return }
                let reason = try? fields.decode(String.self, forKey: .heldReason)
                // The computer holds these back whatever the person says, and doesn't count them as waiting.
                if status != "held" || reason == "credential_returning_tool" || reason == "recipient_schema_requires_review" {
                    self = .notWaiting
                } else {
                    self = WaitingTool(fields).map(Self.waiting) ?? .unshown
                }
            }
        }

        private enum Keys: String, CodingKey { case listing, tools }

        package init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: Keys.self)
            listing = Listing(rawValue: try fields.decode(String.self, forKey: .listing)) ?? .failed
            var tools: [WaitingTool] = []
            var unshown = 0
            for row in try fields.decode([Row].self, forKey: .tools) {
                switch row {
                case .waiting(let tool): tools.append(tool)
                case .unshown: unshown += 1
                case .notWaiting: break
                }
            }
            // An approval names each tool once, so two rows of one name can't be told apart.
            let names = Dictionary(grouping: tools) { Data($0.name.utf8) }
            waiting = tools.filter { names[Data($0.name.utf8)]?.count == 1 }
            self.unshown = unshown + tools.count - waiting.count
        }
    }

    package enum ToolApprovalOutcome: Equatable, Decodable, Sendable {
        /// The names the computer approved, byte for byte.
        case approved(Set<Data>), declined, unrecognized

        private enum Keys: String, CodingKey { case outcome, tools }

        package init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: Keys.self)
            switch try fields.decode(String.self, forKey: .outcome) {
            case "approved": self = .approved(Set(try fields.decode([String].self, forKey: .tools).map { Data($0.utf8) }))
            case "declined": self = .declined
            default: self = .unrecognized
            }
        }
    }
}
