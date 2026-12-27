import CryptoKit
import Foundation
import os
import UIKit

/// Keeps what is written in a chat or a room but not sent yet, so the words,
/// photos and files are in the field again after iOS closes the app.
///
/// Each draft is a small record of its own, with its files in a folder beside
/// it. The record is read on the main thread the first time its chat or room
/// asks, which is before the person can type there, and written by an actor
/// after typing pauses. Under Application Support and left out of backups,
/// like the messages the outbox holds.
@MainActor
final class UnsentDraftStore {
    struct Key: Hashable, Codable, Sendable {
        enum Place: String, Codable, Sendable { case chat, room }

        /// The computer's public key (`PairedComputer.id`), never its name.
        let computer: String
        let place: Place
        /// The chat's session id, or the room's id.
        let id: String
    }

    nonisolated static var standardDirectory: URL { AppStores.current.places.unsentDrafts }

    static var shared: UnsentDraftStore { AppStores.current.unsentDrafts }

    /// The app sets no length limit on a typed message. This is far more than
    /// anyone types, and still quick to read on the main thread.
    nonisolated static let largestFile = 1_048_576

    private struct State {
        var text = ""
        var attachments: [StagedComposerAttachment] = []
        /// Whether a saved photo or file couldn't be brought back and the
        /// person hasn't been told yet.
        var lostAttachments = false
        /// Messages that left the field and that the outbox doesn't hold on
        /// disk yet, oldest first.
        var sending: [(id: String, text: String, attachments: [StagedComposerAttachment])] = []
        /// The Fonso whose chat this is, when known.
        var agent: String?

        var savedText: String {
            (sending.map(\.text) + [text]).filter { !$0.isEmpty }.joined(separator: "\n\n")
        }

        /// Only prepared ones: before that there is no file to keep.
        var savedAttachments: [StagedComposerAttachment] {
            (sending.flatMap(\.attachments) + attachments).filter { $0.preparedAttachment != nil }
        }

        var isEmpty: Bool { savedText.isEmpty && savedAttachments.isEmpty }
    }

    private let files: UnsentDraftFiles
    private let holdsBackgroundTime: Bool
    private let pairedComputers: (@MainActor () -> Set<String>?)?
    private let pause: Duration
    private var states: [Key: State] = [:]
    private var unsaved: Set<Key> = []
    /// Drafts the last write couldn't save. They go with the next write.
    private var failed: Set<Key> = []
    /// Drafts whose file on disk can't be used. It is moved aside, not
    /// replaced, when new words need its name.
    private var unusable: Set<Key> = []
    private var typingPause: Task<Void, Never>?
    private var writer: Task<Void, Never>?
    /// Finishes what the app was closed in the middle of the last time.
    private var launchCleanup: Task<Void, Never>?
    /// While drafts are being deleted, none is read back from disk.
    private var deletions = 0
    private let notifications: NotificationCenter
    private var observers: [any NSObjectProtocol] = []

