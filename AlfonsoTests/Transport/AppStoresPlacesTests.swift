import CryptoKit
import Foundation
import Security
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor
struct AppStoresPlacesTests {
    /// The place without the folder it has to be in.
    private func below(_ root: URL, _ url: URL) -> String {
        let root = root.standardizedFileURL.path, path = url.standardizedFileURL.path
        guard path != root else { return "" }
        return path.hasPrefix(root + "/") ? String(path.dropFirst(root.count + 1)) : path
    }

@Test func everyFileInApplicationSupportKeepsItsPlace() async throws {
        let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let picker = try #require(ModelPickerCache.file(computer: "a", name: "models"))
        #expect(below(root, picker) == "Alfonso/ModelPicker/61/models.json")
        let places: [String: URL] = [
            "unsent drafts": AppStores.current.places.unsentDrafts,
            "written": AppStores.current.places.written,
            "outbox": AppStores.current.places.outbox,
            "chat uploads": AppStores.current.places.chatUploads,
            "room post outbox": AppStores.current.places.roomPostOutbox,
            "conversations": try hiddenURL("directory", of: AppStores.current.chatCopies),
            "tool designs": try hiddenURL("file", of: AppStores.current.toolDesigns),
            "sent messages": AppStores.current.places.sentMessages,
            "sent photos": try hiddenURL("contents", of: SentPhotoStore.shared).deletingLastPathComponent(),
            "session routes": try hiddenURL("proofFile", of: SessionRouteRegistry.shared),
            "agent fleet": AgentFleetDiskCache.standard.file,
            "joined lists": try hiddenURL("file", of: AppStores.current.joinedLists),
            "model picker": picker.deletingLastPathComponent().deletingLastPathComponent(),
            "ask drafts": try hiddenURL("directory", of: AskDraftStore.standard),
            "chat level tuning": ChatLevelTuningStore.defaultURL,
            "unknown room shares": AppStores.current.places.unknownRoomShares,
            "pending enrollment": PendingEnrollmentFile.live.url,
            "account deletion notice": AccountDeletionNoticeInbox.live.file,
            "account deletion view": try hiddenURL("retained", of: AccountDeletionCenter.live),
            "added computers": try hiddenURL("file", of: AddedComputerInbox.live()),
            "update rounds": try hiddenURL("folder", of: AppStores.current.updateRounds),
            "local network warmed": LiveLocalNetworkPermissionWarmer.installMarker,
            "attachment refusals": try hiddenURL("fileURL", of: AttachmentRefusalLog.shared),
            "push wakes": try hiddenURL("fileURL", of: PushWakeLog.shared),
            "avatar failures": try hiddenURL("fileURL", of: AvatarRenderDiagnosticLog.shared),
            "voice recordings": VoiceRecordingStore.shared.directory,
            "vault answers": AppStores.current.vaultAnswers.folder,
            "removed computer key lists": AppStores.current.places.removedComputerKeyLists,
            "room actions": RoomLifecycleActions.defaultURL,
            "review drafts": ReviewDraftStore.defaultURL,
            "review reads": ReviewReadStore.defaultURL,
            "connection state": try hiddenURL("stateStoreBaseURL", of: PhoneLink(stateStoreNamespace: "places-test")),
            "caller directory": URL(filePath: FedManagementClient.appCallerDirectory()),
        ]
        #expect(places.mapValues { below(root, $0) } == InstalledPlaces.support)
    }

@Test func everyFileInCachesKeepsItsPlace() throws {
        let root = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let places: [String: URL] = [
            "thumbnails": try hiddenURL("directory", of: OccipitalThumbnailStore.shared),
            "boards": BoardSnapshotStore.shared.directory,
            "rooms": try hiddenURL("directory", of: RoomCacheStore.shared),
            "avatar genomes": AvatarGenomeDiskStore.standard.directory,
            "site icons": try hiddenURL("directory", of: SiteIconStore.shared),
            "permissions": try hiddenURL("folder", of: AppStores.current.permissions),
            "computer readings": try hiddenURL("folder", of: AppStores.current.computerReadings),
        ]
        // The other four aren't made in a hosted test, or are only read once.
        let readFromSource = ["transcript videos", "former sent photos", "catalog logos", "catalog plugin faces"]
        #expect(places.mapValues { below(root, $0) } == InstalledPlaces.caches.filter { !readFromSource.contains($0.key) })
        let source = try String(contentsOf: AppStoresPlacesTestsHelpers.root.appendingPathComponent("Alfonso/Base/Storage/AppPlaces.swift"), encoding: .utf8)
        for name in readFromSource {
            let place = try #require(InstalledPlaces.caches[name])
            #expect(source.contains("\"\(place)\""), "\(name)")
        }
    }

