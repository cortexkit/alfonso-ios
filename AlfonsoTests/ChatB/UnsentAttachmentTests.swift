import Foundation
import os
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The photos and files of an unsent message on disk. A new store over the
/// same folder stands for the app opening again after iOS closed it.
@MainActor
struct UnsentAttachmentTests {
    private let root = FileManager.default.temporaryDirectory
        .appending(path: "unsent-attachments-\(UUID().uuidString)", directoryHint: .isDirectory)
    private let key = UnsentDraftStore.Key(computer: "mac", place: .chat, id: "chat")

    private var draftsFolder: URL { root.appending(path: "Drafts", directoryHint: .isDirectory) }
    private var outboxFolder: URL { root.appending(path: "Outbox", directoryHint: .isDirectory) }

    private func store(beforeDiskChange: @escaping @Sendable () throws -> Void = {}) -> UnsentDraftStore {
        UnsentDraftStore(directory: draftsFolder, beforeDiskChange: beforeDiskChange)
    }

    private func removeFiles() { try? FileManager.default.removeItem(at: root) }

    // MARK: Fixtures

    /// A photo whose bytes are only in memory.
    private func photo(_ bytes: String = "photo bytes", id: UUID = UUID()) -> StagedComposerAttachment {
        var attachment = MessageAttachment(mime: "image/png", filename: "image.png", data: Data(bytes.utf8))
        attachment.libraryReference = SentPhotoLibraryReference(
            localIdentifier: "asset", modificationDate: Date(timeIntervalSince1970: 1_700_000_000.25))
        return StagedComposerAttachment(id: id, provisionalFilename: "image.png", preview: Data("small \(bytes)".utf8),
                                        preparation: .ready(attachment))
    }

