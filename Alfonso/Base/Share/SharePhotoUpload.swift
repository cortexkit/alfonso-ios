import CryptoKit
import Foundation
import SubcFed

/// Immutable file and route context for the library's ordered upload slots.
/// Each builder reads one chunk. Once SubcFed records a slot for dispatch, it
/// replays its own immutable payload file rather than calling the builder again.
package struct SharePhotoUpload: Codable, Equatable, Sendable {
    package typealias Session = @Sendable (String, FedShareDirectoryEntry, @escaping @Sendable (Int, FedShareUploadRecord) throws -> FedShareUploadCall) async throws -> FedShareUploadReport

    package struct Attachment: Codable, Equatable, Sendable {
        package var source: SharePhoto? = nil
        package var size: Int
        package var digest: String
        package var begin: Int
        package var chunks: Int
        package var retained: Reference? = nil
        package var promptEncoded: Bool? = nil
        package var file: ShareFile? = nil
        package var finish: Int { begin + chunks + 1 }

        package func url(in root: URL) throws -> URL {
            if let file { return try file.url(in: root) }
            guard let source else { throw CocoaError(.fileReadCorruptFile) }
            return try source.url(in: root)
        }

        package init(source: SharePhoto? = nil, size: Int, digest: String, begin: Int, chunks: Int, retained: Reference? = nil, promptEncoded: Bool? = nil, file: ShareFile? = nil) {
            self.source = source
            self.size = size
            self.digest = digest
            self.begin = begin
            self.chunks = chunks
            self.retained = retained
            self.promptEncoded = promptEncoded
            self.file = file
        }
    }

    package var id: String
    package var route: ShareTargets.Route
    package var caller: ShareCaller
    package var chunkBytes: Int
    // Keep the existing ledger key so pending photo shares survive an update.
    package var photos: [Attachment]
    package var requestsPrompt: Bool? = nil
    package var clientMessageID: String? = nil
    package var placement: [Reference]? = nil
    package var memberCount: Int {
        if let placement { return placement.filter { $0.path == nil }.count + 1 }
        return (photos.filter { $0.retained == nil }.map(\.finish).max() ?? -1) + 2
    }

    package struct Reference: Codable, Equatable, Sendable {
        package var uploadID: String
        package var attachmentID: String?
        package var path: String?
        package var size: Int
        package var mediaOnly: Bool?

        package init(uploadID: String, attachmentID: String? = nil, path: String? = nil, size: Int, mediaOnly: Bool? = nil) {
            self.uploadID = uploadID
            self.attachmentID = attachmentID
            self.path = path
            self.size = size
            self.mediaOnly = mediaOnly
        }
    }

    package static func prepare(item: ShareInboxItem, caller: ShareCaller, limit: Int, root: URL) throws -> Self {
        guard case .agent = item.target, let route = item.route, !route.module.isEmpty, !route.harness.isEmpty,
              (1...SharePhoto.maximumCount).contains(item.attachmentCount),
              limit > 0 else { throw CocoaError(.fileReadCorruptFile) }
        let piece = min(1_048_576, limit)
        var photos: [Attachment] = []
        var slot = 0
        for source in item.photos ?? [] {
            let url = try source.url(in: root)
            let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size > 0, size <= SharePhoto.maximumBytes else { throw CocoaError(.fileReadCorruptFile) }
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            var hash = SHA256()
            var read = 0
            while let bytes = try handle.read(upToCount: 1_048_576), !bytes.isEmpty {
                hash.update(data: bytes)
                read += bytes.count
            }
            guard read == size else { throw CocoaError(.fileReadCorruptFile) }
            let digest = hash.finalize().map { String(format: "%02x", $0) }.joined()
            let photo = Attachment(source: source, size: size, digest: digest, begin: slot,
                                   chunks: (size + piece - 1) / piece)
            photos.append(photo)
            slot = photo.finish + 1
        }
        for file in item.files ?? [] {
            _ = try file.checkedURL(in: root)
            let member = Attachment(size: file.byteCount, digest: file.sha256, begin: slot,
                                    chunks: (file.byteCount + piece - 1) / piece, file: file)
            photos.append(member)
            slot = member.finish + 1
        }
        return Self(id: "", route: route, caller: caller, chunkBytes: piece, photos: photos, requestsPrompt: true)
    }

    package func member(_ index: Int, record: FedShareUploadRecord, item: ShareInboxItem, root: URL) throws -> FedShareUploadCall {
        guard record.members.count == memberCount, record.id == id else { throw CocoaError(.fileReadCorruptFile) }
        if let placement, index != record.visibleMember {
            let unplaced = placement.filter { $0.path == nil }
            return try call("upload.place", params: ["upload_id": unplaced[index].uploadID])
        }
        if index == record.visibleMember {
            let references = try references(record)
            if let placement {
                for (slot, reference) in placement.filter({ $0.path == nil }).enumerated() {
                    let placed = try Self.reply(record.members[slot].outcomeBody)
                    guard let path = placed["path"] as? String, !path.isEmpty,
                          placed["size"] as? Int == reference.size else { throw CocoaError(.fileReadCorruptFile) }
                }
            } else if item.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      references.contains(where: { $0.path == nil && $0.mediaOnly == false }) {
                throw NeedsPlacement(references: references)
            }
            var params = ShareCall.params(for: item, caller: caller)
            params["clientMessageId"] = wireMessageID(for: item)
            params["text"] = ShareUploadText.messageText(item.text, uploadedPaths: Self.uploadedPaths(in: references))
            let parts: [[String: any Sendable]] = try references.enumerated().compactMap { index, reference in
                guard reference.path == nil, let id = reference.attachmentID else { return nil }
                return ["type": "file", "attachment_id": id, "mime": "image/jpeg", "filename": try Self.filename(shareID: item.id, index: index)]
            }
            if !parts.isEmpty { params["parts"] = parts }
            return try call(ShareCall.enqueueMethod, params: params)
        }
        guard let photoIndex = photos.firstIndex(where: { $0.retained == nil && ($0.begin...$0.finish).contains(index) }) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let photo = photos[photoIndex]
        if index == photo.begin {
            guard case let .agent(_, session, _, _) = item.target else { throw CocoaError(.fileReadCorruptFile) }
            var params: [String: any Sendable] = [
                "session": session, "harness": route.harness,
                "name": try photo.file?.name ?? Self.filename(shareID: item.id, index: photoIndex),
                "mime": photo.file?.mime ?? "image/jpeg",
                "size": photo.size, "sha256": photo.digest,
            ]
            if photo.file == nil, requestsPrompt == true { params["prompt"] = true }
            return try call("upload.begin", params: params)
        }
        let reply = try Self.reply(record.members[photo.begin].outcomeBody)
        guard let uploadID = reply["upload_id"] as? String, !uploadID.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        if index == photo.finish { return try call("upload.finish", params: ["upload_id": uploadID]) }
        if reply["destination"] as? String == "prompt", photo.promptEncoded != true, let source = photo.source {
            let bytes = try source.read(in: root)
            let encoded = try PromptImageEncoder.encode(bytes, maxBytes: reply["max_image_bytes"] as? Int,
                                                         maxDimension: reply["max_image_dimension"] as? Int)
            if encoded != bytes { throw NeedsEncoding(index: photoIndex, bytes: encoded) }
        }
        let offset = (index - photo.begin - 1) * chunkBytes
        let length = min(chunkBytes, photo.size - offset)
        let handle = try FileHandle(forReadingFrom: photo.url(in: root))
        defer { try? handle.close() }
        try handle.seek(toOffset: UInt64(offset))
        guard let payload = try handle.read(upToCount: length), payload.count == length else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return try call("upload.chunk", params: ["upload_id": uploadID, "offset": offset], payload: payload)
    }

    package func wireMessageID(for item: ShareInboxItem) -> String { clientMessageID ?? item.id }

    package static func uploadedPaths(in references: [Reference]) -> [String] { references.compactMap(\.path) }

    package func references(_ record: FedShareUploadRecord) throws -> [Reference] {
        if let placement {
            var resolved = placement
            var slot = 0
            for index in placement.indices where placement[index].path == nil {
                if let placed = try? Self.reply(record.members[slot].outcomeBody),
                   let path = placed["path"] as? String, !path.isEmpty,
                   placed["size"] as? Int == placement[index].size {
                    resolved[index].path = path
                }
                slot += 1
            }
            return resolved
        }
        return try photos.map { try reference($0, record: record) }
    }

    package func reference(_ photo: Attachment, record: FedShareUploadRecord) throws -> Reference {
        if let retained = photo.retained { return retained }
        let begin = try Self.reply(record.members[photo.begin].outcomeBody)
        let finish = try Self.reply(record.members[photo.finish].outcomeBody)
        guard let id = begin["upload_id"] as? String, finish["size"] as? Int == photo.size else { throw CocoaError(.fileReadCorruptFile) }
        let path = finish["path"] as? String
        let attachment = finish["attachment_id"] as? String
        if photo.file != nil {
            guard let path, !path.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
            return Reference(uploadID: id, attachmentID: nil, path: path, size: photo.size, mediaOnly: false)
        }
        guard path?.isEmpty == false || attachment?.isEmpty == false else { throw CocoaError(.fileReadCorruptFile) }
        return Reference(uploadID: id, attachmentID: attachment, path: path, size: photo.size, mediaOnly: begin["media_only"] as? Bool)
    }

    package struct NeedsPlacement: Error { package let references: [Reference]
        package init(references: [Reference]) {
            self.references = references
        }
    }
    package struct NeedsEncoding: Error { package let index: Int; package let bytes: Data
        package init(index: Int, bytes: Data) {
            self.index = index
            self.bytes = bytes
        }
    }

    package mutating func reindex() {
        var slot = 0
        for index in photos.indices where photos[index].retained == nil {
            photos[index].begin = slot
            slot = photos[index].finish + 1
        }
    }

    package static func filename(shareID: String, index: Int) throws -> String {
        // UUIDv7's tail is random; its timestamp prefix repeats for nearby shares.
        // Admit only hex digits so the generated name cannot become a path.
        let tail = String(shareID.suffix(8))
        guard tail.utf8.count == 8,
              tail.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              (0..<SharePhoto.maximumCount).contains(index) else { throw CocoaError(.fileReadInvalidFileName) }
        return "Shared photo \(tail)-\(index + 1).jpg"
    }

    private func call(_ method: String, params: [String: any Sendable], payload: Data? = nil) throws -> FedShareUploadCall {
        try FedShareUploadCall(module: route.module,
            head: FedJSONObject(jsonData: FedManagementCallBody.encode(method: method, workerParams: params)), payload: payload)
    }

    package static func reply(_ data: Data?) throws -> [String: Any] {
        guard let data, let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CocoaError(.fileReadCorruptFile)
        }
        if let code = object["code"] as? String { throw Refusal(code: code) }
        if let error = object["error"] as? [String: Any], let code = error["code"] as? String { throw Refusal(code: code) }
        return object["result"] as? [String: Any] ?? object
    }

    package struct Refusal: Error { package let code: String
        package init(code: String) {
            self.code = code
        }
    }

    package init(id: String, route: ShareTargets.Route, caller: ShareCaller, chunkBytes: Int, photos: [Attachment], requestsPrompt: Bool? = nil, clientMessageID: String? = nil, placement: [Reference]? = nil) {
        self.id = id
        self.route = route
        self.caller = caller
        self.chunkBytes = chunkBytes
        self.photos = photos
        self.requestsPrompt = requestsPrompt
        self.clientMessageID = clientMessageID
        self.placement = placement
    }
}

