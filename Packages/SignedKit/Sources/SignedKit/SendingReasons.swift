import Foundation

extension SendingRules {
    /// What stops a message. The rule crate also uses these reasons when taking in a message from another store.
    public enum Why: Codable, Equatable, Sendable {
        case mayHaveArrived
        case refused(by: ForNow, until: Int64?)
        case takenBack, tooLong, moved, notPaired, chatNotRunning, paused, noAccount
        case spendingPlacementChanged, spendCheckUnavailable
        case noProgram(harness: String?, isBroken: Bool)
        case programSwitchedOff(harness: String?)
        case noFolder(path: String?)
        case notRestored(reason: NotBack, path: String?)
        case notBackedUp, wasMoving
        case modelGone(end: ModelEnd, provider: String?, model: String?)
        case notDelivered(String?), hostRefused(String?), archived
        case released(deletedAt: Int64?)
        case notAllowed, runnerRefused, notChecked, invalid, tooLarge
        case requestTooLong(bytes: UInt64, maxBytes: UInt64)
        case idConflict, files, file(FileTrouble), roomEnded, notInRoom, unknown
        case other(String)

        public init(from decoder: any Decoder) throws {
            if let word = try? decoder.singleValueContainer().decode(String.self) {
                self = switch word {
                case "may_have_arrived": .mayHaveArrived
                case "taken_back": .takenBack
                case "too_long": .tooLong
                case "moved": .moved
                case "not_paired": .notPaired
                case "chat_not_running": .chatNotRunning
                case "paused": .paused
                case "no_account": .noAccount
                case "spending_placement_changed": .spendingPlacementChanged
                case "spend_check_unavailable": .spendCheckUnavailable
                case "not_backed_up": .notBackedUp
                case "was_moving": .wasMoving
                case "archived": .archived
                case "not_allowed": .notAllowed
                case "runner_refused": .runnerRefused
                case "not_checked": .notChecked
                case "invalid": .invalid
                case "too_large": .tooLarge
                case "id_conflict": .idConflict
                case "files": .files
                case "room_ended": .roomEnded
                case "not_in_room": .notInRoom
                case "unknown": .unknown
                default: .other(word)
                }
                return
            }
            let tag = try SendingTag(decoder)
            switch tag.name {
            case "refused":
                let fields = try tag.contents()
                self = .refused(by: try fields.field("by"), until: try fields.optional("until"))
            case "noProgram":
                let fields = try tag.contents()
                self = .noProgram(harness: try fields.optional("harness"), isBroken: try fields.field("isBroken"))
            case "programSwitchedOff": self = .programSwitchedOff(harness: try tag.contents().optional("harness"))
            case "noFolder": self = .noFolder(path: try tag.contents().optional("path"))
            case "notRestored":
                let fields = try tag.contents()
                self = .notRestored(reason: try fields.field("reason"), path: try fields.optional("path"))
            case "modelGone":
                let fields = try tag.contents()
                self = .modelGone(end: try fields.field("end"), provider: try fields.optional("provider"), model: try fields.optional("model"))
            case "notDelivered": self = .notDelivered(try tag.read())
            case "hostRefused": self = .hostRefused(try tag.read())
            case "released": self = .released(deletedAt: try tag.contents().optional("deletedAt"))
            case "requestTooLong":
                let fields = try tag.contents()
                self = .requestTooLong(bytes: try fields.field("bytes"), maxBytes: try fields.field("maxBytes"))
            case "file": self = .file(try tag.read())
            default: self = .other(tag.word)
            }
        }