    /// A file copied from where the person picked it, as the Files picker does.
    private func pickedFile(_ name: String, _ bytes: String) throws -> ChatAttachmentFile {
        let source = root.appending(path: "Sources", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try Data(bytes.utf8).write(to: source.appending(path: name))
        return try OutboxPersistence(directory: outboxFolder).copyDraft(from: source.appending(path: name))
    }

    /// What the app finds when it's started anew. A store looks after files that no draft names when it starts, and in the app there's only one,
    /// so the next change waits until it's through with that.
    private func reopened() async -> UnsentDraftStore {
        let store = store()
        await store.settledForTesting()
        return store
    }

    private func document(_ bytes: String = "document bytes") throws -> StagedComposerAttachment {
        StagedComposerAttachment(attachment: MessageAttachment(
            mime: "application/pdf", filename: "Private report.pdf", file: try pickedFile("Private report.pdf", bytes),
            requestsPrompt: false))
    }

    private func video() throws -> StagedComposerAttachment {
        var attachment = MessageAttachment(
            mime: "video/quicktime", filename: "clip.mov", file: try pickedFile("clip.mov", "video bytes"))
        attachment.libraryVideo = ChatLibraryVideo(assetIdentifier: "movie", duration: 3, pixelWidth: 64, pixelHeight: 32)
        return StagedComposerAttachment(attachment: attachment, preview: Data("poster".utf8))
    }

    private func bytes(_ stages: [StagedComposerAttachment]) -> [String] {
        stages.compactMap(\.preparedAttachment).map { String(decoding: $0.data, as: UTF8.self) }
    }

    // MARK: What is on disk

    private func regularFiles(in folder: URL) -> [URL] {
        let found = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey])
        return (found?.allObjects as? [URL] ?? [])
            .filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
    }

    /// The files saved with the drafts. The running app's staged files, which
    /// lie in `.drafts`, aren't counted.
    private func draftFiles() -> [URL] {
        regularFiles(in: draftsFolder).filter { $0.deletingLastPathComponent().pathExtension == "files" }
    }

    private func records() -> [URL] {
        regularFiles(in: draftsFolder).filter { $0.pathExtension == "json" }
    }

    /// The names in every draft's folder, and the names its record gives.
    private func namesOnDiskAndInRecords() throws -> (disk: Set<String>, records: Set<String>) {
        var named: Set<String> = []
        for record in records() {
            let object = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: record)) as? [String: Any])
            let folder = record.deletingPathExtension().lastPathComponent
            for saved in object["attachments"] as? [[String: Any]] ?? [] {
                let id = try #require(saved["id"] as? String)
                named.insert("\(folder)/\(id).bin")
                if saved["hasThumbnail"] as? Bool == true { named.insert("\(folder)/\(id).thumb") }
            }
        }
        let disk = draftFiles().map {
            "\($0.deletingLastPathComponent().deletingPathExtension().lastPathComponent)/\($0.lastPathComponent)"
        }
        return (Set(disk), named)
    }

    // MARK: Coming back

    @Test func wordsPhotosFilesAndVideosComeBackInTheirOrder() async throws {
        defer { removeFiles() }
        let drafts = store()
        let cache = ChatCompositionCache(savedDrafts: drafts)
        let stages = [photo(), try document(), try video()]
        cache.setDraft("Look at these", for: "chat", on: "mac")
        cache.setStagedAttachments(stages, for: "chat", on: "mac")
        await drafts.settledForTesting()

        let after = ChatCompositionCache(savedDrafts: store()).composition(for: "chat", on: "mac")
        #expect(after.draft == "Look at these")
        let back = try #require(after.stagedAttachments)
        #expect(back.map(\.id) == stages.map(\.id))
        #expect(bytes(back) == ["photo bytes", "document bytes", "video bytes"])
        #expect(back.map(\.isPhoto) == [true, false, false])
        #expect(after.attachments == back.compactMap(\.preparedAttachment))
        for (restored, original) in zip(after.attachments, stages.compactMap(\.preparedAttachment)) {
            #expect(restored.filename == original.filename)
            #expect(restored.mime == original.mime)
            #expect(restored.byteCount == original.byteCount)
            #expect(restored.sha256 == original.sha256)
            #expect(restored.requestsPrompt == original.requestsPrompt)
            #expect(restored.libraryReference == original.libraryReference)
            #expect(restored.libraryVideo == original.libraryVideo)
        }
        var thumbnails: [Data?] = []
        for stage in back { thumbnails.append(await stage.thumbnailData()) }
        let expected: [Data?] = [Data("small photo bytes".utf8), nil, Data("poster".utf8)]
        #expect(thumbnails == expected)
        #expect(after.attachments.last?.file?.url.pathExtension == "mov", "the player tells a video by its name")
        #expect(regularFiles(in: draftsFolder).allSatisfy { !$0.lastPathComponent.contains("report") })
    }

    @Test func filesWithoutWordsAreADraft() async throws {
        defer { removeFiles() }
        let drafts = store()
        let cache = ChatCompositionCache(savedDrafts: drafts)
        cache.noteAgent("agent_ada", for: "chat", on: "mac")
        cache.setStagedAttachments([try document()], for: "chat", on: "mac")
        await drafts.settledForTesting()

        let after = ChatCompositionCache(savedDrafts: store())
        #expect(after.composition(for: "chat", on: "mac").draft.isEmpty)
        #expect(after.composition(for: "chat", on: "mac").attachments.map(\.filename) == ["Private report.pdf"])
        #expect(after.lastSession(ofAgent: "agent_ada", on: "mac") == "chat")

        // Another chat's draft never lands on top of it.
        after.setDraft("Words of another chat", for: "older", on: "mac")
        after.moveComposition(from: ("older", "mac"), to: ("chat", "mac"))
        #expect(after.composition(for: "chat", on: "mac").draft.isEmpty)
        #expect(after.composition(for: "older", on: "mac").draft == "Words of another chat")
    }

    @Test func aRemovedFileDoesNotComeBack() async throws {
        defer { removeFiles() }
        let first = store()
        let kept = try document(), removed = photo()
        first.setDraft("Look", attachments: [removed, kept], for: key)
        await first.settledForTesting()
        #expect(draftFiles().count == 3, "two files and one thumbnail")
        first.setDraft("Look", attachments: [kept], for: key)
        await first.settledForTesting()
        #expect(draftFiles().map(\.lastPathComponent) == [kept.id.uuidString + ".bin"])

        // The same for one that an earlier run had saved.
        let second = store()
        #expect(bytes(second.attachments(for: key)) == ["document bytes"])
        second.setDraft("Look", attachments: [], for: key)
        await second.settledForTesting()
        #expect(draftFiles().isEmpty)
        #expect(store().text(for: key) == "Look")
        #expect(store().attachments(for: key).isEmpty)
    }

    /// An edited photo keeps its place in the field, and so its id.
    @Test func anEditedPhotoReplacesTheOneThatWasSaved() async throws {
        defer { removeFiles() }
        let first = store()
        let original = photo("before")
        first.setDraft("Look", attachments: [original], for: key)
        await first.settledForTesting()
        first.setDraft("Look", attachments: [photo("after the edit", id: original.id)], for: key)
        await first.settledForTesting()

        let back = store().attachments(for: key)
        #expect(back.map(\.id) == [original.id])
        #expect(bytes(back) == ["after the edit"])
        #expect(await back.first?.thumbnailData() == Data("small after the edit".utf8))
    }

    // MARK: Sending

    @Test func aMessageOnItsWayKeepsItsFilesUntilTheOutboxHasThem() async throws {
        defer { removeFiles() }
        let drafts = store()
        let ready = try document()
        var preparing = StagedComposerAttachment(provisionalFilename: "image.png")
        drafts.setDraft("Look at this", attachments: [ready], for: key)
        drafts.holdSending("Look at this", id: "message", attachments: [preparing, ready], for: key)
        drafts.setDraft("", attachments: [], for: key)
        await drafts.settledForTesting()
        #expect(drafts.attachments(for: key).isEmpty, "the running app shows the file twice")
        #expect(await reopened().text(for: key) == "Look at this")
        #expect(await bytes(reopened().attachments(for: key)) == ["document bytes"])

        preparing = photo(id: preparing.id)
        drafts.updateSending([preparing, ready])
        await drafts.settledForTesting()
        #expect(await bytes(reopened().attachments(for: key)) == ["photo bytes", "document bytes"])

        let persistence = OutboxPersistence(directory: outboxFolder)
        let outbox = MessageOutbox(persistence: persistence)
        defer { outbox.stop() }
        let unreachable = UndispatchedCallError(ManagementCallError(message: "no dialable candidates"))
        let written = outbox.enqueue(
            record: SentMessage(text: "Look at this"), session: "chat", computer: "mac",
            attachments: [preparing, ready].compactMap(\.preparedAttachment),
            sender: ScriptedSender([.failure(unreachable)]),
            store: SentMessageStore(directory: root.appending(path: "Sent")))
        try #require(await written.value)
        drafts.finishSending("message")
        // A photo that gets ready this late belongs to no held message.
        drafts.updateSending([photo("late", id: preparing.id), ready])
        await drafts.settledForTesting()

        #expect(await reopened().text(for: key).isEmpty)
        #expect(await reopened().attachments(for: key).isEmpty)
        #expect(draftFiles().isEmpty && records().isEmpty)
        let held = try #require(await persistence.loadAll().first?.attachments)
        #expect(held.map { String(decoding: $0.data, as: UTF8.self) } == ["photo bytes", "document bytes"])
    }

    // MARK: Lost files

    private struct SilentClient: ManagementClient {
        let computerID: String? = "mac"
        func call(method: String, params: [String: any Sendable]) async throws -> Data {
            throw ManagementCallError(message: "not answering")
        }
    }

    private func openChat(_ compositions: ChatCompositionCache, route: SessionRoute? = .occipital) -> AlfonChatViewController {
        let chat = AlfonChatViewController(
            agentLabel: "Ada", session: "chat", sender: ScriptedSender([]), client: SilentClient(),
            harness: ConversationHarness.chat, levelWiring: .fixture(),
            store: SentMessageStore(directory: root.appending(path: "Sent")), outbox: MessageOutbox(),
            compositions: compositions, sessionRoute: route)
        chat.loadViewIfNeeded()
        return chat
    }

    @Test(arguments: [false, true])
    func aLostFileIsToldOnceAndTakesNothingElseAlong(isShorter: Bool) async throws {
        defer { removeFiles() }
        let first = store()
        let lost = try document(), kept = photo()
        first.setDraft("Look", attachments: [lost, kept], for: key)
        await first.settledForTesting()
        let file = try #require(draftFiles().first { $0.lastPathComponent == lost.id.uuidString + ".bin" })
        try FileManager.default.removeItem(at: file)
        if isShorter { try Data("docu".utf8).write(to: file) }

        let drafts = store()
        let cache = ChatCompositionCache(savedDrafts: drafts)
        let notice = "A photo or file couldn't be kept. Attach it again."
        // Home builds a chat before its route is known, and then again.
        for chat in [openChat(cache, route: nil), openChat(cache)] {
            #expect(chat.draft == "Look")
            #expect(bytes(chat.stagedAttachments) == ["photo bytes"])
            #expect(chat.sendError == notice)
            #expect(!chat.composerBanner.isHidden)
        }
        #expect(openChat(cache).sendError == nil, "the notice shows again")
        await drafts.settledForTesting()

        let again = ChatCompositionCache(savedDrafts: store())
        #expect(!again.hasLostAttachments(for: "chat", on: "mac"), "the next launch tells it again")
        #expect(again.composition(for: "chat", on: "mac").draft == "Look")
        #expect(bytes(again.composition(for: "chat", on: "mac").stagedAttachments ?? []) == ["photo bytes"])
    }

    /// The tile has its picture without the photo itself being read for it.
    @Test func aRestoredPhotoGetsItsThumbnailAfterTheChatOpens() async throws {
        defer { removeFiles() }
        let picture = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 40)).pngData {
            $0.fill(CGRect(x: 0, y: 0, width: 40, height: 40))
        }
        let attachment = MessageAttachment(mime: "image/png", filename: "image.png", data: picture)
        let first = store()
        first.setDraft("", attachments: [StagedComposerAttachment(preview: picture, preparation: .ready(attachment))], for: key)
        await first.settledForTesting()

        let drafts = store()
        let chat = openChat(ChatCompositionCache(savedDrafts: drafts))
        let restored = try #require(chat.stagedAttachments.first)
        #expect(restored.preview == nil && restored.hasThumbnail)
        #expect(AttachmentTrayChip(attachment: restored).displayedImage == nil, "the photo was decoded on the main thread")
        try #require(await WatchTestSupport.eventually { chat.stagedAttachments.first?.preview == picture })
        let shown = try #require(chat.stagedAttachments.first)
        #expect(AttachmentTrayChip(attachment: shown).displayedImage != nil)
    }

    // MARK: The app ends in the middle

    /// Lets a number of changes to the disk happen and fails all later ones,
    /// as when the app ends there.
    private final class Ending: Sendable {
        private let left: OSAllocatedUnfairLock<Int>
        init(after changes: Int) { left = OSAllocatedUnfairLock(initialState: changes) }
        var cameTrue: Bool { left.withLock { $0 < 0 } }
        func change() throws {
            try left.withLock {
                $0 = $0 > 0 ? $0 - 1 : -1
                if $0 < 0 { throw CocoaError(.fileWriteUnknown) }
            }
        }
    }

    private struct Draft: Equatable {
        let text: String
        let files: [String]
    }

    enum Work: CaseIterable { case save, add, edit, remove, move, delete }

    @Test(arguments: Work.allCases)
    func endingAtAnyStepLeavesAWholeDraftAndNothingBehind(_ work: Work) async throws {
        defer { removeFiles() }
        let moved = UnsentDraftStore.Key(computer: "vm", place: .chat, id: "moved")
        var step = 0
        while true {
            removeFiles()
            let picture = photo("before"), file = try document()
            if work != .save {
                let earlier = store()
                earlier.setDraft("Before", attachments: [picture, file], for: key)
                await earlier.settledForTesting()
            }

            let ending = Ending(after: step)
            let ended = store(beforeDiskChange: { try ending.change() })
            let held = ended.attachments(for: key)
            switch work {
            case .save: ended.setDraft("After", attachments: [picture, file], for: key)
            case .add: ended.setDraft("After", attachments: held + [photo("added")], for: key)
            case .edit: ended.setDraft("After", attachments: [photo("edited", id: picture.id)] + held.dropFirst(), for: key)
            case .remove: ended.setDraft("After", attachments: [held[1]], for: key)
            case .move: #expect(ended.move(from: key, to: moved))
            case .delete: ended.setDraft("", attachments: [], for: key)
            }
            await ended.settledForTesting()

            let after = store()
            let place = Comment(rawValue: "\(work), ended after \(step) changes")
            let texts = [key, moved].map { after.text(for: $0) }
            let found = [key, moved].map { bytes(after.attachments(for: $0)) }
            #expect(![key, moved].contains { after.hasLostAttachments(for: $0) }, place)
            let earlier = Draft(text: "Before", files: ["before", "document bytes"])
            let nothing = Draft(text: "", files: [])
            let drafts = zip(texts, found).map { Draft(text: $0, files: $1) }
            let allowed: [Draft] = switch work {
            case .save: [nothing, Draft(text: "After", files: earlier.files)]
            case .add: [earlier, Draft(text: "After", files: earlier.files + ["added"])]
            // While its bytes change, the photo isn't kept, as while it prepares.
            case .edit: [earlier, Draft(text: "After", files: ["document bytes"]),
                         Draft(text: "After", files: ["edited", "document bytes"])]
            case .remove: [earlier, Draft(text: "After", files: ["document bytes"])]
            case .move: [earlier]
            case .delete: [earlier, nothing]
            }
            if work == .move {
                #expect(drafts.contains(earlier), place)
                #expect(drafts.allSatisfy { $0 == earlier || $0 == nothing }, place)
            } else {
                #expect(allowed.contains(drafts[0]), "\(work), ended after \(step) changes, left \(drafts[0])")
            }

            await after.settledForTesting()
            let names = try namesOnDiskAndInRecords()
            #expect(names.disk == names.records, place)
            guard ending.cameTrue else { break }
            step += 1
            try #require(step < 40, "the work never got through")
        }
        #expect(step >= 2, "no step was ended")
    }

    // MARK: Moving and deleting

    @Test func filesFollowTheFonsoAndLeaveWithTheirComputer() async throws {
        defer { removeFiles() }
        let first = store()
        first.setDraft("Look", attachments: [photo(), try document()], for: key)
        await first.settledForTesting()

        // A new chat on the same computer, then the same chat on another one.
        // Neither is opened, so no thumbnail was read before the move.
        let second = store()
        let cache = ChatCompositionCache(savedDrafts: second)
        cache.moveComposition(from: ("chat", "mac"), to: ("new", "mac"))
        await second.settledForTesting()
        cache.moveComposition(from: ("new", "mac"), to: ("new", "vm"))
        await second.settledForTesting()
        #expect(draftFiles().count == 3)
        await cache.forget(computer: "mac")
        #expect(bytes(cache.composition(for: "new", on: "vm").stagedAttachments ?? []) == ["photo bytes", "document bytes"])

        do {
            let back = store().attachments(for: .init(computer: "vm", place: .chat, id: "new"))
            #expect(bytes(back) == ["photo bytes", "document bytes"])
            #expect(await back.first?.thumbnailData() == Data("small photo bytes".utf8))
        }

        await cache.forget(computer: "vm")
        #expect(cache.composition(for: "new", on: "vm").attachments.isEmpty)
        // The background read of a thumbnail deletes its staged file a moment later.
        #expect(await WatchTestSupport.eventually { regularFiles(in: draftsFolder).isEmpty })
    }

    /// The app can end in the middle of a removal, and an account can be deleted.
    @Test func aLaunchAndADeletedAccountRemoveTheFilesToo() async throws {
        defer { removeFiles() }
        let first = store()
        for computer in ["paired", "removed"] {
            first.setDraft("", attachments: [try document(computer)], for: .init(computer: computer, place: .chat, id: "chat"))
        }
        await first.settledForTesting()

        let launched = UnsentDraftStore(directory: draftsFolder, pairedComputers: { ["paired"] })
        await launched.settledForTesting()
        #expect(try draftFiles().map { try String(contentsOf: $0, encoding: .utf8) } == ["paired"])
        await launched.forgetAll()
        #expect(regularFiles(in: draftsFolder).isEmpty)
    }

    // MARK: Staged files of an earlier run

    @Test func theLaunchSweepTakesOnlyWhatAnEarlierRunLeft() async throws {
        defer { removeFiles() }
        let folders = [outboxFolder, draftsFolder].map { DraftFileSweep.folder(in: $0) }
        let abandoned = folders.map { $0.appending(path: "abandoned.mov") }
        for (folder, file) in zip(folders, abandoned) {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data("left behind".utf8).write(to: file)
        }

        // Staged before anything else asked for the sweep.
        let staged = try document()
        let url = try #require(staged.preparedAttachment?.file?.url)
        #expect(url.deletingLastPathComponent().lastPathComponent == ".drafts")
        #expect(await WatchTestSupport.eventually { !FileManager.default.fileExists(atPath: abandoned[0].path) })
        #expect(DraftFileSweep.emptyOnce(in: outboxFolder) == nil, "a second sweep would take this run's files")
        #expect(FileManager.default.fileExists(atPath: url.path))

        await store().settledForTesting()
        #expect(!FileManager.default.fileExists(atPath: abandoned[1].path))
        #expect(bytes([staged]) == ["document bytes"])
    }

    // MARK: Records of other builds

    @Test func aRecordWithWordsOnlyIsReadAndStillWritten() async throws {
        defer { removeFiles() }
        let first = store()
        first.setText("New words", for: key)
        await first.settledForTesting()
        let record = try #require(records().first)
        let written = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: record)) as? [String: Any])
        #expect(Set(written.keys) == ["key", "text"])

        let words = #"{"key":{"computer":"mac","place":"chat","id":"chat"},"text":"Old words"}"#
        try Data(words.utf8).write(to: record)
        let drafts = store()
        #expect(drafts.text(for: key) == "Old words")
        #expect(drafts.attachments(for: key).isEmpty)
        #expect(!drafts.hasLostAttachments(for: key))
    }
}