extension ShareSender {
    package static func live(
        root: URL, connectionLog: ConnectionLog? = nil, computerNames: [String: String] = [:],
        keyStore: any FedPrivateKeyStore = FedKeychainPrivateKeyStore()
    ) -> ShareSender? {
        guard let policy = try? FedHelloPolicy(deviceName: "Phone") else { return nil }
        let ledger = FedShareLedger(directoryURL: root)
        let client = FedShareClient(keyStore: keyStore, ledger: ledger,
                                    helloPolicy: policy, dialPolicy: PhoneDialPolicy.live)
        return ShareSender(root: root, ledger: ledger, directory: FedShareDirectory(directoryURL: root),
            session: { requests, entry in
                try await logAttempt(.send, log: connectionLog, name: computerNames[HexEncoding.encode(entry.publicKey)], entry: entry) {
                    let report = try await client.send(requests, to: entry)
                    let result = sendLogCause(notSupportedByComputer: report.notSupportedByComputer,
                                              outcomes: report.calls.map(\.outcome), byeCode: report.byeCode)
                    return (report.calls.map(ShareCallAnswer.init), result)
                }
            },
            uploadSession: { id, entry, member in
                try await logAttempt(.uploadSend, log: connectionLog, name: computerNames[HexEncoding.encode(entry.publicKey)], entry: entry) {
                    let report = try await client.sendUpload(id: id, to: entry, member: member)
                    let result: ConnectionLog.Cause
                    if report.upload.visibleSent { result = .success }
                    else if report.upload.abandoned { result = .uploadAbandoned }
                    else if report.upload.members.allSatisfy({ $0.shareID == nil }) { result = .noSession }
                    else if report.calls.last?.outcome.kind == "error" { result = .refused }
                    else { result = .deferred }
                    return (report, result)
                }
            }, connectionLog: connectionLog, computerNames: computerNames)
    }

