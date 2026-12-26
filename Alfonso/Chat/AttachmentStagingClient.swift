import Foundation

/// Staging an attachment on the daemon, over the management surface.
///
/// Four operations: declare an upload, send its chunks, ask what landed, seal it. The
/// driver above holds the ordering and resume rules; this layer only translates them
/// to and from the wire.
struct AttachmentStagingClient: AttachmentStaging {
    let client: any ManagementClient

    /// The size asked for: the largest piece a computer gives.
    static let pieceBytes = 1_048_576
    /// The smallest size a computer lets a phone ask for, and the one it gives
    /// when nothing is asked. It fits in one call as base64.
    static let smallestPieceBytes = 47_613

    /// The largest piece to send as raw bytes, or nil when this computer takes
    /// a piece only as base64.
    ///
    /// Its catalog tells before the first call: computers that take
    /// `max_chunk_bytes` also declare a payload on `attachment.append`, and
    /// earlier ones declare none. Asked again for each piece, because a new
    /// connection can have another limit.
    private func rawPieceLimit() async throws -> Int? {
        guard let limit = try await client.payloadLimit(for: FedOperation.attachmentAppend.rawValue),
              limit >= Self.smallestPieceBytes else { return nil }
        return min(Self.pieceBytes, limit)
    }

    /// Whether this device may stage attachments at all.
    ///
    /// Asked before a picker is offered rather than discovered on send: the operations
    /// are granted per device, so a device without them would otherwise let a reader
    /// choose a photo, wait, and then fail — after the only moment when choosing
    /// something else was still easy.
    ///
    /// All four are required. A device granted some of them can begin an upload it can
    /// never seal, which strands bytes on the host until they expire.
    static func isAvailable(_ client: any ManagementClient) async -> Bool {
        for operation in [
            FedOperation.attachmentBegin,
            FedOperation.attachmentAppend,
            FedOperation.attachmentStatus,
            FedOperation.attachmentCommit,
        ] {
            let method = operation.rawValue
            if await client.isOperationAvailable(method) == false { return false }
        }
        return true
    }

    func begin(sha256: String, size: Int, mime: String) async throws -> AttachmentTerms {
        var params: [String: any Sendable] = ["sha256": sha256, "size": size, "mime": mime]
        if let limit = try await rawPieceLimit() { params["max_chunk_bytes"] = limit }
        let reply = try await client.callJSONRetryingStoreBusy(
            method: FedOperation.attachmentBegin.rawValue,
            params: params)

        guard let id = reply["attachmentId"] as? String, id.isEmpty == false else {
            throw ManagementCallError(message: "attachment.begin: reply carried no attachment id")
        }
        guard let chunkBytes = reply["chunkBytes"] as? Int, chunkBytes > 0 else {
            throw ManagementCallError(message: "attachment.begin: reply carried no chunk size")
        }
        guard let maximumBytes = reply["maxBytes"] as? Int, maximumBytes > 0 else {
            throw ManagementCallError(message: "attachment.begin: reply carried no size ceiling")
        }
        // Epoch milliseconds as a JSON number. Required rather than defaulted: a
        // missing expiry would be read as "never", and an upload resumed against
        // reclaimed staging would re-send every chunk into an id that no longer
        // exists.
        guard let expiresAtMs = reply["expiresAt"] as? Double else {
            throw ManagementCallError(message: "attachment.begin: reply carried no expiry")
        }

        return AttachmentTerms(
            attachmentID: id,
            chunkBytes: chunkBytes,
            maximumBytes: maximumBytes,
            expiresAt: Date(timeIntervalSince1970: expiresAtMs / 1000))
    }

