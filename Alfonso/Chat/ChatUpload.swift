import CoreFoundation
import Foundation
import SubcFed

/// Upload recovery and wording use the refusal code and structured cause, never the reply's prose.
struct ChatUploadRefusal: Error, Equatable, LocalizedError, Sendable {
    static let retryableCodes: Set<String> = [
        "upload_expired", "upload_unknown", "checksum_mismatch", "chunk_mismatch", "offset_gap",
    ]
    let code: String
    var routeHint: ManagementRouteHint? = nil
    var cause: String? = nil
    /// The folder that a refusal names.
    var path: String? = nil
    var placementRetry: ChatUpload.PlacementRetry? = nil
    var waitingForPlacementProvider = false
    /// The project's folder isn't there any more. Nothing was uploaded.
    var isFolderMissing: Bool { code == "destination_unsafe" && cause == "project_folder_missing" }
    var isFolderPermissionRefusal: Bool { code == "destination_unsafe" && cause == "not_permitted" }

    static var folderPermissionRefusal: Self { .init(code: "destination_unsafe", cause: "not_permitted") }

    var errorDescription: String? {
        errorDescription(computerName: nil)
    }

    func errorDescription(computerName: String?) -> String? {
        let computer = computerName ?? "The computer"
        switch code {
        case "upload_expired", "upload_unknown": return "The upload is no longer available. Try sending it again."
        case "upload_too_large": return "\(computer) refused the file as too large."
        case "disk_floor": return "\(computer) needs more free space before it can take this file."
        case "checksum_mismatch", "chunk_mismatch": return "The file did not arrive intact. Try sending it again."
        case "offset_gap": return "Some of the file has not arrived. Try sending it again."
        case "destination_unsafe" where cause == "not_permitted":
            return "\(computer) can't write to this project's folder. Check the folder permissions and privacy settings on that computer, then send again."
        case "destination_unsafe" where cause == "project_folder_changed":
            return "This chat's project folder changed during the upload. Edit the message and send it again to use the new folder."
        case "destination_unsafe" where isFolderMissing:
            return "This project's folder isn't there any more on \(computerName ?? "the computer"). Put it back, then send again."
        case "destination_unsafe": return "\(computer) cannot safely save this file."
        case "session_on_other_machine": return "This conversation is on another computer."
        case "upload_not_yours": return "\(computer) refused this upload because it belongs to another device."
        case "session_unknown": return "\(computer) cannot find this conversation."
        default: return "\(computer) refused the upload."
        }
    }
}

