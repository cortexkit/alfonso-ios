import Foundation
import SignedCore

/// Shared rules for one open page of a computer being brought back. Serialize calls on each handle.
public final class ReturnRules {
    private let core: OpaquePointer
    private var ended = false
    public let firstTurn: Turn

    public init(start: Start) throws(Refusal) {
        let request = try Bridge.encode(start)
        let (handle, result): (OpaquePointer?, Result<Turn, Refusal>) = Bridge.call { reply in
            Bridge.withBytes(request) { rules_return_new($0, $1, reply) }
        }
        switch result {
        case .success(let turn):
            guard let handle else { throw .unreadableReply }
            core = handle
            firstTurn = turn
        case .failure(let refusal):
            rules_return_free(handle)
            throw refusal
        }
    }

    deinit { rules_return_free(core) }

    public func handle(_ event: Event) throws(Refusal) -> Turn {
        guard !ended else { throw .unreadableReply }
        let request = try Bridge.encode(event)
        let (_, result): (Void, Result<Turn, Refusal>) = Bridge.call { reply in
            Bridge.withBytes(request) { rules_return_handle(core, $0, $1, reply) }
        }
        switch result {
        case .success(let turn): return turn
        case .failure(let refusal):
            // An unreadable turn may already have taken work from the rules. It must not be replayed.
            if case .badRequest = refusal {} else { ended = true }
            throw refusal
        }
    }

    public func page(now: Int64, computer: String, languages: [String]? = nil, names: CauseWords.Names = .init()) throws(Refusal) -> Page {
        let words = RestoreWordContext(computer: computer, languages: languages, names: names)
        let reply: PageReply = try ask(.page(now: now, words: words))
        return reply.page
    }

    /// Ask just before handing a queued tick to the connection. A tick that is no longer current must not be sent.
    public func mayDispatch(_ number: UInt64) throws(Refusal) -> Bool {
        let reply: RestoreDispatchReply = try ask(.mayDispatch(number: number))
        return reply.mayDispatch
    }

    private func ask<T: Decodable>(_ question: Question) throws(Refusal) -> T {
        guard !ended else { throw .unreadableReply }
        let request = try Bridge.encode(question)
        let (_, result): (Void, Result<T, Refusal>) = Bridge.call { reply in
            Bridge.withBytes(request) { rules_return_ask(core, $0, $1, reply) }
        }
        if case .failure(.panicked) = result { ended = true }
        return try result.get()
    }

    private struct PageReply: Decodable, ApprovalPayload { let page: Page }
    private enum Question: Encodable, ApprovalPayload {
        case page(now: Int64, words: RestoreWordContext)
        case mayDispatch(number: UInt64)
    }
}

extension ReturnRules {
    public typealias Start = RestoreRulesStart
    public typealias ReadEnd = PermissionRules.ReadEnd

    public enum Source: String, Encodable, Sendable { case read, watch }

    public enum Event: Encodable, Equatable, ApprovalPayload {
        case connection(source: Source?, readWithdrawn: Bool, canTick: Bool, newSession: Bool)
        case frame(number: UInt64, body: Data)
        case answered(number: UInt64, end: ReadEnd, now: Int64)
        case watchEnded(number: UInt64, now: Int64)
        case tick(key: UInt64, done: Bool)
        case tapped(number: UInt64, end: End)
        case wake(now: Int64)
        case reread
    }

    public enum End: Encodable, Equatable, ApprovalPayload {
        /// The computer accepted the tick; the crate checks it against a fresh read.
        case answer
        case refused(code: String, detail: Data? = nil)
        case notSent
        case mayHaveRun
        /// The queued tick no longer belongs to the current checklist.
        case stale
    }

    public struct Turn: Decodable, Equatable, ApprovalPayload {
        public let read: UInt64?
        public let watch: UInt64?
        /// Stop the ongoing read or watch before starting the new one on this turn, if any.
        public let stop: Bool
        public let ticks: [Tick]
        public let wakeAt: Int64?
        /// An already-ended read, watch or tick was returned again.
        public let unexpected: UInt64?
    }

    public struct Tick: Decodable, Equatable, ApprovalPayload {
        public let number: UInt64
        /// Finished parameters for `callosum.restore_todo_set`. Send the text unchanged.
        public let params: String
    }
}
