import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The chats kept on the phone, so that one opens with its messages before
/// the computer has answered.
@MainActor
struct ChatListCopiesTests: AsyncPredicateTestWaits {
    private static func key(_ session: String, computer: String? = "studio") -> ChatListCopies.Key {
        .init(computer: computer, harness: "broca", session: session)
    }

    private static func bytes(_ count: Int, of byte: UInt8 = 1) -> Data { Data(repeating: byte, count: count) }

    /// The dates of the files say which chat was opened last, so two steps
    /// must not share one.
    private static func aMomentLater() async throws { try await Task.sleep(for: .milliseconds(20)) }

    // MARK: The budget

    @Test func theChatsOpenedLongestAgoGoFirst() async throws {
        try await withTemporaryFolder { folder in
            let copies = ChatListCopies(directory: folder, budget: 250)
            for session in ["first", "second"] {
                await copies.write(Self.bytes(100), for: Self.key(session))
                try await Self.aMomentLater()
            }
            _ = await copies.read(Self.key("first"))
            try await Self.aMomentLater()
            await copies.write(Self.bytes(100), for: Self.key("third"))
            #expect(await copies.has(Self.key("first")), "it was opened after the second one was")
            #expect(await !copies.has(Self.key("second")))
            #expect(await copies.has(Self.key("third")))
            #expect(await copies.storedBytes() == 200)
        }
    }

    /// Chats that nobody opens are brought up to date, too. That must not push
    /// out one that somebody reads.
    @Test func newMessagesDoNotCountAsOpening() async throws {
        try await withTemporaryFolder { folder in
            let copies = ChatListCopies(directory: folder, budget: 250)
            for session in ["left long ago", "read today"] {
                await copies.write(Self.bytes(100), for: Self.key(session))
                try await Self.aMomentLater()
            }
            await copies.write(Self.bytes(100, of: 2), for: Self.key("left long ago"))
            try await Self.aMomentLater()
            await copies.write(Self.bytes(100), for: Self.key("new"))
            #expect(await !copies.has(Self.key("left long ago")))
            #expect(await copies.has(Self.key("read today")))
            #expect(await copies.has(Self.key("new")))
        }
    }

    // MARK: Whose chat it is

    @Test func twoComputersKeepTheirChatsOfOneNameApart() async throws {
        try await withTemporaryFolder { folder in
            let copies = ChatListCopies(directory: folder)
            await copies.write(Data("studio".utf8), for: Self.key("chat"))
            #expect(await copies.read(Self.key("chat", computer: "laptop")).isEmpty)
            #expect(await copies.read(Self.key("chat", computer: nil)).isEmpty)
            await copies.write(Data("laptop".utf8), for: Self.key("chat", computer: "laptop"))
            #expect(await copies.read(Self.key("chat")) == Data("studio".utf8))
            await copies.remove(Self.key("chat"))
            #expect(await !copies.has(Self.key("chat")))
            #expect(await copies.read(Self.key("chat", computer: "laptop")) == Data("laptop".utf8))
        }
    }

    // MARK: Files that can't be used

    private static let conversation: [ChatListSample] = [
        .person("How is the build?", message: 1), .passage("All tests pass.", message: 2), .chat(isWorking: false),
    ]