/// Upload ids and the enqueue-started proof are journalled here. The outbox owns
/// the file bytes. A new process asks the host for its durable prefix instead of
/// trusting an offset saved before a connection broke.
actor ChatUploadStore {
    struct ReencodedPhoto: Codable, Sendable {
        let byteCount: Int
        let sha256: String
    }

    struct Entry: Codable, Sendable {
        let id: String
        var expiresAt: Date
        var placementChecksFolder: Bool? = nil
        var destination: String? = nil
        var mediaOnly: Bool? = nil
        var attachmentID: String? = nil
        var path: String? = nil
        var placed: Bool? = nil
        // Read only from upload journals written by older builds, which kept a
        // photo's bytes in the journal itself instead of in a file beside it.
        var bytes: Data? = nil
        var reencoded: ReencodedPhoto? = nil
        var mime: String? = nil
        var filename: String? = nil
    }
    private struct MessagePhase: Codable {
        let enqueueStarted: Bool
        let expiresAt: Date
        var clientMessageID: String? = nil
        var recovery: String? = nil
    }

    static var shared: ChatUploadStore { AppStores.current.chatUploads }
    let root: URL

    init(root: URL) { self.root = root }

    private func messageFile(computer: String?, session: String, message: String) throws -> URL {
        let key = try JSONEncoder().encode([computer ?? "", session, message])
        return root.appendingPathComponent("message-" + AttachmentUploadPlan.digestHex(of: key) + ".json")
    }

    /// This proof is written before uploading and advanced durably before enqueue.
    /// It lets the outbox resume an interrupted upload without claiming that a
    /// message whose enqueue already started was never dispatched.
    func preparing(computer: String?, session: String, message: String, now: Date = Date()) throws {
        let url = try messageFile(computer: computer, session: session, message: message)
        if let data = try? Data(contentsOf: url),
           (try? JSONDecoder().decode(MessagePhase.self, from: data)) != nil { return }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try ShareFolder.writeDurably(JSONEncoder().encode(MessagePhase(
            enqueueStarted: false, expiresAt: now.addingTimeInterval(24 * 60 * 60))), to: url)
    }

    func enqueueStarting(computer: String?, session: String, message: String, now: Date = Date()) throws {
        let url = try messageFile(computer: computer, session: session, message: message)
        let held = try? JSONDecoder().decode(MessagePhase.self, from: Data(contentsOf: url))
        try ShareFolder.writeDurably(JSONEncoder().encode(MessagePhase(
            enqueueStarted: true, expiresAt: now.addingTimeInterval(24 * 60 * 60),
            clientMessageID: held?.clientMessageID, recovery: held?.recovery)), to: url)
    }

    func sendState(computer: String?, session: String, message: String) throws -> (id: String, recovery: String?) {
        let url = try messageFile(computer: computer, session: session, message: message)
        let held = try? JSONDecoder().decode(MessagePhase.self, from: Data(contentsOf: url))
        return (held?.clientMessageID ?? message, held?.recovery)
    }

    /// Only a definite admission refusal can rotate the id. Persist the new id
    /// before placing or replacing files, so a crash cannot replay the refused call.
    func recover(computer: String?, session: String, message: String, recovery: String, now: Date = Date()) throws {
        let url = try messageFile(computer: computer, session: session, message: message)
        try ShareFolder.writeDurably(JSONEncoder().encode(MessagePhase(
            enqueueStarted: false, expiresAt: now.addingTimeInterval(24 * 60 * 60),
            clientMessageID: UUID().uuidString, recovery: recovery)), to: url)
    }

    func isPreparing(computer: String?, session: String, message: String, now: Date = Date()) throws -> Bool {
        let url = try messageFile(computer: computer, session: session, message: message)
        guard let data = try? Data(contentsOf: url) else { return false }
        let phase = try JSONDecoder().decode(MessagePhase.self, from: data)
        return !phase.enqueueStarted && phase.expiresAt > now
    }

    private func file(_ key: String) -> URL {
        root.appendingPathComponent(AttachmentUploadPlan.digestHex(of: Data(key.utf8)) + ".json")
    }

    func entry(_ key: String, now: Date) throws -> Entry? {
        let url = file(key)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let entry = try JSONDecoder().decode(Entry.self, from: Data(contentsOf: url))
        guard entry.expiresAt > now || entry.attachmentID != nil || entry.path != nil else {
            try FileManager.default.removeItem(at: url)
            return nil
        }
        return entry
    }

    func save(_ entry: Entry, key: String) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try JSONEncoder().encode(entry).write(to: file(key), options: .atomic)
    }

    func remove(_ key: String) throws {
        let url = file(key)
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
    }

    private func photoURL(key: String, beside original: ChatAttachmentFile?) -> URL {
        let digest = AttachmentUploadPlan.digestHex(of: Data(key.utf8))
        return (original?.url.deletingLastPathComponent() ?? root).appendingPathComponent("prompt-\(digest).bin")
    }

    func writeReencodedPhoto(_ bytes: Data, key: String, beside original: ChatAttachmentFile?) throws -> ChatAttachmentFile {
        let url = photoURL(key: key, beside: original)
        let directory = url.deletingLastPathComponent()
        if original == nil { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
        try ChatAttachmentFile.checkSpace(for: bytes.count, in: directory)
        try bytes.write(to: url, options: .atomic)
        return try ChatAttachmentFile.measure(url)
    }

    func reencodedPhoto(_ record: ReencodedPhoto, key: String, beside original: ChatAttachmentFile?) -> ChatAttachmentFile {
        ChatAttachmentFile(url: photoURL(key: key, beside: original), byteCount: record.byteCount, sha256: record.sha256)
    }
}

struct AttachmentUploadProgress: Equatable, Sendable {
    let uploadID: String
    let acknowledgedBytes: Int
    let totalBytes: Int

    var fraction: Double { Double(acknowledgedBytes) / Double(max(1, totalBytes)) }
    var accessibilityValue: String { "Uploading, \(Int((fraction * 100).rounded())) percent" }
    var byteLabel: String {
        String(format: "%.1f of %.1f MB", Double(acknowledgedBytes) / 1_000_000, Double(totalBytes) / 1_000_000)
    }
}

struct ChatUpload {
    struct PlacementRetry: Codable, Equatable, Sendable {
        enum Operation: Codable, Equatable, Sendable {
            case finish(size: Int)
            case place
        }

        let key: String
        let uploadID: String
        let expiresAt: Date
        let operation: Operation
    }

