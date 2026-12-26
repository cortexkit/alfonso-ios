import Foundation
import SubcFed

/// A plan or a named refusal from Occipital. An unavailable operation has its
/// own outcome; transport, decoding and unknown errors throw so the Tool tab
/// can retry them only when it is shown again.
enum RequestContextReply: Equatable, Sendable {
    case plan(Plan)
    case noPlan
    case contextNotReady
    case unsupported
    case tooLarge
    case missingOperation

    var isFinalRefusal: Bool {
        switch self {
        case .noPlan, .unsupported, .tooLarge, .missingOperation: true
        case .plan, .contextNotReady: false
        }
    }

    struct Plan: Decodable, Equatable, Sendable {
        let generation: UInt64
        let system: System
        let tools: [Tool]
        let newestStep: NewestStep?
        let pending: Pending?
        let appliedAtMs: Int64?
        let asPlanned: Bool
    }

    struct System: Decodable, Equatable, Sendable {
        let text: String
        let items: [SystemItem]?
    }

    struct SystemItem: Decodable, Equatable, Sendable {
        let provider: String
        let preset: String?
        // Offsets into the UTF-8 bytes of the system text; end is exclusive.
        let start: Int
        let end: Int
    }

    struct Tool: Decodable, Equatable, Sendable {
        let name: String
        let description: String
        let inputSchema: FedJSONValue
        let provider: String
        let tokens: Tokens

        var parameters: [Parameter] {
            guard case .object(let schema) = inputSchema,
                  case .object(let properties)? = schema["properties"] else { return [] }
            let required: Set<String>
            if case .array(let names)? = schema["required"] {
                required = Set(names.compactMap(Self.string))
            } else {
                required = []
            }
            let names = properties.keys.sorted { lhs, rhs in
                let lhsRequired = required.contains(lhs)
                let rhsRequired = required.contains(rhs)
                return lhsRequired != rhsRequired ? lhsRequired : lhs < rhs
            }
            return names.map { name in
                let type: String?, description: String?
                if case .object(let property)? = properties[name] {
                    if case .array(let types)? = property["type"] {
                        type = types.compactMap(Self.string).joined(separator: " | ")
                    } else {
                        type = property["type"].flatMap(Self.string)
                    }
                    description = property["description"].flatMap(Self.string)
                } else {
                    type = nil
                    description = nil
                }
                return Parameter(name: name, type: type, description: description, required: required.contains(name))
            }
        }

        private static func string(_ value: FedJSONValue) -> String? {
            guard case .string(let text) = value, !text.isEmpty else { return nil }
            return text
        }
    }

    struct Parameter: Equatable {
        let name: String
        let type: String?
        let description: String?
        let required: Bool
    }

    struct Tokens: Decodable, Equatable, Sendable {
        let count: Int
        let exact: Bool
    }

    struct NewestStep: Decodable, Equatable, Sendable {
        let atMs: Int64
        let replyMessageId: String?
    }

    struct Pending: Decodable, Equatable, Sendable {
        let generation: UInt64
        let notes: [String]?
    }

    static func read(using client: any ManagementClient, harness: String, session: String) async throws -> Self {
        let method = FedOperation.sessionRequestContext.rawValue
        guard await client.isOperationAvailable(method) else { return .missingOperation }
        try Task.checkCancellation()

        do {
            let data = try await client.call(method: method, params: ["harness": harness, "session": session])
            return .plan(try JSONDecoder().decode(Plan.self, from: data))
        } catch {
            switch error.managementCode {
            case "no_plan": return .noPlan
            case "context_not_ready": return .contextNotReady
            case "unsupported": return .unsupported
            case "too_large": return .tooLarge
            default: throw error
            }
        }
    }
}
