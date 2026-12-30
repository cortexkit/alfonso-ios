import Foundation

extension SendingRules {
    public enum Action: Decodable, Equatable, Sendable {
        case write(Write)
        case send(Send)
        case call(Call)
        case chatCall(ChatCall)
        case makeSmaller(MakeSmaller)
        case reply(Reply)
        case placeIsOld(fonso: String)
        case unreadable(id: String)
        case log(Log)
        case other(String)

        public init(from decoder: any Decoder) throws {
            let tag = try SendingTag(decoder)
            switch tag.name {
            case "write": self = .write(try tag.read())
            case "send": self = .send(try tag.read())
            case "call": self = .call(try tag.read())
            case "chatCall": self = .chatCall(try tag.read())
            case "makeSmaller": self = .makeSmaller(try tag.read())
            case "reply": self = .reply(try tag.read())
            case "placeIsOld": self = .placeIsOld(fonso: try tag.contents().field("fonso"))
            case "unreadable": self = .unreadable(id: try tag.contents().field("id"))
            case "log": self = .log(try tag.read())
            default: self = .other(tag.word)
            }
        }
    }

    public enum Write: Decodable, Equatable, Sendable {
        case messages(number: UInt64, changes: [MessageChange])
        case files(number: UInt64, changes: [FileChange])
        case other(String)

        public init(from decoder: any Decoder) throws {
            let fields = try decoder.container(keyedBy: SendingTag.Key.self)
            let store: String = try fields.field("of")
            switch store {
            case "messages": self = .messages(number: try fields.field("number"), changes: try fields.field("changes"))
            case "files": self = .files(number: try fields.field("number"), changes: try fields.field("changes"))
            default: self = .other(store)
            }
        }
    }

    public enum MessageChange: Decodable, Equatable, Sendable {
        case begin(id: String, record: Data, files: [String], from: String?)
        /// `brought` is the id under which the app has brought it. In here it can have got another one.
        case takeIn(id: String, brought: String, record: Data, files: [String])
        case keep(id: String, record: Data)
        case bare(id: String, record: Data)
        case handBack(id: String, record: Data, to: To, text: String)
        case forget(id: String)
        case other(String)

        public init(from decoder: any Decoder) throws {
            let tag = try SendingTag(decoder)
            let fields = try tag.contents()
            switch tag.name {
            case "begin": self = .begin(id: try fields.field("id"), record: try fields.field("record"),
                                       files: try fields.field("files"), from: try fields.optional("from"))
            case "takeIn": self = .takeIn(id: try fields.field("id"), brought: try fields.field("brought"), record: try fields.field("record"),
                                         files: try fields.field("files"))
            case "keep": self = .keep(id: try fields.field("id"), record: try fields.field("record"))
            case "bare": self = .bare(id: try fields.field("id"), record: try fields.field("record"))
            case "handBack": self = .handBack(id: try fields.field("id"), record: try fields.field("record"),
                                             to: try fields.field("to"), text: try fields.field("text"))
            case "forget": self = .forget(id: try fields.field("id"))
            default: self = .other(tag.word)
            }
        }
    }

    public enum FileChange: Decodable, Equatable, Sendable {
        case upload(file: String, record: Data)
        case replaced(file: File, record: Data)
        case other(String)

        public init(from decoder: any Decoder) throws {
            let tag = try SendingTag(decoder)
            let fields = try tag.contents()
            switch tag.name {
            case "upload": self = .upload(file: try fields.field("file"), record: try fields.field("record"))
            case "replaced": self = .replaced(file: try fields.field("file"), record: try fields.field("record"))
            default: self = .other(tag.word)
            }
        }
    }

    public struct Send: Decodable, Equatable, Sendable {
        public let number: UInt64
        public let computer: String
        public let door: Door
        public let service: String
        public let operation: String
        public let params: String
        public let firstTry: String?
    }

    public struct Call: Decodable, Equatable, Sendable {
        public let number: UInt64
        public let computer: String
        public let service: String
        public let operation: String
        public let params: String
        public let piece: Piece?
    }

    public struct Piece: Decodable, Equatable, Sendable {
        public let storedAs: String
        public let offset: UInt64
        public let length: UInt64
    }

    public struct MakeSmaller: Decodable, Equatable, Sendable {
        public let file: File
        public let maxBytes: UInt64?
        public let maxSide: UInt64?
    }

    public struct Reply: Decodable, Equatable, ApprovalPayload {
        public let id: String
        public let command: Command
        public let answer: Answer
    }

    public enum Command: Decodable, Hashable, Sendable {
        case send, takeIn, tryNow, sendAgain, edit, delete, agree, other(String)

        public init(from decoder: any Decoder) throws {
            self = switch try decoder.singleValueContainer().decode(String.self) {
            case "send": .send
            case "take_in": .takeIn
            case "try_now": .tryNow
            case "send_again": .sendAgain
            case "edit": .edit
            case "delete": .delete
            case "agree": .agree
            case let word: .other(word)
            }
        }
    }

    public enum Answer: Decodable, Equatable, ApprovalPayload {
        case done(id: String)
        case notStored, notNow, gone, hasArrived, notTakenBack, badID, idInUse, noFilesHere, retryIncomplete
        case other(String)

        public init(from decoder: any Decoder) throws {
            let tag = try SendingTag(decoder)
            self = switch tag.name {
            case "done": .done(id: try tag.contents().field("id"))
            case "notStored": .notStored
            case "notNow": .notNow
            case "gone": .gone
            case "hasArrived": .hasArrived
            case "notTakenBack": .notTakenBack
            case "badID": .badID
            case "idInUse": .idInUse
            case "noFilesHere": .noFilesHere
            case "retryIncomplete": .retryIncomplete
            default: .other(tag.word)
            }
        }
    }

    public struct Log: Decodable, Equatable, Sendable {
        public let kind: LogKind
        public let id: String
        public let service: String
        public let operation: String
        public let code: String
    }

    public enum LogKind: Decodable, Equatable, Sendable {
        case unknownCode, ourMistake, other(String)

        public init(from decoder: any Decoder) throws {
            self = switch try decoder.singleValueContainer().decode(String.self) {
            case "unknown_code": .unknownCode
            case "our_mistake": .ourMistake
            case let word: .other(word)
            }
        }
    }
}
