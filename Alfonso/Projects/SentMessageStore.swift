import CryptoKit
import Foundation
import UIKit

/// One message this device sent to an alfonso, with the moment it was accepted.
///
/// A sent message is recorded here because the session takes time to fold it in:
/// an enqueued message becomes a user turn and comes back on a later transcript
/// read, so this covers the window between delivery and arrival. Without it, a
/// message that provably landed leaves no trace on the screen that sent it.
struct SentMessage: Codable, Identifiable, Equatable {
    /// Minted when the reader taps Send. Also sent as the message's
    /// `clientMessageId`, which accepts letters, digits, hyphens and
    /// underscores, so a UUID fits. Every attempt to send the message carries
    /// the same id.
    let id: String
    /// Admission recovery can send under a fresh id without changing bubble identity.
    var clientMessageID: String? = nil
    /// The fresh local message that replaced a finished queued send. Kept even
    /// while the computer continues listing the old receipt.
    var resentAsMessageID: String? = nil
    let text: String
    /// When the daemon accepted it — recorded only after confirmed delivery, so
    /// this is a fact rather than an optimistic guess.
    let sentAt: Date
    /// The files that travelled with it, described rather than kept.
    ///
    /// Names and sizes only: the bytes are deliberately NOT stored. This file holds
    /// up to 200 messages per session across two dozen sessions, and an attachment
    /// may be 8 MB — keeping the images would put gigabytes on the phone to redraw
    /// something the reader already saw when they picked it.
    var attachments: [SentAttachment] = []
    /// When the daemon confirmed it, as distinct from when this device sent it.
    ///
    /// The distinction is what separates a record still on its way from one that
    /// can never arrive. A record is written before the network is touched, so an
    /// unconfirmed one is either in flight or abandoned, and nothing else on the
    /// record can tell those apart.
    var deliveredAt: Date?
    /// Whether the computer took the message and no answer of its chat has been
    /// read since. A chat opened from its kept copy doesn't have the message
    /// then, so it's drawn from this record.
    var awaitsList = false
    /// The outbox's state for this message while it holds it: the alert to
    /// show, and whether the message provably never reached the computer.
    /// Used only to draw and match the message, and never stored: the record
    /// says what was sent, not how sending is going.
    var outboxStanding: OutboxStanding?
    /// Whether the message's text came from a voice recording. Kept with the
    /// record, and matched to the turn the message becomes by its
    /// `clientMessageId` (this record's `clientMessageID`, or its `id`), so the
    /// landed turn's bubble keeps the microphone mark.
    var fromRecording = false
    /// The project-folder paths of the files this message uploaded, in the
    /// order the phone appended them to `text` as `Uploaded file:` lines.
    ///
    /// Kept because the computer stores the message as that combined text,
    /// with no file descriptor. Knowing exactly what was appended is what lets
    /// the landed row hide those lines and show the files as pills instead,
    /// while any other text stays as stored. Nil when no file went as a path,
    /// or for a record written before this was kept.
    var uploadedPaths: [String]? = nil

    private enum CodingKeys: String, CodingKey {
        case id, text, sentAt, attachments, deliveredAt, awaitsList, clientMessageID, resentAsMessageID
        case fromRecording, uploadedPaths
    }

    init(id: String = UUID().uuidString, text: String, sentAt: Date = Date(),
         attachments: [SentAttachment] = [], fromRecording: Bool = false) {
        self.id = id
        self.text = text
        self.sentAt = sentAt
        self.attachments = attachments
        self.fromRecording = fromRecording
    }

    /// A message whose id was minted elsewhere: a share from the share sheet,
    /// which keeps the id it may already have sent the message under.
    init(id: String, text: String, sentAt: Date = Date()) {
        self.id = id
        self.text = text
        self.sentAt = sentAt
    }

    /// Whether the message still reaches the Alfonso without the reader's
    /// help: on its way, accepted, or waiting for the outbox to try again. A
    /// refused one, one only the reader can send again, and one that may
    /// already have arrived (which isn't sent again by itself) don't.
    nonisolated var stillGoes: Bool {
        guard let kind = outboxStanding?.problem?.kind else { return true }
        switch kind {
        case .waiting, .waitingForAgentMove: return true
        case .refused, .notDelivered, .triesEnded, .agentMoving, .agentMoved, .uncertain: return false
        }
    }

