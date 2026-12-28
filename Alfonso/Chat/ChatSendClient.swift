import Foundation

extension ManagementClient {
    /// Sends one attempt of a message to an agent's session, the same place a
    /// message typed at the desktop goes.
    ///
    /// The request carries the session, the text, the message id and any
    /// attachments. It carries nothing about the sender: the computer knows
    /// the sender from the connection.
    ///
    /// Attachments are uploaded first, each over several calls, because one
    /// call can't carry an image; the message then names the uploads. If an
    /// upload fails, nothing is sent, so the text never arrives without its
    /// photo.
    ///
    /// The computer's reply is read rather than assumed: a refusal comes back
    /// as a call that succeeded.
    ///
    /// `clientMessageID` stays the same on each attempt so Chat Views can
    /// return the first receipt instead of delivering a repeat.
    func enqueueUserMessage(
        session: String, text: String, attachments: [MessageAttachment] = [],
        clientMessageID: String? = nil,
        photoStore: SentPhotoStore = .shared,
        harness: String? = nil
    ) async throws -> EnqueueMessageOutcome {
        guard readsOccipitalTranscript, let harness, !harness.isEmpty else {
            throw UndispatchedCallError(SessionRoutePending())
        }
        if !attachments.isEmpty {
            return try await PromptUploadSend(client: self, photoStore: photoStore)
                .send(session: session, harness: harness, text: text, attachments: attachments,
                      messageID: clientMessageID ?? UUID().uuidString)
        }
        var params: [String: any Sendable] = ["session": session, "harness": harness, "text": text, "mode": "steer"]
        if let clientMessageID { params["clientMessageId"] = clientMessageID }
        if let age = MessageAge.milliseconds { params["ageMs"] = age }
        let raw: Any
        do {
            raw = try await callValue(method: FedOperation.sessionEnqueueUserMessage.rawValue, params: params)
        } catch where error.managementCode == "provider_unavailable" {
            // Enqueue refuses this before handing the message to the runner.
            // Let the outbox retry at its usual cadence with the same id.
            return .notSent
        }
        return EnqueueMessageOutcome(reply: raw)
    }
}
