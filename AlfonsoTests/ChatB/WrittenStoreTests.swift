import CryptoKit
import Foundation
import Synchronization
import Testing
@testable import Alfonso

struct WrittenStoreTests {
    private let root = FileManager.default.temporaryDirectory.appending(path: "written-\(UUID().uuidString)")
    private let place = WrittenStore.Place(computer: "computer", place: .chat, id: "chat")
    private var directory: URL { root.appending(path: "Written") }
    private var legacy: URL { root.appending(path: "UnsentDrafts") }

    private struct Stopped: Error {}

    private final class Interruption: Sendable {
        private let remaining: Mutex<Int>
        init(after: Int) { remaining = Mutex(after) }
        var stopped: Bool { remaining.withLock { $0 < 0 } }
        func step() throws {
            try remaining.withLock { left in
                left -= 1
                if left < 0 { throw Stopped() }
            }
        }
    }

    private func clean() { try? FileManager.default.removeItem(at: root) }

    private func value<T>(_ stored: Stored<T>, sourceLocation: SourceLocation = #_sourceLocation) throws -> T {
        guard case let .value(value) = stored else {
            Issue.record("Expected readable storage", sourceLocation: sourceLocation)
            throw Stopped()
        }
        return value
    }

    private func stage(_ words: String) -> StagedComposerAttachment {
        StagedComposerAttachment(attachment: MessageAttachment(mime: "text/plain", filename: words, data: Data(words.utf8)))
    }

    private func draft(_ store: WrittenStore, words: String, files: [String]) async throws -> [WrittenStore.File] {
        let change = WrittenStore.DraftChange(key: place, agent: "ada", text: words, attachments: files.map(stage))
        try #require(await store.write(drafts: [change]))
        return try value(await store.files(ofDraft: place))
    }

    private func newFile(_ id: String, _ words: String, bytes: WrittenStore.Bytes? = nil) -> WrittenStore.NewFile {
        let data = Data(words.utf8)
        return .init(id: id, bytes: bytes ?? .data(data), name: id, mime: "text/plain", size: data.count,
                     sha256: AttachmentUploadPlan.digestHex(of: data))
    }

    /// The words and files of a draft leave it for a message. Nothing of the draft stays.
    private func sent(_ id: String, record: Data = Data(), _ files: [WrittenStore.File]) -> WrittenStore.MessageChange {
        // As in the app, a file of the message is a new one beside the draft's, with the same bytes.
        let new = files.map {
            WrittenStore.NewFile(id: UUID().uuidString, bytes: .stored($0.storedAs), name: $0.name, mime: $0.mime, size: $0.size, sha256: $0.sha256)
        }
        return .begin(id: id, record: record, about: nil, files: new.map(\.id), from: .new(new),
                      draft: .init(key: place, agent: nil, text: "", attachments: []))
    }

    private func contents(_ files: [WrittenStore.File], in store: WrittenStore) throws -> [String] {
        try files.map { try String(contentsOf: store.url(for: $0.storedAs), encoding: .utf8) }
    }

    @Test func endingABeginAtEveryStepLeavesExactlyOneOwner() async throws {
        defer { clean() }
        for step in 0..<32 {
            clean()
            let files = try await draft(WrittenStore(directory: directory), words: "words", files: ["first", "second", "not sent"])
            let end = Interruption(after: step)
            let record = Data("words".utf8)
            let stored: Bool
            do {
                let store = WrittenStore(directory: directory) { _ in try end.step() }
                stored = await store.write([sent("message", record: record, [files[1], files[0]])])
            }
            let reopened = WrittenStore(directory: directory)
            let messages = try value(await reopened.messages())
            let moved = try value(await reopened.files(ofMessages: ["message"]))["message"] ?? []
            let saved = try value(reopened.draft(place))
            if stored {
                #expect(messages.map(\.record) == [record])
                #expect(saved == nil)
                #expect(try contents(moved, in: reopened) == ["second", "first"])
                #expect(moved.map(\.storedAs) == [files[1].storedAs, files[0].storedAs])
            } else {
                #expect(messages.isEmpty && moved.isEmpty)
                #expect(saved?.words == "words")
                #expect(try contents(value(await reopened.files(ofDraft: place)), in: reopened) == ["first", "second", "not sent"])
            }
            if !end.stopped {
                #expect(step >= 6)
                return
            }
        }
        Issue.record("The uninterrupted write was never reached")
    }

