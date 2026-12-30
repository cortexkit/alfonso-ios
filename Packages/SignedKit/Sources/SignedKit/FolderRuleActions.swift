import Foundation

extension FolderRules {
    public struct Turn: Decodable, Equatable, ApprovalPayload {
        public let asks: [Call]
        public let approvals: [Call]
    }

    public struct Call: Decodable, Equatable, ApprovalPayload {
        public let id: UInt64
        public let computer: String
        public let operation: Operation
        /// Finished wire parameters. Send this text without decoding or rewriting it.
        public let params: String
    }

    public enum Operation: Decodable, Equatable, ApprovalPayload {
        case enumerate, approveRootConfirmed, approveWorkspaceRootConfirmed, other(String)

        public var wireName: String {
            switch self {
            case .enumerate: "enumerate"
            case .approveRootConfirmed: "approve_root_confirmed"
            case .approveWorkspaceRootConfirmed: "approve_workspace_root_confirmed"
            case .other(let word): word
            }
        }

        public init(from decoder: any Decoder) throws {
            self = switch try decoder.singleValueContainer().decode(String.self) {
            case "enumerate": .enumerate
            case "approve_root_confirmed": .approveRootConfirmed
            case "approve_workspace_root_confirmed": .approveWorkspaceRootConfirmed
            case let word: .other(word)
            }
        }
    }
}
