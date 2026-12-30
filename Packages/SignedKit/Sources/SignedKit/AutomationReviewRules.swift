import Foundation
import SignedCore

/// Shared restore review for one paired computer, even while the Automations page is closed. Serialize calls on each handle.
public final class AutomationReviewRules {
    private let core: OpaquePointer
    private var ended = false
    public let firstTurn: Turn

    public init(start: Start) throws(Refusal) {
        let request = try Bridge.encode(start)
        let (handle, result): (OpaquePointer?, Result<Turn, Refusal>) = Bridge.call { reply in
            Bridge.withBytes(request) { rules_automation_review_new($0, $1, reply) }
        }
        switch result {
        case .success(let turn):
            guard let handle else { throw .unreadableReply }
            core = handle
            firstTurn = turn
        case .failure(let refusal):
            rules_automation_review_free(handle)
            throw refusal
        }
    }

    deinit { rules_automation_review_free(core) }

    public func handle(_ event: Event) throws(Refusal) -> Turn {
        guard !ended else { throw .unreadableReply }
        let request = try Bridge.encode(event)
        let (_, result): (Void, Result<Turn, Refusal>) = Bridge.call { reply in
            Bridge.withBytes(request) { rules_automation_review_handle(core, $0, $1, reply) }
        }
        switch result {
        case .success(let turn): return turn
        case .failure(let refusal):
            // An unreadable turn may already have taken work from the rules. It must not be replayed.
            if case .badRequest = refusal {} else { ended = true }
            throw refusal
        }
    }

    public func card(now: Int64, computer: String, languages: [String]? = nil, names: CauseWords.Names = .init()) throws(Refusal) -> Page {
        try ask(.card(now: now, words: .init(computer: computer, languages: languages, names: names)))
    }

    /// To match the cards shown elsewhere, use the same computer, languages and names as in `card`.
    public func reminders(now: Int64, computer: String = "", languages: [String]? = nil,
                          names: CauseWords.Names = .init()) throws(Refusal) -> Reminders? {
        let reply: RemindersReply = try ask(.reminders(now: now, words: .init(computer: computer, languages: languages, names: names)))
        return reply.reminders
    }

    /// Pass the original JSON bytes of the overview row's `restore` member.
    public func row(restore: Data, computer: String = "", languages: [String]? = nil, names: CauseWords.Names = .init()) throws(Refusal) -> Row {
        let reply: RowReply = try ask(.row(restore: restore, words: .init(computer: computer, languages: languages, names: names)))
        return reply.row
    }

    /// The sentence below a list that has fewer than the `count` automations of its page. Nil when it lists all of them.
    public func notListed(listed: Int, count: Int, languages: [String]? = nil) throws(Refusal) -> SharedSentence? {
        let reply: NotListedReply = try ask(.notListed(listed: listed, count: count, words: .init(computer: "", languages: languages, names: .init())))
        return reply.notListed
    }

    /// Just before sending, check that the choice still belongs to the current review.
    /// This does not replace the app's checks for resuming automations.
    public func mayDispatch(_ number: UInt64) throws(Refusal) -> Bool {
        let reply: RestoreDispatchReply = try ask(.mayDispatch(number: number))
        return reply.mayDispatch
    }

    private func ask<T: Decodable>(_ question: Question) throws(Refusal) -> T {
        guard !ended else { throw .unreadableReply }
        let request = try Bridge.encode(question)
        let (_, result): (Void, Result<T, Refusal>) = Bridge.call { reply in
            Bridge.withBytes(request) { rules_automation_review_ask(core, $0, $1, reply) }
        }
        if case .failure(.panicked) = result { ended = true }
        return try result.get()
    }

    private struct RemindersReply: Decodable, ApprovalPayload { let reminders: Reminders? }
    private struct RowReply: Decodable, ApprovalPayload { let row: Row }
    private struct NotListedReply: Decodable, ApprovalPayload { let notListed: SharedSentence? }
    private enum Question: Encodable, ApprovalPayload {
        case card(now: Int64, words: RestoreWordContext)
        case reminders(now: Int64, words: RestoreWordContext)
        case row(restore: Data, words: RestoreWordContext)
        case notListed(listed: Int, count: Int, words: RestoreWordContext)
        case mayDispatch(number: UInt64)
    }
}
