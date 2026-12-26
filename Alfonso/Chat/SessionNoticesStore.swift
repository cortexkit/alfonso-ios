import Foundation
import Observation

/// What the page of a call follows of its chat: the notices that came with
/// the calls' results, and whether there are other calls now.
@MainActor @Observable final class SessionNoticesStore {
    private(set) var calls: [String: [SessionNotice]] = [:]
    /// Rises when a call of the chat came, changed or went.
    private(set) var number = 0

    func notices(for call: AgentToolCall) -> [SessionNotice] {
        call.callKey.flatMap { calls[$0] } ?? []
    }

    func receive(_ new: [String: [SessionNotice]], number newNumber: Int) {
        if calls != new { calls = new }
        if number != newNumber { number = newNumber }
    }
}
