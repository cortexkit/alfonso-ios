import Foundation

// What the app and its share extension exchange through the App Group
// container's Share folder. The app writes the targets the share sheet
// offers; the extension leaves behind each share its own share session proved
// it never sent, for the app to send, and each share that may have arrived,
// for the app to list (see ShareSending.swift). Both are compiled into both
// targets from this one file, so the two programs can never disagree about
// the format.

/// The App Group folder the app and the share extension exchange files in.
package enum ShareFolder {
    package static func root(fileManager: FileManager = .default) -> URL? {
        folder(in: AppGroup.container(fileManager: fileManager))
    }

    package static func folder(in group: URL?) -> URL? {
        group?.appendingPathComponent("Share", isDirectory: true)
    }

    /// Writes `data` to `url` in one step, creating the folder first, so a
    /// reader in the other program sees the old file or the new one, never part.
    package static func write(_ data: Data, to url: URL, fileManager: FileManager = .default) throws {
        try fileManager.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }

    /// Like `write`, and also on disk before it returns: the file and the
    /// folder entry naming it are flushed, so a share handed over survives the
    /// process or the phone stopping right after. Used where another record
    /// (the share ledger) is committed on the strength of this file existing.
    package static func writeDurably(_ data: Data, to url: URL, fileManager: FileManager = .default) throws {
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
package struct ShareTargets: Codable, Equatable, Sendable {
    /// Raised when the format changes; an extension that finds another
    /// version offers no targets rather than misreading them.
    package static let currentVersion = 1

    package var version: Int = Self.currentVersion
    package var agents: [Agent]
    package var rooms: [Room]
    /// Whether two or more computers are paired, so each target names its
    /// computer. With one, naming it says nothing.
    package var namesComputers: Bool
    /// The identity fields the app's management client adds to each call,
    /// so a share session's call matches the app's own exactly. Nil in a file
    /// written before they were published; the share sheet then hands every
    /// share to the app.
    package var caller: ShareCaller?

    /// An agent with a chat to share into: the session its chat screen opens.
    package struct Agent: Codable, Equatable, Sendable, Identifiable {
        package var agentId: String
        package var name: String
        /// The paired computer running the agent (`ManagementClient.computerID`).
        package var computer: String
        package var computerName: String
        package var session: String
        package var harness: String?
        package var route: Route? = nil
        package var id: String { agentId }

        package init(agentId: String, name: String, computer: String, computerName: String, session: String, harness: String? = nil, route: Route? = nil) {
            self.agentId = agentId
            self.name = name
            self.computer = computer
            self.computerName = computerName
            self.session = session
            self.harness = harness
            self.route = route
        }
    }

    /// A confirmed runner destination, not a guess from an agent's residence.
    package struct Route: Codable, Equatable, Sendable {
        package let module: String
        package var harness: String

        package init(module: String, harness: String) {
            // Older target lists and pending shares named the previous reader.
            // Keep the session's harness while moving its operations to the current reader.
            self.module = module == ChatRouting.Runner.thalamus ? ChatRouting.readerModule : module
            self.harness = harness
        }

        private enum CodingKeys: String, CodingKey { case module, harness }

        package init(from decoder: any Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            self.init(module: try values.decode(String.self, forKey: .module),
                      harness: try values.decode(String.self, forKey: .harness))
        }
    }

    /// A room the person can post in.
    package struct Room: Codable, Equatable, Sendable, Identifiable {
        package var roomId: String
        package var title: String
        /// The paired computer whose prefrontal keeps the room.
        package var computer: String
        package var computerName: String
        package var id: String { computer + "\u{1}" + roomId }

        package init(roomId: String, title: String, computer: String, computerName: String) {
            self.roomId = roomId
            self.title = title
            self.computer = computer
            self.computerName = computerName
        }
    }

    package static func file(in root: URL) -> URL { root.appendingPathComponent("targets.json") }

    package static func load(from root: URL) -> ShareTargets? {
        guard let data = try? Data(contentsOf: file(in: root)),
              let targets = try? JSONDecoder().decode(ShareTargets.self, from: data),
              targets.version == currentVersion
        else { return nil }
        return targets
    }

    package func save(to root: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try ShareFolder.write(encoder.encode(self), to: Self.file(in: root))
    }

    package init(version: Int = Self.currentVersion, agents: [Agent], rooms: [Room], namesComputers: Bool, caller: ShareCaller? = nil) {
        self.version = version
        self.agents = agents
        self.rooms = rooms
        self.namesComputers = namesComputers
        self.caller = caller
    }
}

/// A share handed to the app to send through its own session, under the same
/// id. The id is the message's `clientMessageId` for an agent and the post's
/// `sendId` for a room. The extension writes one only when the share ledger
/// proves the share session never ran it (`ShareHandOff`).
package struct ShareInboxItem: Codable, Equatable, Sendable, Identifiable {
    package var id: String
    package var createdAt: Date
    package var target: Target
    package var text: String
    package var state: State
    /// Opaque App Group file references; image bytes never enter inbox JSON.
    package var photos: [SharePhoto]? = nil
    package var files: [ShareFile]? = nil
    package var route: ShareTargets.Route? = nil

    package var attachmentCount: Int { (photos?.count ?? 0) + (files?.count ?? 0) }

    package enum Target: Codable, Equatable, Sendable {
        case agent(agentId: String, session: String, harness: String?, computer: String)
        case room(roomId: String, computer: String)
    }

    package enum State: String, Codable, Sendable {
        /// Nothing reached the computer: the app may send it as new.
        case notSent
        /// Written by an earlier build of the share sheet for a share it
        /// couldn't confirm. The app now treats it like a share that may have
        /// arrived: listed for the person, never sent again.
        case uncertain
        /// The account closed before this share could be sent.
        case accountDeleted
    }

    package static func folder(in root: URL) -> URL { root.appendingPathComponent("Inbox", isDirectory: true) }

    /// Each share is its own file, so the extension adding one and the app
    /// removing another never touch the same file.
    package static func file(id: String, in root: URL) -> URL {
        folder(in: root).appendingPathComponent(id + ".json")
    }

    package func save(to root: URL) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try ShareFolder.writeDurably(encoder.encode(self), to: Self.file(id: id, in: root))
    }

    /// Every share waiting in the inbox, oldest first. A file that doesn't
    /// decode is left in place, because deleting it would lose a share an
    /// older or newer app might still read.
    package static func loadAll(from root: URL, fileManager: FileManager = .default) -> [ShareInboxItem] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let files = (try? fileManager.contentsOfDirectory(
            at: folder(in: root), includingPropertiesForKeys: nil)) ?? []
        return files
            .filter { $0.pathExtension == "json" }
            .compactMap { try? decoder.decode(ShareInboxItem.self, from: Data(contentsOf: $0)) }
            .sorted { $0.createdAt < $1.createdAt }
    }

    package static func remove(id: String, from root: URL, fileManager: FileManager = .default) {
        try? fileManager.removeItem(at: file(id: id, in: root))
    }

    package static func refusedAfterDeletion(in root: URL) -> [Self] {
        (loadAll(from: root) + SharePending.loadAll(from: root).map(\.item)).filter { $0.state == .accountDeleted }
    }

    package init(id: String, createdAt: Date, target: Target, text: String, state: State, photos: [SharePhoto]? = nil, files: [ShareFile]? = nil, route: ShareTargets.Route? = nil) {
        self.id = id
        self.createdAt = createdAt
        self.target = target
        self.text = text
        self.state = state
        self.photos = photos
        self.files = files
        self.route = route
    }
}