    /// Reads a record written by any build, including ones older than a field.
    ///
    /// Written out because the synthesized decoder ignores property defaults: a
    /// record saved before `attachments` existed has no such key, and synthesis
    /// throws for it rather than using the empty list. These records are the only
    /// copy of what this device sent, so a field added later must never make an
    /// older one unreadable.
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(String.self, forKey: .id)
        self.clientMessageID = try container.decodeIfPresent(String.self, forKey: .clientMessageID)
        self.resentAsMessageID = try container.decodeIfPresent(String.self, forKey: .resentAsMessageID)
        self.text = try container.decode(String.self, forKey: .text)
        self.sentAt = try container.decode(Date.self, forKey: .sentAt)
        self.attachments = try container.decodeIfPresent(
            [SentAttachment].self, forKey: .attachments) ?? []
        self.deliveredAt = try container.decodeIfPresent(Date.self, forKey: .deliveredAt)
        self.awaitsList = try container.decodeIfPresent(Bool.self, forKey: .awaitsList) ?? false
        self.fromRecording = try container.decodeIfPresent(Bool.self, forKey: .fromRecording) ?? false
        self.uploadedPaths = try container.decodeIfPresent([String].self, forKey: .uploadedPaths)
    }
}

/// A file that went with a sent message, recorded as a description.
///
/// Exists so a message carrying only a photograph is not rendered as an empty
/// bubble: the transcript returns a sent message's TEXT and drops its file parts,
/// so without this the attachment leaves no trace anywhere on the screen that sent
/// it.
struct SentAttachment: Codable, Equatable, Sendable {
    let filename: String
    let mime: String
    /// Size as it travelled, which is the number the daemon's limit applies to.
    let encodedByteCount: Int
    /// A small copy of the image, kept so a photo sent from this device stays
    /// visible in the conversation.
    ///
    /// Transcript pages describe text and tool activity only — a file part is
    /// dropped at the host, so a landed photo comes back as a message with no words
    /// and nothing to draw. Without this the picture disappears the moment its turn
    /// arrives, which reads as the send having failed.
    ///
    /// A thumbnail rather than the original: this exists to be recognised in a
    /// conversation, not to be a copy of the photo library.
    let thumbnail: Data?
    var libraryVideo: ChatLibraryVideo? = nil
    /// Resolved before folding the transcript, so measurement doesn't query Photos.
    var libraryVideoAvailable = false
    // A chip may already have an image before sendable bytes exist. Carry that
    // image into the first bubble without encoding it on the tap's main actor.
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
        self.filename = attachment.filename
        self.mime = attachment.mime
        self.encodedByteCount = attachment.encodedByteCount
        self.thumbnail = thumbnail
        self.libraryVideo = attachment.libraryVideo
    }
}

extension SentMessage {
    /// The same message with its preview bytes released.
    ///
    /// Keeps the record and everything that describes the files — name, type, size —
    /// so the message still renders as having carried them. Only the pictures go.
    func withoutPreviews() -> SentMessage {
        var copy = self
        copy.attachments = attachments.map { $0.withoutPreview() }
        return copy
    }
}

extension SentAttachment {
    func withoutPreview() -> SentAttachment {
        var copy = SentAttachment(filename: filename, mime: mime, encodedByteCount: encodedByteCount,
                                  thumbnail: nil)
        copy.libraryVideo = libraryVideo
        return copy
    }
}

