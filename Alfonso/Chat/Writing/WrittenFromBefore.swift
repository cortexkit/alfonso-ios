import CryptoKit
import Foundation

extension WrittenStore {
    /// The cleanup plan is committed with the new rows. Until then the old
    /// records and bytes are untouched; afterwards only the plan is replayed.
    private struct LegacyCleanup: Codable {
        var wholeFolder = false
        var consumed: [[String]] = []
    }

    private struct LegacyDraft: Decodable {
        let key: Place
        let text: String
        let attachments: [LegacyAttachment]?
    }

    private struct LegacyAttachment: Decodable {
        let id: UUID
        let mime: String
        let filename: String
        let byteCount: Int
        let sha256: String
        let requestsPrompt: Bool
        let libraryReference: SentPhotoLibraryReference?
        let libraryVideo: ChatLibraryVideo?
        let hasThumbnail: Bool
    }

    private struct LegacyPointer: Decodable {
        let agent: String
        let chat: String
    }

    func migrateDrafts(into db: SQLiteFile) throws {
        guard let legacy else { return }
        let folders = try Self.contents(of: legacy)
        guard !folders.isEmpty else { return }
        let name: SQLiteFile.Value = .text("drafts")
        let cleanup: LegacyCleanup
        if let plan = try db.rows("SELECT cleanup FROM migration WHERE name = ?", [name], { $0.blob(0) }).first ?? nil {
            cleanup = try JSONDecoder().decode(LegacyCleanup.self, from: plan)
        } else {
            cleanup = try db.transaction {
                var plan = LegacyCleanup(wholeFolder: true)
                for folder in folders.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                    if folder.lastPathComponent == ".drafts" { continue }
                    guard try folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else {
                        plan.wholeFolder = false
                        continue
                    }
                    try migrate(folder, in: db, cleanup: &plan)
                }
                try beforeDiskChange(.beforeRows)
                try db.run("INSERT INTO migration (name, cleanup) VALUES (?, ?)", [name, .blob(try JSONEncoder().encode(plan))])
                try beforeDiskChange(.beforeCommit)
                return plan
            }
            try beforeDiskChange(.afterCommit)
        }
        if cleanup.wholeFolder {
            try removeLegacy(legacy)
        } else {
            for path in cleanup.consumed {
                guard path.count == 2, path.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("/") }) else {
                    throw Failure.damaged
                }
                try removeLegacy(path.reduce(legacy) { $0.appending(path: $1) })
            }
        }
    }

    private func migrate(_ folder: URL, in db: SQLiteFile, cleanup: inout LegacyCleanup) throws {
        let decoder = JSONDecoder()
        let entries = try Self.contents(of: folder).sorted { $0.lastPathComponent < $1.lastPathComponent }
        var drafts: [(URL, LegacyDraft)] = []
        var pointers: [(URL, LegacyPointer)] = []
        for url in entries where url.pathExtension == "json" {
            guard let size = Self.size(of: url), size <= UnsentDraftStore.largestFile else { continue }
            let data = try Data(contentsOf: url)
            if let draft = try? decoder.decode(LegacyDraft.self, from: data),
               folder.lastPathComponent == Self.legacyHash(draft.key.computer),
               url.deletingPathExtension().lastPathComponent == Self.legacyHash("\(draft.key.place.rawValue):\(draft.key.id)") {
                drafts.append((url, draft))
            } else if let pointer = try? decoder.decode(LegacyPointer.self, from: data),
                      url.deletingPathExtension().lastPathComponent == Self.legacyHash("agent:\(pointer.agent)") {
                pointers.append((url, pointer))
            }
        }
        let consumedBefore = cleanup.consumed.count
        for (url, draft) in drafts {
            let pointer = draft.key.place == .chat ? pointers.first { $0.1.chat == draft.key.id }?.1 : nil
            let attachments = url.deletingPathExtension().appendingPathExtension("files")
            let complete = try migrate(draft, from: attachments, agent: pointer?.agent, in: db)
            cleanup.consumed.append([folder.lastPathComponent, url.lastPathComponent])
            if complete { cleanup.consumed.append([folder.lastPathComponent, attachments.lastPathComponent]) }
        }
        for (url, pointer) in pointers {
            guard let draft = drafts.first(where: { $0.1.key.place == .chat && $0.1.key.id == pointer.chat })?.1 else { continue }
            try putChat(pointer.chat, ofAgent: pointer.agent, on: draft.key.computer, in: db)
            cleanup.consumed.append([folder.lastPathComponent, url.lastPathComponent])
        }
        let consumed = Set(cleanup.consumed.dropFirst(consumedBefore).map { $0[1] })
        if entries.contains(where: { !consumed.contains($0.lastPathComponent) }) { cleanup.wholeFolder = false }
    }

    private func migrate(_ draft: LegacyDraft, from folder: URL, agent: String?, in db: SQLiteFile) throws -> Bool {
        let key = try Self.key(draft.key)
        // A previous migration may have completed even if a legacy record
        // could not be removed. Never replace newer words with an old record.
        guard try draftWords(key, in: db) == nil else { return true }
        var about = DraftAbout(agent: agent)
        try putDraft(key, words: draft.text, about: about, in: db)
        for (position, attachment) in (draft.attachments ?? []).enumerated() {
            let stem = folder.appending(path: attachment.id.uuidString)
            let bytes = stem.appendingPathExtension("bin")
            guard Self.size(of: bytes) == attachment.byteCount else { about.lostAttachments = true; continue }
            let source = ChatAttachmentFile(url: bytes, byteCount: attachment.byteCount, sha256: attachment.sha256)
            var file = NewFile(id: UUID().uuidString, bytes: .file(source), name: attachment.filename,
                               mime: attachment.mime, size: attachment.byteCount, sha256: attachment.sha256)
            let name = try saveBytes(file, onlyLink: true)
            let oldThumbnail = stem.appendingPathExtension("thumb")
            let thumbnailSize = attachment.hasThumbnail ? Self.size(of: oldThumbnail) : nil
            if let thumbnailSize {
                let thumb = ChatAttachmentFile(url: oldThumbnail, byteCount: thumbnailSize, sha256: "")
                try save(.file(thumb), to: thumbnail(for: name), onlyLink: true)
            }
            file.about = try JSONEncoder().encode(AttachmentAbout(
                stage: attachment.id, requestsPrompt: attachment.requestsPrompt, libraryReference: attachment.libraryReference,
                libraryVideo: attachment.libraryVideo, hasThumbnail: thumbnailSize != nil))
            try insert(file, storedAs: name, ownedBy: .draft(key), at: position, in: db)
        }
        if about.lostAttachments { try putDraft(key, words: draft.text, about: about, in: db) }
        return !about.lostAttachments
    }

    private func removeLegacy(_ url: URL) throws {
        try beforeDiskChange(.beforeRemove)
        try Self.removeIfPresent(url)
        try beforeDiskChange(.afterRemove)
    }

    static func legacyHash(_ identity: String) -> String {
        SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