    /// Answers a made-up shared folder, so nothing asks for the real one.
    private final class MadeUpGroup: FileManager {
        static let folder = URL(filePath: "/made-up-group", directoryHint: .isDirectory)
        override func containerURL(forSecurityApplicationGroupIdentifier groupIdentifier: String) -> URL? {
            groupIdentifier == "group.io.cortexkit.alfonso" ? Self.folder : nil
        }
    }

@Test func everyFileInTheAppGroupKeepsItsPlace() throws {
        let manager = MadeUpGroup()
        let places: [String: URL] = [
            "share": try #require(ShareFolder.root(fileManager: manager)),
            "notification pictures": try #require(NotificationPicture.folder(fileManager: manager)),
            "push replay marks": try #require(PushReplayMarks.shared(fileManager: manager)).fileURL,
            "push failures": try #require(PushFailureHistory.shared(fileManager: manager)).fileURL,
        ]
        #expect(places.mapValues { below(MadeUpGroup.folder, $0) } == InstalledPlaces.group)
    }
}

/// The names under which settings and keychain items are kept.
@MainActor
struct InstalledNamesTests {
    /// The keys a store writes, told by letting it write into settings of its own.
    private func keys(_ write: @MainActor (UserDefaults) async throws -> Void) async throws -> Set<String> {
        let suite = "InstalledNames.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        try await write(defaults)
        return Set(defaults.persistentDomain(forName: suite)?.keys.map { $0 } ?? [])
    }

