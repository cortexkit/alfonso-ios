import Foundation

extension SendingRules {
    public struct Address: Codable, Equatable, Hashable, Sendable {
        public let computer: String
        public let harness: String
        public let session: String
        public init(computer: String, harness: String, session: String) {
            self.computer = computer; self.harness = harness; self.session = session
        }
    }

    public struct Room: Codable, Equatable, Sendable {
        public let computer: String
        public let room: String
        public init(computer: String, room: String) { self.computer = computer; self.room = room }
    }

    public struct RetryModel: Encodable, Equatable, ApprovalPayload {
        public let provider: String
        public let model: String
        public let variant: String?
        public let serviceTier: String?

        public init(provider: String, model: String, variant: String? = nil, serviceTier: String? = nil) {
            self.provider = provider; self.model = model; self.variant = variant; self.serviceTier = serviceTier
        }
    }

    public enum Mode: Codable, Equatable, Sendable {
        case steer, queue, other(String)

        public init(from decoder: any Decoder) throws {
            self = switch try decoder.singleValueContainer().decode(String.self) {
            case "steer": .steer
            case "queue": .queue
            case let word: .other(word)
            }
        }

        public func encode(to encoder: any Encoder) throws {
            var value = encoder.singleValueContainer()
            switch self {
            case .steer: try value.encode("steer")
            case .queue: try value.encode("queue")
            case .other(let word): try value.encode(word)
            }
        }
    }

    public enum To: Codable, Equatable, Sendable {
        case fonso(fonso: String, mode: Mode?)
        case chat(chat: Address, mode: Mode?)
        case room(room: Room, urgent: Bool, answers: UInt64?)
        case other(String)

        public init(from decoder: any Decoder) throws {
            let tag = try SendingTag(decoder)
            switch tag.name {
            case "fonso":
                let fields = try tag.contents()
                self = .fonso(fonso: try fields.field("fonso"), mode: try fields.optional("mode"))
            case "chat":
                let fields = try tag.contents()
                self = .chat(chat: try fields.field("chat"), mode: try fields.optional("mode"))
            case "room":
                let fields = try tag.contents()
                self = .room(room: try fields.field("room"), urgent: try fields.field("urgent"), answers: try fields.optional("answers"))
            default: self = .other(tag.word)
            }
        }

        public func encode(to encoder: any Encoder) throws {
            switch self {
            case .fonso(let fonso, let mode): try Fields.fonso(fonso: fonso, mode: mode).encode(to: encoder)
            case .chat(let chat, let mode): try Fields.chat(chat: chat, mode: mode).encode(to: encoder)
            case .room(let room, let urgent, let answers): try Fields.room(room: room, urgent: urgent, answers: answers).encode(to: encoder)
            case .other(let word): try SendingTag.write(word, SendingEmpty(), to: encoder)
            }
        }

        private enum Fields: Encodable {
            case fonso(fonso: String, mode: Mode?)
            case chat(chat: Address, mode: Mode?)
            case room(room: Room, urgent: Bool, answers: UInt64?)
        }
    }

    public enum Door: Codable, Equatable, Sendable {
        case chat(Address), room(Room), other(String)

        public init(from decoder: any Decoder) throws {
            let tag = try SendingTag(decoder)
            switch tag.name {
            case "chat": self = .chat(try tag.read())
            case "room": self = .room(try tag.read())
            default: self = .other(tag.word)
            }
        }

        public func encode(to encoder: any Encoder) throws {
            switch self {
            case .chat(let chat): try SendingTag.write("chat", chat, to: encoder)
            case .room(let room): try SendingTag.write("room", room, to: encoder)
            case .other(let word): try SendingTag.write(word, SendingEmpty(), to: encoder)
            }
        }
    }

    public enum Line: Encodable, Equatable, Sendable {
        case fonso(fonso: String), chat(chat: Address), room(room: Room)
    }

    public enum Standing: Encodable, Equatable, Sendable {
        case here(session: UInt64, wakesSleeping: Bool, maxBytes: UInt64?, photos: Photos?)
        case away, notPaired

        public func encode(to encoder: any Encoder) throws {
            switch self {
            case .here(let session, let wakesSleeping, let maxBytes, let photos):
                try SendingTag.write("here", Here(session: session, wakesSleeping: wakesSleeping, maxBytes: maxBytes, photos: photos), to: encoder)
            case .away: try SendingTag.write("away", SendingEmpty(), to: encoder)
            case .notPaired: try SendingTag.write("not_paired", SendingEmpty(), to: encoder)
            }
        }

