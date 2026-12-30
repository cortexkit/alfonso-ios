import Foundation

extension SendingRules {
    public struct Message: Decodable, Equatable, Sendable {
        public let id: String
        public let firstID: String
        public let to: To
        public let wentTo: Address?
        public let refusedBy: Address?
        public let text: String
        public let files: [String]
        public let written: Int64
        public let state: State
        /// It has left, and no answer has said what became of it. So nobody can say that its words are lost.
        public let hasLeftUnanswered: Bool
        public let takingBack: TakingBack?
        public let offers: Offers
        public let says: Says
    }

    public enum State: Decodable, Equatable, Sendable {
        case onItsWay
        case waiting(what: WaitsFor, since: Int64, mayHaveArrived: Bool)
        case taken(awaits: Awaits?)
        case stopped(why: Why, code: String?, since: Int64)
        case other(String)

        public init(from decoder: any Decoder) throws {
            let tag = try SendingTag(decoder)
            let fields = try tag.contents()
            self = switch tag.name {
            case "onItsWay": .onItsWay
            case "waiting": .waiting(what: try fields.field("what"), since: try fields.field("since"),
                                     mayHaveArrived: try fields.field("mayHaveArrived"))
            case "taken": .taken(awaits: try fields.optional("awaits"))
            case "stopped": .stopped(why: try fields.field("why"), code: try fields.optional("code"), since: try fields.field("since"))
            default: .other(tag.word)
            }
        }
    }

    public enum WaitsFor: Decodable, Equatable, Sendable {
        case computer(computer: String), service(computer: String), restore(computer: String), answer(computer: String)
        case place, move, agreement(computer: String)
        case refusal(by: ForNow, next: Int64?, until: Int64?)
        case files, storage, other(String)

        public init(from decoder: any Decoder) throws {
            let tag = try SendingTag(decoder)
            let fields = try tag.contents()
            self = switch tag.name {
            case "computer": .computer(computer: try fields.field("computer"))
            case "service": .service(computer: try fields.field("computer"))
            case "restore": .restore(computer: try fields.field("computer"))
            case "answer": .answer(computer: try fields.field("computer"))
            case "place": .place
            case "move": .move
            case "agreement": .agreement(computer: try fields.field("computer"))
            case "refusal": .refusal(by: try fields.field("by"), next: try fields.optional("next"), until: try fields.optional("until"))
            case "files": .files
            case "storage": .storage
            default: .other(tag.word)
            }
        }
    }

    public struct Awaits: Decodable, Equatable, Sendable {
        public let party: String
        public let reason: String
        public let since: Int64?
        public let deadline: Int64?
        public let next: Int64?
        public let withoutEnd: WithoutEnd?
    }

    public enum WithoutEnd: Decodable, Equatable, Sendable {
        case asleep, refusal(by: ForNow), other(String)

        public init(from decoder: any Decoder) throws {
            let tag = try SendingTag(decoder)
            self = switch tag.name {
            case "asleep": .asleep
            case "refusal": .refusal(by: try tag.contents().field("by"))
            default: .other(tag.word)
            }
        }
    }

    public enum TakingBack: Decodable, Equatable, Sendable {
        case edit, delete, sendAgain, other(String)

        public init(from decoder: any Decoder) throws {
            self = switch try decoder.singleValueContainer().decode(String.self) {
            case "edit": .edit
            case "delete": .delete
            case "send_again": .sendAgain
            case let word: .other(word)
            }
        }
    }

    public struct Offers: Decodable, Equatable, Sendable {
        public let tryNow: Bool
        public let sendAgain: Bool
        public let edit: Bool
        public let delete: Bool
        public let agree: Bool
    }

    public struct Progress: Decodable, Equatable, Sendable {
        public let number: Int
        public let of: Int
        public let percent: UInt8
    }

    public struct LeftToSend: Decodable, Equatable, Sendable {
        public struct Wait: Decodable, Equatable, Sendable {
            public let computer: String
            public let after: Int64
        }

        public let computers: [Wait]
        public let fonsos: [String]
    }
}
