import CryptoKit
import Foundation
import UniformTypeIdentifiers

/// A file travelling with a message the reader sends.
///
/// Modelled on the shape the harness already stores for its own attachments, so a
/// message sent from this device is indistinguishable from one typed at the desktop
/// once it lands.
struct MessageAttachment: Equatable, Hashable, Identifiable, Sendable {
    /// Distinguishes two attachments that are byte-identical.
    ///
    /// Picking the same photo twice produces two values that are equal in every
    /// field, and the picker names every image `image.png` — so without this the
    /// staged list holds two members nothing can tell apart: removing one removes
    /// both, and a list keyed by value collapses them into a single row.
    let id = UUID()
    /// The file's media type, e.g. `image/png`.
    var mime: String
    /// A display name. The agent's runner stores one for every attachment, so a message
    /// arriving without it would render as an unnamed blob in the desktop client.
    var filename: String
    /// The bytes as they will travel.
    private var preparedData: Data?
    private(set) var file: ChatAttachmentFile?
    /// Local provenance only; never included in the attachment's wire part.
    var libraryReference: SentPhotoLibraryReference? = nil
    // Restored outbox entries from before prompt uploads retain their folder path.
    var requestsPrompt: Bool = true
    var libraryVideo: ChatLibraryVideo? = nil

    init(mime: String, filename: String, data: Data, libraryReference: SentPhotoLibraryReference? = nil,
         requestsPrompt: Bool = true) {
        self.mime = mime
        self.filename = filename
        preparedData = data
        self.libraryReference = libraryReference
        self.requestsPrompt = requestsPrompt
    }

    init(mime: String, filename: String, file: ChatAttachmentFile, requestsPrompt: Bool = true) {
        self.mime = mime
        self.filename = filename
        self.file = file
        self.requestsPrompt = requestsPrompt
    }

    /// Photo encoding and the phone's full-size photo viewer need whole image bytes.
    var data: Data {
        get { preparedData ?? (try? file?.read()) ?? Data() }
        set { preparedData = newValue; file = nil }
    }

    var byteCount: Int { file?.byteCount ?? preparedData?.count ?? 0 }
    var sha256: String { file?.sha256 ?? AttachmentUploadPlan.digestHex(of: data) }
    var isLargeImageDocument: Bool {
        !requestsPrompt && mime.hasPrefix("image/") && byteCount > AttachmentPolicy.maximumBytes
    }
    var isChatPhoto: Bool { mime.hasPrefix("image/") && !isLargeImageDocument }
    var allowanceMIME: String { isLargeImageDocument ? "application/octet-stream" : mime }

    static func pickedDocument(mime: String, filename: String, file: ChatAttachmentFile) -> Self {
        let needsFolder = mime.hasPrefix("image/") && file.byteCount > AttachmentPolicy.maximumBytes
        return Self(mime: mime, filename: filename, file: file, requestsPrompt: !needsFolder)
    }

    func backed(by file: ChatAttachmentFile) -> MessageAttachment {
        var copy = self
        copy.preparedData = nil
        copy.file = file
        return copy
    }

    func piece(offset: Int, count: Int) throws -> Data {
        if let file { return try file.read(offset: offset, count: count) }
        return data.subdata(in: offset..<(offset + count))
    }


    /// Equal when the same file is staged twice, since identity is per staging rather
    /// than per file: two trips through the picker for one photo are two attachments,
    /// and each must be removable on its own.
    static func == (lhs: MessageAttachment, rhs: MessageAttachment) -> Bool {
        lhs.id == rhs.id
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }

    /// The size this attachment will occupy on the wire.
    ///
    /// Base64 expands by about a third, and the daemon's limit is stated in encoded
    /// bytes — so a raw-byte check would pass files the daemon then refuses, after
    /// the reader has waited for the upload.
    var encodedByteCount: Int {
        // Exact rather than estimated: 4 output characters per 3 input bytes, with
        // the final group padded.
        (byteCount + 2) / 3 * 4
    }


}

/// A byte source whose lifetime is owned either by the draft or by its durable
/// outbox entry. The uploader never opens the original document or Photos URL.
final class ChatAttachmentFile: Sendable {
    static let maximumBytes = ChatAttachmentFileLimit.maximumBytes
    private static let freeSpaceFloor = Int64(1_024 * 1_024 * 1_024)

    enum Refusal: LocalizedError {
        case tooLarge(Int), notEnoughSpace