        private struct Here: Encodable {
            let session: UInt64
            let wakesSleeping: Bool
            let maxBytes: UInt64?
            let photos: Photos?

            func encode(to encoder: any Encoder) throws {
                enum Key: String, CodingKey { case session, wakesSleeping, maxBytes, photos }
                var fields = encoder.container(keyedBy: Key.self)
                try fields.encode(session, forKey: .session)
                try fields.encode(wakesSleeping, forKey: .wakesSleeping)
                try fields.encode(maxBytes, forKey: .maxBytes)
                try fields.encode(photos, forKey: .photos)
            }
        }
    }

    public enum Photos: Encodable, Equatable, Sendable {
        case asText, pieces(maxBytes: UInt64)
    }

    public enum Place: Encodable, Equatable, Sendable {
        case at(chat: Address), moving, outOfReach, archived, unknown
    }

    public struct Letter: Encodable, Equatable, Sendable {
        public let id: String
        public let to: To
        public let text: String
        public let files: [File]
        public let written: Int64

        public init(id: String, to: To, text: String, files: [File], written: Int64) {
            self.id = id; self.to = to; self.text = text; self.files = files; self.written = written
        }
    }

    public struct File: Codable, Equatable, Sendable {
        public let id: String
        public let storedAs: String
        public let name: String
        public let mime: String
        public let size: UInt64
        public let sha256: String
        public let longSide: UInt64?

        public init(id: String, storedAs: String, name: String, mime: String, size: UInt64, sha256: String, longSide: UInt64?) {
            self.id = id; self.storedAs = storedAs; self.name = name; self.mime = mime
            self.size = size; self.sha256 = sha256; self.longSide = longSide
        }
    }

    public struct FileSize: Encodable, Equatable, Sendable {
        public let size: UInt64
        public let mime: String
        public init(size: UInt64, mime: String) { self.size = size; self.mime = mime }
    }

    public struct Limits: Encodable, Equatable, Sendable {
        public let photos: UInt64
        public let files: UInt64
        public let filesBytes: UInt64?
        public let photoBytes: UInt64?
        public let photoSide: UInt64?

        public init(photos: UInt64, files: UInt64, filesBytes: UInt64?, photoBytes: UInt64?, photoSide: UInt64?) {
            self.photos = photos; self.files = files; self.filesBytes = filesBytes
            self.photoBytes = photoBytes; self.photoSide = photoSide
        }
    }

    public struct Brought: Encodable, Equatable, Sendable {
        public let id: String
        public let firstID: String?
        public let to: To
        public let text: String
        public let files: [File]
        public let written: Int64
        public let was: Was

        public init(id: String, firstID: String?, to: To, text: String, files: [File], written: Int64, was: Was) {
            self.id = id; self.firstID = firstID; self.to = to; self.text = text
            self.files = files; self.written = written; self.was = was
        }
    }

    public enum Was: Encodable, Equatable, Sendable {
        case neverLeft(home: String?, refused: Turned?)
        case mayHaveLeft(door: Door, firstAt: Int64, given: [Part])
        case stopped(why: Why, code: String?, since: Int64, again: SendAgain, left: Door?)
    }

    public struct Turned: Encodable, Equatable, Sendable {
        public let by: ForNow
        public let code: String
        public let door: Door
        public let firstAt: Int64
        public let notBefore: Int64?

        public init(by: ForNow, code: String, door: Door, firstAt: Int64, notBefore: Int64?) {
            self.by = by; self.code = code; self.door = door; self.firstAt = firstAt; self.notBefore = notBefore
        }
    }

    public enum SendAgain: Encodable, Equatable, Sendable {
        case no, sameID, newID(notBefore: Int64?)
    }

    public enum Part: Encodable, Equatable, Sendable {
        case attachment(id: String, name: String, mime: String), path(String)

        public func encode(to encoder: any Encoder) throws {
            switch self {
            case .attachment(let id, let name, let mime):
                try SendingTag.write("attachment", Attachment(id: id, name: name, mime: mime), to: encoder)
            case .path(let path): try SendingTag.write("path", path, to: encoder)
            }
        }

        private struct Attachment: Encodable { let id: String; let name: String; let mime: String }
    }
}
