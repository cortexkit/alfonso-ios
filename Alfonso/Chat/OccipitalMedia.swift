import Foundation
import CryptoKit
import ImageIO
import SubcFed

/// Reads immutable media by the digest carried on an Occipital page.
enum OccipitalMedia {
    static func isDigest(_ text: String) -> Bool {
        text.utf8.count == 64 && text.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    static let pieceBytes = 1_048_576
    static let refusalCodes: Set<String> = ["unknown_media", "media_not_image", "media_too_large_to_thumb", "unsupported"]

    static func params(harness: String, session: String, sha256: String, size: String, offset: Int = 0) -> [String: any Sendable] {
        var params: [String: any Sendable] = ["session": session, "harness": harness, "sha256": sha256, "size": size]
        if offset > 0 { params["offset"] = offset }
        return params
    }

    static func thumbnail(client: any ManagementClient, harness: String, session: String, sha256: String,
                          cache: OccipitalThumbnailStore = .shared) async throws -> TranscriptAttachmentThumbnailReply {
        try await cache.load(sha256: sha256) {
            try await readThumbnail(client: client, params: params(harness: harness, session: session, sha256: sha256, size: "thumb"))
        }
    }

    static func spokenThumbnail(client: any ManagementClient, session: String, artifact: String, messageID: String,
                                cache: OccipitalThumbnailStore = .shared) async throws -> TranscriptAttachmentThumbnailReply {
        try await cache.load(sha256: spokenThumbnailKey(client: client, session: session, artifact: artifact, messageID: messageID)) {
            try await readThumbnail(client: client, params: spokenThumbnailParams(session: session, artifact: artifact, messageID: messageID))
        }
    }

    /// What a computer said when asked for the small version of a sent picture.
    enum SpokenPictureReply: Equatable, Sendable {
        case small(TranscriptAttachmentThumbnail)
        /// There is no small version to be had, so the picture is its whole file.
        case onlyWholeFile
        /// The message doesn't send this file, which no later read changes.
        case unknown
        /// The computer couldn't be reached, or couldn't read the file just now.
        case askAgain
    }

    /// The small version of a picture a Fonso sent with a message. It shares
    /// its request and its place on disk with a sent video's still, but it
    /// tells the refusals apart: a video needs only to know that no still is
    /// coming, while a picture can still be drawn from its whole file.
    static func spokenPicture(client: any ManagementClient, session: String, artifact: String, messageID: String,
                              cache: OccipitalThumbnailStore = .shared) async -> SpokenPictureReply {
        do {
            let key = try spokenThumbnailKey(client: client, session: session, artifact: artifact, messageID: messageID)
            let reply = try await cache.load(sha256: key) {
                let result = try await request(client: client,
                    params: spokenThumbnailParams(session: session, artifact: artifact, messageID: messageID))
                guard let picture = decodeThumbnail(result) else { throw UnreadableThumbnail() }
                return .available(picture)
            }
            guard case .available(let picture) = reply else { return .onlyWholeFile }
            return .small(picture)
        } catch is UnreadableThumbnail {
            return .onlyWholeFile
        } catch {
            // The computer doesn't serve this read at all.
            if case .catalogTargetUnavailable? = error.unwrappingUndispatched as? FedFailure { return .onlyWholeFile }
            switch error.managementCode ?? (error as? Refusal)?.code {
            case nil, "provider_unavailable", "fed_target_unavailable", "fed_busy": return .askAgain
            case "unknown_media": return .unknown
            // An Occipital from before sent pictures had small versions refuses
            // each of them `media_not_image`. Any other refusal is final too,
            // and the whole file is what the app drew before it could ask.
            default: return .onlyWholeFile
            }
        }
    }

    private struct UnreadableThumbnail: Error {}

    private static func spokenThumbnailKey(client: any ManagementClient, session: String, artifact: String,
                                           messageID: String) throws -> String {
        // A successful thumbnail read for one row does not authorize another row's read.
        let address = try JSONEncoder().encode(["spoken-artifact", client.computerID ?? "", session, artifact, messageID])
        return AttachmentUploadPlan.digestHex(of: address)
    }

    private static func spokenThumbnailParams(session: String, artifact: String, messageID: String) -> [String: any Sendable] {
        ["session": session, "artifact": artifact, "messageId": messageID, "size": "thumb"]
    }

    private static func readThumbnail(client: any ManagementClient, params: [String: any Sendable]) async throws -> TranscriptAttachmentThumbnailReply {
        do {
            let result = try await request(client: client, params: params)
            let video = TranscriptVideoFacts.decode(result["video"])
            if let video, result["data"] == nil, result["mime"] == nil,
               result["width"] == nil, result["height"] == nil {
                return .videoWithoutFrame(video)
            }
            guard let thumbnail = decodeThumbnail(result, video: video) else { throw malformed() }
            return .available(thumbnail)
        } catch {
            if refusalCodes.contains(error.managementCode ?? "") || (error as? Refusal).map({ refusalCodes.contains($0.code) }) == true {
                return .unavailable(reason: .noThumbnail, detail: nil)
            }
            throw error
        }
    }

    private static func decodeThumbnail(_ result: [String: Any], video: TranscriptVideoFacts? = nil) -> TranscriptAttachmentThumbnail? {
        guard let encoded = result["data"] as? String, encoded.utf8.count <= 12 * 1_024 * 1_024,
              let bytes = Data(base64Encoded: encoded), !bytes.isEmpty,
              let mime = result["mime"] as? String, mime.hasPrefix("image/"),
              let width = result["width"] as? Int, let height = result["height"] as? Int,
              width > 0, height > 0, max(width, height) <= 1024,
              let geometry = imageSize(bytes), geometry.width == width, geometry.height == height
        else { return nil }
        return TranscriptAttachmentThumbnail(bytes: bytes, mime: mime, width: width, height: height, video: video)
    }

    static func full(client: any ManagementClient, harness: String, session: String, sha256: String) async throws -> TranscriptAttachmentFullReply {
        do {
            var bytes = Data()
            var mime: String?
            var size: Int?
            repeat {
                try Task.checkCancellation()
                let result = try await request(client: client, params: params(harness: harness, session: session, sha256: sha256, size: "full", offset: bytes.count))
                guard let total = result["size"] as? Int, total > 0, total <= 32 * 1_024 * 1_024,
                      result["offset"] as? Int == bytes.count,
                      let type = result["mime"] as? String, type.hasPrefix("image/"),
                      let encoded = result["data"] as? String, encoded.utf8.count <= (pieceBytes + 2) / 3 * 4,
                      let piece = Data(base64Encoded: encoded), !piece.isEmpty, piece.count <= pieceBytes,
                      bytes.count + piece.count <= total, size == nil || size == total,
                      mime == nil || mime == type
                else { throw malformed() }
                size = total
                mime = type
                bytes.append(piece)
            } while bytes.count < (size ?? 0)
            guard AttachmentUploadPlan.digestHex(of: bytes) == sha256,
                  let mime, let geometry = imageSize(bytes) else { throw malformed() }
            return .available(.init(bytes: bytes, mime: mime, width: geometry.width, height: geometry.height))
        } catch {
            let code = error.managementCode ?? (error as? Refusal)?.code ?? ""
            if refusalCodes.contains(code), let reason = TranscriptAttachmentFullUnavailableReason(rawValue: code) {
                return .unavailable(reason: reason, detail: nil)
            }
            throw error
        }
    }

    /// Downloads a video in bounded pieces and verifies it before handing the reader a file.
    static func videoFile(client: any ManagementClient, harness: String, session: String,
                          sha256: String, title: String, directory: URL) async throws -> ChatAttachmentFile {
        let suffix = (title as NSString).pathExtension.lowercased()
        let url = directory.appendingPathComponent(UUID().uuidString)
            .appendingPathExtension(["mov", "mp4", "m4v"].contains(suffix) ? suffix : "mp4")
        return try await withTaskCancellationHandler {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            guard FileManager.default.createFile(atPath: url.path, contents: nil) else { throw VideoReadError.invalidFile }
            var verified = false
            defer { if !verified { try? FileManager.default.removeItem(at: url) } }
            let handle = try FileHandle(forWritingTo: url)
            defer { try? handle.close() }

            var digest = SHA256()
            var offset = 0
            var size: Int?
            var mime: String?
            repeat {
                try Task.checkCancellation()
                let result = try await request(client: client, params: params(harness: harness, session: session,
                                                sha256: sha256, size: "full", offset: offset))
                try Task.checkCancellation()
                guard let total = result["size"] as? Int, total > 0, total <= ChatAttachmentFile.maximumBytes,
                      result["offset"] as? Int == offset,
                      let type = result["mime"] as? String, type.hasPrefix("video/"),
                      let encoded = result["data"] as? String, encoded.utf8.count <= (pieceBytes + 2) / 3 * 4,
                      let piece = Data(base64Encoded: encoded), !piece.isEmpty, piece.count <= pieceBytes,
                      offset + piece.count <= total, size == nil || size == total,
                      mime == nil || mime == type else { throw VideoReadError.invalidFile }
                size = total
                mime = type
                try handle.write(contentsOf: piece)
                digest.update(data: piece)
                offset += piece.count
            } while offset < (size ?? 0)
            guard digest.finalize().map({ String(format: "%02x", $0) }).joined() == sha256 else {
                throw VideoReadError.invalidFile
            }
            try Task.checkCancellation()
            verified = true
            return ChatAttachmentFile(url: url, byteCount: offset, sha256: sha256, removeOnRelease: true)
        } onCancel: {
            // A transport may not return immediately on cancellation. Unlink the
            // partial file even if the outstanding reply has not arrived yet.
            try? FileManager.default.removeItem(at: url)
        }
    }

    private enum VideoReadError: Error { case invalidFile }

    /// Header dimensions describe the stored raster. A viewer needs the drawn
    /// dimensions, while Save must retain the original, unmodified EXIF bytes.
    static func imageSize(_ bytes: Data) -> (width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithData(bytes as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int, width > 0, height > 0 else { return nil }
        let orientation = properties[kCGImagePropertyOrientation] as? Int ?? 1
        return (5...8).contains(orientation) ? (height, width) : (width, height)
    }

    private struct Refusal: Error { let code: String }
    private static func request(client: any ManagementClient, params: [String: any Sendable]) async throws -> [String: Any] {
        let reply = try await client.callJSON(method: FedOperation.sessionMedia.rawValue, params: params)
        if let code = reply["code"] as? String { throw Refusal(code: code) }
        return reply["result"] as? [String: Any] ?? reply
    }
    private static func malformed() -> ManagementCallError { .init(message: "session.media returned a malformed image reply") }
}

/// A digest is immutable, so opening a chat can reuse its thumbnails without
/// asking the computer again. Reads never extend oldest-first retention.
actor OccipitalThumbnailStore {
    static var shared: OccipitalThumbnailStore { AppStores.current.thumbnails }
    private struct Stored: Codable {
        let bytes: Data
        let mime: String
        let width: Int
        let height: Int
        let video: TranscriptVideoFacts?
    }
    private let directory: URL
    private let byteLimit: Int
    private var inFlight: [String: Task<TranscriptAttachmentThumbnailReply, Error>] = [:]
    private var clearGeneration: UInt64 = 0
    private let mayKeep: @Sendable () -> Bool
    init(directory: URL, byteLimit: Int = 64 * 1_024 * 1_024, mayKeep: @escaping @Sendable () -> Bool = { true }) {
        self.directory = directory
        self.byteLimit = byteLimit
        self.mayKeep = mayKeep
    }

    func storedBytes() -> Int64 { StorageFileUsage.bytes(in: directory) }

    func clear() {
        try? FileManager.default.removeItem(at: directory)
        clearGeneration &+= 1
        // A request already awaiting a preview can finish, but can't put it back in the cache.
        inFlight.removeAll()
    }

    func load(sha256: String, fetch: @escaping @Sendable () async throws -> TranscriptAttachmentThumbnailReply) async throws -> TranscriptAttachmentThumbnailReply {
        if let held = thumbnail(sha256: sha256) { return .available(held) }
        if let task = inFlight[sha256] { return try await task.value }
        let task = Task { try await fetch() }
        let generation = clearGeneration
        inFlight[sha256] = task
        defer { if generation == clearGeneration { inFlight.removeValue(forKey: sha256) } }
        let reply = try await task.value
        if generation == clearGeneration, case .available(let thumbnail) = reply { keep(thumbnail, sha256: sha256) }
        return reply
    }

    private func file(_ digest: String) -> URL? {
        guard OccipitalMedia.isDigest(digest) else { return nil }
        return directory.appendingPathComponent(digest + ".json")
    }
    func thumbnail(sha256: String) -> TranscriptAttachmentThumbnail? {
        guard let file = file(sha256), let data = try? Data(contentsOf: file),
              let stored = try? JSONDecoder().decode(Stored.self, from: data),
              stored.width > 0, stored.height > 0, max(stored.width, stored.height) <= 1024,
              OccipitalMedia.imageSize(stored.bytes) != nil else { return nil }
        return .init(bytes: stored.bytes, mime: stored.mime, width: stored.width, height: stored.height, video: stored.video)
    }
    func keep(_ thumbnail: TranscriptAttachmentThumbnail, sha256: String) {
        guard let file = file(sha256), !FileManager.default.fileExists(atPath: file.path), mayKeep() else { return }
        let stored = Stored(bytes: thumbnail.bytes, mime: thumbnail.mime, width: thumbnail.width, height: thumbnail.height,
                            video: thumbnail.video)
        guard let data = try? JSONEncoder().encode(stored), data.count <= byteLimit else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
        trim()
    }
    private func trim() {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.fileSizeKey, .creationDateKey])) ?? []
        let entries = files.compactMap { file -> (URL, Int, Date)? in
            guard let values = try? file.resourceValues(forKeys: [.fileSizeKey, .creationDateKey]) else { return nil }
            return (file, values.fileSize ?? 0, values.creationDate ?? .distantPast)
        }.sorted { $0.2 < $1.2 }
        var bytes = entries.reduce(0) { $0 + $1.1 }
        for entry in entries where bytes > byteLimit {
            try? FileManager.default.removeItem(at: entry.0)
            bytes -= entry.1
        }
    }
}
