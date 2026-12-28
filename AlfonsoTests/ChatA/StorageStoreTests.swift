import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

struct StorageStoreTests {
    @Test func savedChatsCountEveryFileAndClearAndRefill() async throws {
        let directory = try ReaderMediaSamples.scratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        let copies = ChatListCopies(directory: directory)
        let first = ChatListCopies.Key(computer: "studio", harness: "broca", session: "first")
        let second = ChatListCopies.Key(computer: "studio", harness: "broca", session: "second")
        await copies.write(Data(repeating: 1, count: 1_000), for: first)
        await copies.write(Data(repeating: 2, count: 234), for: second)
        #expect(await copies.storedBytes() == 1_234)
        await copies.clear()
        #expect(await copies.storedBytes() == 0)
        #expect(await copies.read(first).isEmpty)
        #expect(await copies.read(second).isEmpty)
        // The same bytes are written again: what the store remembers of a file
        // goes with the file.
        await copies.write(Data(repeating: 1, count: 1_000), for: first)
        #expect(await copies.read(first) == Data(repeating: 1, count: 1_000))
        #expect(await copies.storedBytes() == 1_000)
    }

    @Test func sentPhotosCountSharedBytesOnceAndClearEveryAlias() async throws {
        let directory = try ReaderMediaSamples.scratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SentPhotoStore(directory: directory)
        let bytes = Data(repeating: 72, count: 100)
        await store.keep(bytes, message: "message", index: 0)
        await store.keep(bytes, attachmentID: "attachment")
        #expect(await store.storedBytes() == 228) // One blob and two 64-byte aliases.
        await store.clear()
        #expect(await store.storedBytes() == 0)
        #expect(await store.bytes(message: "message", index: 0) == nil)
        #expect(await store.bytes(attachmentID: "attachment") == nil)
        await store.keep(bytes, attachmentID: "attachment")
        #expect(await store.bytes(attachmentID: "attachment") == bytes)
        #expect(await store.storedBytes() == 164)
    }

    @Test func previewsClearAndRefillWithoutAnOldFetchRestoringTheCache() async throws {
        let directory = try ReaderMediaSamples.scratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = OccipitalThumbnailStore(directory: directory)
        let digest = String(repeating: "a", count: 64)
        let otherDigest = String(repeating: "b", count: 64)
        let bytes = try ReaderMediaSamples.originalPNG()
        let image = TranscriptAttachmentThumbnail(bytes: bytes, mime: "image/png", width: 2, height: 2)
        await store.keep(image, sha256: digest)
        let file = directory.appendingPathComponent(digest + ".json")
        #expect(await store.storedBytes() == Int64(try Data(contentsOf: file).count))
        let gate = PreviewGate()
        let oldLoad = Task {
            try await store.load(sha256: otherDigest) {
                await gate.wait()
                return .available(image)
            }
        }
        await gate.waitUntilStarted()
        await store.clear()
        await gate.resume()
        _ = try await oldLoad.value
        #expect(await store.storedBytes() == 0)
        #expect(await store.thumbnail(sha256: digest) == nil)
        #expect(await store.thumbnail(sha256: otherDigest) == nil)
        _ = try await store.load(sha256: otherDigest) { .available(image) }
        #expect(await store.thumbnail(sha256: otherDigest)?.bytes == bytes)
        #expect(await store.storedBytes() > 0)
    }

    @Test func roomsCountBothListAndPostsAndClearQueuedWrites() async throws {
        let directory = try ReaderMediaSamples.scratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = RoomCacheStore(directory: directory)
        let room = RoomCacheStore.StoredRoom(roomId: "room", computer: "host", snapshot: nil, events: [],
                                             lastSeq: 42, reachedStart: true, canPost: true, canAck: nil)
        store.saveList(.init(rows: []))
        store.saveRoom(room)
        let initialSize = await store.storedBytes()
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        #expect(files.count == 2)
        #expect(initialSize == (try files.reduce(0) { $0 + Int64(try Data(contentsOf: $1).count) }))
        store.saveRoom(room)
        await store.clear()
        #expect(store.loadList() == nil)
        #expect(store.loadRoom("room") == nil)
        #expect(await store.storedBytes() == 0)
        store.saveRoom(room)
        await store.settle()
        #expect(store.loadRoom("room")?.lastSeq == 42)
    }

