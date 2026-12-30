import Foundation

extension WrittenStore {
    struct DraftChange: Sendable {
        let key: Place
        let agent: String?
        let text: String
        let attachments: [StagedComposerAttachment]

        var isEmpty: Bool { text.isEmpty && attachments.isEmpty }
    }

    struct Draft: Sendable {
        let words: String
        let agent: String?
        let attachments: [StagedComposerAttachment]
        let lostAttachments: Bool
    }

    struct AttachmentAbout: Codable {
        let stage: UUID
        let requestsPrompt: Bool
        let libraryReference: SentPhotoLibraryReference?
        let libraryVideo: ChatLibraryVideo?
        let hasThumbnail: Bool
    }

    struct DraftAbout: Codable {
        let agent: String?
        var lostAttachments = false
    }

    static var changedNow: SQLiteFile.Value { .integer(Int64(Date().timeIntervalSince1970 * 1000)) }

    static func key(_ place: Place) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return String(decoding: try encoder.encode(place), as: UTF8.self)
    }

    static func place(_ key: String) throws -> Place {
        try JSONDecoder().decode(Place.self, from: Data(key.utf8))
    }

    func draftWords(_ key: String, in db: SQLiteFile) throws -> String? {
        try db.rows("SELECT words FROM draft WHERE place = ?", [.text(key)]) { $0.text(0) }.first ?? nil
    }

    func draft(_ place: Place) -> Stored<Draft?> {
        read { db in
            let key = try Self.key(place)
            guard let (words, about) = try db.rows("SELECT words, about FROM draft WHERE place = ?", [.text(key)], { row in
                (row.text(0) ?? "", Self.draftAbout(row.text(1)))
            }).first else { return nil }
            let saved = try files(of: .draft(key), in: db)
            let attachments = try saved.compactMap { try restore($0, needsItsOwnName: false) }
            return Draft(words: words, agent: about?.agent, attachments: attachments,
                         lostAttachments: about?.lostAttachments == true || attachments.count != saved.count)
        }
    }

    func lastChat(ofAgent agent: String, on computer: String) -> String? {
        if case .value(let chat) = read({ db in
            try db.rows("SELECT chat FROM last_chat WHERE computer = ? AND agent = ?", [.text(computer), .text(agent)]) {
                $0.text(0)
            }.first ?? nil
        }) { return chat }
        return nil
    }

    func drafts() async -> Stored<[UnsentDraftStore.Summary]> {
        await onWriter {
            self.result {
                try self.open().rows("""
                    SELECT place, words, about, (SELECT count(*) FROM file WHERE draft = place) FROM draft
                    """) { row in
                    let about = Self.draftAbout(row.text(2))
                    return try UnsentDraftStore.Summary(key: Self.place(row.text(0) ?? ""), agent: about?.agent,
                                                       text: row.text(1) ?? "", files: Int(row.integer(3) ?? 0))
                }
            }
        }
    }

    /// The files of a message as a field stages them. `areIncomplete`: some are gone from the disk for good. Unavailable when one that is
    /// there can't be taken out just now, for example on a full disk. Then the message has to stay as it is, or that file would be lost.
    func attachments(ofMessage id: String) async -> Stored<(found: [StagedComposerAttachment], areIncomplete: Bool)> {
        await onWriter {
            self.result {
                let kept = try self.files(of: .message(id), in: self.open())
                let found = try kept.compactMap { try self.restore($0, needsItsOwnName: true) }
                return (found, found.count != kept.count)
            }
        }
    }

    func write(_ change: DraftChange, in db: SQLiteFile, released: inout Set<String>) throws {
        if change.isEmpty { try deleteDraft(change.key, in: db, released: &released) }
        else { try saveDraft(change, in: db, released: &released) }
    }

    func write(drafts changes: [DraftChange]) async -> Bool {
        guard !changes.isEmpty else { return true }
        return await onWriter {
            self.mutate { db, released in
                // A move may name the same file at its destination. Keep the
                // old rows available until the destination owns its bytes.
                for change in changes where !change.isEmpty {
                    try self.saveDraft(change, in: db, released: &released)
                }
                for change in changes where change.isEmpty {
                    try self.deleteDraft(change.key, in: db, released: &released)
                }
            }
        }
    }

    func forgetDrafts(on computer: String) async -> Bool {
        await filterDrafts { $0 == computer }
    }

    func keepDrafts(on computers: Set<String>) async -> Bool {
        await filterDrafts { !computers.contains($0) }
    }

    private func filterDrafts(removing matches: @escaping @Sendable (String) -> Bool) async -> Bool {
        await onWriter {
            self.mutate { db, released in
                for place in try db.rows("SELECT place FROM draft", [], { try Self.place($0.text(0) ?? "") }) where matches(place.computer) {
                    try self.deleteDraft(place, in: db, released: &released)
                }
                for computer in try db.rows("SELECT DISTINCT computer FROM last_chat", [], { $0.text(0) ?? "" }) where matches(computer) {
                    try self.beforeDiskChange(.beforeRows)
                    try db.run("DELETE FROM last_chat WHERE computer = ?", [.text(computer)])
                }
            }
        }
    }

    func putDraft(_ key: String, words: String, about: DraftAbout, in db: SQLiteFile) throws {
        let encoded = String(decoding: try JSONEncoder().encode(about), as: UTF8.self)
        try beforeDiskChange(.beforeRows)
        try db.run("""
            INSERT INTO draft(place, words, about, changed) VALUES (?, ?, ?, ?)
                ON CONFLICT(place) DO UPDATE SET words = excluded.words, about = excluded.about, changed = excluded.changed
            """, [.text(key), .text(words), .text(encoded), Self.changedNow])
    }

    func putChat(_ chat: String, ofAgent agent: String, on computer: String, in db: SQLiteFile) throws {
        try beforeDiskChange(.beforeRows)
        try db.run("""
            INSERT INTO last_chat(computer, agent, chat) VALUES (?, ?, ?)
                ON CONFLICT(computer, agent) DO UPDATE SET chat = excluded.chat
            """, [.text(computer), .text(agent), .text(chat)])
    }

    func deleteDraft(_ place: Place, in db: SQLiteFile, released: inout Set<String>) throws {
        let key = try Self.key(place)
        released.formUnion(try files(of: .draft(key), in: db).map(\.storedAs))
        try beforeDiskChange(.beforeRows)
        try db.run("DELETE FROM draft WHERE place = ?", [.text(key)])
        if place.place == .chat {
            try beforeDiskChange(.beforeRows)
            try db.run("DELETE FROM last_chat WHERE computer = ? AND chat = ?", [.text(place.computer), .text(place.id)])
        }
    }

    private func saveDraft(_ change: DraftChange, in db: SQLiteFile, released: inout Set<String>) throws {
        let key = try Self.key(change.key)
        let owner = Owner.draft(key)
        let before = try files(of: owner, in: db)
        var reused: Set<String> = []
        try putDraft(key, words: change.text, about: DraftAbout(agent: change.agent), in: db)
        try removeFiles(of: owner, in: db, released: &released)
        for (position, stage) in change.attachments.enumerated() {
            guard let attachment = stage.preparedAttachment else { continue }
            let digest = attachment.sha256
            let known = before.first {
                Self.attachmentAbout($0)?.stage == stage.id && $0.size == attachment.byteCount && $0.sha256 == digest &&
                    Self.size(of: url(for: $0.storedAs)) == $0.size
            }
            let knownThumbnail = known.map {
                Self.attachmentAbout($0)?.hasThumbnail == true && Self.size(of: thumbnail(for: $0.storedAs)) != nil
            } ?? false
            let reusable = stage.hasThumbnail && !knownThumbnail ? nil : known
            let bytes: Bytes = if let reusable { .stored(reusable.storedAs) }
                else if let file = attachment.file { .file(file) } else { .data(attachment.data) }
            let id = known.flatMap { reused.insert($0.id).inserted ? $0.id : nil } ?? UUID().uuidString
            var file = NewFile(id: id, bytes: bytes,
                               name: attachment.filename, mime: attachment.mime, size: attachment.byteCount, sha256: digest)
            let name = try saveBytes(file)
            let hasThumbnail = try reusable != nil ? knownThumbnail : saveThumbnail(of: stage, as: name)
            file.about = try JSONEncoder().encode(AttachmentAbout(
                stage: stage.id, requestsPrompt: attachment.requestsPrompt, libraryReference: attachment.libraryReference,
                libraryVideo: attachment.libraryVideo, hasThumbnail: hasThumbnail))
            try insert(file, storedAs: name, ownedBy: owner, at: position, in: db)
        }
        if let agent = change.agent, change.key.place == .chat {
            try putChat(change.key.id, ofAgent: agent, on: change.key.computer, in: db)
        }
    }

    private func saveThumbnail(of stage: StagedComposerAttachment, as name: String) throws -> Bool {
        if let data = stage.transcriptThumbnail {
            return try save(.data(data), to: thumbnail(for: name), optional: true)
        } else if let thumb = stage.savedThumbnail, let size = Self.size(of: thumb.url) {
            let source = ChatAttachmentFile(url: thumb.url, byteCount: size, sha256: "")
            return try save(.file(source), to: thumbnail(for: name), optional: true)
        } else { return false }
    }

    private static func draftAbout(_ about: String?) -> DraftAbout? {
        about.flatMap { try? JSONDecoder().decode(DraftAbout.self, from: Data($0.utf8)) }
    }

    private static func attachmentAbout(_ file: File) -> AttachmentAbout? {
        file.about.flatMap { try? JSONDecoder().decode(AttachmentAbout.self, from: $0) }
    }

    /// Nil for one that is gone or damaged. With `needsItsOwnName`, what is stored here may go while the field still shows the file.
    private func restore(_ stored: File, needsItsOwnName: Bool) throws -> StagedComposerAttachment? {
        let source = url(for: stored.storedAs)
        guard Self.size(of: source) == stored.size else { return nil }
        let file: ChatAttachmentFile
        do {
            let link = try ChatAttachmentFile.draftLink(to: source, in: directory, pathExtension: (stored.name as NSString).pathExtension)
            file = ChatAttachmentFile(url: link, byteCount: stored.size, sha256: stored.sha256, removeOnRelease: true)
        } catch where !needsItsOwnName {
            file = ChatAttachmentFile(url: source, byteCount: stored.size, sha256: stored.sha256)
        }
        let about = Self.attachmentAbout(stored)
        var attachment = MessageAttachment(mime: stored.mime, filename: stored.name, file: file,
                                           requestsPrompt: about?.requestsPrompt ?? true)
        attachment.libraryReference = about?.libraryReference
        attachment.libraryVideo = about?.libraryVideo
        let thumbnail = about?.hasThumbnail == true ? try? SavedThumbnail(linking: thumbnail(for: stored.storedAs), in: directory) : nil
        return StagedComposerAttachment(restoring: attachment, id: about?.stage ?? UUID(uuidString: stored.id) ?? UUID(), thumbnail: thumbnail)
    }
}
