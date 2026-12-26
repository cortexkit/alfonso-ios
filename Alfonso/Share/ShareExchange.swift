import Foundation

// What the app and its share extension exchange through the App Group
// container's Share folder. The app writes the targets the share sheet
// offers; the extension leaves behind each share its own share session proved
// it never sent, for the app to send, and each share that may have arrived,
// for the app to list (see ShareSending.swift). Both are compiled into both
// targets from this one file, so the two programs can never disagree about
// the format.

/// The App Group folder the app and the share extension exchange files in.
enum ShareFolder {
    static func root(fileManager: FileManager = .default) -> URL? {
        folder(in: AppGroup.container(fileManager: fileManager))
    }

    static func folder(in group: URL?) -> URL? {
        group?.appendingPathComponent("Share", isDirectory: true)
    }

    /// Writes `data` to `url` in one step, creating the folder first, so a
    /// reader in the other program sees the old file or the new one, never part.
    static func write(_ data: Data, to url: URL, fileManager: FileManager = .default) throws {
        try fileManager.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }

    /// Like `write`, and also on disk before it returns: the file and the
    /// folder entry naming it are flushed, so a share handed over survives the
    /// process or the phone stopping right after. Used where another record
    /// (the share ledger) is committed on the strength of this file existing.
    static func writeDurably(_ data: Data, to url: URL, fileManager: FileManager = .default) throws {
        let folder = url.deletingLastPathComponent()
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        let temporary = folder.appendingPathComponent(".\(UUID().uuidString).tmp")
        guard fileManager.createFile(atPath: temporary.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        do {
            let handle = try FileHandle(forWritingTo: temporary)
            defer { try? handle.close() }
            try handle.write(contentsOf: data)
            try handle.synchronize()
            guard rename(temporary.path, url.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
        } catch {
            try? fileManager.removeItem(at: temporary)
            throw error
        }
        let directory = open(folder.path, O_RDONLY)
        if directory >= 0 {
            _ = fsync(directory)
            close(directory)
        }
    }
}

/// The agents and rooms the share sheet offers, written by the app whenever
/// its agent list or rooms list changes. The extension never reads the app's
/// own caches: this file is its whole picture of the fleet.
struct ShareTargets: Codable, Equatable, Sendable {
    /// Raised when the format changes; an extension that finds another
    /// version offers no targets rather than misreading them.
    static let currentVersion = 1

    var version: Int = Self.currentVersion
    var agents: [Agent]
    var rooms: [Room]
    /// Whether two or more computers are paired, so each target names its
    /// computer. With one, naming it says nothing.
    var namesComputers: Bool
    /// The identity fields the app's management client adds to each call,
    /// so a share session's call matches the app's own exactly. Nil in a file
    /// written before they were published; the share sheet then hands every
    /// share to the app.
    var caller: ShareCaller?

    /// An agent with a chat to share into: the session its chat screen opens.
    struct Agent: Codable, Equatable, Sendable, Identifiable {
        var agentId: String
        var name: String
        /// The paired computer running the agent (`ManagementClient.computerID`).
        var computer: String
        var computerName: String
        var session: String
        var harness: String?
        var route: Route? = nil
        var id: String { agentId }
    }

    /// A confirmed runner destination, not a guess from an agent's residence.
    struct Route: Codable, Equatable, Sendable {
        let module: String
        var harness: String

        init(module: String, harness: String) {
            // Older target lists and pending shares named the previous reader.
            // Keep the session's harness while moving its operations to the current reader.
            self.module = module == ChatRouting.Runner.thalamus ? ChatRouting.readerModule : module
            self.harness = harness
        }

        private enum CodingKeys: String, CodingKey { case module, harness }

        init(from decoder: any Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            self.init(module: try values.decode(String.self, forKey: .module),
                      harness: try values.decode(String.self, forKey: .harness))
        }
    }

    /// A room the person can post in.
    struct Room: Codable, Equatable, Sendable, Identifiable {
        var roomId: String
        var title: String
        /// The paired computer whose prefrontal keeps the room.
        var computer: String
        var computerName: String
        var id: String { computer + "\u{1}" + roomId }
    }

    static func file(in root: URL) -> URL { root.appendingPathComponent("targets.json") }

    static func load(from root: URL) -> ShareTargets? {
        guard let data = try? Data(contentsOf: file(in: root)),
              let targets = try? JSONDecoder().decode(ShareTargets.self, from: data),
              targets.version == currentVersion
        else { return nil }
        return targets
    }

    func save(to root: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try ShareFolder.write(encoder.encode(self), to: Self.file(in: root))
    }
}

/// A share handed to the app to send through its own session, under the same
/// id. The id is the message's `clientMessageId` for an agent and the post's
/// `sendId` for a room. The extension writes one only when the share ledger
/// proves the share session never ran it (`ShareHandOff`).
struct ShareInboxItem: Codable, Equatable, Sendable, Identifiable {
    var id: String
    var createdAt: Date
    var target: Target
    var text: String
    var state: State
    /// Opaque App Group file references; image bytes never enter inbox JSON.
    var photos: [SharePhoto]? = nil
    var files: [ShareFile]? = nil
    var route: ShareTargets.Route? = nil
    var waitsForAgentMove: Bool? = nil
    var moveRefusedAt: Date? = nil

    var attachmentCount: Int { (photos?.count ?? 0) + (files?.count ?? 0) }

    enum Target: Codable, Equatable, Sendable {
        case agent(agentId: String, session: String, harness: String?, computer: String)
        case room(roomId: String, computer: String)
    }

    enum State: String, Codable, Sendable {
        /// Nothing reached the computer: the app may send it as new.
        case notSent
        /// Written by an earlier build of the share sheet for a share it
        /// couldn't confirm. The app now treats it like a share that may have
        /// arrived: listed for the person, never sent again.
        case uncertain
        /// The account closed before this share could be sent.
        case accountDeleted
    }

    static func folder(in root: URL) -> URL { root.appendingPathComponent("Inbox", isDirectory: true) }

    /// Each share is its own file, so the extension adding one and the app
    /// removing another never touch the same file.
    static func file(id: String, in root: URL) -> URL {
        folder(in: root).appendingPathComponent(id + ".json")
    }

    func save(to root: URL) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try ShareFolder.writeDurably(encoder.encode(self), to: Self.file(id: id, in: root))
    }

    /// Every share waiting in the inbox, oldest first. A file that doesn't
    /// decode is left in place, because deleting it would lose a share an
    /// older or newer app might still read.
    static func loadAll(from root: URL, fileManager: FileManager = .default) -> [ShareInboxItem] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let files = (try? fileManager.contentsOfDirectory(
            at: folder(in: root), includingPropertiesForKeys: nil)) ?? []
        return files
            .filter { $0.pathExtension == "json" }
            .compactMap { try? decoder.decode(ShareInboxItem.self, from: Data(contentsOf: $0)) }
            .sorted { $0.createdAt < $1.createdAt }
    }