package struct SharePhoto: Codable, Equatable, Sendable {
    package let file: String
    package static let maximumCount = 4
    package static let maximumBytes = 20 * 1_048_576

    package static func folder(_ root: URL) -> URL { root.appendingPathComponent("Photos", isDirectory: true) }

    package func url(in root: URL) throws -> URL {
        guard !file.isEmpty, file == URL(fileURLWithPath: file).lastPathComponent,
              !file.contains(".."), !file.contains("/") else { throw CocoaError(.fileReadInvalidFileName) }
        return Self.folder(root).appendingPathComponent(file)
    }

    package func read(in root: URL) throws -> Data {
        let url = try url(in: root)
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size > 0, size <= Self.maximumBytes else { throw CocoaError(.fileReadCorruptFile) }
        return try Data(contentsOf: url)
    }

    package func copy(for share: String, index: Int, in root: URL) throws -> SharePhoto {
        let photo = SharePhoto(file: share + "-\(index).jpg")
        try ShareFolder.writeDurably(read(in: root), to: photo.url(in: root))
        return photo
    }

    package static func remove(share: String, root: URL?) {
        guard let root else { return }
        for index in 0..<maximumCount {
            let photo = SharePhoto(file: share + "-\(index).jpg")
            if let url = try? photo.url(in: root) { try? FileManager.default.removeItem(at: url) }
        }
    }

    /// A cancelled extension can leave a draft without inbox metadata. The share
    /// ledger's retention is thirty days; photo files use the same bound.
    package static func prune(root: URL, now: Date = Date()) {
        guard let kept = ShareRecords.photos(in: root) else { return }
        let files = (try? FileManager.default.contentsOfDirectory(at: folder(root),
            includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for file in files where !kept.contains(file.lastPathComponent) {
            if let date = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
               now.timeIntervalSince(date) > 30 * 24 * 60 * 60 {
                try? FileManager.default.removeItem(at: file)
            }
        }
    }

    package init(file: String) {
        self.file = file
    }
}

/// The files that shares still need, however old they are. The app may not have been opened for a month, and a share that waits for it goes
/// with all of its photos and documents.
enum ShareRecords {
    static func photos(in root: URL) -> Set<String>? {
        items(in: root).map { Set($0.flatMap(\.photos).map(\.file)) }
    }

    static func files(in root: URL) -> Set<String>? {
        items(in: root).map { Set($0.flatMap(\.files).compactMap { try? $0.url(in: root).lastPathComponent }) }
    }

    /// Nil when a folder can't be read now, so that nobody knows what is still needed.
    private static func items(in root: URL) -> [(photos: [SharePhoto], files: [ShareFile])]? {
        for folder in [ShareInboxItem.folder(in: root), SharePending.folder(in: root), ShareDeliveredPhotos.folder(root)] {
            do { _ = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) }
            catch CocoaError.fileReadNoSuchFile { continue }
            catch { return nil }
        }
        let items = ShareInboxItem.loadAll(from: root) + ShareDeliveredPhotos.load(from: root).map(\.item)
        return items.map { ($0.photos ?? [], $0.files ?? []) } + SharePending.loadAll(from: root).map { pending in
            let sent = pending.upload?.photos ?? []
            return ((pending.item.photos ?? []) + sent.compactMap(\.source), (pending.item.files ?? []) + sent.compactMap(\.file))
        }
    }
}

/// The signal the extension posts after leaving a share in the inbox, so a
/// running app sends it at once rather than at its next activation.
package enum ShareInboxSignal {
    package static let name = "io.cortexkit.alfonso.share-inbox"

    package static var notificationName: CFNotificationName { CFNotificationName(name as CFString) }

    package static func post() {
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(), notificationName, nil, nil, true)
    }
}

/// The message a share becomes: the person's note, then what they shared.
/// A link becomes a Markdown link with its page title, which every Alfonso
/// app and agent reads; other shared text goes in as written.
package enum ShareMessage {
    package static func text(note: String, link: URL?, title: String?, sharedText: String?) -> String {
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