    package static func sendLogCause(
        notSupportedByComputer: Bool, outcomes: [FedShareOutcome], byeCode: String?
    ) -> ConnectionLog.Cause {
        if notSupportedByComputer { return .unsupported }
        if outcomes.contains(where: { $0.disposition == .sent && $0.kind != nil && $0.kind != "error" }) {
            return .success
        }
        if outcomes.contains(where: { $0.disposition == .refused || $0.kind == "error" }) { return .refused }
        // The normal close ends the session without saying whether a call got a reply.
        if let byeCode, byeCode != FedShareByeCode.done.rawValue { return .refused }
        return .noReply
    }

    // The SDK keeps socket opens private. These times cover the public send
    // call; the offered routes do not claim that a socket was opened to each.
    private static func logAttempt<T>(
        _ stage: ConnectionLog.ShareStage, log: ConnectionLog?, name: String?, entry: FedShareDirectoryEntry,
        _ send: () async throws -> (T, ConnectionLog.Cause)
    ) async throws -> T {
        guard let log else { return try await send().0 }
        var offered: [ConnectionLog.Kind] = []
        if !entry.lanCandidates.isEmpty { offered.append(.lan) }
        if !entry.publicCandidates.isEmpty { offered.append(.public) }
        let start = DispatchTime.now()
        var result: ConnectionLog.Cause = .failed
        log.record(.share(stage, edge: .start, computer: name, offered: offered))
        defer {
            log.record(.share(stage, edge: .end, computer: name, offered: offered,
                              milliseconds: ConnectionLog.milliseconds(since: start), result: result))
        }
        do {
            let (value, cause) = try await send()
            result = cause
            return value
        } catch {
            result = ConnectionLog.Cause(error)
            throw error
        }
    }

