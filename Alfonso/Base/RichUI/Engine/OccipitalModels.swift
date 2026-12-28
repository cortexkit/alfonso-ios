import Foundation

package struct OccipitalVersionDescriptor: Codable, Sendable, Equatable {
    package struct Catalog: Codable, Sendable, Equatable {
        package let version: String
        package let digest: String
        package let layout: String
        /// Absent when the library reports no earlier digests.
        package let aliases: [String]

        package init(version: String, digest: String, layout: String, aliases: [String] = []) {
            self.version = version
            self.digest = digest
            self.layout = layout
            self.aliases = aliases
        }

        package init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            version = try container.decode(String.self, forKey: .version)
            digest = try container.decode(String.self, forKey: .digest)
            layout = try container.decode(String.self, forKey: .layout)
            aliases = try container.decodeIfPresent([String].self, forKey: .aliases) ?? []
        }

        /// Earlier catalog digests remain valid on replies only. Documents with
        /// schema occipital.template/1 require their catalog's exact digest.
        package func acceptsReplyDigest(_ candidate: String) -> Bool {
            version == "1.0" && (candidate == digest || aliases.contains(candidate))
        }
    }

    package let executionDialect: String
    package let catalog: Catalog
    package let toolCatalog: Catalog?

    /// Whether a tool template stamped `candidate` (the wire form,
    /// `sha256:<hex>`) was written for the tool catalog this app draws.
    ///
    /// The app draws tool rows with its own components, built for tool
    /// catalog 1.1, so only that catalog's own digest is accepted. Any other
    /// digest is refused, including an alias the library still lists for an
    /// older catalog.
    package func acceptsToolDigest(_ candidate: String) -> Bool {
        guard let toolCatalog, toolCatalog.version == "1.1", !toolCatalog.digest.isEmpty else { return false }
        return candidate == "sha256:\(toolCatalog.digest)"
    }

    package init(executionDialect: String, catalog: Catalog, toolCatalog: Catalog?) {
        self.executionDialect = executionDialect
        self.catalog = catalog
        self.toolCatalog = toolCatalog
    }
}

