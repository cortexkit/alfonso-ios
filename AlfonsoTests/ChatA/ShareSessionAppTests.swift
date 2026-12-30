import Foundation
import SubcFed
import Testing
@testable import Alfonso
@testable import AlfonsoBase
@testable import AlfonsoTestSupport

/// The app's side of share sessions: what the Send to page shows after Send,
/// durable hand-off from the share sheet, and refreshes of the share directory.
@MainActor
@Suite(.serialized)
struct ShareSessionAppTests: AsyncPredicateTestWaits {

    // MARK: The Send to page

    @Test func afterSendEachTargetShowsOneLine() throws {
        let root = ShareCallTestsHelpers.folder("share-page")
        defer { try? FileManager.default.removeItem(at: root) }
        try ShareTargets(
            agents: [
                .init(agentId: "a1", name: "CORAL", computer: "k1", computerName: "home", session: "s1", harness: nil),
                .init(agentId: "a2", name: "ALE", computer: "k1", computerName: "home", session: "s2", harness: nil),
            ],
            rooms: [.init(roomId: "r1", title: "notices", computer: "k1", computerName: "home")],
            namesComputers: false
        ).save(to: root)
        let sheet = ShareSheetModel(content: SharedContent(link: nil, title: nil, text: "Hello"), root: root)
        let room = ShareTargets.Room(roomId: "r1", title: "notices", computer: "k1", computerName: "home").id
        for id in ["a1", "a2", room] { sheet.toggle(id) }
        let shares = sheet.plannedShares()
        #expect(shares.allSatisfy { FedShareCodec.isCanonicalShareID($0.item.id) })
        #expect(sheet.resultLine(for: "a1") == nil)

        sheet.sendingStarted()
        #expect(sheet.sendTitle == "Send")
        #expect(!sheet.canSend)
        sheet.finish(shares, results: [shares[0].item.id: .sent, shares[1].item.id: .willSend])

        #expect(sheet.resultLine(for: "a1") == "Sent")
        #expect(sheet.resultLine(for: "a2") == "Sends when you open Alfonso")
        // No settled answer: the page can't say it didn't arrive.
        #expect(sheet.resultLine(for: room) == "May have arrived; check in Alfonso")
        #expect(sheet.sendTitle == "Done")
        #expect(!sheet.canPick("a1"))
        sheet.toggle("a1")
        #expect(sheet.isPicked("a1"), "a target changed after Send")
    }

    @Test func theResultLinesAreWordedForThePerson() {
        #expect(ShareSendResult.sent.line == "Sent")
        #expect(ShareSendResult.willSend.line == "Alfonso will send it")
        #expect(ShareSendResult.mayHaveArrived.line == "May have arrived; check in Alfonso")
    }

    @Test func anOutboxWriteFailureLeavesTheShareInTheInbox() async throws {
        try await withTemporaryFolder { root in
            try await withOwnStoresInUse {
                AppStores.use(AppStores(temporaryFolder: root.appendingPathComponent("App")))
                let rig = SendingRig(protectedDataAvailable: false)
                rig.studio.comes()
                let item = makeInboxItem()
                try item.save(to: root)
                let importer = ShareInboxImporter(root: root, outbox: rig.driver, store: .scratch(),
                    isPaired: { $0 == "studio" }, onShareRefused: { _ in })
                await importer.drain()
                #expect(ShareInboxItem.loadAll(from: root).map(\.id) == [item.id])
                #expect(rig.studio.asked("session.enqueue_user_message").isEmpty)
            }
        }
    }

