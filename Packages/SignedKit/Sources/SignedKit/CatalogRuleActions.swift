import Foundation

extension CatalogRules {
    public struct Turn: Decodable, Equatable, ApprovalPayload {
        public let fetches: [Fetch]
        public let asks: [Ask]
        public let calls: [Call]
        public let open: [Watch]
        public let close: [UInt64]
        public let forget: [UInt64]
        public let sign: PermissionRules.ToSign?
        public let signing: UInt64?
        public let store: [Store]
        public let records: [Record]
        public let unseal: [String]
        public let drop: [String]
        public let changed: [Change]
        public let packages: [PackageKey]
        public let wakeAt: Int64?
        public let unexpected: [Unexpected]
    }

    public struct Fetch: Decodable, Equatable, ApprovalPayload {
        public let id: UInt64
        /// A path at `catalog.cortexkit.io` only, with no identity or session attached.
        public let path: String
        public let longestMs: Int64
    }

    public struct Ask: Decodable, Equatable, ApprovalPayload {
        public let id: UInt64
        public let computer: String
        public let service: Service
        public let operation: Operation
        /// Finished wire parameters. Send this text without decoding or rewriting it.
        public let params: String
        public let longestMs: Int64
    }

    public struct Call: Decodable, Equatable, ApprovalPayload {
        public let id: UInt64
        public let computer: String
        public let service: Service
        public let operation: Operation
        public let params: String
        public let longestMs: Int64
        public let beginWithinMs: Int64?
    }

    public struct Watch: Decodable, Equatable, ApprovalPayload {
        public let id: UInt64
        public let computer: String
        public let service: Service
        public let operation: Operation
        public let params: String
    }

    public struct Store: Decodable, Equatable, ApprovalPayload { public let name: String }

    public struct Record: Decodable, Equatable, ApprovalPayload {
        public let key: String
        public let record: String
        public let sealed: String?
    }

    public struct Unexpected: Decodable, Equatable, ApprovalPayload {
        public let code: UnexpectedCode
        public let computer: String?
        public let part: String
    }

    public enum Change: Decodable, Equatable, ApprovalPayload {
        case list, package, sheet, review, text, project, other(String)

        public init(from decoder: any Decoder) throws {
            self = switch try decoder.singleValueContainer().decode(String.self) {
            case "list": .list
            case "package": .package
            case "sheet": .sheet
            case "review": .review
            case "text": .text
            case "project": .project
            case let word: .other(word)
            }
        }
    }

    public enum Service: Decodable, Equatable, ApprovalPayload {
        case entorhinal, other(String)

        public var wireName: String {
            switch self {
            case .entorhinal: "entorhinal"
            case .other(let word): word
            }
        }

        public init(from decoder: any Decoder) throws {
            let word = try decoder.singleValueContainer().decode(String.self)
            self = word == "entorhinal" ? .entorhinal : .other(word)
        }
    }

    public enum Operation: Decodable, Equatable, ApprovalPayload {
        case installed, installedWatch, autoUpdatesSet, reviewPrepare, reviewGet, reviewStatus, reviewApplyChecked
        case reviewPickedGrants, reviewSource, reviewCompare
        case other(String)

        public var wireName: String {
            switch self {
            case .installed: "catalog.installed"
            case .installedWatch: "catalog.installed_watch"
            case .autoUpdatesSet: "catalog.auto_updates_set"
            case .reviewPrepare: "catalog.review_prepare"
            case .reviewGet: "catalog.review_get"
            case .reviewStatus: "catalog.review_status"
            case .reviewApplyChecked: "catalog.review_apply_checked"
            case .reviewPickedGrants: "catalog.review_picked_grants"
            case .reviewSource: "catalog.review_source"
            case .reviewCompare: "catalog.review_compare"
            case .other(let word): word
            }
        }

        public init(from decoder: any Decoder) throws {
            self = switch try decoder.singleValueContainer().decode(String.self) {
            case "catalog.installed": .installed
            case "catalog.installed_watch": .installedWatch
            case "catalog.auto_updates_set": .autoUpdatesSet
            case "catalog.review_prepare": .reviewPrepare
            case "catalog.review_get": .reviewGet
            case "catalog.review_status": .reviewStatus
            case "catalog.review_apply_checked": .reviewApplyChecked
            case "catalog.review_picked_grants": .reviewPickedGrants
            case "catalog.review_source": .reviewSource
            case "catalog.review_compare": .reviewCompare
            case let word: .other(word)
            }
        }
    }

    public enum UnexpectedCode: Decodable, Equatable, ApprovalPayload {
        case unexpected, other(String)

        public init(from decoder: any Decoder) throws {
            let word = try decoder.singleValueContainer().decode(String.self)
            self = word == "unexpected" ? .unexpected : .other(word)
        }
    }
}