        public func encode(to encoder: any Encoder) throws {
            let word: String
            switch self {
            case .mayHaveArrived: word = "may_have_arrived"
            case .takenBack: word = "taken_back"
            case .tooLong: word = "too_long"
            case .moved: word = "moved"
            case .notPaired: word = "not_paired"
            case .chatNotRunning: word = "chat_not_running"
            case .paused: word = "paused"
            case .noAccount: word = "no_account"
            case .spendingPlacementChanged: word = "spending_placement_changed"
            case .spendCheckUnavailable: word = "spend_check_unavailable"
            case .notBackedUp: word = "not_backed_up"
            case .wasMoving: word = "was_moving"
            case .archived: word = "archived"
            case .notAllowed: word = "not_allowed"
            case .runnerRefused: word = "runner_refused"
            case .notChecked: word = "not_checked"
            case .invalid: word = "invalid"
            case .tooLarge: word = "too_large"
            case .idConflict: word = "id_conflict"
            case .files: word = "files"
            case .roomEnded: word = "room_ended"
            case .notInRoom: word = "not_in_room"
            case .unknown: word = "unknown"
            case .other(let other): word = other
            case .refused(let by, let until): return try ReasonFields.refused(by: by, until: until).encode(to: encoder)
            case .noProgram(let harness, let isBroken): return try ReasonFields.noProgram(harness: harness, isBroken: isBroken).encode(to: encoder)
            case .programSwitchedOff(let harness): return try ReasonFields.programSwitchedOff(harness: harness).encode(to: encoder)
            case .noFolder(let path): return try ReasonFields.noFolder(path: path).encode(to: encoder)
            case .notRestored(let reason, let path): return try ReasonFields.notRestored(reason: reason, path: path).encode(to: encoder)
            case .modelGone(let end, let provider, let model):
                return try ReasonFields.modelGone(end: end, provider: provider, model: model).encode(to: encoder)
            case .notDelivered(let reason): return try SendingTag.write("not_delivered", reason, to: encoder)
            case .hostRefused(let reason): return try SendingTag.write("host_refused", reason, to: encoder)
            case .released(let deletedAt): return try ReasonFields.released(deletedAt: deletedAt).encode(to: encoder)
            case .requestTooLong(let bytes, let maxBytes): return try ReasonFields.requestTooLong(bytes: bytes, maxBytes: maxBytes).encode(to: encoder)
            case .file(let trouble): return try SendingTag.write("file", trouble, to: encoder)
            }
            var value = encoder.singleValueContainer()
            try value.encode(word)
        }

        private enum ReasonFields: Encodable {
            case refused(by: ForNow, until: Int64?)
            case noProgram(harness: String?, isBroken: Bool)
            case programSwitchedOff(harness: String?)
            case noFolder(path: String?)
            case notRestored(reason: NotBack, path: String?)
            case modelGone(end: ModelEnd, provider: String?, model: String?)
            case released(deletedAt: Int64?)
            case requestTooLong(bytes: UInt64, maxBytes: UInt64)
        }
    }

    public enum ForNow: Codable, Equatable, Sendable {
        case accountLimit, noAccountNow, accountBusy, spendCheck, modelList(ModelList), vaultNotOpen
        case restoring(reason: NotBack, path: String?), replyPaused(PausedBy), busy, other(String)

        public init(from decoder: any Decoder) throws {
            if let word = try? decoder.singleValueContainer().decode(String.self) {
                self = switch word {
                case "account_limit": .accountLimit
                case "no_account_now": .noAccountNow
                case "account_busy": .accountBusy
                case "spend_check": .spendCheck
                case "vault_not_open": .vaultNotOpen
                case "busy": .busy
                default: .other(word)
                }
                return
            }
            let tag = try SendingTag(decoder)
            switch tag.name {
            case "modelList": self = .modelList(try tag.read())
            case "restoring":
                let fields = try tag.contents()
                self = .restoring(reason: try fields.field("reason"), path: try fields.optional("path"))
            case "replyPaused": self = .replyPaused(try tag.read())
            default: self = .other(tag.word)
            }
        }

        public func encode(to encoder: any Encoder) throws {
            let word: String
            switch self {
            case .accountLimit: word = "account_limit"
            case .noAccountNow: word = "no_account_now"
            case .accountBusy: word = "account_busy"
            case .spendCheck: word = "spend_check"
            case .vaultNotOpen: word = "vault_not_open"
            case .busy: word = "busy"
            case .other(let other): word = other
            case .modelList(let reason): return try SendingTag.write("model_list", reason, to: encoder)
            case .replyPaused(let reason): return try SendingTag.write("reply_paused", reason, to: encoder)
            case .restoring(let reason, let path): return try SendingTag.write("restoring", Restoring(reason: reason, path: path), to: encoder)
            }
            var value = encoder.singleValueContainer()
            try value.encode(word)
        }

        private struct Restoring: Encodable { let reason: NotBack; let path: String? }
    }

    public enum NotBack: Codable, Equatable, Sendable {
        case underway, needsFolder, stillUsed, failing, needsOwner, other(String)

        public init(from decoder: any Decoder) throws {
            self = switch try decoder.singleValueContainer().decode(String.self) {
            case "underway": .underway
            case "needs_folder": .needsFolder
            case "still_used": .stillUsed
            case "failing": .failing
            case "needs_owner": .needsOwner
            case let word: .other(word)
            }
        }

        public func encode(to encoder: any Encoder) throws {
            var value = encoder.singleValueContainer()
            let word = switch self {
            case .underway: "underway"
            case .needsFolder: "needs_folder"
            case .stillUsed: "still_used"
            case .failing: "failing"
            case .needsOwner: "needs_owner"
            case .other(let word): word
            }
            try value.encode(word)
        }
    }