    @Test func aReplayedInboxItemAfterAcceptanceDoesNotSendOrAppendAgain() async throws {
        try await withTemporaryFolder { root in
            try await withOwnStoresInUse {
                AppStores.use(AppStores(temporaryFolder: root.appendingPathComponent("App")))
                let rig = SendingRig()
                rig.studio.comes()
                let item = makeInboxItem()
                let importer = ShareInboxImporter(root: root, outbox: rig.driver, store: .scratch(),
                    isPaired: { $0 == "studio" }, onShareRefused: { _ in })
                try item.save(to: root)
                await importer.drain()
                try #require(await rig.eventually { if case .taken? = rig.driver.message(item.id)?.state { true } else { false } })
                #expect(ShareInboxItem.loadAll(from: root).isEmpty)
                try item.save(to: root)
                await importer.drain()
                #expect(ShareInboxItem.loadAll(from: root).isEmpty)
                #expect(rig.driver.messages().map(\.id) == [item.id])
                #expect(rig.studio.asked("session.enqueue_user_message").map { $0["clientMessageId"] as? String } == [item.id])
            }
        }
    }

    private func makeInboxItem() -> ShareInboxItem {
        let date = Date(timeIntervalSince1970: Double(TurnedClock.begin) / 1000)
        return ShareInboxItem(id: FedShareCodec.mintShareID(), createdAt: date,
            target: .agent(agentId: "mila", session: "ses_1", harness: "opencode2", computer: "studio"),
            text: "Shared", state: .notSent)
    }

    // MARK: The share directory

