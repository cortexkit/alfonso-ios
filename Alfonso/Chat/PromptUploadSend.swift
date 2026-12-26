import Foundation

/// Shared admission recovery for app sends. Upload references and the current
/// wire id are durable; an uncertain enqueue never changes either of them.
struct PromptUploadSend {
    let client: any ManagementClient
    var store: ChatUploadStore = .shared
    var photoStore: SentPhotoStore = .shared
    var sentStore: SentMessageStore = .shared
    var dedupeEvidence: MessageDedupeEvidence = .shared
    var now: @Sendable () -> Date = { Date() }

    func send(session: String, harness: String, text: String, attachments: [MessageAttachment], messageID: String) async throws -> EnqueueMessageOutcome {
        let uploader = ChatUpload(client: client, store: store, now: now)
        do { try await store.preparing(computer: client.computerID, session: session, message: messageID) }
        catch { throw UndispatchedCallError(error) }
        if let retry = ChatUpload.placementRetry {
            do {
                let state = try await store.sendState(computer: client.computerID, session: session, message: messageID)
                // These are the only journal keys this send can use, including files
                // replaced after the runner refused them. A different route won't match.
                var keys: Set<String> = []
                for (index, attachment) in attachments.enumerated() {
                    for id in [messageID, state.id, state.id + "-folder"] {
                        keys.insert(try uploader.key(attachment, session: session, harness: harness, messageID: id, index: index))
                    }
                }
                try await uploader.retryPlacement(retry, matching: keys)
            } catch { throw UndispatchedCallError(error) }
        }
        for _ in 0..<3 {
            let state = try await store.sendState(computer: client.computerID, session: session, message: messageID)
            var parts: [[String: any Sendable]] = []
            var paths: [String] = []
            do {
                for (index, attachment) in attachments.enumerated() {
                    let key = try uploader.key(attachment, session: session, harness: harness, messageID: messageID, index: index)
                    var entry = try await uploader.prepare(attachment, session: session, harness: harness,
                                                          messageID: messageID, index: index, prompt: attachment.requestsPrompt)
                    if entry.destination == "prompt", entry.path == nil {
                        if state.recovery == "expired" || state.recovery == "folder" {
                            entry = try await uploader.prepare(attachment, session: session, harness: harness,
                                                               messageID: state.id, index: index, prompt: state.recovery == "expired")
                        } else if state.recovery == "place" || (text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && entry.mediaOnly == false) {
                            let replacementKey = try uploader.key(attachment, session: session, harness: harness, messageID: state.id + "-folder", index: index)
                            if try await store.entry(replacementKey, now: Date()) != nil {
                                entry = try await uploader.prepare(attachment, session: session, harness: harness,
                                                                   messageID: state.id + "-folder", index: index, prompt: false)
                            } else {
                                do { entry = try await uploader.place(entry, key: key) }
                                catch let refusal as ChatUploadRefusal where Self.fileRefusals.contains(refusal.code) || refusal.code == "upload_expired" {
                                    entry = try await uploader.prepare(attachment, session: session, harness: harness,
                                                                       messageID: state.id + "-folder", index: index, prompt: false)
                                }
                            }
                        }
                    }
                    if let path = entry.path {
                        paths.append(path)
                    } else if let id = entry.attachmentID {
                        parts.append(["type": "file", "attachment_id": id,
                                      "mime": entry.mime ?? attachment.mime, "filename": entry.filename ?? attachment.filename])
                    }
                    if attachment.isChatPhoto {
                        await photoStore.keep(attachment.data, message: state.id, index: index, libraryReference: attachment.libraryReference)
                        if let id = entry.attachmentID ?? entry.path {
                            _ = await photoStore.link(message: state.id, index: index, attachmentID: id)
                        }
                    }
                }
                // Publish the alias before dispatch so a transcript racing the
                // receipt can replace the existing bubble, never add a second one.
                await sentStore.noteClientMessageID(state.id, id: messageID, forSession: session)
                // The paths go with the alias for the same reason: the stored copy
                // of this message is these words plus one line per path, and the
                // landed row needs to know exactly which lines this phone added.
                await sentStore.noteUploadedPaths(paths, id: messageID, forSession: session)
                try await store.enqueueStarting(computer: client.computerID, session: session, message: messageID)
            } catch { throw UndispatchedCallError(error) }
            var params: [String: any Sendable] = ["session": session, "harness": harness,
                "text": ChatUpload.messageText(text, uploadedPaths: paths), "clientMessageId": state.id, "mode": "steer"]
            if !parts.isEmpty { params["parts"] = parts }
            let raw: [String: Any]
            do {
                let reply = try await client.callJSON(method: FedOperation.sessionEnqueueUserMessage.rawValue, params: params)
                raw = reply["result"] as? [String: Any] ?? reply
            } catch {
                if error.managementCode == "provider_unavailable" {
                    // Enqueue did not take the message or copy its files. Keep
                    // the prepared upload and id for the outbox's next attempt.
                    return .notSent
                }
                if let moved = EnqueueMessageOutcome.moveRefusal(error) { return moved }
                guard let code = error.managementCode, Self.recoveries[code] != nil else { throw error }
                raw = ["code": code]
            }
            if let code = raw["code"] as? String, let recovery = Self.recoveries[code], !parts.isEmpty {
                do { try await store.recover(computer: client.computerID, session: session, message: messageID, recovery: recovery) }
                catch { throw UndispatchedCallError(error) }
                continue
            }
            let outcome = EnqueueMessageOutcome(reply: raw)
            if outcome == .delivered {
                await dedupeEvidence.note(receiptShowsRepeats: MessageDedupeEvidence.showsRepeats(raw), session: session,
                                          computer: client.computerID, route: .occipital)
            }
            return outcome
        }
        // Every refused request has already advanced its durable identity. Yield
        // to the outbox rather than spin if uploads keep expiring at admission.
        return .notSent
    }

    static let fileRefusals: Set<String> = ["upload_sent", "upload_not_finished", "upload_not_for_prompt", "upload_not_yours", "upload_gone"]
    static let recoveries = Dictionary(uniqueKeysWithValues: fileRefusals.map { ($0, "folder") })
        .merging(["media_unsupported": "place", "media_too_large": "place", "files_need_text": "place", "upload_expired": "expired"]) { _, new in new }
}