    // The observer follows the outbox's send, including a new upload after
    // the computer refuses to use the first one. Other uploads have no observer.
    @TaskLocal static var reportProgress: (@Sendable (Int, AttachmentUploadProgress?) async -> Void)?
    @TaskLocal static var placementRetry: PlacementRetry?

    private static func stricter(_ catalog: Int?, _ upload: Int?) -> Int? {
        switch (catalog, upload) {
        case let (left?, right?): min(left, right)
        case let (left?, nil): left
        case let (nil, right?): right
        case (nil, nil): nil
        }
    }

    static let pieceBytes = 1_048_576
    let client: any ManagementClient
    var store: ChatUploadStore = .shared
    var now: @Sendable () -> Date = { Date() }

    /// Folder uploads retain the same text format on servers without prompt uploads.
    static func messageText(_ typedText: String, uploadedPaths: [String]) -> String {
        ShareUploadText.messageText(typedText, uploadedPaths: uploadedPaths)
    }

    func upload(_ attachment: MessageAttachment, session: String, harness: String?, messageID: String?, index: Int) async throws -> String {
        let result = try await prepare(attachment, session: session, harness: harness,
                                       messageID: messageID, index: index, prompt: false)
        guard let path = result.path else { throw malformed() }
        return path
    }

    func key(_ attachment: MessageAttachment, session: String, harness: String, messageID: String, index: Int) throws -> String {
        try key(attachment, session: session, harness: harness, messageID: messageID, index: index,
                digest: attachment.sha256)
    }

    private func key(_ attachment: MessageAttachment, session: String, harness: String, messageID: String,
                     index: Int, digest: String) throws -> String {
        try String(decoding: JSONEncoder().encode([
            client.computerID ?? "", harness, session, messageID,
            String(index), attachment.filename, attachment.mime, digest,
        ]), as: UTF8.self)
    }

