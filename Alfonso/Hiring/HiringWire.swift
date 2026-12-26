import Foundation
import SubcChatAskSupport

enum HiringWire {
    /// The persona that every computer comes with. Agent Coordination called it
    /// `swe-head` until it became a package of the catalog (25 December 2026),
    /// so an older computer knows only the first name.
    enum StandardPersona {
        static let olderID = "swe-head"
        static let package = "@cortexkit/persona-swe-head"

        static func matches(_ id: String?) -> Bool { id == olderID || id == package }
    }

    struct ProjectComputers: Decodable, Sendable {
        struct Computer: Decodable, Sendable {
            let machine: String
            let name: String?
        }

        struct Project: Decodable, Sendable {
            let projectId: String
            let computers: [Computer]
        }

        struct Workspace: Decodable, Sendable {
            let workspaceId: String
            let computers: [Computer]
        }

        let generation: UInt64
        let projects: [Project]
        let workspaces: [Workspace]
    }

    struct Placement: Codable, Equatable, Sendable {
        var role: String? = nil
        var projectID: String? = nil
        var workspaceID: String? = nil
        var reportsTo: String? = nil
        var hire: Bool? = nil

        enum CodingKeys: String, CodingKey {
            case role, hire
            case projectID = "project_id", workspaceID = "workspace_id", reportsTo = "reports_to"
        }
    }

    struct Model: Codable, Equatable, Sendable {
        let provider: String
        let model: String
    }

    struct Avatar: Encodable, Equatable, Sendable {
        let type: String
        let version: Int
        let genome: String?
    }

    struct Request: Encodable, Sendable {
        let requestKey: String
        let name: String
        let tag: String
        let placement: Placement
        let persona: JSONValue
        let harness: String
        let model: Model
        let purpose: String?
        var avatar: Avatar? = nil
        var configuration: JSONValue? = nil
        var proposal: String? = nil
        var startFolder: String? = nil

        private enum CodingKeys: String, CodingKey {
            case requestKey = "request_key", startFolder = "start_folder"
            case name, tag, placement, persona, harness, model, purpose, avatar, configuration, proposal
        }

        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(requestKey, forKey: .requestKey)
            try c.encode(name, forKey: .name)
            try c.encode(tag, forKey: .tag)
            try c.encode(placement, forKey: .placement)
            try c.encode(persona, forKey: .persona)
            try c.encode(harness, forKey: .harness)
            try c.encode(model, forKey: .model)
            try c.encode(purpose, forKey: .purpose)
            try c.encodeIfPresent(avatar, forKey: .avatar)
            try c.encodeIfPresent(configuration, forKey: .configuration)
            try c.encodeIfPresent(proposal, forKey: .proposal)
            try c.encodeIfPresent(startFolder, forKey: .startFolder)
        }

        func params() throws -> [String: any Sendable] {
            let value = try JSONDecoder().decode([String: JSONValue].self, from: JSONEncoder().encode(self))
            return value.mapValues(HiringWire.sendable)
        }

        func hasSameChoices(as other: Self) -> Bool {
            name == other.name && tag == other.tag && placement == other.placement && persona == other.persona
                && harness == other.harness && model == other.model && purpose == other.purpose && avatar == other.avatar
                && configuration == other.configuration && proposal == other.proposal && startFolder == other.startFolder
        }
    }

    private static func sendable(_ value: JSONValue) -> any Sendable {
        switch value {
        case .null: NSNull()
        case .string(let value): value
        case .bool(let value): value
        case .number(let value): value
        case .array(let values): values.map(sendable)
        case .object(let values): values.mapValues(sendable)
        }
    }

    struct Reply: Decodable, Equatable, Sendable {
        let state: String
        let agentId: String?
        let step: String?
        let code: String?
        let detail: JSONValue?

        /// A code such as `name_taken`, or a whole sentence about what went wrong.
        var detailText: String? { if case .string(let text)? = detail { text } else { nil } }
    }

    struct Personas: Decodable, Sendable {
        struct Choice: Decodable, Equatable, Sendable {
            struct Source: Decodable, Equatable, Sendable {
                let kind: String
                let package: String?
            }
            let id: String
            let title: String
            let description: String?
            let source: Source?
            let selectable: Bool
            let isDefault: Bool?

            enum CodingKeys: String, CodingKey {
                case id, title, description, source, selectable
                case isDefault = "default"
            }

            var sourceLine: String? {
                if source?.kind == "builtin" { return "Built in." }
                guard source?.kind == "catalog", let package = source?.package, title != package else { return nil }
                let parts = package.split(separator: "/", omittingEmptySubsequences: false)
                guard parts.count == 2, !parts[1].isEmpty else { return nil }
                let scope = parts[0]
                guard scope.hasPrefix("@"), scope.count > 1, scope != "@cortexkit" else { return nil }
                return "From \(scope)."
            }
        }
        let choices: [Choice]

        var ordered: [Choice] {
            choices.filter { $0.source?.kind == "builtin" } + choices.filter { $0.source?.kind != "builtin" }
        }
    }

    /// `fleet.status` passes through unchanged. The places list needs only
    /// the relationship fields, and joins names and images from the home fleet.
    struct Fleet: Decodable, Sendable {
        struct Member: Decodable, Sendable {
            struct Project: Decodable, Sendable {
                let id: String
                let roots: [String]?
                let workingRoot: String?

                enum CodingKeys: String, CodingKey { case id, roots; case workingRoot = "working_root" }
            }
            let agentId: String
            let project: Project?
            let workspace: AgentFleetWorkspace?
            let seat: String?
            let supervisorAgentId: String?
        }
        let agents: [Member]
    }

    /// The management client camelizes `enumerate` results. Approval
    /// must come from the same computer that would carry out the hire.
    struct Inventory: Decodable, Sendable {
        struct Workspace: Decodable, Sendable {
            struct Approval: Decodable, Sendable { let state: String }
            let workspaceId: String
            let name: String?
            let root: String?
            let approval: Approval?
            var usable: Bool { root != nil && approval?.state == "approved" }
        }
        struct Project: Decodable, Sendable {
            let projectId: String
            let name: String?
        }
        let workspaces: [Workspace]
        let projects: [Project]
    }
}

extension HiringWire.Placement {
    init(_ placement: HireDecision.Placement) {
        self.init(role: placement.role, projectID: placement.projectId, workspaceID: placement.workspaceId,
                  reportsTo: placement.reportsTo, hire: placement.hire)
    }
}