    func append(attachmentID: String, offset: Int, bytes: Data) async throws {
        // SNAKE_CASE ON THE WAY OUT. Request params are passed to the daemon
        // verbatim, and this module names these fields with underscores; replies
        // come back camelCased because the transport normalises them on arrival.
        // The two directions genuinely differ, so a field spelled one way here is
        // not evidence about how to read it there.
        var params: [String: any Sendable] = ["attachment_id": attachmentID, "offset": offset]
        let reply: [String: Any]
        if let limit = try await rawPieceLimit() {
            // A connection opened since the upload began can allow less than the
            // pieces it was given. Beginning again asks for a size that fits.
            guard bytes.count <= limit else {
                throw UndispatchedCallError(ManagementCallError(
                    message: "attachment.append: \(bytes.count) bytes are over this connection's limit of \(limit)"))
            }
            let head = params
            let body = try await StoreBusyRetry.run {
                try await client.call(method: FedOperation.attachmentAppend.rawValue, params: head, payload: bytes)
            }
            reply = (try JSONSerialization.jsonObject(with: body, options: .fragmentsAllowed) as? [String: Any]) ?? [:]
        } else {
            params["bytes_b64"] = bytes.base64EncodedString()
            reply = try await client.callJSONRetryingStoreBusy(
                method: FedOperation.attachmentAppend.rawValue, params: params)
        }

        // The acknowledgement is checked, not assumed. A call that returns without
        // error has been ACCEPTED; this says the chunk is PRESENT, and the difference
        // otherwise surfaces as a digest failure at commit, three operations away
        // from its cause.
        guard let landed = reply["landedOffset"] as? Int else { return }
        guard landed == offset else {
            throw ManagementCallError(
                message: "attachment.append: sent offset \(offset), host recorded \(landed)")
        }
    }

    func status(attachmentID: String) async throws -> AttachmentProgress {
        do {
            let reply = try await client.callJSON(
                method: FedOperation.attachmentStatus.rawValue, params: ["attachment_id": attachmentID])
            // Older replies omit state. When a reply includes it, an empty
            // landedOffsets list is safe to resume from only if staging still exists.
            if let state = reply["state"] {
                switch state as? String {
                case "expired":
                    return .expired
                case "staging":
                    break
                default:
                    throw ManagementCallError(
                        message: "attachment.status: reply carried an unrecognized state", malformedReply: true)
                }
            }
            let offsets = (reply["landedOffsets"] as? [Int]) ?? []
            return .staged(landedOffsets: Set(offsets))
        } catch let error as ManagementCallError where error.code == Self.expiredCode {
            // Reclaimed staging is a distinct outcome, not a failure to report
            // progress: the upload restarts rather than resuming, and a caller that
            // saw a generic error would retry into an id that no longer exists.
            return .expired
        }
    }

    func commit(attachmentID: String) async throws {
        do {
            let reply = try await client.callJSONRetryingStoreBusy(
                method: FedOperation.attachmentCommit.rawValue, params: ["attachment_id": attachmentID])

            // A REFUSAL CAN ARRIVE AS A SUCCESSFUL CALL. Commit answers a question it
            // was asked to evaluate — whether every chunk is present — so a gap comes
            // back as a structured reply rather than as a transport error. Treating
            // any non-throwing call as success would report a torn upload as sent.
            //
            guard let committed = reply["committed"] as? Bool else {
                throw ManagementCallError(message: "attachment.commit reply omitted committed")
            }
            if committed == false {
                let code = reply["code"] as? String ?? "attachment_incomplete"
                let missing = (reply["missingOffsets"] as? [Int]) ?? []
                throw AttachmentUploadError.incomplete(code: code, missingOffsets: missing)
            }
        } catch {
            // Branching on the CODE, never the message: the code is the contract and
            // the sentence is presentation the daemon may reword without notice.
            // Commit is a mutation, so SubcFed throws a refusal as
            // `FedFailure.moduleError`; `managementCode` reads it from either form.
            switch error.managementCode {
            case Self.expiredCode:
                throw AttachmentUploadError.expired
            case let code? where code == Self.incompleteCode || code == Self.digestMismatchCode:
                throw AttachmentUploadError.rejected(code)
            default:
                throw error
            }
        }
    }

    /// Codes the daemon uses for the outcomes this client acts on.
    static let expiredCode = "attachment_expired"
    static let incompleteCode = "attachment_incomplete"
    static let digestMismatchCode = "attachment_digest_mismatch"
}