    final class Writes: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [[FedShareComputer]] = []
        var all: [[FedShareComputer]] { lock.withLock { stored } }
        func record(_ computers: [FedShareComputer]) { lock.withLock { stored.append(computers) } }
    }

    @Test func theDirectoryIsRewrittenWhenPairingOrLearnedFactsChange() async throws {
        let writes = Writes()
        let publisher = ShareDirectoryPublisher(update: { writes.record($0) })
        let a = HexEncoding.encode(ShareHandOffTestsHelpers.computerA)
        let b = HexEncoding.encode(ShareHandOffTestsHelpers.computerB)

        await publisher.paired([a, b])
        #expect(writes.all.count == 1)
        #expect(writes.all.last?.map(\.advertisedShareV1) == [false, false])

        let lan = try FedLANDirectCandidate(candidateID: "lan", host: "192.168.1.2", port: 9)
        await publisher.learned(.init(lan: [lan], advertisedShareV1: true), forComputer: a)
        #expect(writes.all.count == 2, "a new session's facts didn't refresh the directory")
        #expect(writes.all.last?.first { $0.publicKey == ShareHandOffTestsHelpers.computerA }?.advertisedShareV1 == true)
        #expect(writes.all.last?.first { $0.publicKey == ShareHandOffTestsHelpers.computerA }?.lanCandidates == [lan])

        // Nothing changed: nothing written.
        await publisher.learned(.init(lan: [lan], advertisedShareV1: true), forComputer: a)
        // A fact not learned this time keeps its value.
        await publisher.learned(.init(), forComputer: a)
        #expect(writes.all.count == 2)

        let wan = try FedPublicDirectCandidate(candidateID: "wan", host: "8.8.8.8", port: 10)
        await publisher.learned(.init(publicCandidates: [wan]), forComputer: a)
        #expect(writes.all.count == 3, "new candidates didn't refresh the directory")

        await publisher.paired([a])
        #expect(writes.all.count == 4)
        #expect(writes.all.last?.map(\.publicKey) == [ShareHandOffTestsHelpers.computerA], "an unpaired computer stayed")
    }

    /// The facts a publisher hands SubcFed make a snapshot the share sheet
    /// reads back, with the app's store's origin values.
    @Test func thePublishedSnapshotIsWhatTheShareSheetReads() async throws {
        let root = ShareCallTestsHelpers.folder("share-directory")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = FedMemoryStateStore()
        _ = try await store.open(localPublicKey: ShareHandOffTestsHelpers.own)
        let directory = FedShareDirectory(directoryURL: root)
        let publisher = ShareDirectoryPublisher(update: {
            try await directory.update(computers: $0, ownPublicKey: ShareHandOffTestsHelpers.own, stateStore: store)
        })
        let a = HexEncoding.encode(ShareHandOffTestsHelpers.computerA)
        await publisher.paired([a])
        await publisher.learned(.init(advertisedShareV1: true), forComputer: a)
        let entry = try #require(try directory.entry(forComputerKey: ShareHandOffTestsHelpers.computerA))
        #expect(entry.advertisedShareV1)
        #expect(entry.ownPublicKey == ShareHandOffTestsHelpers.own)
    }

    /// Each session a computer's client installs tells the app to refresh
    /// that computer's share facts. A session that isn't ready lists no
    /// features from the computer, so it reads as no share support.
    @Test func anInstalledSessionAnnouncesNewShareFacts() async throws {
        let manager = try FedManagementClient(
            computer: PairedComputer(peerPublicKeyHex: "", name: "home-mac"), account: FedSettings(),
            dialOverride: { try DisconnectDuringDialTestsHelpers.makeSession() })
        #expect(await manager.shareFacts().advertisedShareV1 == nil)
        _ = try await manager.ensureClientForTesting()
        var iterator = manager.shareFactsChanged.makeAsyncIterator()
        #expect(await iterator.next() != nil)
        #expect(await manager.shareFacts().advertisedShareV1 == false)
    }

    /// The share flag follows the features the computer's own hello lists
    /// (SubcFed's `peerAdvertisedFeatures`): true for Callosum's hello that
    /// lists share-v1, false for one that doesn't, false once the session is
    /// gone; and the directory snapshot the share sheet reads says the same.
    @Test func theShareFlagFollowsWhatTheComputersHelloLists() async throws {
        let hellos = try ShareV1Vectors.rows("hellos.json", "cases")
        func features(_ id: String) throws -> [String] {
            let row = try #require(hellos.first { $0["id"] as? String == id })
            return try #require((row["header"] as? [String: Any])?["features"] as? [String])
        }
        let serving = try features("computer_hello_advertising_share_v1")
        let ordinary = try features("ordinary_hello_without_session_kind")
        #expect(FedManagementClient.shareV1Advertised(inPeerFeatures: serving))
        #expect(!FedManagementClient.shareV1Advertised(inPeerFeatures: ordinary))
        #expect(!FedManagementClient.shareV1Advertised(inPeerFeatures: []))

        // A real session that has ended lists nothing.
        let ended = try DisconnectDuringDialTestsHelpers.makeSession()
        await ended.disconnect()
        #expect(await !FedManagementClient.shareV1Advertised(by: ended))

        let root = ShareCallTestsHelpers.folder("share-flag")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = FedMemoryStateStore()
        _ = try await store.open(localPublicKey: ShareHandOffTestsHelpers.own)
        let directory = FedShareDirectory(directoryURL: root)
        let publisher = ShareDirectoryPublisher(update: {
            try await directory.update(computers: $0, ownPublicKey: ShareHandOffTestsHelpers.own, stateStore: store)
        })
        let a = HexEncoding.encode(ShareHandOffTestsHelpers.computerA)
        await publisher.paired([a])
        for (listed, expected) in [(serving, true), (ordinary, false), (serving, true), ([], false)] {
            await publisher.learned(
                .init(advertisedShareV1: FedManagementClient.shareV1Advertised(inPeerFeatures: listed)),
                forComputer: a)
            #expect(try directory.entry(forComputerKey: ShareHandOffTestsHelpers.computerA)?.advertisedShareV1 == expected)
        }
    }

    /// Both places the app replaces its computers' clients follow their
    /// share facts, so a pairing change and every later session refresh the
    /// directory.
    @Test func everyTransportTheAppBuildsFeedsTheShareDirectory() throws {
        let file = TestFolders.repository
            .appendingPathComponent("Alfonso/AppEnvironment.swift")
        let text = try String(contentsOf: file, encoding: .utf8)
        #expect(text.components(separatedBy: "followShareFacts(of: transport.computers)").count - 1 == 2)
        #expect(text.contains("for await _ in client.shareFactsChanged {"))
    }
}
