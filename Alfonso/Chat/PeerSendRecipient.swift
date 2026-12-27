import Foundation

/// The Alfonso a `peer_send` call wrote to, so a tap on the call can open the
/// conversation between the two instead of the call's page.
struct PeerSendRecipient {
    let agentID: String
    /// Nil if neither the call nor the fleet names the recipient.
    let knownName: String?
    /// For a place where the name stands alone.
    var name: String { knownName ?? String(localized: .Chat.anotherFonsoFirst) }

    /// The send record names the recipient even when the message being answered
    /// has left the loaded history. Use the same call key for the picture and the tap.
    static func recorded(for call: AgentToolCall, in records: [String: String],
                         name: (String) -> String?) -> Self? {
        guard call.name == "peer_send", !call.isError, call.resultIsError != true,
              let key = call.callKey, let json = records[key],
              let record = ToolCallJSON.decode(json) as? [String: Any],
              record["outcome"] as? String == "success",
              let state = record["state"] as? String, state == "sent" || state == "held",
              let id = record["toAgent"] as? String, !id.isEmpty,
              !id.contains(where: \.isWhitespace) else { return nil }
        return Self(agentID: id, knownName: name(id))
    }

    /// The recipient the call's arguments name: an agent id, a fleet name
    /// (`agent`), the session OpenCode's `peer_send` takes, or the sender of
    /// the message it replies to. Nil for a call to a session outside the
    /// fleet, for a name or session no running agent has, and for arguments
    /// held only in part.
    @MainActor
    static func of(_ call: AgentToolCall?, directory: AgentCreatureDirectory,
                   replySender: (String) -> SessionWakeRecord.Agent? = { _ in nil }) -> Self? {
        guard let call, !call.argumentsTruncated,
              let arguments = ToolCallJSON.decode(call.argumentsJSON) as? [String: Any] else { return nil }
        func string(_ key: String) -> String? { (arguments[key] as? String).flatMap { $0.isEmpty ? nil : $0 } }
        if let id = string("agent_id") {
            return Self(agentID: id, knownName: directory.entry(agentID: id)?.name ?? string("agent"))
        }
        if let id = directory.agentID(named: string("agent")) ?? directory.entry(session: string("session_id"))?.agentID,
           let entry = directory.entry(agentID: id) {
            return Self(agentID: id, knownName: entry.name)
        }
        if let pmid = string("reply_to_pmid"), let sender = replySender(pmid), !sender.id.isEmpty {
            return Self(agentID: sender.id,
                        knownName: directory.entry(agentID: sender.id)?.name ?? sender.displayName)
        }
        return nil
    }

    @MainActor
    static func fromPage(_ target: AppPageTarget?, directory: AgentCreatureDirectory) -> Self? {
        guard case .peer(let agentID)? = target else { return nil }
        return Self(agentID: agentID, knownName: directory.entry(agentID: agentID)?.name)
    }

    /// Who sent the peer message with this id, from the wake records of the
    /// turns that delivered it, newest first.
    static func sender(ofPeerMessage pmid: String, in turns: [AgentTranscriptMessage]) -> SessionWakeRecord.Agent? {
        for turn in turns.reversed() {
            for item in turn.wakeResolution?.record?.items ?? [] {
                if let message = item.receivedMessage, message.id == pmid { return message.sender }
            }
        }
        return nil
    }
}
