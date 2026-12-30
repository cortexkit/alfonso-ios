import Foundation

extension SendingRules {
    public struct ListEnd: Encodable, Equatable, Sendable {
        public let log: String
        public let asOf: UInt64

        public init(log: String, asOf: UInt64) { self.log = log; self.asOf = asOf }
    }

    /// The entry's state and content as the computer supplied them, not from a copy kept on the device.
    public struct ChatEntry: Encodable, Equatable, Sendable {
        public let state: String
        public let content: [String: JSON]

        public init(state: String, content: [String: JSON]) { self.state = state; self.content = content }

        public init(state: String, json: Data) throws {
            self.init(state: state, content: try JSONDecoder().decode([String: JSON].self, from: json))
        }
    }

    /// An uninterpreted value from a chat entry. The rule crate reads the service's keys, including ones this app does not know.
    public enum JSON: Codable, Equatable, Sendable {
        case null, boolean(Bool), integer(Int64), unsigned(UInt64), number(Double), text(String)
        case array([JSON]), object([String: JSON])

        public init(from decoder: any Decoder) throws {
            let value = try decoder.singleValueContainer()
            if value.decodeNil() { self = .null }
            else if let flag = try? value.decode(Bool.self) { self = .boolean(flag) }
            else if let number = try? value.decode(Int64.self) { self = .integer(number) }
            else if let number = try? value.decode(UInt64.self) { self = .unsigned(number) }
            else if let number = try? value.decode(Double.self) { self = .number(number) }
            else if let text = try? value.decode(String.self) { self = .text(text) }
            else if let array = try? value.decode([JSON].self) { self = .array(array) }
            else { self = .object(try value.decode([String: JSON].self)) }
        }

        public func encode(to encoder: any Encoder) throws {
            var value = encoder.singleValueContainer()
            switch self {
            case .null: try value.encodeNil()
            case .boolean(let flag): try value.encode(flag)
            case .integer(let number): try value.encode(number)
            case .unsigned(let number): try value.encode(number)
            case .number(let number): try value.encode(number)
            case .text(let text): try value.encode(text)
            case .array(let array): try value.encode(array)
            case .object(let object): try value.encode(object)
            }
        }
    }

    public struct ChatCall: Decodable, Equatable, Sendable {
        public let chat: Address
        public let number: UInt64
        public let service: String
        public let operation: String
        public let params: String
    }

    public struct ChatView: Decodable, Equatable, ApprovalPayload {
        public let hidden: [String]
        /// These messages still have their words, but the list won't draw an entry under that id again.
        public let withoutEntry: [String]
        public let deletes: Deletes
        /// Row names that changed since the last time the app asked about this chat.
        public let renamed: [Renamed]
        /// Both ids are reserved while a retry is open.
        public let retrying: [Retrying]
    }

    public struct Retrying: Decodable, Equatable, ApprovalPayload {
        public let previous: String
        public let new: String
        /// The list entry under which the outbox's local row appears. Nil if no entry stands for a local row, including retries of another device's message.
        public let shownUnder: String?
    }

    public struct Renamed: Decodable, Equatable, Sendable {
        public let from: String
        public let to: String
    }

    public struct Deletes: Decodable, Equatable, Sendable {
        public let isOffered: Bool
        public let wanted: [DeleteWish]
    }

    public struct DeleteWish: Decodable, Equatable, Sendable {
        public let id: String
        public let stays: Stays?
    }

    public enum Stays: Decodable, Equatable, Sendable {
        case hasArrived, stillWaits, cannotBe, other(String)

        public init(from decoder: any Decoder) throws {
            self = switch try decoder.singleValueContainer().decode(String.self) {
            case "has_arrived": .hasArrived
            case "still_waits": .stillWaits
            case "cannot_be": .cannotBe
            case let word: .other(word)
            }
        }
    }
}