    /// Two screens can show one chat, and one can still be closing while its
    /// chat is deleted.
    @Test func anOldScreenBringsNothingBack() async throws {
        let copies = ChatListCopies(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        let key = Self.key("chat")
        let first = await copies.open(key).opening
        let second = await copies.open(key).opening
        await copies.write(Data("new".utf8), for: key, by: second)
        await copies.write(Data("old".utf8), for: key, by: first)
        #expect(await copies.read(key) == Data("new".utf8))

        await copies.remove(key)
        await copies.write(Data("late".utf8), for: key, by: second)
        #expect(await !copies.has(key))
        let third = await copies.open(key).opening
        await copies.write(Data("again".utf8), for: key, by: third)
        #expect(await copies.has(key))
        await copies.clear()
        await copies.write(Data("late".utf8), for: key, by: third)
        #expect(await !copies.has(key))
    }

    private static func reader(_ computer: ChatListComputer, _ copies: ChatListCopies) -> ChatListReader {
        let reader = ChatListReader(client: computer, session: "chat", harness: "broca", copies: copies, table: ChatLevelsTable.load())
        reader.open()
        reader.shows(.full, between: nil)
        reader.watches(true)
        return reader
    }

    private static func texts(_ reader: ChatListReader) -> [String] {
        reader.drawing.entries.map(\.message.text).filter { !$0.isEmpty }
    }

    /// Half a file is what a full disk leaves, and any version of the app may
    /// have written another form.
    @Test func aDamagedOrForeignCopyReadsAsNothing() async throws {
        try await withTemporaryFolder { folder in
            let copies = ChatListCopies(directory: folder)
            let computer = ChatListComputer(Self.conversation)
            let key = ChatListCopies.Key(computer: computer.computerID, harness: "broca", session: "chat")
            let first = Self.reader(computer, copies)
            try #require(await eventually { Self.texts(first).count == 2 })
            first.leaves()
            try #require(await eventually { await copies.has(key) })
            first.close(keeping: false)
            let whole = await copies.read(key)

            let silent = ChatListComputer(Self.conversation)
            silent.refuse("runner_unavailable")
            let kept = Self.reader(silent, copies)
            #expect(await eventually { Self.texts(kept) == ["How is the build?", "All tests pass."] })
            kept.close(keeping: false)

            for unusable in [whole.prefix(whole.count / 2), Data("[]".utf8), Data(#"{"messages":[]}"#.utf8), Data([0xFF, 0x00, 0x7B])] {
                await copies.write(Data(unusable), for: key)
                let withoutAnswer = Self.reader(silent, copies)
                try #require(await eventually { withoutAnswer.drawing.trouble != nil || withoutAnswer.drawing.refused != nil })
                #expect(Self.texts(withoutAnswer).isEmpty, "\(unusable.count) bytes")
                withoutAnswer.close(keeping: false)

                // The chat itself opens as if nothing had been kept.
                let again = Self.reader(computer, copies)
                #expect(await eventually { Self.texts(again) == ["How is the build?", "All tests pass."] },
                        "\(unusable.count) bytes")
                again.close(keeping: false)
            }
        }
    }

    /// Nothing reads them, so they would take space for ever.
    @Test func filesOfAnEarlierVersionAreRemoved() async throws {
        try await withTemporaryFolder { folder in
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for name in ["chat", "chat.tool-display"] { try Self.bytes(100).write(to: folder.appendingPathComponent(name)) }
            let copies = ChatListCopies(directory: folder)
            #expect(await copies.read(Self.key("chat")).isEmpty)
            #expect(await copies.storedBytes() == 0)
        }
    }

    // MARK: Backups and Storage

    @Test func keptChatsAndToolDesignsStayOutOfBackups() async throws {
        try await withTemporaryFolder { folder in
            let stores = AppStores(temporaryFolder: folder)
            BackupExclusion.applyAtLaunch(places: stores.places)
            await stores.chatCopies.write(Self.bytes(100), for: Self.key("chat"))
            stores.toolDesigns.keep(ToolDisplayCache(templates: ["template": "{}"]))
            try #require(await eventually { stores.toolDesigns.storedBytes() > 0 })
            let chat = try #require(FileManager.default.contentsOfDirectory(at: stores.places.conversations, includingPropertiesForKeys: nil).first)
            for file in [chat, stores.places.toolDesigns] {
                // A mark on a folder counts for everything in it.
                var place = file, isLeftOut = false
                while !isLeftOut, place.path.hasPrefix(folder.path), place.pathComponents.count > folder.pathComponents.count {
                    isLeftOut = try place.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true
                    place.deleteLastPathComponent()
                }
                #expect(isLeftOut, "\(file.lastPathComponent)")
            }
        }
    }

    @Test func storageCountsTheChatsAndTheirToolDesigns() async throws {
        try await withTemporaryFolder { folder in
            let stores = AppStores(temporaryFolder: folder)
            await stores.chatCopies.write(Self.bytes(700), for: Self.key("first"))
            await stores.chatCopies.write(Self.bytes(300), for: Self.key("second"))
            #expect(await stores.storage.bytes(for: .chats) == 1_000)
            stores.toolDesigns.keep(ToolDisplayCache(templates: ["template": "{}"]))
            try #require(await eventually { stores.toolDesigns.storedBytes() > 0 })
            let designs = Int64(try Data(contentsOf: stores.places.toolDesigns).count)
            #expect(await stores.storage.bytes(for: .chats) == 1_000 + designs)
        }
    }
}

extension StoredFedSettingsTests {
    @MainActor struct RemovedComputerChatsTests {
        @Test func aRemovedComputersChatsGoWithIt() async throws {
            try await withTemporaryFolder { folder in
                try await withOwnStoresInUse {
                    AppStores.use(AppStores(temporaryFolder: folder))
                    let removed = HexEncoding.encode(Data(repeating: 1, count: 32))
                    let staying = HexEncoding.encode(Data(repeating: 2, count: 32))
                    let environment = AppEnvironment(
                        managementClient: FixtureManagementClient(), transportDescription: "test",
                        enrollmentService: FixtureEnrollmentService(), localNetworkWarmer: FixtureLocalNetworkPermissionWarmer(),
                        pairingStateStore: InMemoryPairingStateStore())
                    PairedComputerList.save([PairedComputer(peerPublicKeyHex: removed, name: "Studio"),
                                             PairedComputer(peerPublicKeyHex: staying, name: "Laptop")])
                    let chat = ChatListCopies.Key(computer: removed, harness: "broca", session: "chat")
                    await AppStores.current.chatCopies.write(Data("hello".utf8), for: chat)
                    try #require(await AppStores.current.chatCopies.has(chat))
                    _ = await PhoneAppAttestKeys.$injected.withValue(MemoryPhoneAppAttestKeys()) {
                        await environment.removePairedComputer(key: removed)
                    }
                    #expect(PairedComputerList.load().map(\.id) == [staying])
                    #expect(await !AppStores.current.chatCopies.has(chat))
                    #expect(await AppStores.current.chatCopies.storedBytes() == 0)
                }
            }
        }
    }
}
