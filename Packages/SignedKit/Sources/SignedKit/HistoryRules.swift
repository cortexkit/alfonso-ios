import Foundation
import SignedCore

/// Shared answer history for the lifetime of the app. One owner serializes calls and carries out each turn once.
public final class HistoryRules {
    private let core: OpaquePointer
    private var ended = false
    public let firstTurn: Turn

    public init(start: Start) throws(Refusal) {
        let request = try Bridge.encode(start)
        let (handle, result): (OpaquePointer?, Result<Turn, Refusal>) = Bridge.call { reply in
            Bridge.withBytes(request) { rules_history_new($0, $1, reply) }
        }
        switch result {
        case .success(let turn):
            guard let handle else { throw .unreadableReply }
            core = handle
            firstTurn = turn
        case .failure(let refusal):
            rules_history_free(handle)
            throw refusal
        }
    }

    deinit { rules_history_free(core) }

    public func handle(_ event: Event) throws(Refusal) -> Turn {
        guard !ended else { throw .unreadableReply }
        let request = try Bridge.encode(event)
        let (_, result): (Void, Result<Turn, Refusal>) = Bridge.call { reply in
            Bridge.withBytes(request) { rules_history_handle(core, $0, $1, reply) }
        }
        switch result {
        case .success(let turn): return turn
        case .failure(let refusal):
            // An unreadable turn may already have taken work from the rules. It must not be replayed.
            if case .badRequest = refusal {} else { ended = true }
            throw refusal
        }
    }

    public func page(now: Int64) throws(Refusal) -> Page? {
        let result: PageReply = try ask(.page(now: now))
        return result.page
    }

    public func answer(now: Int64) throws(Refusal) -> Answer? {
        let result: AnswerReply = try ask(.answer(now: now))
        return result.answer
    }

    public func question(now: Int64) throws(Refusal) -> QuestionWords? {
        let result: QuestionReply = try ask(.question(now: now))
        return result.question
    }

    private func ask<Answer: Decodable>(_ question: Question) throws(Refusal) -> Answer {
        guard !ended else { throw .unreadableReply }
        let request = try Bridge.encode(question)
        let (_, result): (Void, Result<Answer, Refusal>) = Bridge.call { reply in
            Bridge.withBytes(request) { rules_history_ask(core, $0, $1, reply) }
        }
        if case .failure(.panicked) = result { ended = true }
        return try result.get()
    }

    private struct PageReply: Decodable, ApprovalPayload { let page: Page? }
    private struct AnswerReply: Decodable, ApprovalPayload { let answer: Answer? }
    private struct QuestionReply: Decodable, ApprovalPayload { let question: QuestionWords? }

    private enum Question: Encodable {
        case page(now: Int64), answer(now: Int64), question(now: Int64)
    }
}

extension HistoryRules {
    public typealias Start = PermissionRules.Start
    public typealias Fonso = PermissionRules.Fonso
    public typealias ReadEnd = PermissionRules.ReadEnd
    public typealias CallEnd = PermissionRules.CallEnd

    public struct Computer: Encodable, Equatable, ApprovalPayload {
        public let key: String
        public let name: String
        public let machine: String?
        public let keepsHistory: Bool?

        public init(key: String, name: String, machine: String? = nil, keepsHistory: Bool? = nil) {
            self.key = key
            self.name = name
            self.machine = machine
            self.keepsHistory = keepsHistory
        }
    }

    public enum Event: Encodable, Equatable, ApprovalPayload {
        case computers(computers: [Computer], now: Int64)
        case fonsos(fonsos: [Fonso])
        case ownDevice(id: String?)
        case language(languages: [String])
        case open(about: String?, now: Int64)
        case close
        case cameBack(now: Int64)
        case refresh(now: Int64)
        case more(now: Int64)
        case isThere(computer: String, now: Int64)
        case heard(id: UInt64, end: ReadEnd, now: Int64)
        case chooseBy(by: Whose, now: Int64)
        case chooseFonso(fonso: String?, now: Int64)
        case showAll(now: Int64)
        case openAnswer(row: String)
        case closeAnswer
        case pressDelete(computer: String)
        case confirm(id: UInt64)
        case dismiss
        case checked(id: UInt64, end: Checked, now: Int64)
        case ended(id: UInt64, end: CallEnd, now: Int64)
        case putAway(computer: String)
        case tick(now: Int64)
    }

    public enum Checked: Encodable, Equatable, Sendable {
        case verified, cancelled, notPossible(why: NoCheck)
    }

    public enum NoCheck: String, Encodable, Sendable {
        case noScreenLock = "no_screen_lock", noFinger = "no_finger", noSensor = "no_sensor", keyGone = "key_gone", other
    }
}