    @Test func accountSettingsKeepTheirKeys() async throws {
        #expect(try await keys { AccountEmailStore(defaults: $0).save("someone@example.com") } == ["alfonso.account.email"])
        #expect(try await keys {
            let gate = AccountDeletionGate(defaults: $0)
            gate.reportDeleted(accountID: "account", generation: try gate.activeGeneration())
        } == ["account-deletion.terminal", "account-deletion.deleted-ids", "account-deletion.last-latched-at"])
        #expect(try await keys { RenewalStateStore(defaults: $0).save(RenewalState(tokenID: "token")) }
            == ["rdv.token-renewal.state"])
        #expect(try await keys { _ = FedManagementClient.appSessionID(defaults: $0) } == ["fed.app.session.id"])
        #expect(ComputerMachineIDs.defaultsKey == "fed.computer.machine-ids")
    }

    @Test func pairingSettingsKeepTheirKeys() async throws {
        #expect(try await keys {
            _ = SpentPairingCodes(defaults: $0).spend("digest", until: .max, now: Date(timeIntervalSince1970: 0))
        } == ["alfonso.pairing.spent-codes"])
        #expect(try await keys {
            PairingBatchReceipt.Store.local(defaults: $0)
                .write("account", [PairingBatchReceipt(key: Data([1]), name: "a", fingerprint: "b", confirmer: "c")])
        } == ["fed.batch-pairing.labels.account"])
        var account = FedSettings()
        account.accountULID = "ulid"
        account.accountKeyId = "key"
        account.accountSigningPubkeyHex = "hex"
        #expect(try await keys {
            RemotePairingHints.local(account: account, phoneKey: "phone", defaults: $0)
                .write(RemotePairingHint(targetKey: "a", targetName: "b", confirmerName: "c"))
        } == ["fed.remote-pairing.labels.ulid:key:hex:phone"])
    }

    @Test func readingSettingsKeepTheirKeys() async throws {
        #expect(try await keys { FleetFilterStore(defaults: $0).save(FleetFilter(labels: ["a"])) } == ["home.dock-filter"])
        #expect(try await keys {
            let choice = AgentHistoryPreferences(defaults: $0)
            choice.tab = .timeline
            choice.workFilter = "mason"
        } == ["agentDetails.tab", "agentDetails.workFilter"])
        #expect(try await keys { DetailsTabPreferences(defaults: $0).remember(.setup, agentID: "a") }
            == ["details.tabByAgent"])
        #expect(try await keys {
            let effect = SendEffectSettings(defaults: $0)
            effect.isOn = true
            effect.colour = .ours
            effect.landingTime = 1
        } == ["chat.sendEffect.isOn", "chat.sendEffect.colour", "chat.sendEffect.oneLineTime"])
        #expect(try await keys { ThinkingLatencyStore(defaults: $0).record(1, connection: "a") }
            == ["chat.thinking.receipt-latencies.v1"])
        #expect(try await keys { _ = SavedResetRequests(defaults: $0).requestID(for: "a") }
            == ["quotas.savedResetOpenRequests"])
        #expect(SavedResetRequests.effectsKey == "quotas.savedResetOpenEffects")
        #expect(try await keys { _ = AgentPageGreetings(defaults: $0).takeGreeting(for: "a") } == ["avatar.pageGreetings"])
        #expect(try await keys { AgentPageRobotSettings(defaults: $0).isOn = true } == ["avatar.robotsOnAgentPages"])
        #expect(try await keys { PageRunFullyStore(defaults: $0).remember("a") } == ["pages.runFully"])
        #expect(try await keys { ReviewViewedStore(defaults: $0).markOpened(computer: "a", review: "b", atMs: 1) }
            == ["reviews.lastOpenedAtMs"])
    }

    @Test func sharedSettingsKeepTheirKeysAndSuite() async throws {
        #expect(AppGroup.identifier == "group.io.cortexkit.alfonso")
        #expect(FedSettings.defaultsKey == "fed.dev.peer.settings")
        #expect(FedSettings.unreadableBackupKey == "fed.dev.peer.settings.unreadable")
        #expect(FedSettings().stateStoreNamespace == "home-mac")
        #expect(PairedComputerList.defaultsKey == "fed.paired.computers")
        #expect(PairedComputerList.unreadableBackupKey == "fed.paired.computers.unreadable")
        #expect(AppearancePreference.key == "appAppearance")
        #expect(Haptics.preferenceKey == "hapticsEnabled")
        #expect(try await keys {
            _ = PeerAddressCache(defaults: $0).store(addresses: ["10.0.0.1:1"], peerPublicKeyHex: "AB")
        } == ["fed.peer.addresses.ab"])
    }

    @Test func keychainItemsKeepTheirNames() throws {
        #expect(AppPrivateKeychain.group == "5R5846NBPW.io.cortexkit.alfonso.consent")
        #expect(AppPrivateKeychain.legacyGroup == "5R5846NBPW.io.cortexkit.alfonso")
        #expect(PushSealingKey.accessGroup == "5R5846NBPW.io.cortexkit.alfonso.shared")
        #expect(AppPrivateKeychain.markerService == "io.cortexkit.alfonso.private.migration")
        #expect(AppPrivateKeychain.markerAccount == "default-group-items-moved-v1")
        #expect(AppPrivateKeychain.quarantineService == "io.cortexkit.alfonso.private.quarantine")

        func names(_ item: PrivateKeychainItem) -> [String] { [item.service, item.legacyService, item.account] }
        #expect(names(SecurityFrameworkTokenBacking.item)
            == ["io.cortexkit.alfonso.private.bearer", "io.cortexkit.alfonso", "rdv-device-token"])
        #expect(names(EnrollmentTokenStore.live.item)
            == ["io.cortexkit.alfonso.private.bearer", "io.cortexkit.alfonso", "rdv-enrollment-token"])
        #expect(names(KeychainDeviceApprovalActionKeyStore.item(derivePublicKey: { _ in nil }))
            == ["io.cortexkit.alfonso.private.device-approval-action", "io.cortexkit.subc.fed", "device-approval-action-p256"])
        #expect(names(SecretDepositKey.keychainItem)
            == ["io.cortexkit.alfonso.private.secret-deposit", "io.cortexkit.alfonso.secret-deposit", "agent-secret-deposit-x25519"])
        #expect(names(SecretPhoneKeyStore.approvalItem(derivePublicKey: { _ in nil }))
            == ["io.cortexkit.alfonso.private.secret-approval", "io.cortexkit.alfonso.secret-approval", "agent-secret-approval-p256"])
        #expect(names(KeychainPhoneAppAttestKeys().family.item(account: "a"))
            == ["io.cortexkit.alfonso.private.app-attest", "io.cortexkit.alfonso.app-attest", "a"])

        #expect(ConfigConsentKeyStore.service == "io.cortexkit.alfonso.config-consent")
        #expect(ConfigConsentKeyStore.account == "config-consent-p256")
        #expect(TapKeyStore.service == "io.cortexkit.alfonso.tap-key")
        #expect(TapKeyStore.account == "tap-key-p256")
        #expect(ConfigConsentKeychain.accessGroup == AppPrivateKeychain.group)
        #expect(PushSealingKey.service == "io.cortexkit.alfonso.push-seal")
        #expect(PushSealingKey.account == "hpke-recipient-x25519")
        #expect(PushSealingKey.shared.serviceForTesting == PushSealingKey.service)
        #expect(PushSenderKeyStore.service == "io.cortexkit.alfonso.push-sender-keys")
        #expect(PushSenderKeyStore.shared.serviceForTesting == PushSenderKeyStore.service)
        #expect(PushTapKeyStore.shared.service == "io.cortexkit.alfonso.push-tap")
        #expect(PushTapKeyStore.shared.accessGroup == PushSealingKey.accessGroup)
    }

    /// Names that are private to a store and have no other way in.
    @Test func hiddenNamesStayAsWritten() throws {
        for (file, names) in [
            ("Alfonso/Home/Attention.swift", ["attention.mutedComputers", "attention.order", "attention.tab"]),
            ("Alfonso/ChatLevels/ChatLevelStore.swift", ["chatLevels.agentDetails", "chatLevels.workerTranscriptDetail"]),
            ("Alfonso/Presence/OperatorPresenceService.swift", ["presence.closedUntil"]),
            ("Alfonso/Base/Push/PushTapAuthentication.swift", ["hmac-sha256-v1"]),
            ("Alfonso/Enrollment/DeviceKeys.swift", ["io.cortexkit.subc.fed", "relay-companion-ed25519"]),
        ] {
            let source = try String(contentsOf: AppStoresPlacesTestsHelpers.root.appendingPathComponent(file), encoding: .utf8)
            for name in names { #expect(source.contains("\"\(name)\""), "\(file)") }
        }
    }
}