/// Decimal coefficients and catalog numbers remain strings, so decoding a tree
/// never rounds them through a floating-point representation.
package indirect enum OccipitalValue: Codable, Sendable, Equatable {
    case null
    case bool(Bool)
    case string(String)
    case integer(Int)
    case array([OccipitalValue])
    case object([String: OccipitalValue])

    package init(from decoder: any Decoder) throws {
        let value = try decoder.singleValueContainer()
        if value.decodeNil() { self = .null }
        else if let bool = try? value.decode(Bool.self) { self = .bool(bool) }
        else if let string = try? value.decode(String.self) { self = .string(string) }
        else if let integer = try? value.decode(Int.self) { self = .integer(integer) }
        else if let array = try? value.decode([Self].self) { self = .array(array) }
        else { self = .object(try value.decode([String: Self].self)) }
    }

    package func encode(to encoder: any Encoder) throws {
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
package struct OccipitalTreeNode: Codable, Sendable, Equatable {
    package var m: String?
    package var c: String?
    package var p: [String: OccipitalValue]?
    package var k: [OccipitalTreeNode]?
    package var t: String?
    package var e: String?
    package var r: String?
    package var level: Int?
    package var lang: String?
    package var text: String?
    package var ordered: Bool?
    package var start: UInt64?
    package var checked: Bool?
    package var href: String?
    package var title: String?
    package var image: Bool?

    package init(m: String? = nil, c: String? = nil, p: [String: OccipitalValue]? = nil, k: [OccipitalTreeNode]? = nil, t: String? = nil, e: String? = nil, r: String? = nil, level: Int? = nil, lang: String? = nil, text: String? = nil, ordered: Bool? = nil, start: UInt64? = nil, checked: Bool? = nil, href: String? = nil, title: String? = nil, image: Bool? = nil) {
        self.m = m
        self.c = c
        self.p = p
        self.k = k
        self.t = t
        self.e = e
        self.r = r
        self.level = level
        self.lang = lang
        self.text = text
        self.ordered = ordered
        self.start = start
        self.checked = checked
        self.href = href
        self.title = title
        self.image = image
    }
}

package struct OccipitalRevision: Codable, Sendable, Equatable {
    package struct Span: Codable, Sendable, Equatable {
        package let line: Int
        package let column: Int
        package let endLine: Int
        package let endColumn: Int

        package init(line: Int, column: Int, endLine: Int, endColumn: Int) {
            self.line = line
            self.column = column
            self.endLine = endLine
            self.endColumn = endColumn
        }
    }

    package let id: UInt64
    package let provisional: Bool
    package let tree: OccipitalTreeNode
    package let literals: [Span]
    package let diagnostics: [OccipitalValue]
    package let plain_text: String

    package init(id: UInt64, provisional: Bool, tree: OccipitalTreeNode, literals: [Span], diagnostics: [OccipitalValue], plain_text: String) {
        self.id = id
        self.provisional = provisional
        self.tree = tree
        self.literals = literals
        self.diagnostics = diagnostics
        self.plain_text = plain_text
    }
}

package struct OccipitalChatScope: Hashable, Sendable {
    fileprivate let id = UUID()

    package init() {}
}

package enum OccipitalStatus: Int32, Codable, Sendable {
    case ok = 0, invalidArgument, refused, rejected, measureError, panic, sessionState, internalError
}

package struct OccipitalCall: Sendable, Equatable {
    package let status: OccipitalStatus
    package let response: String?

    package init(status: OccipitalStatus, response: String?) {
        self.status = status
        self.response = response
    }
}

package enum OccipitalLegacyReason: Sendable, Equatable {
    case timeout
    case closedChat
    case library(OccipitalStatus)
}

package enum OccipitalPreparation<Value: Sendable>: Sendable {
    case ready(Value)
    case legacy(OccipitalLegacyReason)
}

package struct OccipitalExecution: Sendable, Equatable {
    package let calls: [OccipitalCall]
    package let legacyReason: OccipitalLegacyReason?

    package init(calls: [OccipitalCall]) {
        self.calls = calls
        legacyReason = calls.first(where: { $0.status != .ok }).map { .library($0.status) }
    }

    package init(legacy reason: OccipitalLegacyReason) {
        calls = []
        legacyReason = reason
    }
}

package enum OccipitalReplyStep: Sendable {
    case chunk(Data)
    case finish(tail: Data, records: String)
    case event(String)
    case measure(layout: String)
}

package enum OccipitalRequest: Sendable {
    case toolTemplate(OccipitalToolTemplateRequest)
    case checkProgram(source: Data, context: String)
    case measureTree(tree: String, layout: String)
    case measureBlock(tree: String, path: String, layout: String)
    case reply(stamp: String, layout: String, steps: [OccipitalReplyStep])
}

package enum OccipitalToolTemplateProfile: Sendable {
    case row, page
}

/// App-owned values let views request template evaluation without importing
/// OccipitalKit; only the engine's worker converts to library types and calls it.
package struct OccipitalToolTemplateRequest: Sendable {
    package var source: Data
    package var profile: OccipitalToolTemplateProfile
    package var executionDialect = "1.0"
    package var input = "{}"
    package var truncatedFields: [String] = []
    package var view = "{}"
    package var nowMs: UInt64
    package var zone: String
    package var notice = false

    package init(source: Data, profile: OccipitalToolTemplateProfile, executionDialect: String = "1.0", input: String = "{}", truncatedFields: [String] = [], view: String = "{}", nowMs: UInt64, zone: String, notice: Bool = false) {
        self.source = source
        self.profile = profile
        self.executionDialect = executionDialect
        self.input = input
        self.truncatedFields = truncatedFields
        self.view = view
        self.nowMs = nowMs
        self.zone = zone
        self.notice = notice
    }
}
