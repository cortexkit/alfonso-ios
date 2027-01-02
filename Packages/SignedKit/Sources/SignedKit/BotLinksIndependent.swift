import Foundation
import SignedCore

extension BotLinks {
    public struct Words: Decodable, Equatable, ApprovalPayload {
        public let verify: SharedSentence
        public let cancel: SharedSentence
        public let giveAway: SharedSentence
        public let tokenLeft: SharedSentence
    }

    public static func words(languages: [String]) throws(Refusal) -> Words {
        guard let words: Words = try independent(.plain(languages: languages)) else { throw .unreadableReply }
        return words
    }

    public static func stayBehind(_ fonso: Fonso, body: String, to: Computer, languages: [String]) throws(Refusal) -> SharedSentence? {
        try independent(.stayBehind(languages: languages, fonso: fonso, body: body, to: to))
    }

    private enum Query: Encodable, ApprovalPayload {
        case plain(languages: [String])
        case stayBehind(languages: [String], fonso: Fonso, body: String, to: Computer)
    }

    private static func independent<T: Decodable & ApprovalPayload>(_ query: Query) throws(Refusal) -> T? {
        let request = try Bridge.encode(query)
        let reply: Result<Reply<T>, Refusal> = Bridge.call { reply in
            Bridge.withBytes(request) { rules_bot_links_words($0, $1, reply) }
        }.1
        return try reply.get().value
    }

    public struct Reading: Encodable, Equatable, ApprovalPayload {
        public let computer: Computer
        public let body: String
        public init(computer: Computer, body: String) { (self.computer, self.body) = (computer, body) }
    }

    public struct DeletingToken: Decodable, Equatable, ApprovalPayload {
        public struct Request: Decodable, Equatable, ApprovalPayload {
            public let computer: String
            public let part: String
            public let operation: String
            public let body: String
            public let waitMs: UInt64
        }

        public let goes: SharedSentence
        public let then: SharedSentence?
        public let remove: Request?
    }

    /// Ask without opening Bot links. A continuation is returned only when the bot must be removed before its key can be deleted.
    public static func deletingToken(
        provider: String, credential: String, lists: [Reading], isEveryone: Bool, names: [String: String], languages: [String]
    ) throws(Refusal) -> (words: DeletingToken?, removal: Removal?) {
        struct Query: Encodable, ApprovalPayload {
            let provider: String, credential: String, lists: [Reading], isEveryone: Bool, names: [String: String], languages: [String]
        }
        let request = try Bridge.encode(Query(provider: provider, credential: credential, lists: lists, isEveryone: isEveryone, names: names, languages: languages))
        let (made, reply): (OpaquePointer?, Result<Reply<DeletingToken>, Refusal>) = Bridge.call { reply in
            Bridge.withBytes(request) { rules_bot_links_deleting_token($0, $1, reply) }
        }
        let words: DeletingToken?
        do { words = try reply.get().value } catch { rules_bot_removal_free(made); throw error }
        guard (words?.remove != nil) == (made != nil) else {
            rules_bot_removal_free(made)
            throw .unreadableReply
        }
        return (words, made.map(Removal.init))
    }

    /// The removal that precedes deletion of one key. Calls must not overlap.
    public final class Removal: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
        private let core: OpaquePointer
        fileprivate init(_ core: OpaquePointer) { self.core = core }
        deinit { rules_bot_removal_free(core) }

        public var description: String { "BotLinks.Removal" }
        public var debugDescription: String { description }
        public var customMirror: Mirror { Mirror(self, children: [:]) }

        /// On loss, supply a fresh list from the computer that got the removal. If its list couldn't be read, ask again.
        public func answered(_ answer: Answer, at: Int64, list: String? = nil) throws(Refusal) -> RemovalOutcome? {
            struct Request: Encodable, ApprovalPayload { let answer: Answer, at: Int64, list: String? }
            let request = try Bridge.encode(Request(answer: answer, at: at, list: list))
            let reply: Result<Reply<RemovalOutcome>, Refusal> = Bridge.call { reply in
                Bridge.withBytes(request) { rules_bot_removal_answered(core, $0, $1, reply) }
            }.1
            return try reply.get().value
        }
    }

    public enum RemovalOutcome: Decodable, Equatable, ApprovalPayload {
        public struct Result: Decodable, Equatable, ApprovalPayload {
            public let after: After
            /// A new confirmation can ask to remove the bot again. No request goes out by itself.
            public let canRetry: Bool
            /// Whether a new list shows the bot is gone, when there was no answer to the removal.
            public let isGone: Bool?
        }

        case isOpen, after(Result)

        public init(from decoder: any Decoder) throws {
            let fields = try decoder.container(keyedBy: Key.self)
            if try fields.decodeIfPresent(Bool.self, forKey: .isOpen) == true {
                self = .isOpen
            } else {
                self = .after(try Result(from: decoder))
            }
        }

        private enum Key: String, CodingKey { case isOpen }
    }
}
