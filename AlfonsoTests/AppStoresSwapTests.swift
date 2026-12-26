import CryptoKit
import Foundation
import Security
import Testing
@testable import Alfonso

/// What changes, and what doesn't, when the app is given other stores. The
/// first of two containers stands for the app's own, so nothing here comes
/// near what the test host really keeps.
@MainActor
struct AppStoresSwapTests {
    /// Runs `body` with `first` in use, and hands it the container to change to.
    private func withTwoContainers(
        _ body: @MainActor (_ first: AppStores, _ second: AppStores) async throws -> Void
    ) async throws {
        try await withTemporaryFolder { folder in
            try await withOwnStoresInUse {
                let first = AppStores(temporaryFolder: folder.appendingPathComponent("first", isDirectory: true))
                let second = AppStores(temporaryFolder: folder.appendingPathComponent("second", isDirectory: true))
                AppStores.use(first)
                try await body(first, second)
            }
        }
    }

    /// Pairs "computer" in the container in use. A draft is only saved for a
    /// computer that is paired.
    func pairComputer() {
        PairedComputerList.save([PairedComputer(peerPublicKeyHex: "computer", name: "Studio")])
    }

    func files(of stores: AppStores) throws -> [String] {
        try [stores.places.support, stores.places.caches, #require(stores.places.group())].flatMap { folder in
            FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey])?
                .compactMap { $0 as? URL }
                .filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true }
                .map(\.path) ?? []
        }
    }

    private func keychainIsEmpty(of stores: AppStores) -> Bool {
        stores.keychain.calls.copyAccounts([:]).status == errSecItemNotFound
    }

    @Test func everyStoreIsAnotherOne() async throws {
        let stores: [(name: String, instance: @MainActor () -> AnyObject)] = [
            ("UnsentDraftStore", { UnsentDraftStore.shared }), ("OutboxPersistence", { OutboxPersistence.standard }),
            ("MessageOutbox", { MessageOutbox.shared }), ("ChatUploadStore", { ChatUploadStore.shared }),
            ("ChatListCopies", { AppStores.current.chatCopies }), ("SentMessageStore", { SentMessageStore.shared }),
            ("SentPhotoStore", { SentPhotoStore.shared }), ("SessionRouteRegistry", { SessionRouteRegistry.shared }),
            ("AgentFleetDiskCache", { AgentFleetDiskCache.standard }), ("AskDraftStore", { AskDraftStore.standard }),
            ("UnknownRoomShares", { UnknownRoomShares.shared }), ("AccountDeletionCenter", { AccountDeletionCenter.live }),
            ("AttachmentRefusalLog", { AttachmentRefusalLog.shared }), ("PushWakeLog", { PushWakeLog.shared }),
            ("AvatarRenderDiagnosticLog", { AvatarRenderDiagnosticLog.shared }),
            ("VoiceRecordingStore", { VoiceRecordingStore.shared }), ("SecretApprovalJournal", { SecretApprovalJournal.device }),
            ("ManifestBindingJournal", { ManifestBindingJournal.device }), ("ReviewServices", { ReviewServices.shared }),
            ("OccipitalThumbnailStore", { OccipitalThumbnailStore.shared }), ("BoardSnapshotStore", { BoardSnapshotStore.shared }),
            ("RoomCacheStore", { RoomCacheStore.shared }), ("CatalogLogoStore", { CatalogLogoStore.shared }),
            ("CatalogPluginFaces", { CatalogPluginFaces.shared }), ("SiteIconStore", { SiteIconStore.shared }),
            ("PermissionsCache", { PermissionsCache.shared }), ("ShareTargetsPublisher", { ShareTargetsPublisher.shared }),
            ("AccountDeletionGate", { AccountDeletionGate.live }), ("DeviceTokenRenewal", { DeviceTokenRenewal.shared }),
            ("AppearancePreference", { AppearancePreference.shared }), ("SharedPreferences", { SharedPreferences.current }),
            ("AgentHistoryPreferences", { AgentHistoryPreferences.shared }), ("SendEffectSettings", { SendEffectSettings.shared }),
            ("ToolDesignCopies", { AppStores.current.toolDesigns }), ("AgentPageGreetings", { AgentPageGreetings.shared }),
            ("AgentPageRobotSettings", { AgentPageRobotSettings.shared }), ("MessageDedupeEvidence", { MessageDedupeEvidence.shared }),
            ("ThinkingLatencyStore", { ThinkingLatencyStore.shared }), ("PageRunFullyStore", { PageRunFullyStore.shared }),
            ("SpentPairingCodes", { SpentPairingCodes.live }), ("ReviewViewedStore", { ReviewViewedStore.standard }),
            ("ChatCompositionCache", { ChatCompositionCache.shared }), ("SeenInApp", { SeenInApp.shared }),
            ("ConfigConsentKeyRegistry", { ConfigConsentKeyRegistry.shared }), ("DeviceApprovalModel", { DeviceApprovalModel.shared }),
            ("DeviceApprovalNoticeInbox", { DeviceApprovalNoticeInbox.shared }),
            ("AgentCreatureDirectory", { AgentCreatureDirectory.shared }), ("ChatLinks", { ChatLinks.shared }),
            ("ChatAttachmentLimitsStore", { ChatAttachmentLimitsStore.shared }), ("VoiceWordListCache", { VoiceWordListCache.shared }),
        ]
        try await withTwoContainers { _, second in
            let before = stores.map { $0.instance() }
            for (store, held) in zip(stores, before) {
                #expect(store.instance() === held, "\(store.name) is made more than once")
            }
            AppStores.use(second)
            for (store, held) in zip(stores, before) {
                #expect(store.instance() !== held, "\(store.name) is the same in both")
            }
        }
    }

    /// One thing written with each store that has files. The names are those
    /// of `InstalledPlaces`.
    func writeOneFileWithEach() async throws -> (support: Set<String>, caches: Set<String>, group: Set<String>) {
        let drafts = UnsentDraftStore.shared
        drafts.setText("draft", for: .init(computer: "computer", place: .chat, id: "session"))
        await drafts.settledForTesting()
        let staged = try await OutboxPersistence.standard.storeDraft(
            MessageAttachment(mime: "text/plain", filename: "a.txt", data: Data("a".utf8)))
        try await ChatUploadStore.shared.preparing(computer: "computer", session: "session", message: "message")
        let outbox = RoomPostOutbox(directory: RoomPostOutbox.standardDirectory) { _ in nil }
        _ = try outbox.enqueue(.init(destination: .init(computer: "computer", roomId: "room"), sendId: UUID().uuidString,
                                     text: "post", urgent: false))
        await AppStores.current.chatCopies.write(
            Data("chat".utf8), for: .init(computer: "computer", harness: "harness", session: "session"))
        AppStores.current.toolDesigns.keep(ToolDisplayCache(templates: ["template": "{}"]))
        _ = await SentMessageStore.shared.append(SentMessage(id: "message", text: "sent"), forSession: "session")
        await SentPhotoStore.shared.keep(Data("photo".utf8), message: "message", index: 0)
        SessionRouteRegistry.shared.publish(
            SessionRouteBinding(computer: 0, harness: "harness", session: "session", route: .occipital), computerID: "computer")
        AgentFleetDiskCache.standard.save(try await readTestCacheSnapshot(), computerKeys: ["key-a", "key-b"])
        let picker = ModelPickerCacheWriter()
        picker.save(["model"], to: ModelPickerCache.file(computer: "computer", name: "names"))
        await picker.flush()
        AskDraftStore.standard.save(PreservedDraft(question: "question", answer: "answer"),
                                    for: .init(computerID: "computer", requestID: "ask"))
        let table = try #require(ChatLevelsTable.load())
        let level = try #require(table.levels.first)
        var values = level.values
        values.time.toggle()
        #expect(ChatLevelTuningStore(table: table).set(values, for: level.id))
        try UnknownRoomShares.shared.add(.init(
            shareId: "share", roomId: "room", computer: "computer", text: "text", sendId: "share", sharedAt: Date(),
            problem: .shareMayHaveArrived(since: Date())))
        let pending = PendingEnrollmentFile.live
        try pending.access.write(pending.url, Data("{}".utf8))
        await LiveLocalNetworkPermissionWarmer(browse: {}).warm()
        await AttachmentRefusalLog.shared.record(.tooMany(limit: 1), mime: "text/plain", acceptedTypes: [])
        await PushWakeLog.shared.record(.noPayload)
        await AvatarRenderDiagnosticLog.shared.record("detail")
        _ = VoiceRecordingStore.shared.newRecording(fileExtension: "m4a")
        try SecretApprovalJournal.device.save(.init(effect: "effect", computerKey: "computer", cardID: "card", envelope: Data()))
        try ManifestBindingJournal.device.save(.init(
            cardComputerKey: "computer", cardID: "card", vaultComputerKey: "vault",
            envelope: Data(#"{"proposal_id":"proposal"}"#.utf8), effect: nil, approved: false))
        let reviews = try #require(ReviewServices.shared.drafts)
        try reviews.save(ReviewNoteDraft(kind: .comment, text: "note"), for: .init(computer: "computer", subject: .review("review")))
        try reviews.finishWriting()

        await OccipitalThumbnailStore.shared.keep(
            .init(bytes: Data("a".utf8), mime: "image/png", width: 1, height: 1, video: nil),
            sha256: String(repeating: "a", count: 64))
        BoardSnapshotStore.shared.save(Data(#"{"blocks":[]}"#.utf8), agentID: "agent")
        await BoardSnapshotStore.shared.settle()
        RoomCacheStore.shared.saveList(.init(rows: []))
        await RoomCacheStore.shared.settle()
        AvatarGenomeDiskStore.standard.save(.init(genome: "ab", type: "wild", version: 1), fingerprint: String(repeating: "a", count: 16))
        await PermissionsCache.shared.write(
            .init(version: "1", modules: [], checkedAt: Date(), agentNames: [:]), computerID: "computer")

        ShareTargetsPublisher.shared.publishAgents(
            [.init(agentId: "agent", name: "Agent", computer: "computer", computerName: "Studio", session: "session")],
            namesComputers: false)
        try #require(PushReplayMarks.shared()).recordConfirmation(identifier: "confirmation")
        try #require(PushFailureHistory.shared()).append(.init(stage: PushExtensionStage.entered))
        // What tools look like is written a second after it was learned.
        let designs = AppStores.current.places.toolDesigns.path
        try #require(await ChatScreenSupport.eventually { FileManager.default.fileExists(atPath: designs) })
        withExtendedLifetime(staged) {}

        // The rest need a computer's or the account's reply, a connection or a
        // drawing. Their places are checked by name below.
        return (Set(InstalledPlaces.support.keys).subtracting(
                    ["account deletion notice", "account deletion view", "room actions", "review reads", "connection state"]),
                ["thumbnails", "boards", "rooms", "avatar genomes", "permissions"],
                Set(InstalledPlaces.group.keys).subtracting(["notification pictures"]))
    }

    @Test func filesAreWrittenOnlyBelowTheFolderInUse() async throws {
        try await withTwoContainers { first, second in
            AppStores.use(second)
            pairComputer()
            let written = try await writeOneFileWithEach()
            #expect(try files(of: first) == [])
            func check(_ names: Set<String>, _ places: [String: String], in folder: URL) {
                for name in names {
                    let place = places[name] ?? ""
                    #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent(place).path), "\(name)")
                }
            }
            check(written.support, InstalledPlaces.support, in: second.places.support)
            check(written.caches, InstalledPlaces.caches, in: second.places.caches)
            check(written.group, InstalledPlaces.group, in: try #require(second.places.group()))

            let unwritten = [
                AccountDeletionNoticeInbox.live.file, try hiddenURL("retained", of: AccountDeletionCenter.live),
                RoomLifecycleActions.defaultURL, ReviewReadStore.defaultURL,
                try hiddenURL("stateStoreBaseURL", of: PhoneLink(stateStoreNamespace: "walk")),
                URL(filePath: FedManagementClient.appCallerDirectory()), try hiddenURL("directory", of: SiteIconStore.shared),
                try #require(NotificationPicture.folder()),
            ]
            let folder = second.places.support.deletingLastPathComponent().path
            for url in unwritten { #expect(url.path.hasPrefix(folder + "/"), "\(url.path)") }
        }
    }

    /// One thing written with each store that keeps settings.
    func writeOneSettingWithEach() async throws {
        AccountEmailStore().save("someone@example.com")
        RenewalStateStore().save(RenewalState(tokenID: "token"))
        _ = FedManagementClient.appSessionID()
        #expect(ComputerMachineIDs.record("machine", forComputer: "computer"))
        FleetFilterStore(defaults: AppStores.current.settings).save(FleetFilter(labels: ["label"]))
        await MessageDedupeEvidence.shared.note(receiptShowsRepeats: true, session: "session", computer: "computer")
        AgentHistoryPreferences.shared.tab = .timeline
        SendEffectSettings.shared.isOn = true
        ThinkingLatencyStore.shared.record(1, connection: "computer")
        _ = AgentPageGreetings.shared.takeGreeting(for: "agent")
        AgentPageRobotSettings.shared.isOn = true
        PageRunFullyStore.shared.remember("page")
        ReviewViewedStore.standard.markOpened(computer: "computer", review: "review", atMs: 1)
        _ = SpentPairingCodes.live.spend("digest", until: .max, now: Date(timeIntervalSince1970: 0))
        let gate = AccountDeletionGate.live
        gate.reportDeleted(accountID: "account", generation: try gate.activeGeneration())

        FedSettings().save()
        _ = PeerAddressCache().store(addresses: ["10.0.0.1:1"], peerPublicKeyHex: "ab")
        AppearancePreference.shared.select(.dark)
        Haptics.isEnabled = false
    }

    @Test func settingsAreWrittenOnlyWhereTheyBelong() async throws {
        try await withTwoContainers { first, second in
            AppStores.use(second)
            try await writeOneSettingWithEach()

            #expect(Set(second.settings.dictionaryRepresentation().keys) == [
                "alfonso.account.email", "rdv.token-renewal.state", "fed.app.session.id", "fed.computer.machine-ids",
                "home.dock-filter", "messageDedupeEvidenceByComputer", "agentDetails.tab", "chat.sendEffect.isOn",
                "chat.thinking.receipt-latencies.v1", "avatar.pageGreetings",
                "avatar.robotsOnAgentPages", "pages.runFully", "reviews.lastOpenedAtMs", "alfonso.pairing.spent-codes",
                "account-deletion.terminal", "account-deletion.deleted-ids", "account-deletion.last-latched-at",
            ])
            let shared = try #require(second.groupSettings)
            #expect(Set(shared.dictionaryRepresentation().keys)
                == ["fed.dev.peer.settings", "fed.peer.addresses.ab", "appAppearance", "hapticsEnabled"])
            #expect(first.settings.dictionaryRepresentation().isEmpty)
            #expect(try #require(first.groupSettings).dictionaryRepresentation().isEmpty)
        }
    }

    @Test func keychainItemsAreKeptOnlyInTheKeychainInUse() async throws {
        try await withTwoContainers { first, second in
            AppStores.use(second)
            try DeviceTokenStore().store("device token")
            try EnrollmentTokenStore.live.store("enrollment token")
            try KeychainPhoneAppAttestKeys().save("key id", computerKey: Data([1]))
            #expect(ConfigConsentKeychain().addIfAbsent(Data([1]), service: "consent", account: "consent") == errSecSuccess)
            #expect(DeviceSecretKeychain().addIfAbsent(
                Data([1]), service: SecretDepositKey.service, account: SecretDepositKey.account) == errSecSuccess)
            let sealing = try PushSealingKey.shared.publicKeyHex()
            #expect(try PushSealingKey.shared.publicKeyHex() == sealing)
            _ = try PushTapKeyStore.shared.key()
            try PushSenderKeyStore.shared.recordMachineID("machine", forComputer: "computer")
            #expect(try PushSenderKeyStore.shared.computers().map(\.machineID) == ["machine"])
            let noise = try await DeviceKeys.x25519PrivateKey(), companion = try await DeviceKeys.ed25519PrivateKey()
            #expect(try await DeviceIdentity.staticPublicKeyHex() == HexEncoding.encode(noise.publicKey.rawRepresentation))
            #expect(try await DeviceKeys.ed25519PrivateKey().rawRepresentation == companion.rawRepresentation)
            #expect(try await second.keychain.phoneKeys().existingNoisePublicKey() == noise.publicKey.rawRepresentation)

            #expect(DeviceTokenStore().load() == "device token")
            #expect(keychainIsEmpty(of: first))
            AppStores.use(first)
            #expect(DeviceTokenStore().load() == nil)
        }
    }

    /// Two containers name their items alike, so pairings are told apart by
    /// container: forgetting every computer in one must not end the other's.
    @Test func forgettingComputersInOneLeavesTheOthersPairings() async throws {
        try await withTwoContainers { first, second in
            let pairing = PushSenderKeyStore.shared.pairingLifetime(forComputer: "computer")
            AppStores.use(second)
            #expect(PushSenderKeyStore.shared.pairingLifetime(forComputer: "computer") !== pairing)
            try PushSenderKeyStore.shared.retain(only: [])
            #expect(first.pushSenderKeys.isCurrentPairingGeneration(pairing.generation, forComputer: "computer"))
        }
    }

    @Test func aStoreTakenBeforeKeepsItsPlace() async throws {
        try await withTwoContainers { first, second in
            let drafts = UnsentDraftStore.shared, sent = SentMessageStore.shared, evidence = MessageDedupeEvidence.shared
            let tokens = DeviceTokenStore()
            pairComputer()
            AppStores.use(second)

            drafts.setText("draft", for: .init(computer: "computer", place: .chat, id: "session"))
            await drafts.settledForTesting()
            _ = await sent.append(SentMessage(id: "message", text: "sent"), forSession: "session")
            await evidence.note(receiptShowsRepeats: true, session: "session", computer: "computer")
            try tokens.store("token")

            #expect(try files(of: second) == [])
            #expect(FileManager.default.fileExists(atPath: first.places.unsentDrafts.path))
            #expect(FileManager.default.fileExists(atPath: first.places.sentMessages.path))
            #expect(first.settings.object(forKey: "messageDedupeEvidenceByComputer") != nil)
            #expect(second.settings.dictionaryRepresentation().isEmpty)
            #expect(tokens.load() == "token")
            #expect(keychainIsEmpty(of: second))
        }
    }

    /// The person can leave the sign-in page while the service still answers.
    @Test func aSignInUnderWayStoresItsTokenWhereItBegan() async throws {
        try await withTwoContainers { _, second in
            let login = LoginModel(), client = AccountClient(), calls = AccountDeletionCalls()
            AppStores.use(second)
            try login.persistDeviceToken("token")
            #expect(client.installedDeviceBearer() == "token")
            #expect(calls.bearer() == "token")
            #expect(DeviceTokenStore().load() == nil)
            #expect(keychainIsEmpty(of: second))
        }
    }

    /// The queries the stores of single keys send, attribute by attribute.
    @Test func keychainQueriesStayAsTheyWere() throws {
        let calls = RecordingKeychain()
        func expect(_ service: String, _ account: String?, group: String?, more: [String: String] = [:],
                    sourceLocation: SourceLocation = #_sourceLocation) {
            var query = [
                kSecClass as String: kSecClassGenericPassword as String, kSecAttrService as String: service,
                kSecUseDataProtectionKeychain as String: "1",
            ].merging(more) { $1 }
            query[kSecAttrAccount as String] = account
            query[kSecAttrAccessGroup as String] = group
            #expect(calls.takeFirst() == query, sourceLocation: sourceLocation)
        }
        let shared = "5R5846NBPW.io.cortexkit.alfonso.shared", consent = "5R5846NBPW.io.cortexkit.alfonso.consent"
        let afterUnlock = [kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String]
        let whenUnlocked = [kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String]
        let unsynced = [kSecAttrSynchronizable as String: "0"]

        var tap = PushTapKeyStore.installed
        tap.calls = calls
        _ = try tap.key()
        expect("io.cortexkit.alfonso.push-tap", "hmac-sha256-v1", group: shared)
        expect("io.cortexkit.alfonso.push-tap", "hmac-sha256-v1", group: shared, more: afterUnlock)

        let senders = PushSenderKeyStore.installed.using(calls, named: UUID().uuidString)
        try senders.recordMachineID("machine", forComputer: "computer")
        expect("io.cortexkit.alfonso.push-sender-keys", "computer", group: shared)
        expect("io.cortexkit.alfonso.push-sender-keys", "computer", group: shared)
        expect("io.cortexkit.alfonso.push-sender-keys", "computer", group: shared, more: afterUnlock)
        _ = try senders.computers()
        expect("io.cortexkit.alfonso.push-sender-keys", nil, group: shared)

        let keychain = ConfigConsentKeychain(calls: calls)
        _ = try keychain.read(service: "service", account: "account")
        expect("service", "account", group: consent, more: unsynced)
        _ = keychain.addIfAbsent(Data([1]), service: "service", account: "account")
        expect("service", "account", group: consent, more: unsynced.merging(whenUnlocked) { $1 })

        try DeviceKeys.replaceCompanionKey(calls: calls)
        expect("io.cortexkit.subc.fed", "relay-companion-ed25519", group: nil)
        expect("io.cortexkit.subc.fed", "relay-companion-ed25519", group: nil, more: afterUnlock)
        #expect(calls.takeFirst() == nil)
    }
}

/// Answers "no such item" to every read, takes every write, and remembers
/// each query without the item's bytes.
private final class RecordingKeychain: KeychainCalls, @unchecked Sendable {
    // Guarded by `lock`.
    private let lock = NSLock()
    private var queries: [[String: String]] = []

    func takeFirst() -> [String: String]? { lock.withLock { queries.isEmpty ? nil : queries.removeFirst() } }

    private func note(_ query: [String: Any]) {
        var query = query
        query[kSecValueData as String] = nil
        let text = query.mapValues { ($0 as? NSNumber)?.stringValue ?? "\($0)" }
        lock.withLock { queries.append(text) }
    }

    func copyData(_ query: [String: Any]) -> (status: OSStatus, data: Data?) { note(query); return (errSecItemNotFound, nil) }
    func copyAccounts(_ query: [String: Any]) -> (status: OSStatus, accounts: [String]) { note(query); return (errSecItemNotFound, []) }
    func copyGroup(_ query: [String: Any]) -> (status: OSStatus, group: String?) { note(query); return (errSecItemNotFound, nil) }
    func add(_ attributes: [String: Any]) -> OSStatus { note(attributes); return errSecSuccess }
    func update(_ query: [String: Any], _ changes: [String: Any]) -> OSStatus { note(query); return errSecItemNotFound }
    func delete(_ query: [String: Any]) -> OSStatus { note(query); return errSecItemNotFound }
}