    /// Never puts a member id into the ordinary send path, including when the
    /// app resumes an upload after the share extension has exited.
    package func resumeUpload(_ pending: SharePending, depth: Int = 0) async throws -> ShareSendResult {
        guard depth < 8 else { return .willSend }
        guard let upload = pending.upload else { return .willSend }
        if let record = try await ledger.upload(id: upload.id) {
            if let code = Self.promptRefusal(record.members[record.visibleMember].outcomeBody) {
                return try await recoverPrompt(pending, record: record, code: code, depth: depth)
            }
            if record.visibleSent { return await resolveUpload(pending, result: .sent) }
            if record.abandoned { return try await handOffUpload(pending, reason: .uploadAbandoned) }
            if let created = record.createdAtMs,
               now().timeIntervalSince1970 * 1_000 > Double(created) + Double(FedShareLedger.uploadResendHorizonMilliseconds) {
                // SubcFed no longer retains replay payloads past this horizon.
                // The original photo copies still allow a safe app hand-off.
                try await ledger.abandonUpload(id: upload.id)
                return try await handOffUpload(pending, reason: .expired)
            }
        } else {
            // Missing ledger evidence cannot authorize a fresh upload or outbox send.
            return .mayHaveArrived
        }
        guard let uploadSession, let key = HexEncoding.decode(pending.item.target.computer),
              let computer = await ShareStoreWork.run({ try? directory.entry(forComputerKey: key) }) else { return .willSend }
        do {
            let report = try await uploadSession(upload.id, computer) { index, record in
                try upload.member(index, record: record, item: pending.item, root: root)
            }
            if let code = Self.promptRefusal(report.upload.members[report.upload.visibleMember].outcomeBody) {
                return try await recoverPrompt(pending, record: report.upload, code: code, depth: depth)
            }
            if report.upload.visibleSent { return await resolveUpload(pending, result: .sent) }
            if report.upload.abandoned { return try await handOffUpload(pending, reason: .uploadAbandoned) }
            if report.upload.members.allSatisfy({ $0.shareID == nil }) {
                // No direct connection admitted a member. The app can use its
                // ordinary connection, including relay, after abandonment.
                try await ledger.abandonUpload(id: upload.id)
                return try await handOffUpload(pending, reason: .noSession)
            }
            if let code = report.calls.last?.outcome.code {
                if Self.uploadHandOffCodes.contains(code) {
                    try await ledger.abandonUpload(id: upload.id)
                    return try await handOffUpload(pending, reason: .refused)
                }
                if report.calls.last?.outcome.disposition == .sent {
                    // Module errors are sent outcomes in the share protocol, but
                    // they do not supply the prerequisites for a visible message.
                    try await ledger.abandonUpload(id: upload.id)
                    return await resolveUpload(pending, result: .refused)
                }
            }
            return .willSend
        } catch is CancellationError {
            return .willSend
        } catch let request as SharePhotoUpload.NeedsPlacement {
            var replacement = upload
            replacement.placement = request.references
            return try await replaceUpload(pending, with: replacement, depth: depth)
        } catch let request as SharePhotoUpload.NeedsEncoding {
            var replacement = upload
            if let record = try await ledger.upload(id: upload.id) {
                for index in replacement.photos.indices where index != request.index {
                    replacement.photos[index].retained = try? upload.reference(upload.photos[index], record: record)
                }
            }
            let source = SharePhoto(file: pending.id + "-prompt-" + UUID().uuidString + ".jpg")
            try ShareFolder.writeDurably(request.bytes, to: source.url(in: root))
            replacement.photos[request.index].source = source
            replacement.photos[request.index].size = request.bytes.count
            replacement.photos[request.index].digest = SHA256.hash(data: request.bytes).map { String(format: "%02x", $0) }.joined()
            replacement.photos[request.index].chunks = (request.bytes.count + replacement.chunkBytes - 1) / replacement.chunkBytes
            replacement.photos[request.index].promptEncoded = true
            replacement.reindex()
            return try await replaceUpload(pending, with: replacement, depth: depth, discardingPhoto: request.index)
        } catch let error as SharePhotoUpload.Refusal {
            if Self.promptRecoveryCodes.contains(error.code), let record = try await ledger.upload(id: upload.id) {
                return try await recoverPrompt(pending, record: record, code: error.code, depth: depth)
            }
            try await ledger.abandonUpload(id: upload.id)
            if Self.uploadHandOffCodes.contains(error.code) { return try await handOffUpload(pending, reason: .refused) }
            return await resolveUpload(pending, result: .refused)
        } catch let error as FedFramedCallError {
            switch error {
            case .payloadNotAccepted, .payloadTooLarge:
                try await ledger.abandonUpload(id: upload.id)
                return try await handOffUpload(pending, reason: .refused)
            default: return .willSend
            }
        }
    }

