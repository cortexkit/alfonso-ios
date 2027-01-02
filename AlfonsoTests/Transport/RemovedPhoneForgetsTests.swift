import CryptoKit
import Foundation
import Security
import SubcFed
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// What a phone still holds after its account removed it: nothing of the
/// account, on disk, in the settings or in the memory of a store that goes on
/// being used.
@MainActor
struct RemovedPhoneForgetsTests {
    private enum Fate { case goes, stays, replacedByTheLibrary }

    /// Every place the app has, written out by hand. A place that is added later
    /// fails the test below until somebody decides about it here.
    private static let fates: [String: (place: KeyPath<AppPlaces, URL>, fate: Fate)] = [
        "own": (\.own, .stays),
        "unsentDrafts": (\.unsentDrafts, .goes),
        "written": (\.written, .goes),
        "outbox": (\.outbox, .goes),
        "chatUploads": (\.chatUploads, .goes),
        "roomPostOutbox": (\.roomPostOutbox, .goes),
        "toolDesigns": (\.toolDesigns, .goes),
        "conversations": (\.conversations, .goes),
        "sentMessages": (\.sentMessages, .goes),
        "sentPhotos": (\.sentPhotos, .goes),
        "sessionRoutes": (\.sessionRoutes, .goes),
        "agentFleet": (\.agentFleet, .goes),
        "joinedLists": (\.joinedLists, .goes),
        "formerFleet": (\.formerFleet, .goes),
        "modelPicker": (\.modelPicker, .goes),
        "askDrafts": (\.askDrafts, .goes),
        "chatLevelTuning": (\.chatLevelTuning, .stays),
        "unknownRoomShares": (\.unknownRoomShares, .goes),
        "pendingEnrollment": (\.pendingEnrollment, .goes),
        "accountDeletionNotice": (\.accountDeletionNotice, .goes),
        "accountDeletionView": (\.accountDeletionView, .goes),
        "addedComputers": (\.addedComputers, .goes),
        "addingComputers": (\.addingComputers, .goes),
        "localNetworkWarmed": (\.localNetworkWarmed, .stays),
        "voiceRecordings": (\.voiceRecordings, .goes),
        "vaultAnswers": (\.vaultAnswers, .goes),
        "catalogRequests": (\.catalogRequests, .goes),
        "removedComputerKeyLists": (\.removedComputerKeyLists, .goes),
        "recoveryKeys": (\.recoveryKeys, .goes),
        "roomActions": (\.roomActions, .goes),
        "reviewDrafts": (\.reviewDrafts, .goes),
        "reviewReads": (\.reviewReads, .goes),
        "connectionState": (\.connectionState, .replacedByTheLibrary),
        "thumbnails": (\.thumbnails, .goes),
        "boards": (\.boards, .goes),
        "rooms": (\.rooms, .goes),
        "transcriptVideos": (\.transcriptVideos, .goes),
        "formerSentPhotos": (\.formerSentPhotos, .goes),
        "avatarGenomes": (\.avatarGenomes, .goes),
        "catalogLogos": (\.catalogLogos, .goes),
        "catalogLists": (\.catalogLists, .goes),
        "catalogPluginFaces": (\.catalogPluginFaces, .goes),
        "mailLists": (\.mailLists, .goes),
        "siteIcons": (\.siteIcons, .goes),
        "permissions": (\.permissions, .goes),
        "computerReadings": (\.computerReadings, .goes),
        "updateRounds": (\.updateRounds, .goes),
    ]

    private static let phoneFiles: Set<String> = ["Alfonso/chat-levels.json", "Alfonso/local-network-warmed"]