    func prepare(_ attachment: MessageAttachment, session: String, harness: String?, messageID: String?, index: Int,
                 prompt: Bool) async throws -> ChatUploadStore.Entry {
        guard let harness, !harness.isEmpty else { throw UndispatchedCallError(SessionRoutePending()) }
        // Include the route's computer and stable outbox identity. Identical files
        // in two messages must not accidentally share an upload session.
        let digest = attachment.sha256
        let key = try key(attachment, session: session, harness: harness, messageID: messageID ?? UUID().uuidString,
                          index: index, digest: digest)
        let initialPiece = min(Self.pieceBytes, try await client.uploadPayloadLimit())
        guard initialPiece > 0 else { throw malformed() }
        var entry: ChatUploadStore.Entry
        var transformed: ChatAttachmentFile?
        let held = try await store.entry(key, now: now())
        if let held {
            entry = held
        } else {
            var reply = try await begin(session: session, harness: harness, name: attachment.filename,
                mime: attachment.mime, size: attachment.byteCount, sha256: digest, prompt: prompt)
            var mime = attachment.mime
            var filename = attachment.filename
            if reply["destination"] as? String == "prompt", attachment.isChatPhoto {
                let limits = await ChatAttachmentLimitsStore.shared.limits(
                    computer: client.computerID, session: session, harness: harness)
                let encoded = try PromptPhotoEncoding.encode(
                    attachment,
                    maxBytes: Self.stricter(limits.imageBytes, reply["max_image_bytes"] as? Int),
                    maxDimension: Self.stricter(limits.imageLongEdgePx, reply["max_image_dimension"] as? Int))
                if encoded.mime != attachment.mime || encoded.byteCount != attachment.byteCount
                    || (encoded.file == nil && encoded.data != attachment.data) {
                    guard let id = reply["upload_id"] as? String else { throw malformed() }
                    let photo = try await store.writeReencodedPhoto(encoded.data, key: key, beside: attachment.file)
                    transformed = photo
                    _ = try await abort(id: id)
                    reply = try await begin(session: session, harness: harness, name: encoded.filename,
                        mime: encoded.mime, size: photo.byteCount, sha256: photo.sha256, prompt: prompt)
                    mime = encoded.mime
                    filename = encoded.filename
                }
            }
            guard let id = reply["upload_id"] as? String, !id.isEmpty,
                  let expires = reply["expires_at"] as? Double,
                  let chunk = reply["chunk_bytes"] as? Int, chunk > 0 else { throw malformed() }
            entry = .init(id: id, expiresAt: min(Date(timeIntervalSince1970: expires / 1_000),
                                                now().addingTimeInterval(24 * 60 * 60)))
            if let flag = reply["placement_checks_folder"] as? NSNumber, CFGetTypeID(flag) == CFBooleanGetTypeID() {
                entry.placementChecksFolder = flag.boolValue
            }
            entry.destination = reply["destination"] as? String
            entry.mediaOnly = reply["media_only"] as? Bool
            entry.reencoded = transformed.map { .init(byteCount: $0.byteCount, sha256: $0.sha256) }
            entry.mime = mime
            entry.filename = filename
            try await store.save(entry, key: key)
        }
        // A completed upload is a durable reference, not another transfer. Even
        // after expiry, send it first: the server checks message dedupe before files.
        if entry.attachmentID != nil || entry.path != nil {
            await Self.reportProgress?(index, nil)
            return entry
        }
        if let bytes = entry.bytes {
            let photo = try await store.writeReencodedPhoto(bytes, key: key, beside: attachment.file)
            transformed = photo
            entry.reencoded = .init(byteCount: photo.byteCount, sha256: photo.sha256)
            entry.bytes = nil
            try await store.save(entry, key: key)
        } else if transformed == nil, let reencoded = entry.reencoded {
            transformed = await store.reencodedPhoto(reencoded, key: key, beside: attachment.file)
        }
        let size = transformed?.byteCount ?? attachment.byteCount
        let uploadID = entry.id
        let report = Self.reportProgress
        let acknowledge: @Sendable (Int, Int) async -> Void = { committed, piece in
            guard (0...size).contains(committed) else { return }
            if size > piece || (committed > 0 && committed < size) {
                await report?(index, AttachmentUploadProgress(
                    uploadID: uploadID, acknowledgedBytes: committed, totalBytes: size))
            }
        }
        do {
            // A previous attempt may have written bytes without getting a reply;
            // read the committed prefix before sending any more of that upload.
            var committed = held != nil ? try await prefix(uploadID, size: size) : 0
            await acknowledge(committed, initialPiece)
            if committed == 0 && size <= initialPiece { await report?(index, nil) }
            // Wait for confirmation before advancing the offset or reading the next chunk.
            while committed < size {
                try Task.checkCancellation()
                let piece = min(Self.pieceBytes, try await client.uploadPayloadLimit())
                guard piece > 0 else { throw malformed() }
                let start = committed
                let end = min(size, start + piece)
                let bytes = try transformed?.read(offset: start, count: end - start)
                    ?? attachment.piece(offset: start, count: end - start)
                let confirmed = try await sendChunk(uploadID, offset: start, bytes: bytes)
                committed = (end...size).contains(confirmed ?? -1) ? end : try await prefix(uploadID, size: size)
                await acknowledge(committed, piece)
                guard committed > start else { throw ChatUploadRefusal(code: "offset_gap") }
            }
            try Task.checkCancellation()
            entry = try await finish(entry, key: key, size: size)
            await report?(index, nil)
            return entry
        } catch let refusal as ChatUploadRefusal {
            if ["upload_expired", "upload_unknown", "checksum_mismatch", "chunk_mismatch"].contains(refusal.code) {
                try await store.remove(key)
            }
            throw refusal
        }
    }

    private func finish(_ entry: ChatUploadStore.Entry, key: String, size: Int) async throws -> ChatUploadStore.Entry {
        let reply = try await placementRequest(.finish(size: size), entry: entry, key: key)
        guard reply["size"] as? Int == size else { throw malformed() }
        var finished = entry
        if entry.destination == "prompt" {
            guard let id = reply["attachment_id"] as? String, !id.isEmpty else { throw malformed() }
            finished.attachmentID = id
            if let expires = reply["expires_at"] as? Double {
                finished.expiresAt = min(Date(timeIntervalSince1970: expires / 1_000), now().addingTimeInterval(24 * 60 * 60))
            }
        } else {
            guard let path = reply["path"] as? String, !path.isEmpty else { throw malformed() }
            finished.path = path
        }
        try await store.save(finished, key: key)
        return finished
    }

    private func sendChunk(_ id: String, offset: Int, bytes: Data) async throws -> Int? {
        do {
            let reply = try await request(.uploadChunk, params: ["upload_id": id, "offset": offset], payload: bytes)
            return reply["committed"] as? Int
        } catch let refusal as ChatUploadRefusal where refusal.code == "offset_gap" {
            return nil
        }
    }

    func abort(id: String) async throws -> Bool {
        let reply = try await request(.uploadAbort, params: ["upload_id": id])
        guard let aborted = reply["aborted"] as? Bool else { throw malformed() }
        return aborted
    }