        var errorDescription: String? {
            switch self {
            case let .tooLarge(limit): AttachmentRefusal.tooLarge(limitBytes: limit).message
            case .notEnoughSpace: "There isn't enough free space on this phone to send this file."
            }
        }
    }

    let url: URL
    let byteCount: Int
    let sha256: String
    private let removeOnRelease: Bool

    init(url: URL, byteCount: Int, sha256: String, removeOnRelease: Bool = false) {
        self.url = url
        self.byteCount = byteCount
        self.sha256 = sha256
        self.removeOnRelease = removeOnRelease
    }

    deinit {
        if removeOnRelease { try? FileManager.default.removeItem(at: url) }
    }

    static func checkSpace(for bytes: Int, in directory: URL) throws {
        let values = try directory.resourceValues(forKeys: [.volumeAvailableCapacityKey])
        guard let free = values.volumeAvailableCapacity,
              Int64(free) >= Int64(bytes) + freeSpaceFloor else { throw Refusal.notEnoughSpace }
    }

    static func draftURL(in root: URL) throws -> URL {
        let folder = DraftFileSweep.folder(in: root)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        DraftFileSweep.emptyOnce(in: root)
        return folder.appendingPathComponent(UUID().uuidString)
    }

    func draftLink() throws -> ChatAttachmentFile {
        let link = try Self.draftLink(to: url, in: url.deletingLastPathComponent().deletingLastPathComponent(),
                                      pathExtension: url.pathExtension)
        return ChatAttachmentFile(url: link, byteCount: byteCount, sha256: sha256, removeOnRelease: true)
    }

    /// A second name for a file in `root`'s `.drafts`. The bytes stay until
    /// both names are gone, so either can be deleted first.
    static func draftLink(to source: URL, in root: URL, pathExtension: String) throws -> URL {
        let base = try draftURL(in: root)
        let destination = pathExtension.isEmpty ? base : base.appendingPathExtension(pathExtension)
        try FileManager.default.linkItem(at: source, to: destination)
        return destination
    }

    func read(offset: Int = 0, count: Int? = nil) throws -> Data {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        try handle.seek(toOffset: UInt64(offset))
        let expected = count ?? byteCount
        let bytes = try handle.read(upToCount: expected) ?? Data()
        guard bytes.count == expected else { throw CocoaError(.fileReadCorruptFile) }
        return bytes
    }

    static func measure(_ url: URL, removeOnRelease: Bool = false) throws -> ChatAttachmentFile {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hash = SHA256()
        var size = 0
        while let piece = try handle.read(upToCount: ChatUpload.pieceBytes), !piece.isEmpty {
            size += piece.count
            hash.update(data: piece)
        }
        return ChatAttachmentFile(url: url, byteCount: size,
                                  sha256: hash.finalize().map { String(format: "%02x", $0) }.joined(),
                                  removeOnRelease: removeOnRelease)
    }
}

/// What this session will accept alongside a message.
///
/// Answered by the daemon per session, because it depends on both the harness and
/// the session's CURRENT model — a client-side table of model capabilities goes stale
/// silently the day a session switches model, and the failure is a message the reader
/// believes they sent.
struct AttachmentCapability: Codable, Equatable, Sendable {
    /// Nil when the daemon could not resolve the answer, which is different from a
    /// resolved "no": one is a session it cannot currently inspect, the other is a
    /// verified refusal. Both hide the control, but only one is worth retrying.
    var acceptsAttachments: Bool?
    /// The media types this session accepts. Empty when unknown.
    var acceptedMimeTypes: [String]
    /// Local composer policy, not a model capability. Project files can be read
    /// from their uploaded path even when the model cannot take them inline.
    var allowsProjectFiles: Bool? = nil

    static let projectUploads = AttachmentCapability(
        acceptsAttachments: true, acceptedMimeTypes: ["image/png", "image/jpeg"], allowsProjectFiles: true)

    func acceptsMime(_ mime: String) -> Bool {
        allowsProjectFiles == true || acceptedMimeTypes.contains(mime)
    }

    /// No capability answer, which remains possible for an unresolved live session.
    static let unknown = AttachmentCapability(acceptsAttachments: nil, acceptedMimeTypes: [])

    /// Whether to offer the reader an attach control at all.
    ///
    /// Requires a positive answer AND at least one accepted type: a session that
    /// accepts attachments but names no type it takes cannot be satisfied by any file,
    /// so offering the control would produce a refusal at send.
    var isOffered: Bool {
        allowsProjectFiles == true || (acceptsAttachments == true && !acceptedMimeTypes.isEmpty)
    }