    @Test func somebodyHasDecidedAboutEveryPlace() throws {
        let source = try String(contentsOf: AppStoresPlacesTestsHelpers.root.appendingPathComponent("Alfonso/Base/Storage/AppPlaces.swift"),
                                encoding: .utf8)
        let names = source.matches(of: /var (\w+): URL \{/).map { String($0.output.1) }
        #expect(names.count > 30)
        #expect(Set(names) == Set(Self.fates.keys))
    }

    @Test func onlyThePhonesOwnTwoFilesAreLeft() async throws {
        try await withRemovedPhone { stores in
            for (name, entry) in Self.fates where name != "own" && name != "connectionState" {
                let url = stores.places[keyPath: entry.place]
                try plant(url.pathExtension.isEmpty && entry.fate == .goes && !name.hasPrefix("accountDeletion")
                          ? url.appendingPathComponent("a/b.json") : url)
            }
            // Files without a place of their own, and one an earlier build left.
            for name in ["push-wakes.json", "attachment-refusals.json", "left-by-an-earlier-build"] {
                try plant(stores.places.own.appendingPathComponent(name))
            }
            let group = try #require(stores.places.group())
            for name in ["Logs/connection-app.jsonl", "NotificationPictures/a.png", "push-replay-marks.json", "push-failures.json",
                         "Share/targets.json", "Share/Inbox/a.json", "Share/Pending/a.json", "Share/Photos/a.jpg", "Share/Files/a.pdf",
                         "Share/DeliveredPhotos/a.json", "Share/fed-share-ledger.json", "Share/fed-share-payloads/a"] {
                try plant(group.appendingPathComponent(name))
            }

            try await stores.forgetAccount()

            #expect(try files(below: stores.places.support) == Self.phoneFiles)
            #expect(try files(below: stores.places.caches) == [])
            let left = try files(below: group)
            #expect(left.allSatisfy { $0.hasSuffix(".lock") }, "\(left)")
            for name in left {
                #expect(try Data(contentsOf: group.appendingPathComponent(name)).isEmpty, "a lock holds nothing: \(name)")
            }
        }
    }

    @Test func whatTheStoresWroteIsGoneToo() async throws {
        try await withRemovedPhone(latchedFirst: false) { stores in
            let writers = AppStoresSwapTests()
            writers.pairComputer()
            _ = try await writers.writeOneFileWithEach()
            try #require(try files(below: stores.places.support).count > 10)
            stores.accountDeletionGate.reportRemoved(.removedElsewhere)

            try await stores.forgetAccount()

            #expect(try files(below: stores.places.support) == Self.phoneFiles)
            #expect(try files(below: stores.places.caches) == [])
            let left = try files(below: #require(stores.places.group())).filter { !$0.hasSuffix(".lock") }
            #expect(left.isEmpty, "\(left.sorted())")
        }
    }

    /// Each store is used, forgets, and is used again. It may bring back nothing
    /// it held before, neither in what it answers nor in what it writes.
    @Test func noStoreBringsBackWhatItHeld() async throws {
        try await withRemovedPhone(latchedFirst: false) { stores in
            AppStoresSwapTests().pairComputer()
            let attention = AttentionModel(defaults: stores.settings)
            let choices = HeadModelChoicesStore(client: FixtureManagementClient(),
                                                file: ModelPickerCache.file(computer: "computer", name: "choices"))
            stores.headModelChoices["computer"] = choices

            try await use(stores, attention, choices, "zzold")
            #expect(try text(in: stores).contains("zzold-"), "the stores wrote nothing to forget")
            stores.accountDeletionGate.reportRemoved(.removedHere)
            try await stores.forgetAccount(alsoPins: true)
            #expect(try !text(in: stores).contains("zzold-"))

            #expect(stores.compositions.composition(for: "zzold-session", on: "computer").draft.isEmpty)
            #expect(stores.askDrafts.all.isEmpty)
            let reopened = AppStores(relaunching: stores)
            await reopened.outbox.start()
            #expect(reopened.outbox.messages().isEmpty)
            #expect(await stores.sentMessages.messages(forSession: "zzold-session").isEmpty)
            #expect(await stores.pushWakes.all().isEmpty)
            #expect(await stores.avatarFailures.all().isEmpty)
            #expect(stores.reviews.drafts?.all.isEmpty == true)
            #expect(attention.muted.isEmpty)
            #expect(choices.head(for: "zzold-agent") == nil)

            stores.accountDeletionGate.finishSigningOut()
            AppStoresSwapTests().pairComputer()
            try await use(stores, attention, choices, "zznew")
            let written = try text(in: stores)
            #expect(written.contains("zznew-"))
            #expect(!written.contains("zzold-"), "\(written.ranges(of: "zzold-").count) places hold something of the old account")
        }
    }

    private func use(_ stores: AppStores, _ attention: AttentionModel,
                     _ choices: HeadModelChoicesStore, _ mark: String) async throws {
        stores.compositions.setDraft("\(mark)-draft", for: "\(mark)-session", on: "computer")
        await stores.unsentDrafts.settledForTesting()
        stores.askDrafts.save(PreservedDraft(question: "\(mark)-question", answer: "\(mark)-answer"),
                              for: .init(computerID: "computer", requestID: "\(mark)-ask"))
        await stores.outbox.start()
        let written = Int64(Date().timeIntervalSince1970 * 1000)
        let postID = OutboxDriver.newID()
        let post = await stores.outbox.send(.init(id: postID, to: .room(
            room: .init(computer: "computer", room: "\(mark)-room"), urgent: false, answers: nil),
            text: "\(mark)-post", files: [], written: written), from: .init())
        let letter = SendingRig.letter("\(mark)-words", written: written)
        let message = await stores.outbox.send(letter, from: .init())
        try #require(post == .done(id: postID) && message == .done(id: letter.id))
        await stores.sentMessages.keep(SentMessage(id: "\(mark)-sent", text: "\(mark)-sent"), forSession: "\(mark)-session")
        await stores.pushWakes.record(.noMatch, askID: "\(mark)-ask")
        await stores.avatarFailures.record("\(mark)-detail")
        let drafts = try #require(stores.reviews.drafts)
        try drafts.save(ReviewNoteDraft(kind: .comment, text: "\(mark)-note"),
                        for: .init(computer: "computer", subject: .review("\(mark)-review")))
        try drafts.finishWriting()
        stores.sessionRoutes.publish(
            SessionRouteBinding(computer: 0, harness: "harness", session: "\(mark)-session", route: .occipital), computerID: "computer")
        await stores.chatCopies.write(Data("\(mark)-chat".utf8), for: .init(computer: "computer", harness: "h", session: "s"))
        stores.toolDesigns.keep(ToolDisplayCache(templates: ["\(mark)-template": "{}"]))
        let designs = stores.places.toolDesigns.path
        try #require(await ChatScreenSupport.eventually { FileManager.default.fileExists(atPath: designs) })
        stores.shareTargets.publishRooms([.init(roomId: "\(mark)-room", title: "\(mark)-title", computer: "c", computerName: "n")])
        stores.shareTargets.publishAgents([], namesComputers: mark == "zznew")

        stores.thinkingLatency.record(1, connection: "\(mark)-connection")
        _ = stores.pageGreetings.takeGreeting(for: "\(mark)-agent")
        _ = stores.spentPairingCodes.spend("\(mark)-digest", until: .max, now: Date(timeIntervalSince1970: 0))
        attention.setMuted(true, computerKey: "\(mark)-computer")
        let levels = try #require(ChatLevelsTable.load()).levels.map(\.id)
        let picks = try #require(stores.chatLevels.picks)
        picks.pick(try #require(levels.last), for: "\(mark)-agent")
        _ = ChatLevelStore(defaults: stores.settings, table: try #require(ChatLevelsTable.load()))
        FleetFilterStore(defaults: stores.settings).save(FleetFilter(labels: ["\(mark)-label"]))
        DetailsTabPreferences(defaults: stores.settings).remember(.setup, agentID: "\(mark)-agent")
        choices.remember(RunnerHeadDetails(runnerHeadModel: nil, runnerModule: "\(mark)-runner", runnerHarness: nil,
                                          pendingPlanChanges: nil, pendingPlanChangesSince: nil), agent: "\(mark)-agent")
        await choices.flush()
    }

    // MARK: Settings

    /// Collected from the source, so that a setting added later has to be put on
    /// one of the two lists.
    private static let settingsThatGo: Set<String> = [
        "add-computer.tries", "alfonso.account.email", "alfonso.pairing.spent-codes", "asks.documentsOpenedAtMs", "attention.mutedComputers", "avatar.pageGreetings", "calls.callableFonsos",
        "chat.thinking.receipt-latencies.v1", "chatLevels.agentDetails", "details.tabByAgent", "fed.app.session.id",
        "fed.computer.awaits-continue", "fed.computer.ended-pairings", "fed.computer.key-pairings", "fed.computer.listed-in-account", "fed.computer.machine-ids", "fed.computer.machine-ids.changed", "fed.dev.peer.settings", "fed.dev.peer.settings.unreadable",
        "fed.paired.computers", "fed.paired.computers.unreadable", "fed.remote-pairing.labels", "fleet.failedTurnsSeen", "fonso.move.unanswered-starts",
        "home.dock-filter", "pages.runFully", "presence.closedUntil",
        "quotas.savedResetOpenRequests", "quotas.savedResetOpenEffects", "rdv.token-renewal.state", "reviews.lastOpenedAtMs",
        // Only ever removed: what earlier builds wrote.
        "account-deletion.signed-out", "account-deletion.needs-replacement-push-key", "chatToolDetails", "dictation.failures.v1",
        "messageDedupeEvidenceByComputer", "reader.transcript-content",
    ]

    @Test func everySettingInTheSourceStaysForAReasonOrGoes() throws {
        let folder = AppStoresPlacesTestsHelpers.root.appendingPathComponent("Alfonso")
        let files = try #require(FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil))
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" && !$0.lastPathComponent.contains("Fixture") }
        var found: Set<String> = []
        for file in files {
            let source = try String(contentsOf: file, encoding: .utf8)
            guard source.contains("efaults") || source.contains("references") || source.contains("storageKey") else { continue }
            // A key is a word with dots or capitals, given by name or where it is used.
            for match in source.matches(of: /(?:static let \w*[kK]ey|static let (?:isOn|colour|landingTime)|private let key|let name) = "([A-Za-z][\w.-]+)"/) {
                found.insert(String(match.output.1))
            }
            for match in source.matches(of: /[dD]efaults\??\.(?:\w+\(forKey: |set\([^\n]*, forKey: |removeObject\(forKey: )"([\w.-]+)"/) {
                found.insert(String(match.output.1))
            }
        }
        #expect(found.count > 30)
        let kept = Set(KeptSettings.reasons.keys)
        #expect(kept.isDisjoint(with: Self.settingsThatGo))
        // The name of a signal between the app and the share sheet, not of a setting.
        found.remove("io.cortexkit.alfonso.share-inbox")
        #expect(found.subtracting(kept) == Self.settingsThatGo)
        #expect(kept.subtracting(found).isEmpty, "a kept setting that nothing writes: \(kept.subtracting(found))")
        for (key, reason) in KeptSettings.reasons { #expect(reason.count > 20, "\(key)") }
    }

    @Test func onlyTheListedSettingsAreLeftAfterEveryStoreWrote() async throws {
        try await withRemovedPhone(latchedFirst: false) { stores in
            try await AppStoresSwapTests().writeOneSettingWithEach()
            // That wrote a deleted account too. This phone was removed.
            stores.accountDeletionGate.finishSigningOut()
            let shared = try #require(stores.groupSettings)
            stores.settings.set(["computer": 1], forKey: "fed.batch-pairing.labels.account")
            stores.settings.set("later", forKey: "a.setting.of.a.later.version")
            stores.settings.set(true, forKey: "tapKeyDeletionOwed")
            stores.settings.set(Data("newest".utf8), forKey: AccountKeyProof.savedListKey)
            stores.accountDeletionGate.reportRemoved(.removedHere)
            stores.accountDeletionGate.keepLosses(AccountLossCounts(messages: 1))

            try await stores.forgetAccount(alsoPins: true)

            let left = Set(stores.settings.dictionaryRepresentation().keys)
            #expect(left == [
                "agentDetails.tab", "chat.sendEffect.isOn", "avatar.robotsOnAgentPages", "chatLevels.workNotesInPlace",
                "tapKeyDeletionOwed", AccountKeyProof.savedListKey,
                "account-deletion.terminal", "account-deletion.deleted-ids", "account-deletion.last-latched-at",
                "account-removal.reason", "account-removal.losses",
            ])
            #expect(left.isSubset(of: KeptSettings.reasons.keys))
            #expect(Set(shared.dictionaryRepresentation().keys) == ["appAppearance", "hapticsEnabled"])
            #expect(AppearancePreference(defaults: shared).selection == .dark)
        }
    }

    @Test func thePinsGoOnlyWithTheKeysOfTheComputers() async throws {
        try await withRemovedPhone { stores in
            AppStoresSwapTests().pairComputer()
            try await stores.forgetAccount()
            #expect(PairedComputerList.load().count == 1, "each computer's keys are deleted by its entry in this list")
            try await stores.forgetAccount(alsoPins: true)
            #expect(PairedComputerList.load().isEmpty)
        }
    }

    // MARK: Connection state

    /// The library's own reset replaces the database file. Nothing of a computer
    /// may be left in it, and a folder named after a computer goes as a whole.
    @Test func theConnectionStateHoldsNoComputerAnyMore() async throws {
        try await withTemporaryFolder { folder in
            let stores = AppStores(temporaryFolder: folder)
            let keys = FedKeychainPrivateKeyStore(service: "io.cortexkit.alfonso.tests.removed-phone.\(UUID())")
            defer {
                SecItemDelete([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: keys.service,
                               kSecUseDataProtectionKeychain as String: true] as CFDictionary)
            }
            let computer = Data((0..<32).map { UInt8(0x60 + $0) })
            let oldKey = try await keys.staticPublicKey()
            for name in [FedSettings.legacyPeerLabel, "Harbors-Studio"] {
                let store = try FedSQLiteStateStore(applicationSupportBaseURL: stores.places.support, identityNamespace: name)
                _ = try await store.open(localPublicKey: oldKey)
                try await store.observePeerHello(responderStaticPublicKey: computer, peerIncarnation: "old-incarnation",
                                                 peerLedgerEpoch: "old-epoch")
                try await store.close()
            }
            let state = stores.places.connectionState
            // However the library writes a key down, one of these is how it does.
            let traces = [computer, Data(HexEncoding.encode(computer).utf8), computer.base64EncodedData()]
            #expect(try traces.contains { try holds($0, below: state) } && holds(Data("old-epoch".utf8), below: state))

            let fresh = try FedSQLiteStateStore(applicationSupportBaseURL: stores.places.support,
                                                identityNamespace: FedSettings.legacyPeerLabel)
            _ = try await FedIdentityReset.replaceNoiseKey(keyStore: keys, stateStore: fresh)
            try await stores.forgetConnectionState(exceptFor: FedSettings.legacyPeerLabel)

            #expect(try FileManager.default.contentsOfDirectory(atPath: state.path) == [FedSettings.legacyPeerLabel])
            for trace in traces + [oldKey, Data("old-epoch".utf8), Data("old-incarnation".utf8), Data("Harbor".utf8)] {
                #expect(try !holds(trace, below: state))
            }
        }
    }

    @Test func aFolderInUseIsNotTakenAwayFromItsDatabase() async throws {
        try await withTemporaryFolder { folder in
            let stores = AppStores(temporaryFolder: folder)
            let store = try FedSQLiteStateStore(applicationSupportBaseURL: stores.places.support, identityNamespace: "Studio")
            _ = try await store.open(localPublicKey: Data(repeating: 7, count: 32))
            await #expect(throws: FedStateStoreInUse.self) { try await stores.forgetConnectionState(exceptFor: "home-mac") }
            #expect(FileManager.default.fileExists(atPath: stores.places.connectionState.appendingPathComponent("Studio").path))
            try await store.close()
            try await stores.forgetConnectionState(exceptFor: "home-mac")
            #expect(try FileManager.default.contentsOfDirectory(atPath: stores.places.connectionState.path) == [])
        }
    }

    // MARK: Support

    private func withRemovedPhone(latchedFirst: Bool = true, _ body: @MainActor (AppStores) async throws -> Void) async throws {
        try await withTemporaryFolder { folder in
            try await withOwnStoresInUse {
                let stores = AppStores(temporaryFolder: folder)
                AppStores.use(stores)
                if latchedFirst { stores.accountDeletionGate.reportRemoved(.removedHere) }
                try await body(stores)
            }
        }
    }

    private func plant(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("old".utf8).write(to: url)
    }

    private func regularFiles(below folder: URL) -> [URL] {
        FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey])?
            .compactMap { $0 as? URL }
            .filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true } ?? []
    }

    private func files(below folder: URL) throws -> Set<String> {
        let root = folder.resolvingSymlinksInPath().path + "/"
        return Set(regularFiles(below: folder).map { $0.resolvingSymlinksInPath().path.replacingOccurrences(of: root, with: "") })
    }

    private func holds(_ bytes: Data, below folder: URL) throws -> Bool {
        try regularFiles(below: folder).contains { try Data(contentsOf: $0).range(of: bytes) != nil }
    }

    /// Everything the stores keep, as text.
    private func text(in stores: AppStores) throws -> String {
        let folders = [stores.places.support, stores.places.caches, try #require(stores.places.group())]
        let written = try folders.flatMap(regularFiles(below:)).map { String(decoding: try Data(contentsOf: $0), as: UTF8.self) }
        let settings = [stores.settings, try #require(stores.groupSettings)].flatMap { defaults in
            defaults.dictionaryRepresentation().map { key, value in
                key + " " + ((value as? Data).map { String(decoding: $0, as: UTF8.self) } ?? "\(value)")
            }
        }
        return (written + settings).joined(separator: "\n")
    }
}