    func begin(session: String, harness: String, name: String, mime: String, size: Int, sha256: String, prompt: Bool = false) async throws -> [String: Any] {
        guard !harness.isEmpty else { throw UndispatchedCallError(SessionRoutePending()) }
        var params: [String: any Sendable] = [
            "session": session, "harness": harness, "name": name, "mime": mime,
            "size": size, "sha256": sha256,
        ]
        if prompt { params["prompt"] = true }
        return try await request(.uploadBegin, params: params)
    }

    func place(_ entry: ChatUploadStore.Entry, key: String) async throws -> ChatUploadStore.Entry {
        if entry.path != nil { return entry }
        let reply = try await placementRequest(.place, entry: entry, key: key)
        guard let path = reply["path"] as? String, !path.isEmpty, reply["size"] as? Int != nil else { throw malformed() }
        var placed = entry
        placed.path = path
        placed.placed = true
        try await store.save(placed, key: key)
        return placed
    }

    private func placementRequest(_ operation: PlacementRetry.Operation, entry: ChatUploadStore.Entry, key: String) async throws -> [String: Any] {
        let method: FedOperation = switch operation {
        case .finish: .uploadFinish
        case .place: .uploadPlace
        }
        do {
            return try await request(method, params: ["upload_id": entry.id])
        } catch var refusal as ChatUploadRefusal where refusal.isFolderPermissionRefusal {
            if entry.placementChecksFolder == true, entry.expiresAt > now() {
                refusal.placementRetry = .init(key: key, uploadID: entry.id, expiresAt: entry.expiresAt, operation: operation)
            }
            throw refusal
        } catch var refusal as ChatUploadRefusal where refusal.code == "provider_unavailable" {
            refusal.waitingForPlacementProvider = true
            throw refusal
        }
    }

    func retryPlacement(_ retry: PlacementRetry, matching keys: Set<String>) async throws {
        guard keys.contains(retry.key), let entry = try await store.entry(retry.key, now: now()),
              entry.id == retry.uploadID, entry.placementChecksFolder == true else {
            throw ChatUploadRefusal.folderPermissionRefusal
        }
        // A previous try may have placed the file before the message could be enqueued.
        if entry.path != nil { return }
        if case .finish = retry.operation, entry.attachmentID != nil { return }
        guard min(entry.expiresAt, retry.expiresAt) > now() else { throw ChatUploadRefusal.folderPermissionRefusal }
        do {
            switch retry.operation {
            case let .finish(size): _ = try await finish(entry, key: retry.key, size: size)
            case .place: _ = try await place(entry, key: retry.key)
            }
        } catch let refusal as ChatUploadRefusal where Self.cannotRetryPlacementCodes.contains(refusal.code) {
            // The held upload is no longer usable. Only editing can start a fresh upload.
            throw ChatUploadRefusal.folderPermissionRefusal
        }
    }

    private static let cannotRetryPlacementCodes = Set(["upload_expired", "upload_unknown"])
        .union(ChatUploadRefusal.retryableCodes).union(PromptUploadSend.fileRefusals)

    private func prefix(_ id: String, size: Int) async throws -> Int {
        let reply = try await request(.uploadStatus, params: ["upload_id": id])
        guard let committed = reply["committed"] as? Int, (0...size).contains(committed) else { throw malformed() }
        return committed
    }

    func request(_ operation: FedOperation, params: [String: any Sendable], payload: Data? = nil) async throws -> [String: Any] {
        let data: Data
        do {
            data = try await client.uploadCall(method: operation.rawValue, params: params, payload: payload)
        } catch {
            if let refusal = error.unwrappingUndispatched as? ChatUploadRefusal { throw refusal }
            if let code = error.managementCode {
                var refusal = ChatUploadRefusal(code: code, routeHint: error.managementRouteHint)
                if case let .object(fields)? = error.managementDetail {
                    if case let .string(cause)? = fields["cause"] { refusal.cause = cause }
                    if case let .string(path)? = fields["path"] { refusal.path = path }
                }
                throw refusal
            }
            throw error
        }
        return try decode(data)
    }

    private func decode(_ data: Data) throws -> [String: Any] {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw malformed() }
        if let code = object["code"] as? String {
            let detail = object["detail"] as? [String: Any]
            throw ChatUploadRefusal(code: code, routeHint: ManagementRouteHint.decode(detail), cause: detail?["cause"] as? String,
                                    path: detail?["path"] as? String)
        }
        return object["result"] as? [String: Any] ?? object
    }

    private func malformed() -> ManagementCallError {
        ManagementCallError(message: "The computer returned an unreadable upload reply.")
    }
}