    static func remove(id: String, from root: URL, fileManager: FileManager = .default) {
        try? fileManager.removeItem(at: file(id: id, in: root))
    }

    static func refusedAfterDeletion(in root: URL) -> [Self] {
        (loadAll(from: root) + SharePending.loadAll(from: root).map(\.item)).filter { $0.state == .accountDeleted }
    }
}

enum ShareAttachmentRoomRestriction {
    static func message(hasPhotos: Bool, hasFiles: Bool) -> String? {
        switch (hasPhotos, hasFiles) {
        case (false, false): nil
        case (true, false): "Photos can be shared to Fonsos. Rooms accept text only."
        case (false, true): "Files can be shared to Fonsos. Rooms accept text only."
        case (true, true): "Photos and files can be shared to Fonsos. Rooms accept text only."
        }
    }
}

struct SharePhoto: Codable, Equatable, Sendable {
    let file: String
    static let maximumCount = 4
    static let maximumBytes = 20 * 1_048_576

    static func folder(_ root: URL) -> URL { root.appendingPathComponent("Photos", isDirectory: true) }

    func url(in root: URL) throws -> URL {
        guard !file.isEmpty, file == URL(fileURLWithPath: file).lastPathComponent,
              !file.contains(".."), !file.contains("/") else { throw CocoaError(.fileReadInvalidFileName) }
        return Self.folder(root).appendingPathComponent(file)
    }

    func read(in root: URL) throws -> Data {
        let url = try url(in: root)
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size > 0, size <= Self.maximumBytes else { throw CocoaError(.fileReadCorruptFile) }
        return try Data(contentsOf: url)
    }

    func copy(for share: String, index: Int, in root: URL) throws -> SharePhoto {
        let photo = SharePhoto(file: share + "-\(index).jpg")
        try ShareFolder.writeDurably(read(in: root), to: photo.url(in: root))
        return photo
    }

    static func remove(share: String, root: URL?) {
        guard let root else { return }
        for index in 0..<maximumCount {
            let photo = SharePhoto(file: share + "-\(index).jpg")
            if let url = try? photo.url(in: root) { try? FileManager.default.removeItem(at: url) }
        }
    }

    /// A cancelled extension can leave a draft without inbox metadata. The share
    /// ledger's retention is thirty days; photo files use the same bound.
    static func prune(root: URL, now: Date = Date(), preserving: Set<String> = []) {
        let kept = preserving.union(ShareInboxItem.refusedAfterDeletion(in: root).flatMap { ($0.photos ?? []).map(\.file) })
        let files = (try? FileManager.default.contentsOfDirectory(at: folder(root),
            includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for file in files where !kept.contains(file.lastPathComponent) {
            if let date = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
               now.timeIntervalSince(date) > 30 * 24 * 60 * 60 {
                try? FileManager.default.removeItem(at: file)
            }
        }
    }
}

/// The signal the extension posts after leaving a share in the inbox, so a
/// running app sends it at once rather than at its next activation.
enum ShareInboxSignal {
    static let name = "io.cortexkit.alfonso.share-inbox"

    static var notificationName: CFNotificationName { CFNotificationName(name as CFString) }

    static func post() {
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(), notificationName, nil, nil, true)
    }
}

/// The message a share becomes: the person's note, then what they shared.
/// A link becomes a Markdown link with its page title, which every Alfonso
/// app and agent reads; other shared text goes in as written.
enum ShareMessage {
    static func text(note: String, link: URL?, title: String?, sharedText: String?) -> String {
        var parts: [String] = []
        let trimmedNote = note.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedNote.isEmpty { parts.append(trimmedNote) }
        if let link {
            let label = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            parts.append(label.isEmpty ? link.absoluteString : "[\(escaped(label))](\(link.absoluteString))")
        }
        if let sharedText {
            let trimmed = sharedText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, trimmed != link?.absoluteString { parts.append(trimmed) }
        }
        return parts.joined(separator: "\n\n")
    }

    /// Brackets and backslashes in a page title would end or break the
    /// Markdown link's label, so they're escaped.
    private static func escaped(_ label: String) -> String {
        var out = ""
        for character in label {
            if character == "[" || character == "]" || character == "\\" { out.append("\\") }
            out.append(character)
        }
        return out
    }
}