    /// `pairedComputers` names the computers whose drafts may be saved, and
    /// answers nil when that isn't known. Without it every draft is saved.
    /// `beforeDiskChange` lets a test end the app's work at any step.
    init(directory: URL, holdsBackgroundTime: Bool = false,
         pairedComputers: (@MainActor () -> Set<String>?)? = nil,
         pause: Duration = .milliseconds(500), notifications: NotificationCenter = .default,
         beforeDiskChange: @escaping @Sendable () throws -> Void = {}) {
        files = UnsentDraftFiles(directory: directory, beforeChange: beforeDiskChange)
        self.holdsBackgroundTime = holdsBackgroundTime
        self.pairedComputers = pairedComputers
        self.pause = pause
        self.notifications = notifications
        for name in [UIApplication.willResignActiveNotification, UIApplication.didEnterBackgroundNotification] {
            observers.append(notifications.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.write(holdingTime: true) }
            })
        }
        let paired = pairedComputers?()
        launchCleanup = Task { [files] in
            await DraftFileSweep.emptyOnce(in: directory)?.value
            if let paired { await files.keepOnly(computers: paired) }
            await files.deleteAbandonedFiles()
        }
    }

    isolated deinit {
        for observer in observers { notifications.removeObserver(observer) }
    }

    // MARK: What the field holds

    /// What belongs in the field: never the words of a message being sent.
    func text(for key: Key) -> String { state(for: key).text }

    /// The photos and files staged beside those words, in their order.
    func attachments(for key: Key) -> [StagedComposerAttachment] { state(for: key).attachments }

    func setText(_ text: String, for key: Key) {
        setDraft(text, attachments: state(for: key).attachments, for: key)
    }

    func setDraft(_ text: String, attachments: [StagedComposerAttachment], for key: Key) {
        var state = state(for: key)
        let changesText = state.text != text
        let changesFiles = !Self.sameFiles(state.attachments, attachments)
        guard changesText || changesFiles else { return }
        state.text = text
        if changesFiles { state.attachments = Self.withoutPixels(attachments) }
        states[key] = state
        // Deleted and sent words must not come back, so an emptied field
        // doesn't wait for a pause. Nor does an attached or removed file.
        changed([key], atOnce: changesFiles || text.isEmpty)
    }

    /// Whether a saved photo or file of this draft was missing or damaged.
    func hasLostAttachments(for key: Key) -> Bool { state(for: key).lostAttachments }

    /// The person has been told. Saves the draft without the lost files, so
    /// the next launch doesn't miss them again.
    func forgetLostAttachments(for key: Key) {
        guard states[key]?.lostAttachments == true else { return }
        states[key]?.lostAttachments = false
        changed([key], atOnce: true)
    }

    /// Whether two lists would be saved as the same files. An edited photo
    /// keeps its place in the field but is another prepared attachment.
    private static func sameFiles(_ one: [StagedComposerAttachment], _ other: [StagedComposerAttachment]) -> Bool {
        one.elementsEqual(other) {
            $0.id == $1.id && $0.preparedAttachment == $1.preparedAttachment && $0.hasThumbnail == $1.hasThumbnail
        }
    }

    /// The full-size source and the decoded picture are for the running
    /// screen, and holding them here would keep their memory in use.
    private static func withoutPixels(_ attachments: [StagedComposerAttachment]) -> [StagedComposerAttachment] {
        attachments.map {
            var kept = $0
            kept.sourceImageData = nil
            kept.displayImage = nil
            return kept
        }
    }

    // MARK: Messages being sent

    /// Keeps a message's words and files from the tap on Send until the outbox
    /// has the message. If the app closes before that, they are the start of
    /// the draft at the next launch.
    func holdSending(_ text: String, id: String, attachments: [StagedComposerAttachment] = [], for key: Key) {
        guard !text.isEmpty || !attachments.isEmpty else { return }
        var state = state(for: key)
        state.sending.append((id, text, Self.withoutPixels(attachments)))
        states[key] = state
        changed([key], atOnce: true)
    }

    /// Adds the photos of held messages that got ready after the tap on Send.
    /// A message that is no longer held takes none.
    func updateSending(_ attachments: [StagedComposerAttachment]) {
        for (key, state) in states {
            for (index, message) in state.sending.enumerated() {
                let updated = message.attachments.map { held in attachments.first { $0.id == held.id } ?? held }
                guard !Self.sameFiles(updated, message.attachments) else { continue }
                states[key]?.sending[index].attachments = Self.withoutPixels(updated)
                changed([key], atOnce: true)
            }
        }
    }

    /// The outbox has the message on disk, or it is in the field again.
    func finishSending(_ id: String) {
        for (key, state) in states where state.sending.contains(where: { $0.id == id }) {
            states[key]?.sending.removeAll { $0.id == id }
            changed([key], atOnce: true)
        }
    }

    // MARK: A Fonso's new session

    /// Remembers whose chat this is, so its draft can be found after the
    /// Fonso got a new session while the app was closed.
    func noteAgent(_ agent: String, for key: Key) {
        var state = state(for: key)
        guard state.agent != agent else { return }
        state.agent = agent
        states[key] = state
    }

    /// The chat that a Fonso's last saved draft on `computer` belongs to.
    func lastChat(ofAgent agent: String, on computer: String) -> Key? {
        guard deletions == 0 else { return nil }
        return files.chat(ofAgent: agent, on: computer).map { Key(computer: computer, place: .chat, id: $0) }
    }

    /// Moves a draft, and the messages still being sent, to the chat that
    /// replaced it. Answers false, and moves nothing, when that chat has a
    /// draft of its own.
    func move(from old: Key, to new: Key) -> Bool {
        guard old != new else { return true }
        var target = state(for: new)
        guard target.text.isEmpty, target.attachments.isEmpty else { return false }
        let source = state(for: old)
        guard !source.isEmpty || source.lostAttachments else { return true }
        target.text = source.text
        target.attachments = source.attachments
        target.lostAttachments = target.lostAttachments || source.lostAttachments
        target.sending = source.sending + target.sending
        target.agent = target.agent ?? source.agent
        states[new] = target
        states[old] = State()
        changed([old, new], atOnce: true)
        return true
    }

    // MARK: Deleting

    /// Deletes every draft for a computer that is no longer paired.
    func forget(computer: String) async {
        forget { $0.computer == computer }
        deletions += 1
        defer { deletions -= 1 }
        await settled()
        await files.delete(computer: computer)
    }

    func forgetAll() async {
        forget { _ in true }
        deletions += 1
        defer { deletions -= 1 }
        await settled()
        await files.deleteAll()
    }

    /// A draft as far as leaving the account asks.
    struct Summary: Equatable, Sendable {
        let key: Key
        let agent: String?
        let text: String
        let files: Int
    }

    /// Every draft that holds something, those of an earlier run of the app
    /// included.
    func all() async -> [Summary] {
        await settled()
        var found = Dictionary(await files.all().map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        for (key, state) in states where !unusable.contains(key) {
            found[key] = state.isEmpty ? nil : Summary(
                key: key, agent: state.agent ?? found[key]?.agent, text: state.savedText, files: state.savedAttachments.count)
        }
        return found.values.sorted { ($0.key.computer, $0.key.id) < ($1.key.computer, $1.key.id) }
    }

    private func forget(where matches: (Key) -> Bool) {
        for key in Array(states.keys) where matches(key) { states[key] = nil }
        unsaved = unsaved.filter { !matches($0) }
        failed = failed.filter { !matches($0) }
        unusable = unusable.filter { !matches($0) }
    }

    // MARK: Disk

    private func state(for key: Key) -> State {
        if let known = states[key] { return known }
        guard deletions == 0 else { return State() }
        switch files.read(key) {
        case .nothing:
            states[key] = State()
        case let .draft(text, attachments, lostAttachments):
            states[key] = State(text: text, attachments: attachments, lostAttachments: lostAttachments)
        case .unusable:
            unusable.insert(key)
            states[key] = State()
        case .locked:
            // The phone hasn't been unlocked since it started. Ask again later.
            return State()
        }
        return states[key] ?? State()
    }

    private func changed(_ keys: [Key], atOnce: Bool) {
        unsaved.formUnion(keys)
        guard !atOnce else { return write(holdingTime: true) }
        typingPause?.cancel()
        typingPause = Task { [weak self, pause] in
            try? await Task.sleep(for: pause)
            guard !Task.isCancelled else { return }
            self?.write(holdingTime: false)
        }
    }

    /// Starts the writer, or leaves the change to the one already running: it
    /// takes the newest state of every changed draft when it gets there.
    private func write(holdingTime: Bool) {
        typingPause?.cancel()
        typingPause = nil
        unsaved.formUnion(failed)
        failed = []
        if writer == nil, !unsaved.isEmpty {
            writer = Task {
                while !unsaved.isEmpty {
                    let missed = await files.apply(nextChanges())
                    failed.formUnion(missed)
                }
                writer = nil
            }
        }
        guard holdingTime, let writer,
              let time = BackgroundWork.begin(if: holdsBackgroundTime, named: "Save drafts") else { return }
        Task {
            await writer.value
            time.end()
        }
    }

    private func nextChanges() -> [UnsentDraftFiles.Change] {
        let keys = unsaved
        unsaved = []
        let paired = pairedComputers.map { $0() ?? [] }
        return keys.compactMap { key in
            guard paired?.contains(key.computer) != false, let state = states[key] else { return nil }
            // An unusable file is left alone until there is something to save.
            if state.isEmpty, unusable.contains(key) { return nil }
            return .init(key: key, agent: state.agent, text: state.savedText, attachments: state.savedAttachments,
                         movesOldFileAside: unusable.remove(key) != nil)
        }
    }

    /// Returns once every write that has started is on disk or has failed.
    private func settled() async {
        while let writer { await writer.value }
    }

    #if DEBUG
    /// Saves what typing would save after a pause, and waits for it.
    func settledForTesting() async {
        await launchCleanup?.value
        write(holdingTime: false)
        await settled()
    }
    #endif
}

