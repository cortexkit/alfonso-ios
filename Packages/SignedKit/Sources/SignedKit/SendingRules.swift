import Foundation
import SignedCore

/// The shared rules for messages, room posts and their files. One owner gives them events, performs each turn's actions in
/// order, and answers each numbered action even if it is now late. The rules don't run calls or write to storage themselves.
public final class SendingRules {
    private let core: OpaquePointer?
    private var ended: Bool

    /// The actions to perform immediately after loading the records.
    public let firstTurn: Turn

    public init(start: Start) {
        guard let request = try? Bridge.encode(start) else {
            core = nil
            ended = true
            firstTurn = .ended
            return
        }
        let (handle, result): (OpaquePointer?, Result<Turn, Refusal>) = Bridge.call { reply in
            Bridge.withBytes(request) { rules_sending_new($0, $1, reply) }
        }
        core = handle
        if case .success(let turn) = result, handle != nil {
            ended = false
            firstTurn = turn
        } else {
            ended = true
            firstTurn = .ended
        }
    }

    deinit { rules_sending_free(core) }

    public func handle(_ event: Event, now: Now) -> Turn {
        guard !ended else { return .ended }
        guard let request = try? Bridge.encode(Request(now: now, event: event)) else { return .empty }
        let (_, result): (Void, Result<Turn, Refusal>) = Bridge.call { reply in
            Bridge.withBytes(request) { rules_sending_handle(core, $0, $1, reply) }
        }
        switch result {
        case .success(let turn): return turn
        case .failure(.badRequest): return .empty
        case .failure:
            // If a turn was lost or interrupted, its actions can't be replayed. Start again from the stored records.
            ended = true
            return .ended
        }
    }

    public func messages(line: Line? = nil, around: Around = .init()) throws(Refusal) -> [Message] {
        try ask(.messages(line: line, around: around))
    }

    public func entry(state: String, content: [String: JSON], to: To, around: Around) throws(Refusal) -> Says? {
        let answer: EntryAnswer = try ask(.entry(state: state, content: content, to: to, around: around))
        return answer.entry
    }

    /// Whether a message of another device that was refused can be sent again whole. Its computer has to offer it, too.
    public func canRetry(state: String, content: [String: JSON]) throws(Refusal) -> Bool { try ask(.canRetry(state: state, content: content)) }

    public func chat(chat: Address, isSure: Bool) throws(Refusal) -> ChatView {
        try ask(.chat(chat: chat, isSure: isSure))
    }

    public func wantedIDs(chat: Address) throws(Refusal) -> [String] {
        try ask(.wantedIds(chat: chat))
    }

    public func fonsos() throws(Refusal) -> [String] { try ask(.fonsos) }
    public func isUnsure(id: String) throws(Refusal) -> Bool { try ask(.isUnsure(id: id)) }

    /// Ask just before handing the numbered request to the connection, using the current time.
    public func mayDispatch(number: UInt64, now: Now) throws(Refusal) -> Bool { try ask(.mayDispatch(number: number, now: now)) }

    public func leftToSend() throws(Refusal) -> LeftToSend? {
        let answer: LeftAnswer = try ask(.leftToSend)
        return answer.left
    }

    public func progress(owner: String) throws(Refusal) -> Progress? {
        let answer: ProgressAnswer = try ask(.progress(owner: owner))
        return answer.progress
    }

    /// A nil result means the chat takes these files. The rules use both the sizes and the MIME types.
    public static func limits(files: [FileSize], limits: Limits) throws(Refusal) -> FileTrouble? {
        let request = try Bridge.encode(LimitsRequest(files: files, limits: limits))
        let (_, result): (Void, Result<LimitsAnswer, Refusal>) = Bridge.call { reply in
            Bridge.withBytes(request) { rules_sending_limits($0, $1, reply) }
        }
        return try result.get().trouble
    }

    private func ask<Answer: Decodable>(_ question: Question) throws(Refusal) -> Answer {
        guard !ended else { throw .unreadableReply }
        let request = try Bridge.encode(question)
        let (_, result): (Void, Result<Answer, Refusal>) = Bridge.call { reply in
            Bridge.withBytes(request) { rules_sending_ask(core, $0, $1, reply) }
        }
        if case .failure(.panicked) = result { ended = true }
        return try result.get()
    }

