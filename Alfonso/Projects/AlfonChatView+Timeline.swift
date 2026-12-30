import PhotosUI
import SubcChatAskSupport
import UIKit
import UniformTypeIdentifiers

/// One row in the conversation: something of the chat, a message on its way, or
/// a line about the chat.
enum AlfonChatEntry: Identifiable, Equatable, Sendable {
    case sent(SentMessage)
    case heldSend(SentMessage, HeldSendPresentation)
    case turn(AgentTranscriptMessage)
    case message(AgentTranscriptMessage, TranscriptSpokenMessage)
    case ask(AgentTranscriptMessage, AgentToolCall, TranscriptAskQuestion)
    case loadingOlder
    /// Why the messages above can't be read, in words.
    case olderMissing(String)
    case runOutcome(TranscriptLastRun)
    /// From here on the Fonso works with another model (`provider/model`).
    case modelNow(id: String, model: String)
    /// Words of a reply that are still coming.
    case display(String, TranscriptInFlightDisplay)
    case fold(ChatFoldLine)

    /// The words and rich reply metadata passed to the shared reply renderer.
    var replyTurn: AgentTranscriptMessage? {
        switch self {
        case .turn(let turn): return turn
        case .message(let turn, let part):
            return AgentTranscriptMessage(ordinal: turn.ordinal, role: "assistant", messageID: turn.messageID,
                text: part.text, blockSummaries: [], richUi: turn.richUi, network: turn.network,
                createdAtMs: turn.createdAtMs, completion: turn.completion)
        default: return nil
        }
    }

    /// The person's message in a row that says how sending it goes.
    var sentRecord: SentMessage? {
        switch self {
        case .sent(let record), .heldSend(let record, _): record
        default: nil
        }
    }

    var drawsReplyBubble: Bool {
        switch self {
        case .turn(let turn), .message(let turn, _): turn.drawsReplyBubble
        default: false
        }
    }

    var isStopped: Bool {
        switch self {
        case .turn(let turn), .message(let turn, _): turn.isStopped
        default: false
        }
    }

    var id: String {
        switch self {
        // Namespaced so entries from different sources can never collide on id.
        case .sent(let message), .heldSend(let message, _):
            return Self.sentID(message.id)
        case .turn(let message):
            if let rowID = message.orderedReplyRowID { return rowID }
            if let strip = message.toolStrip { return "t:\(Self.turnIdentity(message)):chips:\(strip)" }
            return "t:\(Self.turnIdentity(message))"
        case .message(let turn, let part):
            if let rowID = turn.orderedReplyRowID { return rowID }
            if let callID = part.callID, !callID.isEmpty {
                return Self.spokenID(callID, in: turn.messageID ?? Self.turnIdentity(turn))
            }
            return "say:\(Self.turnIdentity(turn)):\(part.partKey)"
        case .ask(let turn, let call, _):
            if let rowID = turn.orderedReplyRowID { return rowID }
            return "ask:\(Self.turnIdentity(turn)):\(call.partKey ?? call.callID ?? String(call.index))"
        case .loadingOlder:
            return "p:loading-older"
        case .olderMissing:
            return "p:older-missing"
        case .runOutcome(let outcome):
            return "outcome:\(outcome.runID ?? "latest")"
        case .modelNow(let id, _), .display(let id, _):
            return id
        case .fold(let row):
            return row.id
        }
    }

    static func sentID(_ recordID: String) -> String { "s:\(recordID)" }

    /// The row of a message sent through a tool, live and stored. It names the
    /// message too: a model may reuse a call ID, and two rows with one ID crash the list.
    static func spokenID(_ callID: String, in messageID: String) -> String { "say:call:\(messageID):\(callID)" }

    private static func turnIdentity(_ message: AgentTranscriptMessage) -> String {
        if let messageID = message.messageID, messageID.isEmpty == false {
            // The diffable snapshot and exact-height cache share the durable host ID
            // with transcript merging. A timestamp revision therefore reconfigures
            // and remeasures one retained row instead of orphaning its old height.
            return MessageIdentity(message).stableKey
        }
        if let scoped = ReaderTranscriptIdentity.key(for: message) { return scoped }
        return MessageIdentity(message).stableKey
    }
}

extension AlfonChatViewController {
    func scrollToQuotedMessage(_ messageID: String) {
        Task { [weak self] in await self?.goTo(.message(messageID)) }
    }

    func openAgentMessage(_ route: AgentMessageRoute) {
        agentMessageRouteTask?.cancel()
        loadViewIfNeeded()
        agentMessageRouteTask = Task { [weak self] in
            // The alert can be faster than the chat: the message comes with
            // the first answer.
            for _ in 0..<100 {
                guard let self, !Task.isCancelled else { return }
                if self.list.hasAnswered || self.readProblem != nil { break }
                try? await Task.sleep(for: .milliseconds(50))
            }
            guard let self, !Task.isCancelled, self.routeIsActive, self.session == route.sessionID else { return }
            if let key = route.callKey, await self.goTo(.call(key)) { return }
            guard !Task.isCancelled else { return }
            self.jumpTapped()
        }
    }

    /// When an entry was recorded, for ordering only.
    ///
    nonisolated static func entryStampMs(_ entry: AlfonChatEntry) -> Int64? {
        switch entry {
        case .sent(let message), .heldSend(let message, _):
            return Int64(message.sentAt.timeIntervalSince1970 * 1000)
        case .turn(let message):
            return message.createdAtMs
        case .message(let turn, _), .ask(let turn, _, _):
            return turn.createdAtMs
        case .fold(let row):
            return row.time
        case .loadingOlder, .olderMissing, .runOutcome, .modelNow, .display:
            return nil
        }
    }
}
