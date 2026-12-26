import Foundation

struct PhoneOperations: Decodable, Equatable, Sendable {
    let modules: [Module]

    struct Module: Decodable, Equatable, Sendable {
        let id: String
        let displayName: String
        let state: String
        let viewOnly: Bool
        let groups: [Group]
        let operations: [Operation]

        enum CodingKeys: String, CodingKey {
            case id = "module"
            case displayName = "display_name"
            case viewOnly = "view_only"
            case state, groups, operations
        }
    }

    struct Group: Decodable, Equatable, Sendable {
        let id: String
        let title: String
        let description: String?
        let state: String
        let operations: [Operation]
    }

    struct Operation: Decodable, Equatable, Sendable {
        let name: String
        let surface: String
        let title: String?
        let description: String?
        let kind: String?
        let state: String
        let reason: String?
        let requires: [Requirement]
    }

    struct Requirement: Decodable, Equatable, Hashable, Sendable {
        let module: String
        let surface: String?
        let name: String
    }
}
