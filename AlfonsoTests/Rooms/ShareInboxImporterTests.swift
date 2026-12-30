import Foundation
import SubcFed
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The app's side of sharing: the shares the share sheet left behind are sent
/// under their own ids, and the share sheet's list of agents and rooms follows
/// the app's lists.
@MainActor
@Suite(.serialized)
struct ShareInboxImporterTests: AsyncPredicateTestWaits {
    private let enqueue = "session.enqueue_user_message"

    private static func folder(_ name: String) -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("\(name)-\(UUID().uuidString)", isDirectory: true)
    }

    private func agentShare(_ id: String) -> ShareInboxItem {
        ShareInboxItem(
            id: id, createdAt: Date(timeIntervalSince1970: Double(TurnedClock.begin) / 1000),
            target: .agent(agentId: "mila", session: "ses_1", harness: "opencode2", computer: "studio"),
            text: "Look\n\n[Page](https://example.com)", state: .notSent)
    }

    private func importer(root: URL, rig: SendingRig, says: @escaping @MainActor (String) -> Void = { Issue.record(Comment(rawValue: $0)) })
        -> ShareInboxImporter {
        ShareInboxImporter(root: root, outbox: rig.driver,
            store: SentMessageStore(directory: rig.folder.appendingPathComponent("Sent")),
            isPaired: { $0 == "studio" }, onShareRefused: says)
    }

    /// The Fonso can have moved to another computer before the first one was removed.
    @Test func aShareGoesToTheComputerWhereItsFonsoLivesNow() async throws {
        let rig = SendingRig()
        let root = rig.folder.appendingPathComponent("Share")
        defer { try? FileManager.default.removeItem(at: rig.folder) }
        var item = agentShare(OutboxDriver.newID())
        item.target = .agent(agentId: "mila", session: "ses_1", harness: "opencode2", computer: "removed")
        try item.save(to: root)
        rig.studio.comes()

        await importer(root: root, rig: rig).drain()

        #expect(await rig.eventually { rig.studio.asked(enqueue).compactMap { $0["clientMessageId"] as? String } == [item.id] })
        #expect(ShareInboxItem.loadAll(from: root).isEmpty)
    }

    private func photoShare(in root: URL, photos count: Int) throws -> ShareInboxItem {
        var item = agentShare(OutboxDriver.newID())
        item.photos = try (0..<count).map { index in
            let photo = SharePhoto(file: item.id + "-\(index).jpg")
            try ShareFolder.writeDurably(Data(repeating: UInt8(index + 1), count: 40), to: photo.url(in: root))
            return photo
        }
        try item.save(to: root)
        return item
    }

    /// Every return to the app would fail in the same way, and the person would never see the words again.
    @Test func aShareThatHasLostAPhotoStandsInItsChatWithWhatIsLeft() async throws {
        let rig = SendingRig(), root = rig.folder.appendingPathComponent("Share")
        defer { try? FileManager.default.removeItem(at: rig.folder) }
        let item = try photoShare(in: root, photos: 2)
        try FileManager.default.removeItem(at: #require(item.photos?.first).url(in: root))
        rig.studio.comes()
        await importer(root: root, rig: rig).drain()
        let message = try #require(rig.driver.message(item.id))
        if case .stopped(why: .file(.lost), _, _) = message.state {} else { Issue.record("\(message.state)") }
        #expect(message.text == item.text && message.files.count == 1)
        #expect(ShareInboxItem.loadAll(from: root).isEmpty && rig.studio.asked.isEmpty)
    }

    @Test(arguments: [false, true])
    func aPhotoThatCanNotBeReadNowKeepsItsShareForALaterPass(mayHaveArrived: Bool) async throws {
        let rig = SendingRig(), root = rig.folder.appendingPathComponent("Share")
        defer { try? FileManager.default.removeItem(at: rig.folder) }
        let item = try photoShare(in: root, photos: 1), photo = try #require(item.photos?.first).url(in: root)
        if mayHaveArrived {
            ShareInboxItem.remove(id: item.id, from: root)
            try SharePending(item: item, state: .mayHaveArrived).save(to: root)
        }
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: photo.path)
        let importer = importer(root: root, rig: rig)
        await importer.drain()
        #expect(rig.driver.messages().isEmpty)
        #expect(ShareInboxItem.loadAll(from: root).count + SharePending.loadAll(from: root).count == 1)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: photo.path)
        await importer.drain()
        #expect(rig.driver.message(item.id)?.files.count == 1)
        #expect(ShareInboxItem.loadAll(from: root).isEmpty && SharePending.loadAll(from: root).isEmpty)
    }

    /// The person hasn't opened the app for more than a month.
    @Test func thePhotosOfAnOldShareWaitForTheAppHoweverLongItTakes() async throws {
        let rig = SendingRig(), root = rig.folder.appendingPathComponent("Share")
        defer { try? FileManager.default.removeItem(at: rig.folder) }
        let item = try photoShare(in: root, photos: 1), long = Date().addingTimeInterval(-40 * 86_400)
        let photo = try #require(item.photos?.first).url(in: root), nobodys = SharePhoto(file: "nobodys.jpg")
        try ShareFolder.writeDurably(Data([1]), to: nobodys.url(in: root))
        for url in [photo, try nobodys.url(in: root)] {
            try FileManager.default.setAttributes([.modificationDate: long], ofItemAtPath: url.path)
        }
        // The share sheet cleans up, too, each time it opens.
        SharePhoto.prune(root: root)
        #expect(FileManager.default.fileExists(atPath: photo.path))
        #expect(!FileManager.default.fileExists(atPath: try nobodys.url(in: root).path))
        await importer(root: root, rig: rig).drain()
        #expect(rig.driver.message(item.id)?.files.count == 1)
    }

    @Test func aShareForARoomOnARemovedComputerIsSaidAndKeepsItsWords() async throws {
        let rig = SendingRig()
        let root = rig.folder.appendingPathComponent("Share")
        defer { try? FileManager.default.removeItem(at: rig.folder) }
        let item = ShareInboxItem(id: OutboxDriver.newID(), createdAt: Date(timeIntervalSince1970: Double(TurnedClock.begin) / 1000),
            target: .room(roomId: "room_1", computer: "removed"), text: "For the room", state: .notSent)
        try item.save(to: root)
        var said: [String] = []

        await importer(root: root, rig: rig) { said.append($0) }.drain()

        #expect(said.count == 1 && ShareInboxItem.loadAll(from: root).isEmpty)
        #expect(await rig.eventually {
            if case .stopped(why: .notPaired, _, _)? = rig.driver.message(item.id)?.state { true } else { false }
        })
        #expect(rig.driver.message(item.id)?.text == item.text)
    }

    @Test func anAgentShareKeepsItsIDWordsAndWrittenTime() async throws {
        let rig = SendingRig()
        let root = rig.folder.appendingPathComponent("Share")
        defer { try? FileManager.default.removeItem(at: rig.folder) }
        let item = agentShare(OutboxDriver.newID())
        try item.save(to: root)
        rig.studio.answers(enqueue, .held(then: #"{"ok":true}"#))
        rig.studio.comes()
        defer { rig.studio.letGo() }

        await importer(root: root, rig: rig).drain()

        try #require(await rig.eventually { rig.studio.asked(enqueue).count == 1 })
        let call = try #require(rig.studio.asked(enqueue).first)
        #expect(call["clientMessageId"] as? String == item.id && call["text"] as? String == item.text)
        #expect(rig.driver.message(item.id)?.written == TurnedClock.begin)
        #expect(ShareInboxItem.loadAll(from: root).isEmpty)
    }

    @Test func aRunningImporterTakesANewShareOnTheExtensionSignal() async throws {
        let rig = SendingRig()
        let root = rig.folder.appendingPathComponent("Share")
        defer { try? FileManager.default.removeItem(at: rig.folder) }
        let first = agentShare(OutboxDriver.newID()), next = agentShare(OutboxDriver.newID())
        try first.save(to: root)
        rig.studio.comes()
        let inbox = importer(root: root, rig: rig)
        inbox.start()
        try #require(await rig.eventually { rig.studio.asked(enqueue).compactMap { $0["clientMessageId"] as? String } == [first.id] })

        try next.save(to: root)
        ShareInboxSignal.post()
        #expect(await rig.eventually {
            rig.studio.asked(enqueue).compactMap { $0["clientMessageId"] as? String } == [first.id, next.id]
                && ShareInboxItem.loadAll(from: root).isEmpty
        })
        withExtendedLifetime(inbox) {}
    }

    @Test func aRoomShareIsPostedUnderItsSendID() async throws {
        let rig = SendingRig()
        let root = rig.folder.appendingPathComponent("Share")
        defer { try? FileManager.default.removeItem(at: rig.folder) }
        let item = ShareInboxItem(id: OutboxDriver.newID(), createdAt: Date(timeIntervalSince1970: Double(TurnedClock.begin) / 1000),
            target: .room(roomId: "room_1", computer: "studio"), text: "For the room", state: .notSent)
        try item.save(to: root)
        rig.studio.comes()

        await importer(root: root, rig: rig).drain()

        try #require(await rig.eventually { rig.studio.asked("rooms.post").count == 1 })
        let call = try #require(rig.studio.asked("rooms.post").first)
        #expect(call["sendId"] as? String == item.id && call["roomId"] as? String == "room_1" && call["text"] as? String == item.text)
        #expect(ShareInboxItem.loadAll(from: root).isEmpty)
    }

    // MARK: The share sheet's list

    @Test func eachHalfOfTheListReplacesOnlyItselfAndAnEarlierRunsFileStandsUntilThen() throws {
        let root = Self.folder("share-targets")
        defer { try? FileManager.default.removeItem(at: root) }
        let agent = ShareTargets.Agent(agentId: "a1", name: "CORAL", computer: "k1", computerName: "home-mac",
                                       session: "s1", harness: nil)
        let room = ShareTargets.Room(roomId: "r1", title: "release-notes", computer: "k1", computerName: "home-mac")
        let first = ShareTargetsPublisher(root: root)
        first.publishAgents([agent], namesComputers: false)
        first.publishRooms([room])

        // A new run of the app publishes its rooms before its agents arrive.
        let next = ShareTargetsPublisher(root: root)
        next.publishRooms([])
        #expect(ShareTargets.load(from: root)?.agents == [agent], "a launch emptied the agents")
        #expect(ShareTargets.load(from: root)?.rooms == [])
        next.publishAgents([], namesComputers: true)
        #expect(ShareTargets.load(from: root) == ShareTargets(agents: [], rooms: [], namesComputers: true))
    }

    @Test func theRoomsListOffersOpenChannelsThePersonIsIn() async throws {
        let root = Self.folder("share-targets")
        let cacheFolder = Self.folder("share-rooms-cache")
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: cacheFolder)
        }
        let me = RoomMember(identity: MemberIdentity(harness: "ck-app", sessionId: "me"))
        func row(_ id: String, mode: String, state: String, member: RoomMember?) -> RoomCacheStore.StoredList.Row {
            .init(row: RoomsListRow(room: RoomInfo(roomId: id, title: "#\(id)", state: state, mode: mode),
                                    member: member),
                  computer: "AB12")
        }
        let cache = RoomCacheStore(directory: cacheFolder)
        cache.saveList(.init(rows: [
            row("open", mode: "channel", state: "active", member: me),
            row("meeting", mode: "meeting", state: "active", member: me),
            row("outside", mode: "channel", state: "active", member: nil),
            row("closed", mode: "channel", state: "adjourned", member: me),
        ]))
        await cache.settle()

        _ = RoomsViewModel(
            clients: [RoomsFixtureClient()], computerNames: ["home-mac"], computerKeys: ["AB12"],
            cache: cache, shareTargets: ShareTargetsPublisher(root: root), outbox: .scratch())
        #expect(ShareTargets.load(from: root)?.rooms == [
            ShareTargets.Room(roomId: "open", title: "#open", computer: "ab12", computerName: "home-mac"),
        ])
    }
}