    @Test func boardsCountRewrittenSnapshotsAndClearQueuedWrites() async throws {
        let directory = try ReaderMediaSamples.scratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = BoardSnapshotStore(directory: directory)
        let board = Data(#"{"blocks":[]}"#.utf8)
        let withAsk = Data(#"{"blocks":[{"kind":"ask"}]}"#.utf8)
        store.save(withAsk, agentID: "agent")
        #expect(await store.storedBytes() == Int64(board.count))
        #expect(store.load(agentID: "agent") == board)
        store.save(board, agentID: "second")
        await store.clear()
        #expect(store.load(agentID: "agent") == nil)
        #expect(store.load(agentID: "second") == nil)
        #expect(await store.storedBytes() == 0)
        store.save(board, agentID: "agent")
        await store.settle()
        #expect(store.load(agentID: "agent") == board)
    }

    @Test func creaturesClearAcrossStoreValuesAndRefill() throws {
        let directory = try ReaderMediaSamples.scratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = AvatarGenomeDiskStore(directory: directory)
        let other = AvatarGenomeDiskStore(directory: directory)
        let fingerprint = "0123456789abcdef"
        let entry = AvatarGenomeDiskStore.Entry(genome: "abad1dea", type: "wild", version: 1)
        store.save(entry, fingerprint: fingerprint)
        let data = try Data(contentsOf: directory.appendingPathComponent(fingerprint + ".json"))
        #expect(other.storedBytes() == Int64(data.count))
        other.clear()
        #expect(other.storedBytes() == 0)
        #expect(store.load(fingerprint: fingerprint) == nil)
        store.save(entry, fingerprint: fingerprint)
        #expect(other.load(fingerprint: fingerprint) == entry)
        #expect(other.storedBytes() == Int64(data.count))
    }

    @Test func logsCountBothProcessesAndClearPendingAppRowsButKeepSalt() async throws {
        let root = try ReaderMediaSamples.scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let log = ConnectionLog(process: .app, container: { root })
        let share = ConnectionLog(process: .share, container: { root })
        log.flush()
        share.flush()
        // Each log writes on its own queue, so wait for both flushes to finish.
        _ = await share.storedBytes()
        _ = await log.storedBytes()
        let directory = root.appendingPathComponent("Logs")
        let appFile = directory.appendingPathComponent("connection-app.jsonl")
        let shareFile = directory.appendingPathComponent("connection-share.jsonl")
        let saltFile = directory.appendingPathComponent("connection-salt")
        let salt = try Data(contentsOf: saltFile)
        let appBytes = try Data(contentsOf: appFile)
        let shareBytes = try Data(contentsOf: shareFile)
        #expect(!appBytes.isEmpty && !shareBytes.isEmpty)
        #expect(await log.storedBytes() == Int64(appBytes.count + shareBytes.count))
        log.record(.phase(.background, protectedDataAvailable: true))
        await log.clear()
        #expect(await log.storedBytes() == 0)
        #expect(try Data(contentsOf: saltFile) == salt)
        #expect(try await log.rawRowsForTesting().isEmpty)
        log.record(.phase(.active, protectedDataAvailable: true))
        let line = String(decoding: try await log.rawRowsForTesting(), as: UTF8.self)
        #expect(line.split(separator: "\n").count == 1)
        #expect(line.contains("active"))
        #expect(await log.storedBytes() == Int64(line.utf8.count))
    }
}

private actor PreviewGate {
    private var waiting: CheckedContinuation<Void, Never>?
    private var started: CheckedContinuation<Void, Never>?

    func wait() async {
        await withCheckedContinuation { continuation in
            waiting = continuation
            started?.resume()
            started = nil
        }
    }

    func waitUntilStarted() async {
        if waiting == nil { await withCheckedContinuation { started = $0 } }
    }

    func resume() {
        waiting?.resume()
        waiting = nil
    }
}
