import CryptoKit
import Foundation
import UIKit

/// One message of the person's, as this phone draws it.
///
/// The chat's list and the outbox say that there is a message and how it stands. This adds what only the phone it was sent from knows: small
/// pictures of its photos, a video that plays from the library, that the words were spoken.
struct SentMessage: Codable, Identifiable, Equatable, Sendable {
    /// The id under which it goes. Its entry in the chat's list has the same.
    let id: String
    /// The id under which ``SentPhotoStore`` keeps its photos, when that is another one: sent again, a message gets a new id.
    var photosID: String?
    let text: String
    let sentAt: Date
    var attachments: [SentAttachment] = []
    /// Whether the text came from a voice recording.
    var fromRecording = false
    /// How it stands until its Fonso has it. Never kept, because it's the outbox and the list that know it.
    var standing: MessageStanding?

    /// Under which its photos are kept.
    var photos: String { photosID ?? id }

    private enum CodingKeys: String, CodingKey {
        case id, photosID, text, sentAt, attachments, fromRecording
        /// Earlier builds could send a message under another id than its record's.
        case clientMessageID
    }

    init(id: String = OutboxDriver.newID(), photosID: String? = nil, text: String, sentAt: Date = Date(),
         attachments: [SentAttachment] = [], fromRecording: Bool = false) {
        self.id = id
        self.photosID = photosID == id ? nil : photosID
        self.text = text
        self.sentAt = sentAt
        self.attachments = attachments
        self.fromRecording = fromRecording
    }

    init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        let kept = try fields.decode(String.self, forKey: .id)
        id = try fields.decodeIfPresent(String.self, forKey: .clientMessageID) ?? kept
        photosID = try fields.decodeIfPresent(String.self, forKey: .photosID) ?? (id == kept ? nil : kept)
        text = try fields.decode(String.self, forKey: .text)
        sentAt = try fields.decode(Date.self, forKey: .sentAt)
        attachments = try fields.decodeIfPresent([SentAttachment].self, forKey: .attachments) ?? []
        fromRecording = try fields.decodeIfPresent(Bool.self, forKey: .fromRecording) ?? false
    }

    func encode(to encoder: any Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encode(id, forKey: .id)
        try fields.encodeIfPresent(photosID, forKey: .photosID)
        try fields.encode(text, forKey: .text)
        try fields.encode(sentAt, forKey: .sentAt)
        try fields.encode(attachments, forKey: .attachments)
        try fields.encode(fromRecording, forKey: .fromRecording)
    }
}

/// A file that went with a message, as its row shows it.
struct SentAttachment: Codable, Equatable, Sendable {
    let filename: String
    let mime: String
    /// Its size as it travels, which is the number that a computer's limit applies to.
    let encodedByteCount: Int
    /// A small copy of a photo, for the row's first layout. The original is in ``SentPhotoStore``.
    let thumbnail: Data?
    var libraryVideo: ChatLibraryVideo? = nil
    /// Looked up before the rows are measured, so that measuring doesn't ask Photos.
    var libraryVideoAvailable = false
    /// A photo's picture from the message field, until its thumbnail is made.
    var displayImage: UIImage? = nil

    private enum CodingKeys: String, CodingKey {
        case filename, mime, encodedByteCount, thumbnail, libraryVideo
    }

    init(filename: String, mime: String, encodedByteCount: Int, thumbnail: Data?) {
        self.filename = filename
        self.mime = mime
        self.encodedByteCount = encodedByteCount
        self.thumbnail = thumbnail
    }

    init(_ attachment: MessageAttachment, thumbnail: Data? = nil) {
        self.init(filename: attachment.filename, mime: attachment.mime, encodedByteCount: attachment.encodedByteCount, thumbnail: thumbnail)
        libraryVideo = attachment.libraryVideo
    }

    fileprivate var withoutPreview: SentAttachment {
        var copy = SentAttachment(filename: filename, mime: mime, encodedByteCount: encodedByteCount, thumbnail: nil)
        copy.libraryVideo = libraryVideo
        return copy
    }
}

/// How the messages that this phone has sent look, for each chat: written once when a message has left for it.
///
/// Losing one costs nothing but the look. Its words are in the chat.
actor SentMessageStore {
    static var shared: SentMessageStore { AppStores.current.sentMessages }

    /// How many of a chat's newest messages are kept, and how many bytes their small pictures may have together. A message whose
    /// pictures are beyond that keeps the names of its files.
    static let limits = (messages: 200, pictureBytes: 2 * 1_048_576)

    private let directory: URL
    private var chats: [String: [SentMessage]] = [:]

    init(directory: URL? = nil) {
        self.directory = directory ?? AppStores.current.places.sentMessages
    }

    func messages(forSession session: String) -> [SentMessage] {
        if let known = chats[session] { return known }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let kept = (try? Data(contentsOf: file(session))).flatMap { try? decoder.decode([Readable].self, from: $0) } ?? []
        let messages = Self.withinLimits(kept.compactMap(\.message))
        chats[session] = messages
        return messages
    }

    /// Keeps how a message looks, in the place of what was kept of it before.
    func keep(_ message: SentMessage, forSession session: String) {
        var messages = messages(forSession: session)
        var message = message
        message.standing = nil
        if let index = messages.firstIndex(where: { $0.id == message.id }) {
            guard messages[index] != message else { return }
            messages[index] = message
        } else {
            messages.insert(message, at: messages.lastIndex { $0.sentAt <= message.sentAt }.map { $0 + 1 } ?? 0)
        }
        messages = Self.withinLimits(messages)
        chats[session] = messages
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(messages) else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: file(session), options: .atomic)
    }

    func forgetAll() {
        chats = [:]
        try? FileManager.default.removeItem(at: directory)
    }

    static func withinLimits(_ messages: [SentMessage]) -> [SentMessage] {
        var bytes = 0
        return messages.suffix(limits.messages).reversed().map { message in
            let own = message.attachments.reduce(0) { $0 + ($1.thumbnail?.count ?? 0) }
            guard own > 0 else { return message }
            guard bytes + own <= limits.pictureBytes else {
                var named = message
                named.attachments = message.attachments.map(\.withoutPreview)
                return named
            }
            bytes += own
            return message
        }.reversed()
    }

    /// One that can't be read costs only itself.
    private struct Readable: Decodable {
        let message: SentMessage?
        init(from decoder: any Decoder) throws { message = try? SentMessage(from: decoder) }
    }

    /// Named by a digest, because a chat's id needn't be a safe file name.
    private func file(_ session: String) -> URL {
        let digest = SHA256.hash(data: Data(session.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent("\(digest).json")
    }
}
