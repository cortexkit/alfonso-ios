import Foundation

/// What names one tool call. The key is unique in a chat, but an older call or
/// runner may have none. The model's own ID may repeat in a later message, so
/// it decides only when one of the two calls has no key.
struct ToolCallNames: Equatable, Sendable {
    let callKey: String?
    let callID: String?

    init(callKey: String?, callID: String?) {
        self.callKey = callKey?.isEmpty == false ? callKey : nil
        self.callID = callID?.isEmpty == false ? callID : nil
    }

    var isEmpty: Bool { callKey == nil && callID == nil }

    func isSameCall(as other: Self) -> Bool {
        if let callKey, let otherKey = other.callKey { return callKey == otherKey }
        return callID != nil && callID == other.callID
    }
}

extension AgentToolCall {
    var names: ToolCallNames { ToolCallNames(callKey: callKey, callID: callID) }
}

extension AgentToolCall {
    var hasNoRecordedOutcome: Bool {
        finishedAtMs == nil && unanswered == nil && output == nil && outputBytes == nil
            && resultIsError == nil && !isError
    }
}