/// Stores sent messages per alfonso session, so they survive leaving the screen
/// and relaunching the app.
///
/// This is a local record of what THIS DEVICE sent, never a claim about what the
/// alfonso holds. The board remains the authority for the conversation itself.
actor SentMessageStore {
    /// All production screens share one owner of the decoded cache and its files.
    /// Independent actors over the same directory could overwrite newer records
    /// when an older screen finishes a delivery after the conversation reopens.
    static var shared: SentMessageStore { AppStores.current.sentMessages }

    private let directory: URL
    /// In-memory content version for each session's local-send records.
    ///
    /// The timeline cache already holds the records themselves, so this does not need
    /// to persist across launches. It only has to move whenever this actor changes a
    /// record while a screen and its cached fold are alive.
    private var revisions: [String: Int] = [:]
    // This actor owns session-file mutations. Reuse decoded records across reads
    // and writes rather than parsing the same preview-heavy JSON on every send.
    private var sessions: [String: LoadResult] = [:]
    #if DEBUG
    private(set) var decodePasses: [String: Int] = [:]
    private var beforeAppend: (@Sendable () async -> Void)?
    private var beforeMove: (@Sendable () async -> Void)?

    func holdAppend(_ gate: (@Sendable () async -> Void)?) { beforeAppend = gate }
    func holdMove(_ gate: (@Sendable () async -> Void)?) { beforeMove = gate }
    #endif
    /// Keeps the on-disk record from growing without bound on a long-lived
    /// install. The alfonso's session holds the durable conversation and returns
    /// sent messages as user turns, so this only has to cover the window before
    /// a message comes back — plus enough history to survive a spell of
    /// unreadable transcripts.
    private static let perSessionLimit = 200

    /// How many bytes of kept previews one session may hold.
    ///
    /// A record is a few hundred bytes; a preview is tens of kilobytes, so previews
    /// are the whole of this store's size. Left uncapped they grow without bound —
    /// 200 records of four photos each measures at 90 MB for ONE session, and this
    /// phone lists dozens of agents, so the honest worst case reaches gigabytes on a
    /// device the reader never expected to spend storage.
    ///
    /// 2 MB holds roughly the last forty photos per conversation, which is far more
    /// than the window a preview exists to cover: it keeps a photo visible from the
    /// moment it is sent until the transcript can describe it, not forever.
    private static let previewBudgetBytes = 2 * 1_048_576

    /// Drops the OLDEST previews until the kept bytes fit the budget.
    ///
    /// Previews only, never records. A message whose preview is dropped still shows
    /// as a named file, which is what a reader gets for a photo sent from any other
    /// device anyway — so the record keeps its meaning while the bytes are released.
    ///
    /// Oldest first because a preview earns its space by being recent: the photo
    /// just sent is the one still being looked at, and an older one has a transcript
    /// turn describing it.
    static func withinPreviewBudget(_ messages: [SentMessage]) -> [SentMessage] {
        var kept = 0
        var trimmed: [SentMessage] = []
        // Newest first, so the budget is spent on the most recent photos and the
        // remainder is dropped rather than the other way round.
        for message in messages.reversed() {
            let cost = message.attachments.reduce(0) { $0 + ($1.thumbnail?.count ?? 0) }
            if cost == 0 || kept + cost <= previewBudgetBytes {
                kept += cost
                trimmed.append(message)
            } else {
                trimmed.append(message.withoutPreviews())
            }
        }
        return trimmed.reversed()
    }

    init(directory: URL? = nil) {
        self.directory = directory ?? AppStores.current.places.sentMessages
    }

    /// Forgets every conversation's records, in memory and on disk.
    func forgetAll() {
        for session in Array(sessions.keys) { bumpRevision(forSession: session) }
        sessions = [:]
        try? FileManager.default.removeItem(at: directory)
    }

    /// Reads a session's records, bringing them within the preview budget.
    ///
    /// Trimming on READ as well as on write, because a budget applied only when a
    /// message is stored never reaches a conversation that is not written to again —
    /// and records written before the budget existed are exactly that population.
    /// Without this, an oversized store would sit on the phone until the reader
    /// happened to send another message to that same alfonso, which they may never
    /// do.
    ///
    /// The trimmed result is written back so the bytes are actually released rather
    /// than merely hidden from the view. That write happens ONCE per oversized
    /// session: the next read finds it already inside the budget and does nothing,
    /// so this is a self-healing migration rather than a write on every read.
    func messages(forSession session: String) -> [SentMessage] {
        // A file that cannot be read at all is shown as empty but left exactly as
        // it is: rewriting it here would replace records this build merely failed
        // to parse with nothing.
        guard case let .readable(stored) = load(forSession: session) else { return [] }

        let trimmed = Self.withinPreviewBudget(stored.messages)
        if Self.previewBytes(trimmed) != Self.previewBytes(stored.messages) {
            write(StoredSession(messages: trimmed, unreadable: stored.unreadable),
                  forSession: session)
        }
        return trimmed
    }

    /// A session's file as read from disk.
    ///
    /// Records this build cannot decode are carried alongside the readable ones
    /// rather than dropped, so a write that follows a read puts them back
    /// unchanged. One bad record then costs only its own place on screen, never
    /// the rest of the conversation's history, and a later build that can read it
    /// still finds it.
    private struct StoredSession {
        var messages: [SentMessage]
        /// The JSON of each record that failed to decode, as it was read.
        var unreadable: [Data]
        /// False when an unparseable file is still where a write would go.
        var isWritable = true
    }

    private enum LoadResult {
        case absent
        case readable(StoredSession)
        /// The file exists but is not a JSON list of records at all.
        case unreadable
    }

    /// Reads a session's file one record at a time.
    ///
    /// Decoding the list as a whole lets a single record that fails, whether
    /// corrupt or written by a build with a different shape, fail every record
    /// beside it. Each element is decoded on its own instead.
    private func load(forSession session: String) -> LoadResult {
        if let cached = sessions[session] { return cached }
        let loaded = loadFromDisk(forSession: session)
        sessions[session] = loaded
        return loaded
    }

    private func loadFromDisk(forSession session: String) -> LoadResult {
        guard let data = try? Data(contentsOf: fileURL(session)) else { return .absent }
        #if DEBUG
        decodePasses[session, default: 0] += 1
        #endif
        guard let elements = (try? JSONSerialization.jsonObject(with: data)) as? [Any] else {
            return .unreadable
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var stored = StoredSession(messages: [], unreadable: [])
        for element in elements {
            guard let elementData = try? JSONSerialization.data(
                withJSONObject: element, options: [.fragmentsAllowed])
            else { continue }
            if let message = try? decoder.decode(SentMessage.self, from: elementData) {
                stored.messages.append(message)
            } else {
                stored.unreadable.append(elementData)
            }
        }
        return .readable(stored)
    }

    /// Reads a session's file for a change that is about to be written back.
    ///
    /// A file that cannot be parsed is moved aside under a new name before
    /// anything is written, so the write that follows never lands on top of it.
    /// Its bytes may be the only record of messages this device sent, and a
    /// failure to read them is not evidence that they are worthless.
    private func loadForUpdate(forSession session: String) -> StoredSession {
        switch load(forSession: session) {
        case .absent:
            return StoredSession(messages: [], unreadable: [])
        case var .readable(stored):
            // The same budget a plain read applies, so a change never writes
            // back more preview bytes than a read would have left.
            stored.messages = Self.withinPreviewBudget(stored.messages)
            return stored
        case .unreadable:
            let original = fileURL(session)
            let aside = directory.appendingPathComponent(
                original.deletingPathExtension().lastPathComponent
                    + ".unreadable-\(UUID().uuidString).json")
            do {
                try FileManager.default.moveItem(at: original, to: aside)
            } catch {
                // The file could not be moved out of the way, so writing now
                // would overwrite it. Callers skip the write when this is nil.
                return StoredSession(messages: [], unreadable: [], isWritable: false)
            }
            sessions[session] = .absent
            return StoredSession(messages: [], unreadable: [])
        }
    }

    /// Bytes of preview held by a set of records, which is what the budget bounds.
    static func previewBytes(_ messages: [SentMessage]) -> Int {
        messages.reduce(0) { total, message in
            total + message.attachments.reduce(0) { $0 + ($1.thumbnail?.count ?? 0) }
        }
    }

    /// Metadata only; never decodes the session just to describe its disk cost.
    func fileSize(forSession session: String) -> Int? {
        (try? fileURL(session).resourceValues(forKeys: [.fileSizeKey]))?.fileSize
    }

    func revision(forSession session: String) -> Int {
        revisions[session] ?? 0
    }

    private func bumpRevision(forSession session: String) {
        revisions[session, default: 0] &+= 1
    }

    /// Appends a message and returns the resulting list.
    ///
    /// A write failure is deliberately not thrown: this is a local echo, not the
    /// authority on delivery, and a disk failure must not prevent messaging. The
    /// cost after a crash is a missing echo until the host transcript supplies it.
    @discardableResult
    func append(_ message: SentMessage, forSession session: String) async -> [SentMessage] {
        #if DEBUG
        await beforeAppend?()
        #endif
        var stored = loadForUpdate(forSession: session)
        var all = stored.messages
        all.append(message)
        if all.count > Self.perSessionLimit {
            all.removeFirst(all.count - Self.perSessionLimit)
        }
        all = Self.withinPreviewBudget(all)
        stored.messages = all
        write(stored, forSession: session)
        bumpRevision(forSession: session)
        return all
    }

    /// Keep a share's existing echo, including any delivery evidence, if it is imported again.
    @discardableResult
    func upsertShareEcho(_ message: SentMessage, forSession session: String) -> [SentMessage] {
        var stored = loadForUpdate(forSession: session)
        guard !stored.messages.contains(where: { $0.id == message.id }) else { return stored.messages }
        let index = stored.messages.firstIndex { $0.sentAt > message.sentAt } ?? stored.messages.endIndex
        stored.messages.insert(message, at: index)
        if stored.messages.count > Self.perSessionLimit {
            stored.messages.removeFirst(stored.messages.count - Self.perSessionLimit)
        }
        stored.messages = Self.withinPreviewBudget(stored.messages)
        write(stored, forSession: session)
        bumpRevision(forSession: session)
        return stored.messages
    }

    /// Records that the daemon accepted a message.
    ///
    /// Kept because an unconfirmed record cannot be told from an abandoned one by
    /// anything else it carries, and the two deserve opposite treatment: one is
    /// waiting for the turn it will become, the other will wait forever.
    @discardableResult
    func markDelivered(
        id: String, forSession session: String, at moment: Date = Date()
    ) -> [SentMessage] {
        var stored = loadForUpdate(forSession: session)
        guard let index = stored.messages.firstIndex(where: { $0.id == id }) else {
            return stored.messages
        }
        stored.messages[index].deliveredAt = moment
        stored.messages[index].awaitsList = true
        write(stored, forSession: session)
        bumpRevision(forSession: session)
        return stored.messages
    }

    /// The chat was read after the computer took these messages, so its kept
    /// copy says from now on whether they stand in it.
    func chatWasRead(after ids: Set<String>, forSession session: String) {
        var stored = loadForUpdate(forSession: session)
        for index in stored.messages.indices where ids.contains(stored.messages[index].id) {
            stored.messages[index].awaitsList = false
        }
        write(stored, forSession: session)
        bumpRevision(forSession: session)
    }

    func noteClientMessageID(_ clientMessageID: String, id: String, forSession session: String) {
        var stored = loadForUpdate(forSession: session)
        guard let index = stored.messages.firstIndex(where: { $0.id == id }),
              stored.messages[index].clientMessageID != clientMessageID else { return }
        stored.messages[index].clientMessageID = clientMessageID
        write(stored, forSession: session)
        bumpRevision(forSession: session)
    }

    /// Records the upload paths a send appended to its words, so the landed
    /// turn can recognise exactly the text this phone sent.
    func noteUploadedPaths(_ paths: [String], id: String, forSession session: String) {
        var stored = loadForUpdate(forSession: session)
        let kept: [String]? = paths.isEmpty ? nil : paths
        guard let index = stored.messages.firstIndex(where: { $0.id == id }),
              stored.messages[index].uploadedPaths != kept else { return }
        stored.messages[index].uploadedPaths = kept
        write(stored, forSession: session)
        bumpRevision(forSession: session)
    }

    /// Claims a finished queued send and saves its replacement in the same write.
    /// Missing or changed originals mean the person has already dealt with it.
    /// Unlike an ordinary local echo, this claim must reach disk before dispatch.
    func replaceHeldSend(_ original: SentMessage, with replacement: SentMessage,
                         forSession session: String) -> [SentMessage]? {
        let previous = load(forSession: session)
        var stored = loadForUpdate(forSession: session)
        guard let index = stored.messages.firstIndex(where: { $0.id == original.id }),
              stored.messages[index].resentAsMessageID == nil,
              stored.messages[index].text == original.text,
              stored.messages[index].attachments == original.attachments else { return nil }
        stored.messages[index].resentAsMessageID = replacement.id
        stored.messages.append(replacement)
        if stored.messages.count > Self.perSessionLimit {
            stored.messages.removeFirst(stored.messages.count - Self.perSessionLimit)
        }
        stored.messages = Self.withinPreviewBudget(stored.messages)
        guard write(stored, forSession: session) else {
            sessions[session] = previous
            return nil
        }
        bumpRevision(forSession: session)
        return stored.messages
    }

    /// Removes one record, for a message that turned out not to have been sent.
    ///
    /// The optimistic path records a message before the daemon has accepted it, so
    /// a refusal has to take it back — otherwise the screen keeps showing a
    /// message the alfonso never received, which is the one failure this store
    /// must never produce: it is a local record of what THIS DEVICE sent, and a
    /// record of something that did not happen is worse than no record.
    @discardableResult
    func remove(id: String, forSession session: String) -> [SentMessage] {
        _ = removePersisted(id: id, forSession: session)
        return loadForUpdate(forSession: session).messages
    }

    @discardableResult
    func removePersisted(id: String, forSession session: String) -> Bool {
        var stored = loadForUpdate(forSession: session)
        stored.messages.removeAll { $0.id == id }
        let saved = write(stored, forSession: session)
        bumpRevision(forSession: session)
        return saved
    }

    /// Writes the destination first so reopening after either write can finish
    /// the move without losing the local record or its previews.
    func move(_ fallback: SentMessage, from source: String, to destination: String) async
        -> (source: [SentMessage], destination: [SentMessage])? {
        #if DEBUG
        await beforeMove?()
        #endif
        let id = fallback.id
        var old = loadForUpdate(forSession: source)
        var new = loadForUpdate(forSession: destination)
        if !new.messages.contains(where: { $0.id == id }) {
            let before = new
            let message = old.messages.first { $0.id == id } ?? fallback
            let index = new.messages.firstIndex { $0.sentAt > message.sentAt } ?? new.messages.endIndex
            new.messages.insert(message, at: index)
            new.messages = Self.withinPreviewBudget(new.messages)
            guard write(new, forSession: destination) else {
                sessions[destination] = .readable(before)
                return nil
            }
            bumpRevision(forSession: destination)
        }
        if old.messages.contains(where: { $0.id == id }) {
            let before = old
            old.messages.removeAll { $0.id == id }
            guard write(old, forSession: source) else {
                sessions[source] = .readable(before)
                return nil
            }
            bumpRevision(forSession: source)
        }
        return (old.messages, new.messages)
    }

    /// Persists a session's records.
    ///
    /// Failures are swallowed deliberately, for the same reason as in `append`: this
    /// store is a local convenience and a write problem must never be mistaken for a
    /// delivery problem.
    ///
    /// Records that could not be decoded are written back first, exactly as they
    /// were read, followed by the readable ones. The readable list is encoded once;
    /// raw unreadable elements are prefixed without trying to re-encode them.
    @discardableResult
    private func write(_ stored: StoredSession, forSession session: String) -> Bool {
        sessions[session] = .readable(stored)
        guard stored.isWritable else { return false }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard var data = try? encoder.encode(stored.messages) else { return false }
        if !stored.unreadable.isEmpty {
            data.removeFirst()
            var prefix = Data("[".utf8)
            prefix.append(contentsOf: stored.unreadable.joined(separator: Data(",".utf8)))
            if !stored.messages.isEmpty { prefix.append(contentsOf: Data(",".utf8)) }
            prefix.append(data)
            data = prefix
        }
        try? FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true)
        do {
            try data.write(to: fileURL(session), options: .atomic)
            return true
        } catch {
            return false
        }
    }

    /// One file per session, named by a digest rather than the session id:
    /// session ids are opaque daemon identifiers and need not be safe path
    /// components.
    ///
    /// SHA-256 rather than Swift's `Hasher`, which is seeded randomly per
    /// process — a file written under one launch's name would be looked up
    /// under a different name on the next, so nothing would ever be found and
    /// the store would appear to work while persisting nothing.
    private func fileURL(_ session: String) -> URL {
        let digest = SHA256.hash(data: Data(session.utf8))
        let name = digest.prefix(16).map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent("\(name).json")
    }
}