/// The files behind `UnsentDraftStore`: one folder per computer, holding a
/// record per draft, a folder with that draft's photos and files, and a
/// pointer per Fonso to the chat of its last draft. All names are hashes or
/// ids, so none shows a chat's id or what a file is called.
///
/// Every step may be the last before iOS closes the app. So a file is on disk
/// before a record names it, and is deleted only after no record does. What
/// is left over that way is deleted at the next launch.
actor UnsentDraftFiles {
    struct Change: Sendable {
        let key: UnsentDraftStore.Key
        let agent: String?
        let text: String
        let attachments: [StagedComposerAttachment]
        let movesOldFileAside: Bool

        /// Deletes the draft.
        var isEmpty: Bool { text.isEmpty && attachments.isEmpty }
    }

    enum Found {
        case nothing
        /// `lostAttachments` says that the record names a file that is
        /// missing or has another size. The others are here.
        case draft(text: String, attachments: [StagedComposerAttachment], lostAttachments: Bool)
        /// Damaged, or larger than any draft.
        case unusable
        case locked
    }

    /// A build that knows only the words ignores `attachments`, and a record
    /// it wrote has none.
    private struct SavedDraft: Codable {
        let key: UnsentDraftStore.Key
        let text: String
        var attachments: [SavedAttachment]?
    }

    private struct SavedAttachment: Codable {
        /// The staged attachment's id, which also names its files.
        let id: UUID
        let mime: String
        let filename: String
        let byteCount: Int
        let sha256: String
        let requestsPrompt: Bool
        let libraryReference: SentPhotoLibraryReference?
        let libraryVideo: ChatLibraryVideo?
        let hasThumbnail: Bool

        var bytesName: String { id.uuidString + ".bin" }
        var thumbnailName: String { id.uuidString + ".thumb" }
        var names: [String] { hasThumbnail ? [bytesName, thumbnailName] : [bytesName] }
    }

    private struct SavedPointer: Codable {
        let agent: String
        let chat: String
    }

    private static let log = Logger(subsystem: "com.cortexkit.alfonso", category: "UnsentDraftStore")
    private let directory: URL
    private let beforeChange: @Sendable () throws -> Void
    /// Digests of the attachments written from memory in this run, by
    /// `MessageAttachment.id`, so a pause in typing doesn't hash a photo again.
    private var writtenDigests: [UUID: String] = [:]

    init(directory: URL, beforeChange: @escaping @Sendable () throws -> Void = {}) {
        self.directory = directory
        self.beforeChange = beforeChange
    }

    // MARK: Reading, on the caller's thread

    /// Reads the record and looks at each file's size, and no more: this runs
    /// while a chat opens. The upload checks the digest.
    nonisolated func read(_ key: UnsentDraftStore.Key) -> Found {
        let url = file(for: key)
        guard let size = Self.size(of: url) else { return .nothing }
        guard size <= UnsentDraftStore.largestFile else { return .unusable }
        guard let data = try? Data(contentsOf: url) else { return .locked }
        guard let saved = try? JSONDecoder().decode(SavedDraft.self, from: data), saved.key == key else {
            Self.log.error("An unsent draft couldn't be read")
            return .unusable
        }
        let described = saved.attachments ?? []
        let attachments = described.compactMap { restored($0, from: attachmentFolder(for: key)) }
        if attachments.count < described.count { Self.log.error("A photo or file of an unsent draft is gone") }
        return .draft(text: saved.text, attachments: attachments, lostAttachments: attachments.count < described.count)
    }

    /// Links the file instead of handing out the draft's own, so removing it
    /// from the field, sending it and deleting the draft can happen in any
    /// order. The link has the file's own type at its end, which playing a
    /// video needs.
    private nonisolated func restored(_ saved: SavedAttachment, from folder: URL) -> StagedComposerAttachment? {
        let source = folder.appending(path: saved.bytesName)
        guard Self.size(of: source) == saved.byteCount,
              let link = try? ChatAttachmentFile.draftLink(
                to: source, in: directory, pathExtension: (saved.filename as NSString).pathExtension) else { return nil }
        let file = ChatAttachmentFile(url: link, byteCount: saved.byteCount, sha256: saved.sha256, removeOnRelease: true)
        var attachment = MessageAttachment(
            mime: saved.mime, filename: saved.filename, file: file, requestsPrompt: saved.requestsPrompt)
        attachment.libraryReference = saved.libraryReference
        attachment.libraryVideo = saved.libraryVideo
        var thumbnail: SavedThumbnail?
        if saved.hasThumbnail {
            thumbnail = try? SavedThumbnail(linking: folder.appending(path: saved.thumbnailName), in: directory)
        }
        return StagedComposerAttachment(restoring: attachment, id: saved.id, thumbnail: thumbnail)
    }

    nonisolated func chat(ofAgent agent: String, on computer: String) -> String? {
        guard let data = try? Data(contentsOf: pointer(for: agent, on: computer)),
              let saved = try? JSONDecoder().decode(SavedPointer.self, from: data), saved.agent == agent else { return nil }
        return saved.chat
    }

    // MARK: Writing

    /// Saves before it deletes: closing the app during a move leaves a draft
    /// twice rather than not at all. Returns the drafts it couldn't change,
    /// or couldn't save whole.
    func apply(_ changes: [Change]) -> Set<UnsentDraftStore.Key> {
        var failed: Set<UnsentDraftStore.Key> = []
        for change in changes where !change.isEmpty {
            do {
                if try !save(change) { failed.insert(change.key) }
            } catch {
                Self.log.error("Couldn't save an unsent draft")
                failed.insert(change.key)
            }
        }
        for change in changes where change.isEmpty {
            do { try remove(change) } catch {
                Self.log.error("Couldn't delete an unsent draft")
                failed.insert(change.key)
            }
        }
        return failed
    }

    /// Answers false when the words are saved but not every file is, as when
    /// the phone has no space for one. That file stays in memory only.
    private func save(_ change: Change) throws -> Bool {
        let url = file(for: change.key)
        let folder = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var root = directory
        try? root.setResourceValues(values)
        if change.movesOldFileAside, FileManager.default.fileExists(atPath: url.path) {
            try beforeChange()
            try FileManager.default.moveItem(at: url, to: url.appendingPathExtension("\(UUID().uuidString).unreadable"))
        }
        var saved: [SavedAttachment] = []
        let files = attachmentFolder(for: change.key)
        let hasFiles = FileManager.default.fileExists(atPath: files.path)
        if hasFiles || !change.attachments.isEmpty {
            saved = try saveFiles(of: change, in: files)
        }
        guard !change.text.isEmpty || !saved.isEmpty else {
            try remove(change)
            return false
        }
        try writeRecord(SavedDraft(key: change.key, text: change.text, attachments: saved.isEmpty ? nil : saved), to: url)
        if let agent = change.agent, change.key.place == .chat {
            try writeRecord(SavedPointer(agent: agent, chat: change.key.id), to: pointer(for: agent, on: change.key.computer))
        }
        if hasFiles { try deleteFiles(notNamedBy: saved, in: files) }
        return saved.count == change.attachments.count
    }

    private func saveFiles(of change: Change, in folder: URL) throws -> [SavedAttachment] {
        let url = file(for: change.key)
        let recorded = record(at: url)?.attachments ?? []
        let known = recorded.filter { old in
            change.attachments.contains { $0.id == old.id && $0.preparedAttachment.map { hasBytes($0, of: old) } == true }
        }
        let isReplaced = recorded.contains { old in
            !known.contains { $0.id == old.id } && change.attachments.contains { $0.id == old.id }
        }
        if isReplaced {
            // An edited photo keeps its id and so its file's name. No record
            // may name that file while its bytes change.
            try writeRecord(SavedDraft(key: change.key, text: change.text, attachments: known.isEmpty ? nil : known), to: url)
        }
        return change.attachments.compactMap { stage in
            do { return try save(stage, known: known.first { $0.id == stage.id }, in: folder) } catch {
                // The kind of failure only: a description can name the file.
                let failure = error as NSError
                Self.log.error("Couldn't save a photo or file of an unsent draft (\(failure.domain, privacy: .public) \(failure.code))")
                return nil
            }
        }
    }

    private func save(
        _ stage: StagedComposerAttachment, known: SavedAttachment?, in folder: URL
    ) throws -> SavedAttachment? {
        guard let attachment = stage.preparedAttachment else { return nil }
        let url = folder.appending(path: stage.id.uuidString + ".bin")
        let isKnown = known.map { $0.byteCount == Self.size(of: url) } == true
        var digest = known?.sha256
        if !isKnown {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try removeIfPresent(url)
            if let file = attachment.file {
                try link(file.url, to: url)
                digest = file.sha256
            } else {
                try ChatAttachmentFile.checkSpace(for: attachment.byteCount, in: folder)
                try write(attachment.data, to: url)
                digest = try ChatAttachmentFile.measure(url).sha256
                writtenDigests[attachment.id] = digest
            }
        }
        return SavedAttachment(
            id: stage.id, mime: attachment.mime, filename: attachment.filename, byteCount: attachment.byteCount,
            sha256: digest ?? attachment.sha256, requestsPrompt: attachment.requestsPrompt,
            libraryReference: attachment.libraryReference, libraryVideo: attachment.libraryVideo,
            hasThumbnail: saveThumbnail(of: stage, isKnown: isKnown && known?.hasThumbnail == true, in: folder))
    }

    /// A photo without its thumbnail is still worth keeping, so a failure here
    /// only says that there is none.
    private func saveThumbnail(of stage: StagedComposerAttachment, isKnown: Bool, in folder: URL) -> Bool {
        let url = folder.appending(path: stage.id.uuidString + ".thumb")
        if isKnown, FileManager.default.fileExists(atPath: url.path) { return true }
        do {
            if let data = stage.transcriptThumbnail {
                try write(data, to: url)
            } else if let saved = stage.savedThumbnail {
                try removeIfPresent(url)
                try link(saved.url, to: url)
            } else {
                return false
            }
            return true
        } catch {
            return false
        }
    }

    private func hasBytes(_ attachment: MessageAttachment, of saved: SavedAttachment) -> Bool {
        attachment.byteCount == saved.byteCount
            && (attachment.file?.sha256 ?? writtenDigests[attachment.id]) == saved.sha256
    }

    private func remove(_ change: Change) throws {
        try removeIfPresent(file(for: change.key))
        if let agent = change.agent, chat(ofAgent: agent, on: change.key.computer) == change.key.id {
            try removeIfPresent(pointer(for: agent, on: change.key.computer))
        }
        try removeIfPresent(attachmentFolder(for: change.key))
    }

    private func record(at url: URL) -> SavedDraft? {
        (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(SavedDraft.self, from: $0) }
    }

    private func writeRecord(_ value: some Encodable, to url: URL) throws {
        try write(JSONEncoder().encode(value), to: url)
    }

    private func write(_ data: Data, to url: URL) throws {
        try beforeChange()
        try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    private func link(_ source: URL, to url: URL) throws {
        try beforeChange()
        try FileManager.default.linkItem(at: source, to: url)
    }

    private func removeIfPresent(_ url: URL) throws {
        try beforeChange()
        do { try FileManager.default.removeItem(at: url) } catch CocoaError.fileNoSuchFile {}
    }

    /// Every saved draft, read without linking its files.
    func all() -> [UnsentDraftStore.Summary] {
        computerFolders().flatMap { folder -> [UnsentDraftStore.Summary] in
            let records = Self.contents(of: folder).filter { $0.pathExtension == "json" }
            let bytes = records.compactMap { try? Data(contentsOf: $0) }
            let agents = Dictionary(
                bytes.compactMap { try? JSONDecoder().decode(SavedPointer.self, from: $0) }.map { ($0.chat, $0.agent) },
                uniquingKeysWith: { first, _ in first })
            return bytes.compactMap { try? JSONDecoder().decode(SavedDraft.self, from: $0) }.map { saved in
                .init(key: saved.key, agent: saved.key.place == .chat ? agents[saved.key.id] : nil,
                      text: saved.text, files: saved.attachments?.count ?? 0)
            }
        }
    }

    // MARK: Deleting

    func delete(computer: String) { delete(folder(for: computer)) }

    func deleteAll() { delete(directory) }

    func keepOnly(computers: Set<String>) {
        let kept = Set(computers.map(Self.hash))
        for folder in computerFolders() where !kept.contains(folder.lastPathComponent) { delete(folder) }
    }

    /// Deletes the files that no record names, which a run of the app left
    /// when it was closed while saving or deleting a draft.
    func deleteAbandonedFiles() {
        for files in computerFolders().flatMap({ Self.contents(of: $0) }) where files.pathExtension == "files" {
            let url = files.deletingPathExtension().appendingPathExtension("json")
            guard FileManager.default.fileExists(atPath: url.path) else {
                delete(files)
                continue
            }
            // A record that can't be read now may name them all.
            guard let saved = record(at: url) else { continue }
            do { try deleteFiles(notNamedBy: saved.attachments ?? [], in: files) } catch {
                Self.log.error("Couldn't delete an unsent draft's old files")
            }
        }
    }

    private func deleteFiles(notNamedBy saved: [SavedAttachment], in folder: URL) throws {
        guard !saved.isEmpty else { return try removeIfPresent(folder) }
        let named = Set(saved.flatMap(\.names))
        for file in Self.contents(of: folder) where !named.contains(file.lastPathComponent) { try removeIfPresent(file) }
    }

    /// Without `.drafts`, which holds the links of the running app.
    private func computerFolders() -> [URL] {
        Self.contents(of: directory).filter { !$0.lastPathComponent.hasPrefix(".") }
    }

    private static func contents(of folder: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
    }

    private func delete(_ url: URL) {
        do { try removeIfPresent(url) } catch { Self.log.error("Couldn't delete a removed draft's files") }
    }

    // MARK: Names

    private nonisolated func folder(for computer: String) -> URL {
        directory.appending(path: Self.hash(computer), directoryHint: .isDirectory)
    }

    private nonisolated func file(for key: UnsentDraftStore.Key) -> URL {
        folder(for: key.computer).appending(path: Self.hash("\(key.place.rawValue):\(key.id)") + ".json")
    }

    private nonisolated func attachmentFolder(for key: UnsentDraftStore.Key) -> URL {
        file(for: key).deletingPathExtension().appendingPathExtension("files")
    }

    private nonisolated func pointer(for agent: String, on computer: String) -> URL {
        folder(for: computer).appending(path: Self.hash("agent:\(agent)") + ".json")
    }

    private nonisolated static func size(of url: URL) -> Int? {
        try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize
    }

    private static func hash(_ identity: String) -> String {
        SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