    private static let promptPlacementCodes: Set<String> = ["media_unsupported", "media_too_large", "files_need_text"]
    private static let promptRecoveryCodes = promptPlacementCodes.union([
        "upload_expired", "upload_sent", "upload_not_finished",
        "upload_not_for_prompt", "upload_not_yours", "upload_gone",
    ])

    private static func promptRefusal(_ body: Data?) -> String? {
        guard let body else { return nil }
        do { _ = try SharePhotoUpload.reply(body); return nil }
        catch let error as SharePhotoUpload.Refusal { return promptRecoveryCodes.contains(error.code) ? error.code : nil }
        catch { return nil }
    }

    private func recoverPrompt(_ pending: SharePending, record: FedShareUploadRecord, code: String, depth: Int) async throws -> ShareSendResult {
        guard var replacement = pending.upload else { return .willSend }
        let references = try replacement.references(record)
        // A module admission refusal is final even though share-v1 records the
        // completed call as sent. Never replay that member or reuse its message id.
        replacement.clientMessageID = FedShareCodec.mintShareID()
        if Self.promptPlacementCodes.contains(code), replacement.placement == nil {
            replacement.placement = references
        } else {
            let wireID = replacement.clientMessageID
            replacement = try SharePhotoUpload.prepare(item: pending.item, caller: replacement.caller, limit: replacement.chunkBytes, root: root)
            replacement.clientMessageID = wireID
            replacement.requestsPrompt = code == "upload_expired"
            for index in replacement.photos.indices {
                replacement.photos[index].retained = references[index].path != nil ? references[index] : nil
            }
            replacement.reindex()
        }
        return try await replaceUpload(pending, with: replacement, depth: depth)
    }