    /// Whether a specific file can be sent.
    ///
    /// Checked against the daemon's list rather than a local allowlist, so a type the
    /// daemon adds later works without an app build.
    func accepts(_ attachment: MessageAttachment) -> Bool {
        isOffered && acceptsMime(attachment.mime)
    }

    /// Reads the capability from a session's decoded reply object.
    ///
    /// An absent field means the live session could not be resolved; it does not
    /// turn a missing answer into a verified refusal. A runner may name only the
    /// kinds of file that its model takes. A picture then goes as one of the two
    /// types that this app makes of every picture.
    static func from(_ object: [String: Any]) -> AttachmentCapability {
        let accepts = object["acceptsAttachments"] as? Bool
        let types = (object["acceptedMimeTypes"] as? [Any])?.compactMap { $0 as? String }
            ?? (object["acceptedModalities"] as? [Any] ?? []).flatMap { kind -> [String] in
                switch kind as? String {
                case "image": ["image/png", "image/jpeg"]
                case "pdf": ["application/pdf"]
                default: []
                }
            }
        return AttachmentCapability(acceptsAttachments: accepts, acceptedMimeTypes: types)
    }
}

/// Why an attachment cannot be sent, in words the reader can act on.
extension AttachmentPolicy {
    /// The document types this app can offer for a session that accepts them.
    ///
    /// Documents are passed through as they stand, so this lists only types whose
    /// bytes are usable unchanged. Images are excluded deliberately: they go
    /// through the photo path, which resizes and re-encodes them to fit the size
    /// limit, and offering the same file through both routes would make which one
    /// the reader picked decide whether it was accepted.
    ///
    /// Derived from what the SESSION named rather than from a fixed list, so a
    /// model that accepts nothing but images offers no document route at all.
    static func documentTypes(acceptedBy accepted: [String]) -> [UTType] {
        let known: [String: UTType] = ["application/pdf": .pdf, "text/plain": .plainText]
        return accepted.compactMap { known[$0] }
    }
}

enum AttachmentPolicy {
    static func refusal(
        for attachment: MessageAttachment, capability: AttachmentCapability,
        staged: [MessageAttachment], limits: ChatAttachmentLimits
    ) -> AttachmentRefusal? {
        if let refusal = refusal(for: attachment, capability: capability) { return refusal }
        guard limits.capacity(for: attachment.allowanceMIME, staged: staged) > 0 else {
            return .allowanceFull(limits.fullMessage(for: attachment.allowanceMIME))
        }
        return nil
    }

    /// Local sanity ceiling for one attachment, in the file's OWN bytes.
    ///
    /// Raw rather than encoded, because raw is the quantity the host bounds: an
    /// upload declares the file's size when staging begins and the host compares
    /// that number against its ceiling. Measuring encoded bytes here against a raw
    /// ceiling would refuse files the host accepts — base64 is a third larger, so a
    /// 20 MB encoded bound stops at 15 MB of actual file and reports a limit that
    /// exists nowhere.
    ///
    /// NOT the transport's per-call limit. An attachment is staged across many calls
    /// and referenced by id, so no single call carries the whole file and the 16-bit
    /// record length does not bound it.
    ///
    /// The AUTHORITY is the host, which returns its own ceiling when an upload
    /// begins; the uploader refuses against that value. This exists only so an
    /// obviously impossible file is refused while it is still being picked, rather
    /// than after an upload has begun.
    static let maximumBytes = 20 * 1_048_576

    /// The combined allowance for photos attached to an ask answer or imported from the share sheet.
    /// Routed chat composition uses the model's independent allowances instead.
    static let maximumParts = 4

    /// Whether this attachment can be sent to a session with this capability.
    ///
    /// `alreadyStaged` is how many files are already waiting to go, since the count
    /// limit is a property of the MESSAGE rather than of any one file.
    static func refusal(
        for attachment: MessageAttachment,
        capability: AttachmentCapability,
        alreadyStaged: Int = 0
    ) -> AttachmentRefusal? {
        guard capability.isOffered else { return .notSupported }
        guard capability.acceptsMime(attachment.mime) else {
            return .wrongType(attachment.mime)
        }
        let limit = capability.allowsProjectFiles == true && !attachment.isChatPhoto
            ? ChatAttachmentFile.maximumBytes : maximumBytes
        guard attachment.byteCount <= limit else {
            return .tooLarge(limitBytes: limit)
        }
        guard alreadyStaged < maximumParts else {
            return .tooMany(limit: maximumParts)
        }
        return nil
    }
}