    public enum PausedBy: Codable, Equatable, Sendable {
        case signIn, accountLimit, spendLimit, spendCheck, heldTool, restart, other(String?)

        public init(from decoder: any Decoder) throws {
            if let word = try? decoder.singleValueContainer().decode(String.self) {
                self = switch word {
                case "sign_in": .signIn
                case "account_limit": .accountLimit
                case "spend_limit": .spendLimit
                case "spend_check": .spendCheck
                case "held_tool": .heldTool
                case "restart": .restart
                default: .other(word)
                }
            } else {
                let tag = try SendingTag(decoder)
                self = .other(tag.name == "other" ? try tag.read() : tag.word)
            }
        }

        public func encode(to encoder: any Encoder) throws {
            let word: String
            switch self {
            case .signIn: word = "sign_in"
            case .accountLimit: word = "account_limit"
            case .spendLimit: word = "spend_limit"
            case .spendCheck: word = "spend_check"
            case .heldTool: word = "held_tool"
            case .restart: word = "restart"
            case .other(let reason): return try SendingTag.write("other", reason, to: encoder)
            }
            var value = encoder.singleValueContainer()
            try value.encode(word)
        }
    }

    public enum ModelList: Codable, Equatable, Sendable {
        case withdrawn, unchecked, replaced, other(String)

        public init(from decoder: any Decoder) throws {
            self = switch try decoder.singleValueContainer().decode(String.self) {
            case "withdrawn": .withdrawn
            case "unchecked": .unchecked
            case "replaced": .replaced
            case let word: .other(word)
            }
        }

        public func encode(to encoder: any Encoder) throws {
            var value = encoder.singleValueContainer()
            let word = switch self {
            case .withdrawn: "withdrawn"
            case .unchecked: "unchecked"
            case .replaced: "replaced"
            case .other(let word): word
            }
            try value.encode(word)
        }
    }

    public enum ModelEnd: Codable, Equatable, Sendable {
        case notSignedIn, unknown, other(String)

        public init(from decoder: any Decoder) throws {
            self = switch try decoder.singleValueContainer().decode(String.self) {
            case "not_signed_in": .notSignedIn
            case "unknown": .unknown
            case let word: .other(word)
            }
        }

        public func encode(to encoder: any Encoder) throws {
            var value = encoder.singleValueContainer()
            let word = switch self {
            case .notSignedIn: "not_signed_in"
            case .unknown: "unknown"
            case .other(let word): word
            }
            try value.encode(word)
        }
    }

    public enum FileTrouble: Codable, Equatable, Sendable {
        case tooLarge(limit: UInt64?), noSpace, notTaken, damaged, lost, notPermitted, folderChanged, folderUnsafe
        case notOnThisDevice, tooMany, tooLargeTogether(limit: UInt64?), other(String)

        public init(from decoder: any Decoder) throws {
            if let word = try? decoder.singleValueContainer().decode(String.self) {
                self = switch word {
                case "no_space": .noSpace
                case "not_taken": .notTaken
                case "damaged": .damaged
                case "lost": .lost
                case "not_permitted": .notPermitted
                case "folder_changed": .folderChanged
                case "folder_unsafe": .folderUnsafe
                case "not_on_this_device": .notOnThisDevice
                case "too_many": .tooMany
                default: .other(word)
                }
                return
            }
            let tag = try SendingTag(decoder)
            self = switch tag.name {
            case "tooLarge": .tooLarge(limit: try tag.contents().optional("limit"))
            case "tooLargeTogether": .tooLargeTogether(limit: try tag.contents().optional("limit"))
            default: .other(tag.word)
            }
        }

        public func encode(to encoder: any Encoder) throws {
            let word: String
            switch self {
            case .noSpace: word = "no_space"
            case .notTaken: word = "not_taken"
            case .damaged: word = "damaged"
            case .lost: word = "lost"
            case .notPermitted: word = "not_permitted"
            case .folderChanged: word = "folder_changed"
            case .folderUnsafe: word = "folder_unsafe"
            case .notOnThisDevice: word = "not_on_this_device"
            case .tooMany: word = "too_many"
            case .other(let other): word = other
            case .tooLarge(let limit): return try SendingTag.write("too_large", Limit(limit: limit), to: encoder)
            case .tooLargeTogether(let limit): return try SendingTag.write("too_large_together", Limit(limit: limit), to: encoder)
            }
            var value = encoder.singleValueContainer()
            try value.encode(word)
        }

        private struct Limit: Encodable { let limit: UInt64? }
    }
}
