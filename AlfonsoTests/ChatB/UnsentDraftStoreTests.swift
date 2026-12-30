import Foundation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Unsent words on disk. A new store over the same folder stands for the app
/// opening again after iOS closed it.
@MainActor
struct UnsentDraftStoreTests {
    private let directory = FileManager.default.temporaryDirectory
        .appending(path: "unsent-drafts-\(UUID().uuidString)", directoryHint: .isDirectory)

    private func store() -> UnsentDraftStore { UnsentDraftStore(directory: directory) }
    private func relaunchedCache() -> ChatCompositionCache { ChatCompositionCache(savedDrafts: store()) }
    private func removeFiles() { try? FileManager.default.removeItem(at: directory) }

    private func files() throws -> [URL] {
        let found = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: [.isRegularFileKey])
        return (found?.allObjects as? [URL] ?? []).filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
    }

    @Test func chatWordsComeBackAndSentDeletedAndReplacedOnesDoNot() async throws {
        defer { removeFiles() }
        let drafts = store()
        let cache = ChatCompositionCache(savedDrafts: drafts)
        cache.setDraft("Kept", for: "kept", on: "mac")
        cache.setDraft("First words", for: "replaced", on: "mac")
        cache.setDraft("Later words", for: "replaced", on: "mac")
        cache.setDraft("Deleted", for: "deleted", on: "mac")
        await drafts.settledForTesting()
        cache.setDraft("", for: "deleted", on: "mac")
        await drafts.settledForTesting()

        let after = relaunchedCache()
        #expect(after.composition(for: "kept", on: "mac").draft == "Kept")
        #expect(after.composition(for: "replaced", on: "mac").draft == "Later words")
        #expect(after.composition(for: "deleted", on: "mac").draft.isEmpty)
        #expect(after.composition(for: "kept").draft.isEmpty, "a chat without a computer took a saved draft")
    }

    @Test func leavingTheForegroundSavesWithoutWaitingForAPause() async throws {
        defer { removeFiles() }
        let center = NotificationCenter()
        let drafts = UnsentDraftStore(directory: directory, pause: .seconds(3600), notifications: center)
        let key = UnsentDraftStore.Key(computer: "mac", place: .chat, id: "chat")
        drafts.setText("Half a thought", for: key)
        try await Task.sleep(for: .milliseconds(50))
        #expect(store().text(for: key).isEmpty, "a pause in typing hasn't come yet")
        center.post(name: UIApplication.willResignActiveNotification, object: nil)
        try #require(await WatchTestSupport.eventually { store().text(for: key) == "Half a thought" })
    }

    @Test func twoComputersWithTheSameChatStayApartAndNoFileNameShowsAnID() async throws {
        defer { removeFiles() }
        let drafts = store()
        let cache = ChatCompositionCache(savedDrafts: drafts)
        cache.noteAgent("agent_ada", for: "shared-session", on: "mac-one")
        cache.setDraft("For one", for: "shared-session", on: "mac-one")
        cache.setDraft("For two", for: "shared-session", on: "mac-two")
        await drafts.settledForTesting()

        let after = relaunchedCache()
        #expect(after.composition(for: "shared-session", on: "mac-one").draft == "For one")
        #expect(after.composition(for: "shared-session", on: "mac-two").draft == "For two")
        #expect(after.lastSession(ofAgent: "agent_ada", on: "mac-one") == "shared-session")
        #expect(after.lastSession(ofAgent: "agent_ada", on: "mac-two") == nil)
        let paths = try files().map { $0.pathComponents.suffix(2).joined(separator: "/") }
        for id in ["shared-session", "mac-one", "mac-two", "agent_ada"] {
            #expect(paths.allSatisfy { !$0.contains(id) })
        }
    }

    @Test func aRunnerSwitchMovesTheSavedWordsOnce() async throws {
        defer { removeFiles() }
        let drafts = store()
        let cache = ChatCompositionCache(savedDrafts: drafts)
        cache.setDraft("Half a thought", for: "old", on: "mac")
        await drafts.settledForTesting()
        cache.moveComposition(from: ("old", "mac"), to: ("new", "mac"))
        await drafts.settledForTesting()

        let after = relaunchedCache()
        #expect(after.composition(for: "new", on: "mac").draft == "Half a thought")
        #expect(after.composition(for: "old", on: "mac").draft.isEmpty)
        #expect(await store().all().map(\.key.id) == ["new"])
    }

    /// Quote cards can't be saved, so their words come back the way Send
    /// writes them. In the running app they stay cards.
    @Test func quotesComeBackAsTheTextSendWouldWrite() async throws {
        defer { removeFiles() }
        let drafts = store()
        let cache = ChatCompositionCache(savedDrafts: drafts)
        let parts: [ChatComposerPart] = [.quote("Deploy tonight?"), .text("Yes"), .quote("Or wait?"), .text("No")]
        cache.setQuoteDocument(parts, for: "chat", on: "mac")
        await drafts.settledForTesting()
        #expect(cache.composition(for: "chat", on: "mac").quoteDocument == parts)
        let after = relaunchedCache().composition(for: "chat", on: "mac")
        #expect(after.quoteDocument == nil)
        #expect(after.draft == "> Deploy tonight?\n\nYes\n\n> Or wait?\n\nNo")
    }

    @Test func aRemovedComputerAndARemovedPhoneLeaveNothing() async throws {
        defer { removeFiles() }
        let drafts = store()
        let cache = ChatCompositionCache(savedDrafts: drafts)
        for computer in ["mac-one", "mac-two"] { cache.setDraft("Unsent", for: "chat", on: computer) }
        await drafts.settledForTesting()

        await cache.forget(computer: "mac-one")
        #expect(cache.composition(for: "chat", on: "mac-one").draft.isEmpty)
        #expect(relaunchedCache().composition(for: "chat", on: "mac-one").draft.isEmpty)
        #expect(relaunchedCache().composition(for: "chat", on: "mac-two").draft == "Unsent")

        await cache.forgetEverything()
        #expect(try files().isEmpty)
        #expect(cache.composition(for: "chat", on: "mac-two").draft.isEmpty)
    }

    /// A chat still on screen can write once more after its computer was
    /// removed, and the app can close in the middle of a removal.
    @Test func onlyPairedComputersKeepDrafts() async throws {
        defer { removeFiles() }
        let first = store()
        for computer in ["paired", "removed"] {
            first.setText("Unsent", for: .init(computer: computer, place: .chat, id: "chat"))
        }
        await first.settledForTesting()

        let drafts = UnsentDraftStore(directory: directory, pairedComputers: { ["paired"] })
        await drafts.settledForTesting()
        #expect(await drafts.all().map(\.key.computer) == ["paired"])
        drafts.setText("Written late", for: .init(computer: "removed", place: .chat, id: "chat"))
        await drafts.settledForTesting()
        #expect(await store().all().map(\.key.computer) == ["paired"])
        #expect(store().text(for: .init(computer: "paired", place: .chat, id: "chat")) == "Unsent")
    }

    @Test(arguments: [false, true])
    func aFileThatCannotBeUsedIsKeptAndDoesNotBlock(isTooLarge: Bool) async throws {
        defer { removeFiles() }
        let key = UnsentDraftStore.Key(computer: "mac", place: .chat, id: "chat")
        let bytes = isTooLarge ? Data(count: UnsentDraftStore.largestFile + 1) : Data("{damaged".utf8)
        let legacy = directory.appending(path: "Legacy")
        let written = directory.appending(path: "Written")
        let file = try WrittenStoreTests.placeLegacyDraft(in: legacy, place: key, words: bytes)

        let drafts = UnsentDraftStore(directory: written, legacy: legacy)
        #expect(drafts.text(for: key).isEmpty)
        #expect(try Data(contentsOf: file) == bytes, "opening the chat changed the file")
        drafts.setText("New words", for: key)
        await drafts.settledForTesting()
        #expect(UnsentDraftStore(directory: written, legacy: legacy).text(for: key) == "New words")
        #expect(try Data(contentsOf: file) == bytes)
    }

    /// Between the tap on Send and the outbox, the words are only on disk.
    @Test func aMessageBeingSentIsSavedInFrontOfTheNewerWords() async throws {
        defer { removeFiles() }
        let key = UnsentDraftStore.Key(computer: "mac", place: .chat, id: "chat")
        let drafts = store()
        drafts.setText("Look at this", for: key)
        drafts.holdSending("Look at this", id: "message", for: key)
        drafts.setText("", for: key)
        await drafts.settledForTesting()
        #expect(drafts.text(for: key).isEmpty, "the running app shows the words twice")
        #expect(store().text(for: key) == "Look at this")

        drafts.setText("And this", for: key)
        await drafts.settledForTesting()
        #expect(drafts.text(for: key) == "And this")
        #expect(store().text(for: key) == "Look at this\n\nAnd this")

        drafts.finishSending("message")
        await drafts.settledForTesting()
        #expect(store().text(for: key) == "And this")
    }

    @Test(arguments: [false, true])
    func theOutboxSaysWhetherAMessageReachedTheDisk(fails: Bool) async throws {
        defer { removeFiles() }
        let storage = WrittenStore(directory: directory.appending(path: "Written")) { step in
            if case .beforeCommit = step, fails { throw CocoaError(.fileWriteOutOfSpace) }
        }
        let computers = SendingComputers(hasEnded: { _ in false })
        computers.follow([PretendSendingComputer("studio")])
        let outbox = OutboxDriver(store: storage, drafts: UnsentDraftStore(storage: storage), computers: computers)
        defer { Task { await outbox.stop() } }
        let letter = SendingRig.letter("hello")
        #expect(await outbox.send(letter, from: .init()) == (fails ? .notStored : .done(id: letter.id)))
        guard case let .value(records) = await storage.messages() else { Issue.record("Couldn't read the message records"); return }
        #expect(records.map(\.id) == (fails ? [] : [letter.id]))
    }

    // MARK: Rooms

    private struct NamedRoomsClient: ManagementClient {
        let base = RoomsFixtureClient()
        let computerID: String?
        func call(method: String, params: [String: any Sendable]) async throws -> Data {
            try await base.call(method: method, params: params)
        }
    }

    /// The words of the rooms and the posts under way. The app keeps both in one storage, so that they change in one write.
    private struct Written {
        let drafts: UnsentDraftStore
        let outbox: OutboxDriver

        @MainActor init(in folder: URL) {
            let storage = WrittenStore(directory: folder)
            drafts = UnsentDraftStore(storage: storage)
            outbox = OutboxDriver(store: storage, drafts: drafts, computers: SendingComputers(hasEnded: { _ in false }))
        }

        @MainActor func settled() async {
            _ = await WatchTestSupport.eventually { !outbox.isWriting }
            await drafts.settledForTesting()
        }
    }

    private func written() -> Written { Written(in: directory) }

    private func rooms(on computer: String, _ written: Written) -> RoomsViewModel {
        RoomsViewModel(clients: [NamedRoomsClient(computerID: computer)], outbox: written.outbox, savedDrafts: written.drafts)
    }

    @Test func roomWordsComeBackOnTheirOwnComputerUntilTheyArePosted() async throws {
        defer { removeFiles() }
        let room = "room_fixture_channel"
        let before = written()
        for computer in ["mac-one", "mac-two"] {
            let model = rooms(on: computer, before)
            await model.openRoom(room)
            model.composerText = "For \(computer)"
        }
        await before.settled()

        let relaunched = written()
        let model = rooms(on: "mac-one", relaunched)
        // Before anything is read from the computer, as in the screen's first frame.
        model.prepareRoom(room)
        #expect(model.composerText == "For mac-one")
        await model.openRoom(room)
        await model.post()
        #expect(model.composerText.isEmpty)
        await relaunched.settled()

        let last = written()
        for (computer, text) in [("mac-one", ""), ("mac-two", "For mac-two")] {
            let model = rooms(on: computer, last)
            model.prepareRoom(room)
            #expect(model.composerText == text)
        }
    }

    /// A shared room came from one computer when its words were written, and
    /// comes from another one after a restart. The words are there, and once
    /// posted they don't come back when the first computer serves it again.
    @Test func wordsForASharedRoomFollowTheComputerThatServesIt() async throws {
        defer { removeFiles() }
        let room = "room_fixture_channel"
        func model(servedBy computer: String, _ written: Written) async -> RoomsViewModel {
            let clients: [any ManagementClient] = ["mac-one", "mac-two"].map { id in
                if id == computer { return NamedRoomsClient(computerID: id) }
                return SilentRoomsClient(computerID: id)
            }
            let model = RoomsViewModel(clients: clients, outbox: written.outbox, savedDrafts: written.drafts)
            await model.refreshRooms()
            model.prepareRoom(room)
            return model
        }
        let first = written()
        await model(servedBy: "mac-one", first).composerText = "See you at noon"
        await first.settled()

        let second = written()
        let moved = await model(servedBy: "mac-two", second)
        #expect(moved.composerText == "See you at noon")
        await moved.openRoom(room)
        await moved.post()
        #expect(moved.composerText.isEmpty)
        #expect(second.outbox.messages().map(\.text) == ["See you at noon"])
        await second.settled()

        #expect(await model(servedBy: "mac-one", written()).composerText.isEmpty)
    }

    private struct SilentRoomsClient: ManagementClient {
        let computerID: String?
        func call(method: String, params: [String: any Sendable]) async throws -> Data {
            throw ManagementCallError(message: "not answering")
        }
    }
}
