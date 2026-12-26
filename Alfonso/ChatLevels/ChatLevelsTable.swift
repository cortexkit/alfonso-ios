import Foundation

/// Chat defaults and labels from the shared library, plus the bundled tool classification.
struct ChatLevelsTable: Sendable {
    struct Kind: Decodable, Sendable {
        let id: String
        let label: String
        let shortForm: String?
        let canStandApart: Bool
    }

    struct KindValues: Codable, Equatable, Sendable {
        var show: Bool
        var group: Bool
        var short: Bool
    }

    struct Values: Equatable, Sendable {
        var kinds: [String: KindValues]
        var stretches: String
        var bubbles: Bool
        var time: Bool
        var tokens: Bool
        var seal: Bool
        var lines: Bool

        /// The Simple view has messages and asks, but none of the agent's work.
        var showsNoWork: Bool {
            stretches == "hidden" && kinds.values.allSatisfy { !$0.show }
        }

        /// Whether the chat hides the work's stretches (Conversation). The
        /// line at its end then says what the newest call does, as the
        /// desktop's does; where the stretches show, even as one line each,
        /// it only says that the Alfonso works.
        var hidesStretches: Bool { stretches == "hidden" }
    }

    struct Level: Decodable, Sendable {
        let id: String
        let name: String
        let sentence: String
        let defaults: [String: KindValues]
        let stretches: String
        let bubbles: Bool
        let time: Bool
        let tokens: Bool
        let seal: Bool
        let lines: Bool

        var values: Values {
            Values(kinds: defaults, stretches: stretches, bubbles: bubbles,
                   time: time, tokens: tokens, seal: seal, lines: lines)
        }
    }

    struct Stretch: Decodable, Sendable {
        let id: String
        let label: String
    }

    struct Width: Decodable, Sendable {
        let id: String
        let label: String
        let points: Double
        let `default`: Bool
    }

    struct ToolKinds: Decodable, Sendable {
        struct Rule: Decodable, Sendable {
            struct Condition: Decodable, Sendable {
                let field: String
                let anyOf: [String]
            }

            let tool: String
            let when: Condition?
            let kind: String

            private enum CodingKeys: CodingKey { case tool, when, kind }

            init(from decoder: Decoder) throws {
                let fields = try decoder.container(keyedBy: CodingKeys.self)
                tool = try fields.decode(String.self, forKey: .tool)
                // An explicit null matches every call. A missing key must not broaden a rule.
                when = try fields.decode(Condition?.self, forKey: .when)
                kind = try fields.decode(String.self, forKey: .kind)
            }
        }

        let rules: [Rule]
        let fallback: String

        func kind(for tool: String, input: [String: Any] = [:]) -> String {
            for rule in rules where rule.tool == tool {
                guard let condition = rule.when else { return rule.kind }
                if let value = input[condition.field] as? String, condition.anyOf.contains(value) {
                    return rule.kind
                }
            }
            return fallback
        }
    }

    let kinds: [Kind]
    let levels: [Level]
    let stretches: [Stretch]
    let widths: [Width]
    let defaultWidth: Width
    let defaultLevel: String
    let toolKinds: ToolKinds

    private struct Definitions: Decodable {
        let kinds: [Kind]
        let levels: [Level]
        let stretches: [Stretch]
        let widths: [Width]
        let defaultLevel: String
    }

    enum Resource: String {
        case levels = "chat-levels"
        case toolKinds = "tool-kinds"
    }

    private enum LoadError: Error {
        case missingResource(Resource)
        case inconsistentTables
    }

    /// A nil table leaves callers without any work settings to apply.
    static func load(
        readResource: (Resource) throws -> Data = readBundledResource,
        onFailure: (Error) -> Void = { assertionFailure("Could not load the chat levels tables: \($0)") }
    ) -> Self? {
        do {
            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            let definitions = try decoder.decode(Definitions.self, from: readResource(.levels))
            let toolKinds = try decoder.decode(ToolKinds.self, from: readResource(.toolKinds))
            return try Self(definitions: definitions, toolKinds: toolKinds)
        } catch {
            onFailure(error)
            return nil
        }
    }

    static func readBundledResource(_ resource: Resource) throws -> Data {
        if resource == .levels { return Data(try OccipitalChatRules.levels().utf8) }
        guard let url = Bundle.main.url(forResource: resource.rawValue, withExtension: "json") else {
            throw LoadError.missingResource(resource)
        }
        return try Data(contentsOf: url)
    }

    private init(definitions: Definitions, toolKinds: ToolKinds) throws {
        let kindIDs = Set(definitions.kinds.map(\.id))
        let levelIDs = Set(definitions.levels.map(\.id))
        let stretchIDs = Set(definitions.stretches.map(\.id))
        let defaultWidths = definitions.widths.filter(\.`default`)
        guard !kindIDs.isEmpty, kindIDs.count == definitions.kinds.count,
              levelIDs.count == definitions.levels.count, levelIDs.contains(definitions.defaultLevel),
              stretchIDs.count == definitions.stretches.count,
              definitions.levels.allSatisfy({ Set($0.defaults.keys) == kindIDs && stretchIDs.contains($0.stretches) }),
              Set(definitions.widths.map(\.id)).count == definitions.widths.count,
              defaultWidths.count == 1, let defaultWidth = defaultWidths.first,
              definitions.widths.allSatisfy({ $0.points > 0 }),
              kindIDs.contains(toolKinds.fallback), toolKinds.rules.allSatisfy({ kindIDs.contains($0.kind) }) else {
            throw LoadError.inconsistentTables
        }
        kinds = definitions.kinds
        levels = definitions.levels
        stretches = definitions.stretches
        widths = definitions.widths
        self.defaultWidth = defaultWidth
        defaultLevel = definitions.defaultLevel
        self.toolKinds = toolKinds
    }
}
