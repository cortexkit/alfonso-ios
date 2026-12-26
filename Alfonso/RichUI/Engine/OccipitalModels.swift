import Foundation

struct OccipitalVersionDescriptor: Codable, Sendable, Equatable {
    struct Catalog: Codable, Sendable, Equatable {
        let version: String
        let digest: String
        let layout: String
        /// Absent when the library reports no earlier digests.
        let aliases: [String]

        init(version: String, digest: String, layout: String, aliases: [String] = []) {
            self.version = version
            self.digest = digest
            self.layout = layout
            self.aliases = aliases
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            version = try container.decode(String.self, forKey: .version)
            digest = try container.decode(String.self, forKey: .digest)
            layout = try container.decode(String.self, forKey: .layout)
            aliases = try container.decodeIfPresent([String].self, forKey: .aliases) ?? []
        }

        /// Earlier catalog digests remain valid on replies only. Documents with
        /// schema occipital.template/1 require their catalog's exact digest.
        func acceptsReplyDigest(_ candidate: String) -> Bool {
            version == "1.0" && (candidate == digest || aliases.contains(candidate))
        }
    }

    let executionDialect: String
    let catalog: Catalog
    let toolCatalog: Catalog?

    /// Whether a tool template stamped `candidate` (the wire form,
    /// `sha256:<hex>`) was written for the tool catalog this app draws.
    ///
    /// The app draws tool rows with its own components, built for tool
    /// catalog 1.1, so only that catalog's own digest is accepted. Any other
    /// digest is refused, including an alias the library still lists for an
    /// older catalog.
    func acceptsToolDigest(_ candidate: String) -> Bool {
        guard let toolCatalog, toolCatalog.version == "1.1", !toolCatalog.digest.isEmpty else { return false }
        return candidate == "sha256:\(toolCatalog.digest)"
    }
}

/// Decimal coefficients and catalog numbers remain strings, so decoding a tree
/// never rounds them through a floating-point representation.
indirect enum OccipitalValue: Codable, Sendable, Equatable {
    case null
    case bool(Bool)
    case string(String)
    case integer(Int)
    case array([OccipitalValue])
    case object([String: OccipitalValue])

    init(from decoder: any Decoder) throws {
        let value = try decoder.singleValueContainer()
        if value.decodeNil() { self = .null }
        else if let bool = try? value.decode(Bool.self) { self = .bool(bool) }
        else if let string = try? value.decode(String.self) { self = .string(string) }
        else if let integer = try? value.decode(Int.self) { self = .integer(integer) }
        else if let array = try? value.decode([Self].self) { self = .array(array) }
        else { self = .object(try value.decode([String: Self].self)) }
    }

    func encode(to encoder: any Encoder) throws {
        var value = encoder.singleValueContainer()
        switch self {
        case .null: try value.encodeNil()
        case .bool(let bool): try value.encode(bool)
        case .string(let string): try value.encode(string)
        case .integer(let integer): try value.encode(integer)
        case .array(let array): try value.encode(array)
        case .object(let object): try value.encode(object)
        }
    }
}

/// The tree JSON format uses short keys for both Markdown and catalog components.
/// Keep the original JSON alongside decoded nodes when remeasuring: JSON object
/// order carries prop order, which a Swift dictionary does not preserve.
struct OccipitalTreeNode: Codable, Sendable, Equatable {
    var m: String?
    var c: String?
    var p: [String: OccipitalValue]?
    var k: [OccipitalTreeNode]?
    var t: String?
    var e: String?
    var r: String?
    var level: Int?
    var lang: String?
    var text: String?
    var ordered: Bool?
    var start: UInt64?
    var checked: Bool?
    var href: String?
    var title: String?
    var image: Bool?
}

struct OccipitalRevision: Codable, Sendable, Equatable {
    struct Span: Codable, Sendable, Equatable {
        let line: Int
        let column: Int
        let endLine: Int
        let endColumn: Int
    }

    let id: UInt64
    let provisional: Bool
    let tree: OccipitalTreeNode
    let literals: [Span]
    let diagnostics: [OccipitalValue]
    let plain_text: String
}

struct OccipitalChatScope: Hashable, Sendable {
    fileprivate let id = UUID()
}

enum OccipitalStatus: Int32, Codable, Sendable {
    case ok = 0, invalidArgument, refused, rejected, measureError, panic, sessionState, internalError
}

struct OccipitalCall: Sendable, Equatable {
    let status: OccipitalStatus
    let response: String?
}

enum OccipitalLegacyReason: Sendable, Equatable {
    case timeout
    case closedChat
    case library(OccipitalStatus)
}

enum OccipitalPreparation<Value: Sendable>: Sendable {
    case ready(Value)
    case legacy(OccipitalLegacyReason)
}

struct OccipitalExecution: Sendable, Equatable {
    let calls: [OccipitalCall]
    let legacyReason: OccipitalLegacyReason?

    init(calls: [OccipitalCall]) {
        self.calls = calls
        legacyReason = calls.first(where: { $0.status != .ok }).map { .library($0.status) }
    }

    init(legacy reason: OccipitalLegacyReason) {
        calls = []
        legacyReason = reason
    }
}

enum OccipitalReplyStep: Sendable {
    case chunk(Data)
    case finish(tail: Data, records: String)
    case event(String)
    case measure(layout: String)
}

enum OccipitalRequest: Sendable {
    case toolTemplate(OccipitalToolTemplateRequest)
    case checkProgram(source: Data, context: String)
    case measureTree(tree: String, layout: String)
    case measureBlock(tree: String, path: String, layout: String)
    case reply(stamp: String, layout: String, steps: [OccipitalReplyStep])
}

enum OccipitalToolTemplateProfile: Sendable {
    case row, page
}

/// App-owned values let views request template evaluation without importing
/// OccipitalKit; only the engine's worker converts to library types and calls it.
struct OccipitalToolTemplateRequest: Sendable {
    var source: Data
    var profile: OccipitalToolTemplateProfile
    var executionDialect = "1.0"
    var input = "{}"
    var truncatedFields: [String] = []
    var view = "{}"
    var nowMs: UInt64
    var zone: String
    var notice = false
}