    private func replaceUpload(_ pending: SharePending, with plan: SharePhotoUpload, depth: Int, discardingPhoto: Int? = nil) async throws -> ShareSendResult {
        // The share sheet and the app can both see the same refusal. Each would
        // send the message under a new id of its own, and it would arrive
        // twice. So only the one that still finds the refused upload in the
        // record replaces it, in the same step.
        // The pending record points at the new ledger before any new dispatch.
        // Old sent members stay settled. Abandoning an old upload whose visible
        // member has not started prevents it from dispatching that message later.
        let replaced = try await ShareStoreWork.runThrowing {
            try ledger.withLedgerLock { transaction -> SharePending? in
                guard let old = pending.upload, try SharePending.isCurrent(old.id, of: pending.id, in: root) else { return nil }
                var updated = pending, plan = plan
                plan.id = try transaction.createUpload(memberCount: plan.memberCount).id
                updated.upload = plan
                try updated.save(to: root)
                return updated
            }
        }
        guard let updated = replaced else { return .willSend }
        if let old = pending.upload, let record = try await ledger.upload(id: old.id), !record.visibleSent {
            try await ledger.abandonUpload(id: old.id)
            if let discardingPhoto,
               let reply = try? SharePhotoUpload.reply(record.members[old.photos[discardingPhoto].begin].outcomeBody),
               let uploadID = reply["upload_id"] as? String, !uploadID.isEmpty {
                await abortReplacedPhoto(uploadID, module: old.route.module, computer: pending.item.target.computer)
            }
        }
        return try await resumeUpload(updated, depth: depth + 1)
    }