    @Test func aMissingFileRollsBackTheEntireWrite() async throws {
        defer { clean() }
        let store = WrittenStore(directory: directory)
        let files = try await draft(store, words: "words", files: ["part"])
        #expect(!(await store.write([
            sent("earlier in batch", []),
            .begin(id: "message", record: Data(), about: nil, files: [files[0].id], from: .new([newFile(files[0].id, "part", bytes: .stored(UUID().uuidString))]), draft: nil),
        ])))
        let reopened = WrittenStore(directory: directory)
        #expect(try value(await reopened.messages()).isEmpty)
        #expect(try value(reopened.draft(place))?.words == "words")
        #expect(try contents(value(await reopened.files(ofDraft: place)), in: reopened) == ["part"])
    }

    @Test func sharedBytesRemainUntilTheLastRowGoes() async throws {
        defer { clean() }
        let store = WrittenStore(directory: directory)
        let one = newFile("one", "shared")
        let about = Data([0, 255, 7])
        try #require(await store.write([.begin(id: "one", record: Data(), about: about,
                                               files: [one.id], from: .new([one]), draft: nil)]))
        let file = try #require(value(await store.files(ofMessages: ["one"]))["one"]?.first)
        let two = newFile("two", "shared", bytes: .stored(file.storedAs))
        try #require(await store.write([.begin(id: "two", record: Data(), about: nil,
                                               files: [two.id], from: .new([two]), draft: nil)]))
        #expect(try value(await store.messages()).first?.about == about)
        #expect(await store.write([.bare(id: "one", record: Data([1]))]))
        #expect(try value(await store.files(ofMessages: ["one", "two"]))["one"]?.isEmpty == true)
        #expect(try Data(contentsOf: store.url(for: file.storedAs)) == Data("shared".utf8))
        #expect(await store.write([.forget(id: "two")]))
        #expect(!FileManager.default.fileExists(atPath: store.url(for: file.storedAs).path))
        #expect(try value(await store.messages()).map(\.record) == [Data([1])])
        #expect(try value(await store.messages()).first?.about == nil)
    }

    @Test func uploadAndReplacementDoNotBringBackARemovedFile() async throws {
        defer { clean() }
        let store = WrittenStore(directory: directory)
        let part = newFile("file", "before")
        try #require(await store.write([.begin(id: "message", record: Data(), about: nil,
                                               files: [part.id], from: .new([part]), draft: nil)]))
        let old = try #require(value(await store.files(ofMessages: ["message"]))["message"]?.first)
        #expect(await store.write(files: [.upload(file: part.id, record: Data([1]))]))
        #expect(try value(await store.files(ofMessages: ["message"]))["message"]?.first?.upload == Data([1]))
        #expect(await store.write(files: [.replaced(file: newFile(part.id, "after"), record: Data([2]))]))
        #expect(!FileManager.default.fileExists(atPath: store.url(for: old.storedAs).path))
        let fresh = try #require(value(await store.files(ofMessages: ["message"]))["message"])
        #expect(try contents(fresh, in: store) == ["after"])
        #expect(fresh.first?.upload == Data([2]))
        #expect(await store.write([.forget(id: "message")]))
        #expect(await store.write(files: [.upload(file: part.id, record: Data([3])), .replaced(file: part, record: Data([4]))]))
        #expect(try WrittenStore.contents(of: store.fileDirectory).isEmpty)
    }

    @MainActor @Test func handBackKeepsTheMessageRecordAndPrependsWordsAndFiles() async throws {
        defer { clean() }
        let store = WrittenStore(directory: directory)
        let old = try await draft(store, words: "earlier words", files: ["earlier file"])
        try #require(await store.write([sent("message", record: Data([1]), old)]))
        _ = try await draft(store, words: "later words", files: ["later file"])
        let settled = Data([2])
        let drafts = UnsentDraftStore(storage: store), files = try value(await store.attachments(ofMessage: "message"))
        let back = drafts.draft(for: place, without: [], with: [.init(text: "earlier words", files: files.found)])
        try #require(await store.write([.handBack(id: "message", record: settled, draft: back)]))
        let reopened = WrittenStore(directory: directory)
        #expect(try value(await reopened.messages()).map(\.record) == [settled])
        #expect(try value(await reopened.files(ofMessages: ["message"]))["message"]?.isEmpty == true)
        #expect(try value(reopened.draft(place))?.words == "earlier words\n\nlater words")
        #expect(try contents(value(await reopened.files(ofDraft: place)), in: reopened) == ["earlier file", "later file"])
    }

    @Test func aLockedStoreIsNotEmptyAndDoesNotCreateAnything() async throws {
        defer { clean() }
        let store = WrittenStore(directory: directory, protectedDataAvailable: false)
        if case .locked = await store.messages() {} else { Issue.record("Expected locked messages") }
        if case .locked = store.draft(place) {} else { Issue.record("Expected a locked draft") }
        #expect(!(await store.write([.begin(id: "message", record: Data(), about: nil,
                                             files: [], from: .new([]), draft: nil)])))
        #expect(!FileManager.default.fileExists(atPath: directory.path))
        store.protectedDataChanged(available: true)
        #expect(try value(await store.messages()).isEmpty)
        #expect(FileManager.default.fileExists(atPath: store.database.path))
    }

    /// A person can go back to an earlier build, and to the newer one again.
    @Test func aNewerDatabaseIsLeftAloneAndNothingIsKeptBesideIt() async throws {
        defer { clean() }
        let store = WrittenStore(directory: directory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        do {
            let db = try SQLiteFile(store.database, flags: SQLiteFile.create | SQLiteFile.readWrite)
            try db.run("PRAGMA user_version=999")
            try db.run("CREATE TABLE future (words TEXT)")
            try db.run("INSERT INTO future VALUES ('words the new app kept')")
        }
        if case .unavailable = await store.messages() {} else { Issue.record("An empty store stands for the newer one") }
        #expect(!(await store.write([.begin(id: "message", record: Data(), about: nil, files: [], from: .new([]), draft: nil)])))
        #expect(try WrittenStore.recoveredDirectories(for: directory).isEmpty)
        #expect(!store.hasJustBeenDamaged())
        #expect(try SQLiteFile(store.database, flags: SQLiteFile.readOnly).rows("SELECT words FROM future") { $0.text(0) } == ["words the new app kept"])
    }

    /// One page of the file is overwritten. Everything on the others is somebody's words.
    @Test func whatCanStillBeReadOfADamagedStoreIsTakenOver() async throws {
        defer { clean() }
        var store: WrittenStore? = WrittenStore(directory: directory)
        let kept = try await draft(#require(store), words: "a draft", files: ["part"])
        for index in 0..<120 {
            let record = Data(repeating: UInt8(index), count: 900)
            try #require(await store?.write([.begin(id: "message \(index)", record: record, about: nil, files: [], from: .new([]), draft: nil)]) == true)
        }
        let database = try #require(store).database
        store = nil
        do {
            let db = try SQLiteFile(database, flags: SQLiteFile.readWrite)
            try db.run("PRAGMA wal_checkpoint(TRUNCATE)")
        }
        let handle = try FileHandle(forUpdating: database), pages = try handle.seekToEnd() / 4096
        try #require(pages > 20)
        try handle.seek(toOffset: pages / 2 * 4096)
        try handle.write(contentsOf: Data(repeating: 0xff, count: 4096))
        try handle.close()

        let opened = WrittenStore(directory: directory)
        let messages = try value(await opened.messages())
        #expect(messages.count > 100 && messages.count < 120)
        #expect(messages.allSatisfy { $0.record == Data(repeating: UInt8($0.id.split(separator: " ")[1])!, count: 900) })
        #expect(try value(opened.draft(place))?.words == "a draft")
        #expect(try contents(value(await opened.files(ofDraft: place)), in: opened) == ["part"] && kept.count == 1)
        #expect(opened.hasJustBeenDamaged() && !opened.hasJustBeenDamaged())
        #expect(try WrittenStore.recoveredDirectories(for: directory).count == 1)
    }

    @Test func aDamagedDatabaseMovesAsideWithItsFiles() async throws {
        defer { clean() }
        let store = WrittenStore(directory: directory)
        try FileManager.default.createDirectory(at: store.fileDirectory, withIntermediateDirectories: true)
        try Data("not a database".utf8).write(to: store.database)
        let wal = Data("journal".utf8), shm = Data("index".utf8), bytes = Data("attachment".utf8)
        try wal.write(to: directory.appending(path: "written.sqlite-wal"))
        let index = directory.appending(path: "written.sqlite-shm")
        try shm.write(to: index)
        try bytes.write(to: store.fileDirectory.appending(path: "part"))
        let original = try Data(contentsOf: store.database)
        let indexInode = try inode(of: index)
        #expect(try value(await store.messages()).isEmpty)
        let recovered = try #require(WrittenStore.recoveredDirectories(for: directory).first)
        #expect(try Data(contentsOf: recovered.appending(path: "written.sqlite")) == original)
        #expect(try Data(contentsOf: recovered.appending(path: "written.sqlite-wal")) == wal)
        // SQLite can refresh its derived WAL index during a read-only probe.
        #expect(try inode(of: recovered.appending(path: "written.sqlite-shm")) == indexInode)
        #expect(try Data(contentsOf: recovered.appending(path: "files/part")) == bytes)
        _ = try await draft(store, words: "new words", files: [])
        try await store.erase()
        #expect(!FileManager.default.fileExists(atPath: recovered.path))
        #expect(!FileManager.default.fileExists(atPath: directory.path))
    }

    static func placeLegacyDraft(in legacy: URL, place: WrittenStore.Place, words: Data) throws -> URL {
        func hash(_ text: String) -> String {
            SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
        }
        let folder = legacy.appending(path: hash(place.computer))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let record = folder.appending(path: hash("\(place.place.rawValue):\(place.id)") + ".json")
        try words.write(to: record)
        return record
    }

    private func inode(of file: URL) throws -> NSNumber {
        try #require(FileManager.default.attributesOfItem(atPath: file.path)[.systemFileNumber] as? NSNumber)
    }

    @Test func anEndAtEveryMigrationStepKeepsTheDraftWholeAndOnlyShowsItOnce() async throws {
        defer { clean() }
        for step in 0..<32 {
            clean()
            let id = UUID().uuidString
            let digest = AttachmentUploadPlan.digestHex(of: Data("file".utf8))
            let old = Data("""
                {"key":{"computer":"computer","place":"chat","id":"chat"},"text":"legacy words","attachments":[
                    {"id":"\(id)","mime":"text/plain","filename":"part.txt","byteCount":4,"sha256":"\(digest)",
                     "requestsPrompt":false,"hasThumbnail":true}]}
                """.utf8)
            let record = try Self.placeLegacyDraft(in: legacy, place: place, words: old)
            let oldFiles = record.deletingPathExtension().appendingPathExtension("files")
            try FileManager.default.createDirectory(at: oldFiles, withIntermediateDirectories: true)
            let bytes = oldFiles.appending(path: id + ".bin")
            try Data("file".utf8).write(to: bytes)
            try Data("thumb".utf8).write(to: oldFiles.appending(path: id + ".thumb"))
            let oldInode = try inode(of: bytes)
            let end = Interruption(after: step)
            do {
                let store = WrittenStore(directory: directory, legacy: legacy) { _ in try end.step() }
                _ = await store.prepare()
                if FileManager.default.fileExists(atPath: record.path) {
                    #expect(try Data(contentsOf: record) == old)
                    #expect(try Data(contentsOf: bytes) == Data("file".utf8))
                } else {
                    let db = try SQLiteFile(store.database, flags: SQLiteFile.readOnly)
                    #expect(try db.rows("SELECT words FROM draft") { $0.text(0) } == ["legacy words"])
                    let files = try db.rows("SELECT stored_as FROM file") { $0.text(0) }
                    let name = try #require(files.first ?? nil)
                    #expect(try Data(contentsOf: store.url(for: name)) == Data("file".utf8))
                }
            }
            let reopened = WrittenStore(directory: directory, legacy: legacy)
            #expect(try value(await reopened.drafts()).map(\.text) == ["legacy words"])
            let files = try value(await reopened.files(ofDraft: place))
            #expect(try contents(files, in: reopened) == ["file"])
            let stored = try #require(files.first)
            #expect(try inode(of: reopened.url(for: stored.storedAs)) == oldInode)
            #expect(try Data(contentsOf: reopened.thumbnail(for: stored.storedAs)) == Data("thumb".utf8))
            #expect(!FileManager.default.fileExists(atPath: legacy.path))
            if !end.stopped {
                #expect(step >= 10)
                return
            }
        }
        Issue.record("The uninterrupted migration was never reached")
    }

    @Test func theSweepKeepsYoungAndReferencedBytes() async throws {
        defer { clean() }
        let files = try await draft(WrittenStore(directory: directory), words: "words", files: ["keep"])
        let store = WrittenStore(directory: directory)
        let referenced = store.url(for: try #require(files.first).storedAs)
        let old = store.url(for: UUID().uuidString), recent = store.url(for: UUID().uuidString)
        for file in [old, recent] { try Data([1]).write(to: file) }
        for file in [old, referenced] {
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -90_000)], ofItemAtPath: file.path)
        }
        #expect(try contents(value(await store.files(ofDraft: place)), in: store) == ["keep"])
        #expect(!FileManager.default.fileExists(atPath: old.path))
        #expect(FileManager.default.fileExists(atPath: recent.path))
    }

    @Test func signpostedBeginWithOneFile() async throws {
        defer { clean() }
        let store = WrittenStore(directory: directory)
        let files = try await draft(store, words: "timed words", files: ["already stored file"])
        let start = ContinuousClock.now
        let written = await store.write([sent("message", record: Data("timed words".utf8), files)])
        let elapsed = start.duration(to: .now)
        print("WrittenStore signposted Begin written message (one file): \(elapsed)")
        #expect(written)
    }
}