/// The model's independent allowances for images and other files.
/// Older readers use independent allowances of four images and four files.
struct ChatAttachmentLimits: Decodable, Equatable, Sendable {
    var maxImages: Int
    var maxFiles: Int
    var imageBytes: Int? = nil
    var imageLongEdgePx: Int? = nil
    var filesBytes: Int? = nil

    static let fallback = ChatAttachmentLimits(maxImages: 4, maxFiles: 4)

    static func decode(_ object: [String: Any]) -> ChatAttachmentLimits? {
        guard let images = object["maxImages"] as? Int, images >= 0,
              let files = object["maxFiles"] as? Int, files >= 0 else { return nil }
        return ChatAttachmentLimits(maxImages: images, maxFiles: files,
                                    imageBytes: object["imageBytes"] as? Int,
                                    imageLongEdgePx: object["imageLongEdgePx"] as? Int,
                                    filesBytes: object["filesBytes"] as? Int)
    }

    func capacity(for mime: String, staged: [MessageAttachment]) -> Int {
        capacity(for: mime, stagedMIMEs: staged.map(\.allowanceMIME))
    }

    func capacity(for mime: String, stagedMIMEs: [String]) -> Int {
        let image = mime.hasPrefix("image/")
        let count = stagedMIMEs.filter { $0.hasPrefix("image/") == image }.count
        return max(0, (image ? maxImages : maxFiles) - count)
    }

    func fullMessage(for mime: String) -> String {
        return mime.hasPrefix("image/")
            ? "This message already has \(maxImages) photos."
            : "This message already has \(maxFiles) files."
    }

    func fileBudgetRefusal(adding attachment: MessageAttachment, to staged: [MessageAttachment]) -> AttachmentFileBudgetRefusal? {
        guard let filesBytes, !attachment.mime.hasPrefix("image/") else { return nil }
        let total = staged.filter { !$0.mime.hasPrefix("image/") }.reduce(Int64(attachment.byteCount)) {
            $0 + Int64($1.byteCount)
        }
        return AttachmentFileBudgetRefusal(filesBytes: Int64(filesBytes), bytes: total)
    }
}

/// Uploads use the same per-chat image bounds that the composer last read.
actor ChatAttachmentLimitsStore {
    static var shared: ChatAttachmentLimitsStore { AppStores.current.attachmentLimits }
    private struct Key: Hashable {
        let computer: String?
        let session: String
        let harness: String
    }
    private var held: [Key: ChatAttachmentLimits] = [:]

    func set(_ limits: ChatAttachmentLimits, computer: String?, session: String, harness: String) {
        held[Key(computer: computer, session: session, harness: harness)] = limits
    }

    func forgetAll() { held = [:] }

    func limits(computer: String?, session: String, harness: String) -> ChatAttachmentLimits {
        held[Key(computer: computer, session: session, harness: harness)] ?? .fallback
    }
}

/// The server's count refusal describes the allowance the model actually enforced.
struct AttachmentCountRefusal: Equatable, Sendable {
    let maxImages: Int
    let maxFiles: Int
    let images: Int
    let files: Int

    static func decode(_ raw: Any?) -> AttachmentCountRefusal? {
        guard let object = raw as? [String: Any],
              let limits = ChatAttachmentLimits.decode(object),
              let images = object["images"] as? Int, let files = object["files"] as? Int else { return nil }
        return AttachmentCountRefusal(maxImages: limits.maxImages, maxFiles: limits.maxFiles,
                                      images: images, files: files)
    }

    var message: String {
        var sentences: [String] = []
        if images > maxImages {
            sentences.append("Too many photos for this model: it takes up to \(maxImages) in one message.")
        }
        if files > maxFiles {
            sentences.append("Too many files for this model: it takes up to \(maxFiles) in one message.")
        }
        return sentences.isEmpty
            ? "This message has too many photos or files for this model. Remove some and send it again."
            : sentences.joined(separator: " ")
    }
}

struct AttachmentFileBudgetRefusal {
    let filesBytes: Int64
    let bytes: Int64

    init?(filesBytes: Int64, bytes: Int64) {
        guard filesBytes >= 0, bytes > filesBytes else { return nil }
        self.filesBytes = filesBytes
        self.bytes = bytes
    }

    func message(modelName: String?) -> String {
        let size = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        return "These files are more than \(modelName ?? "this model") can take in one message (\(size) together). Send them in separate messages."
    }
}