    private func abortReplacedPhoto(_ uploadID: String, module: String, computer: String) async {
        // Only the photo re-encoded before its first chunk is discarded. Other
        // photos and placement retries can still use their completed uploads.
        guard let key = HexEncoding.decode(computer),
              let entry = await ShareStoreWork.run({ try? directory.entry(forComputerKey: key) }),
              let body = try? FedManagementCallBody.encode(method: "upload.abort", workerParams: ["upload_id": uploadID]),
              let request = try? FedShareRequest(shareID: FedShareCodec.mintShareID(), module: module, body: body) else { return }
        let cleanup = Task { try await session([request], entry) }
        // Cleanup is best effort: a failed or unresponsive abort must leave time
        // for the replacement send. The unused upload will otherwise expire.
        _ = await Self.within(.seconds(1), cleanup)
        cleanup.cancel()
    }

    private static let uploadHandOffCodes: Set<String> = [
        "session_unknown", "session_not_found", "not_found", "runner_unavailable", "runner_refused",
        "route_refused", "route_changed", "session_moved", "harness_mismatch",
        "fed_unknown_module", "fed_not_exposed", "fed_target_unavailable",
        "fed_payload_not_accepted", "fed_payload_too_large",
    ]

    private func handOffUpload(_ pending: SharePending, reason: ConnectionLog.Cause) async throws -> ShareSendResult {
        guard let upload = pending.upload, try await ledger.upload(id: upload.id)?.abandoned == true else { return .willSend }
        // The root share id has never been a member. Successful abandonment
        // permanently disables retries and outbox moves for every member id
        // before the root share id can move to the outbox.
        return try await ShareStoreWork.runThrowing {
            do {
                guard try ShareHandOff.moveToInbox(pending.item, claim: nil, ledger: ledger, root: root, upload: upload.id) else { return .mayHaveArrived }
            } catch is ShareHandOff.Superseded { return .willSend }
            logShare(.handToApp, computer: pending.item.target.computer, result: reason)
            SharePending.remove(id: pending.id, from: root)
            return .willSend
        }
    }

    private func resolveUpload(_ pending: SharePending, result: ShareSendResult) async -> ShareSendResult {
        if result == .sent, let upload = pending.upload, let record = try? await ledger.upload(id: upload.id) {
            let references = try? upload.references(record)
            guard record.members[record.visibleMember].outcome?.disposition == .sent else {
                // It left, and nobody knows whether it arrived. The app's outbox
                // finds out, and needs everything as it was sent for that.
                var uncertain = pending
                uncertain.state = .mayHaveArrived
                uncertain.given = references
                return (try? uncertain.save(to: root)) == nil ? .willSend : result
            }
            let files = pending.item.files ?? []
            // A photo that went into the project travels as a path under an id of its own, and still shows as a photo.
            if !files.isEmpty || upload.placement != nil || upload.clientMessageID != nil
                || references?.contains(where: { $0.attachmentID != nil }) == true {
                // The app still needs the photo copies for the row in the chat,
                // but only the names, types and sizes of the project files.
                var item = pending.item
                item.files = nil
                let delivered = ShareDeliveredPhotos(item: item, clientMessageID: upload.wireMessageID(for: item),
                                                     files: files.map { .init(name: $0.name, mime: $0.mime, byteCount: $0.byteCount) })
                guard (try? delivered.save(to: root)) != nil else { return .willSend }
                SharePending.remove(id: pending.id, from: root)
                ShareFile.remove(share: pending.id, root: root)
                return result
            }
        }
        return await ShareStoreWork.run {
            SharePending.remove(id: pending.id, from: root)
            SharePhoto.remove(share: pending.id, root: root)
            ShareFile.remove(share: pending.id, root: root)
            return result
        }
    }
}