    private struct Request: Encodable { let now: Now; let event: Event }
    private struct LeftAnswer: Decodable { let left: LeftToSend? }
    private struct ProgressAnswer: Decodable { let progress: Progress? }
    private struct EntryAnswer: Decodable { let entry: Says? }
    private struct LimitsRequest: Encodable { let files: [FileSize]; let limits: Limits }
    private struct LimitsAnswer: Decodable { let trouble: FileTrouble? }
    private enum Question: Encodable {
        case messages(line: Line?, around: Around)
        case entry(state: String, content: [String: JSON], to: To, around: Around)
        case canRetry(state: String, content: [String: JSON])
        case chat(chat: Address, isSure: Bool)
        case wantedIds(chat: Address)
        case fonsos, leftToSend
        case isUnsure(id: String)
        case mayDispatch(number: UInt64, now: Now)
        case progress(owner: String)
    }

    public struct Start: Encodable, Equatable, Sendable {
        public let now: Now
        public let messages: [KeptMessage]
        /// Files in their order within each owner.
        public let files: [KeptFile]
        public let follow: Bool

        public init(now: Now, messages: [KeptMessage], files: [KeptFile], follow: Bool) {
            self.now = now
            self.messages = messages
            self.files = files
            self.follow = follow
        }
    }

    public struct KeptMessage: Encodable, Equatable, Sendable {
        public let id: String
        public let record: Data
        public init(id: String, record: Data) { self.id = id; self.record = record }
    }

    public struct KeptFile: Encodable, Equatable, Sendable {
        public let owner: String
        public let file: File
        public let record: Data?
        public init(owner: String, file: File, record: Data?) { self.owner = owner; self.file = file; self.record = record }
    }

    public struct Now: Encodable, Equatable, Sendable {
        public let steady: Int64
        public let real: Int64
        public init(steady: Int64, real: Int64) { self.steady = steady; self.real = real }
    }

    public enum Event: Encodable, Equatable, ApprovalPayload {
        case send(letter: Letter)
        case sendTogether(letters: [Letter])
        case takeIn(brought: Brought)
        case takeOver(letter: Letter, chat: Address)
        case retryListed(to: To, chat: Address, id: String, newID: String)
        case retryOffer(chat: Address, model: RetryModel?)
        case tryNow(id: String)
        case edit(id: String)
        case delete(id: String)
        case agree(id: String)
        case sendAgain(id: String, newID: String)
        case stored(of: Store, number: UInt64)
        case notStored(of: Store, number: UInt64)
        case ended(of: CallKind, chat: Address? = nil, number: UInt64, end: Outcome)
        case leaves(number: UInt64)
        case notReadable(number: UInt64)
        case smaller(file: String, made: File?)
        case computer(id: String, standing: Standing)
        case takes(chat: Address, limits: Limits)
        case fonso(id: String, place: Place)
        case answersWith(fonso: String, model: String)
        case opened, tick
        case chatOpened(chat: Address)
        case chatClosed(chat: Address)
        case watchOpened(chat: Address)
        case chatList(chat: Address, end: ListEnd?, givesBack: Bool, entries: [String: ChatEntry])
        case deletesOther(chat: Address, id: String)
        case roomShows(room: Room, events: [String], posts: [String], oldest: Int64?, answer: String?)
    }

    public enum Store: String, Encodable, Equatable, Sendable { case messages, files }
    public enum CallKind: String, Encodable, Equatable, Sendable { case message, file, chat }

    public enum Outcome: Encodable, Equatable, Sendable {
        case answered(body: Data)
        /// The computer's JSON detail, as bytes; the request never needs its human-readable failure message.
        case refused(code: String, detail: Data?)
        case didNotRun(why: NotRun)
        case unknown, leftOut
    }

    public enum NotRun: String, Encodable, Equatable, Sendable {
        case noConnection = "no_connection"
        case notReady = "not_ready"
        case restoring
        case tooLarge = "too_large"
        case notOffered = "not_offered"
    }

    public struct Turn: Decodable, Equatable, Sendable {
        public let actions: [Action]
        public let changed: [String]
        public let chats: [Address]
        public let progress: [String]
        public let wakeAt: Int64?
        public private(set) var hasEnded = false

        private enum CodingKeys: String, CodingKey { case actions, changed, chats, progress, wakeAt }
        fileprivate static let empty = Turn(actions: [], changed: [], chats: [], progress: [], wakeAt: nil)
        fileprivate static let ended = Turn(actions: [], changed: [], chats: [], progress: [], wakeAt: nil, hasEnded: true)
    }
}
