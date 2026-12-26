/// What the control in the send button's place shows.
enum ComposerSlot: Equatable {
    case none
    /// The send arrow.
    case send
    /// Hold to stop the agent's reply.
    case holdToStop

    /// The one rule for the slot, first match wins:
    ///
    /// 1. Something to send, and sending is allowed: the send arrow.
    /// 2. The field empty and the reply stoppable: hold to stop.
    /// 3. Otherwise nothing.
    static func rule(canSend: Bool, runStoppable: Bool) -> ComposerSlot {
        if canSend { return .send }
        if runStoppable { return .holdToStop }
        return .none
    }
}
